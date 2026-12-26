import base64
import binascii
import io
import json
import logging
import os
from contextlib import asynccontextmanager
from typing import Annotated, Literal
from uuid import UUID

import firebase_admin
from dotenv import load_dotenv
from fastapi import Depends, FastAPI, HTTPException, Path, Request
from fastapi.responses import JSONResponse
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from firebase_admin import auth, credentials, firestore
from PIL import Image, ImageOps
from pydantic import BaseModel, ConfigDict, Field, ValidationError
from starlette.concurrency import run_in_threadpool

from .agent import DiagnosticAgent, Gemini, Screenshot
from .sessions import FirestoreSessions, MAX_ATTEMPTS, SessionError


MAX_IMAGE = 5 * 1024 * 1024
MAX_BODY = ((MAX_IMAGE + 2) // 3) * 4 + 16 * 1024
logger = logging.getLogger(__name__)
bearer = HTTPBearer(auto_error=False)
AttemptNumber = Annotated[int, Path(ge=1, le=MAX_ATTEMPTS)]


class NewSession(BaseModel):
    model_config = ConfigDict(str_strip_whitespace=True)
    problem: str = Field(min_length=10, max_length=3000)


class HistorySearch(BaseModel):
    model_config = ConfigDict(str_strip_whitespace=True)
    query: str = Field(default="", max_length=200)
    category: Literal["network", "software", "operating_system"] | None = None
    status: Literal["resolved", "unresolved"] | None = None
    after: UUID | None = None


class Feedback(BaseModel):
    model_config = ConfigDict(str_strip_whitespace=True)
    feedback: str = Field(default="", max_length=1500)


class AttemptInput(Feedback):
    screenshot: str | None = None


class Checklist(BaseModel):
    checked: list[Annotated[int, Field(ge=0, le=4)]] = Field(max_length=5)


def parse_screenshot(encoded: str | None) -> Screenshot | None:
    if encoded is None:
        return None
    try:
        raw = base64.b64decode(encoded, validate=True)
        if len(raw) > MAX_IMAGE:
            raise SessionError(413, "Choose a screenshot smaller than 5 MiB.")
        with Image.open(io.BytesIO(raw), formats=["PNG", "JPEG", "WEBP"]) as image:
            if getattr(image, "n_frames", 1) != 1 or image.width * image.height > 16_000_000:
                raise SessionError(422, "Choose a still screenshot with at most 16 megapixels.")
            screenshot = ImageOps.exif_transpose(image).convert("RGB")
            screenshot.thumbnail((2400, 2400), Image.Resampling.LANCZOS)
            screenshot.info.clear()
            clean_image = io.BytesIO()
            screenshot.save(clean_image, format="JPEG", quality=92)
        return Screenshot(clean_image.getvalue(), "image/jpeg")
    except (ValueError, binascii.Error, OSError, Image.DecompressionBombError) as error:
        raise SessionError(422, "Choose a valid PNG, JPEG or WebP screenshot.") from error


def firebase_credential():
    """Admin key from a host's secret settings, or None for Application Default Credentials."""
    account = os.environ.get("FIREBASE_SERVICE_ACCOUNT")
    if not account:
        return None
    try:
        return credentials.Certificate(json.loads(account))
    except ValueError:
        # The original error can carry the key text, so it is not chained.
        raise RuntimeError("FIREBASE_SERVICE_ACCOUNT is not a valid service account key.") from None


def firebase_uid(token: str) -> str:
    return auth.verify_id_token(token, check_revoked=True)["uid"]


def create_app(store=None, agent=None, verify_uid=firebase_uid):
    @asynccontextmanager
    async def lifespan(api):
        if store is None:
            load_dotenv()
            project = os.environ.get("FIREBASE_PROJECT_ID")
            key = os.environ.get("GEMINI_API_KEY")
            if not project or not key:
                raise RuntimeError("Set FIREBASE_PROJECT_ID and GEMINI_API_KEY before starting FixMate AI.")
            firebase_admin.initialize_app(firebase_credential(), {"projectId": project})
            api.state.store = FirestoreSessions(firestore.client())
            api.state.agent = DiagnosticAgent(Gemini(
                key, os.environ.get("GEMINI_MODEL", "gemini-3.1-flash-lite")
            ))
        else:
            api.state.store = store
            api.state.agent = agent
        yield

    api = FastAPI(
        title="FixMate AI",
        version="1.0.0",
        lifespan=lifespan,
        telemetry={"tracing": False, "metrics": False, "logs": False},
    )

    @api.exception_handler(SessionError)
    async def session_error(_request, error):
        return JSONResponse(status_code=error.code, content={"detail": error.detail})

    def require_uid(credentials: Annotated[HTTPAuthorizationCredentials | None, Depends(bearer)]):
        if credentials is not None:
            try:
                return verify_uid(credentials.credentials)
            except (auth.CertificateFetchError, auth.InsufficientPermissionError) as error:
                raise HTTPException(503, "Firebase Authentication is unavailable.") from error
            except (ValueError, auth.InvalidIdTokenError, auth.ExpiredIdTokenError,
                    auth.RevokedIdTokenError, auth.UserDisabledError, auth.UserNotFoundError):
                pass
        raise HTTPException(401, "Sign in again to continue.", headers={"WWW-Authenticate": "Bearer"})

    CurrentUser = Annotated[str, Depends(require_uid)]

    @api.get("/health")
    def health():
        return {"status": "ok"}

    @api.get("/v1/me")
    def profile(request: Request, uid: CurrentUser):
        tier = request.app.state.store.tier(uid)
        return {"tier": tier, "screenshot_access": tier != "free", "max_attempts": MAX_ATTEMPTS}

    @api.get("/v1/sessions")
    def history(request: Request, uid: CurrentUser, after: UUID | None = None):
        return request.app.state.store.history(uid, str(after) if after else None)

    @api.post("/v1/sessions/search")
    def search(request: Request, body: HistorySearch, uid: CurrentUser):
        return request.app.state.store.history(
            uid, str(body.after) if body.after else None, body.category, body.status, body.query
        )

    @api.put("/v1/sessions/{session_id}")
    def create(request: Request, session_id: UUID, body: NewSession, uid: CurrentUser):
        return request.app.state.store.create(uid, str(session_id), body.problem)

    @api.get("/v1/sessions/{session_id}")
    def get(request: Request, session_id: UUID, uid: CurrentUser):
        return request.app.state.store.get(uid, str(session_id))

    @api.delete("/v1/sessions/{session_id}", status_code=204)
    def delete(request: Request, session_id: UUID, uid: CurrentUser):
        request.app.state.store.delete(uid, str(session_id))

    def execute(request, uid, session_id, number, body):
        sessions = request.app.state.store
        if body.screenshot is not None and sessions.tier(uid) == "free":
            raise SessionError(403, "Screenshot analysis requires Premium access.")
        screenshot = parse_screenshot(body.screenshot)
        started, session = sessions.reserve(uid, session_id, number, body.feedback, screenshot is not None)
        if not started:
            return session
        memory = [
            {key: attempt[key] for key in ("number", "status", "feedback", "result") if key in attempt}
            for attempt in session["attempts"][:-1]
        ]

        def emit(kind, message):
            sessions.log(uid, session_id, number, kind, message)

        try:
            result = request.app.state.agent.run(session["problem"], memory, body.feedback, screenshot, emit)
        except SessionError:
            raise
        except Exception as error:
            logger.warning("Diagnostic attempt failed (%s)", type(error).__name__)
            return sessions.finish(uid, session_id, number)
        return sessions.finish(uid, session_id, number, result)

    @api.put(
        "/v1/sessions/{session_id}/attempts/{number}",
        openapi_extra={
            "requestBody": {
                "required": True,
                "content": {"application/json": {"schema": AttemptInput.model_json_schema()}},
            },
        },
    )
    async def attempt(request: Request, session_id: UUID, number: AttemptNumber, uid: CurrentUser):
        data = bytearray()
        async for chunk in request.stream():
            if len(data) + len(chunk) > MAX_BODY:
                raise SessionError(413, "Choose a screenshot smaller than 5 MiB.")
            data.extend(chunk)
        try:
            body = AttemptInput.model_validate_json(data)
        except ValidationError as error:
            raise SessionError(422, "Send valid feedback and an optional screenshot.") from error
        return await run_in_threadpool(execute, request, uid, str(session_id), number, body)

    @api.put("/v1/sessions/{session_id}/attempts/{number}/resolution")
    def resolve(request: Request, session_id: UUID, number: AttemptNumber, body: Feedback, uid: CurrentUser):
        return request.app.state.store.resolve(uid, str(session_id), number, body.feedback)

    @api.put("/v1/sessions/{session_id}/attempts/{number}/checklist")
    def checklist(request: Request, session_id: UUID, number: AttemptNumber, body: Checklist, uid: CurrentUser):
        return request.app.state.store.check(uid, str(session_id), number, body.checked)

    return api


app = create_app()
