from datetime import datetime, timedelta, timezone

from firebase_admin import firestore
from google.cloud.firestore import Query


MAX_ATTEMPTS = 5
RUN_WINDOW = timedelta(minutes=3)
CLOSED = {"resolved", "exhausted", "unsupported"}


class SessionError(Exception):
    def __init__(self, code: int, detail: str):
        self.code = code
        self.detail = detail


def access(account: dict) -> str:
    tier = account.get("tier")
    return tier if tier in ("premium", "evaluator") else "free"


def now() -> datetime:
    return datetime.now(timezone.utc)


def event(kind: str, message: str, timestamp: datetime) -> dict:
    return {"kind": kind, "message": message, "at": timestamp}


def release_expired(session: dict, timestamp: datetime) -> None:
    if session["status"] != "running" or session["lease_until"] > timestamp:
        return
    latest = session["attempts"][-1]
    latest["status"] = "failed"
    latest["failure"] = "The attempt was interrupted. Try again if you have attempts remaining."
    latest["events"].append(event("attempt_interrupted", "The execution window expired.", session["lease_until"]))
    session["lease_until"] = None
    session["status"] = "exhausted" if len(session["attempts"]) == MAX_ATTEMPTS else "active"


def latest_category(session: dict) -> str | None:
    for attempt in reversed(session["attempts"]):
        if "result" in attempt:
            return attempt["result"]["category"]
    return None


def searchable_text(session: dict) -> str:
    parts = [session["problem"], session.get("resolution_feedback", "")]
    for attempt in session["attempts"]:
        result = attempt.get("result", {})
        parts += [attempt.get("feedback", ""), result.get("summary", ""), *result.get("steps", [])]
    return "\n".join(parts).casefold()


def public_session(session: dict) -> dict:
    return {key: value for key, value in session.items() if key != "lease_until"}


class FirestoreSessions:
    def __init__(self, client):
        self.client = client

    def account(self, uid):
        return self.client.collection("accounts").document(uid)

    def collection(self, uid):
        return self.account(uid).collection("sessions")

    def tier(self, uid: str) -> str:
        return access(self.account(uid).get().to_dict() or {})

    @staticmethod
    def read(reference, transaction=None) -> dict:
        session = reference.get(transaction=transaction).to_dict()
        if session is None:
            raise SessionError(404, "Troubleshooting session not found.")
        release_expired(session, now())
        return session

    def create(self, uid, session_id, problem):
        reference = self.collection(uid).document(session_id)

        @firestore.transactional
        def apply(transaction):
            existing = reference.get(transaction=transaction).to_dict()
            if existing is not None:
                if existing["problem"] != problem:
                    raise SessionError(409, "That session already has a different problem.")
                release_expired(existing, now())
                return public_session(existing)
            timestamp = now()
            session = {
                "id": session_id, "problem": problem, "status": "draft",
                "created_at": timestamp, "updated_at": timestamp,
                "attempts": [], "lease_until": None,
            }
            transaction.set(reference, session)
            return public_session(session)

        return apply(self.client.transaction())

    def get(self, uid, session_id):
        return public_session(self.read(self.collection(uid).document(session_id)))

    def check(self, uid, session_id, number, checked):
        reference = self.collection(uid).document(session_id)

        @firestore.transactional
        def apply(transaction):
            session = self.read(reference, transaction)
            attempts = session["attempts"]
            if number > len(attempts) or "result" not in attempts[number - 1]:
                raise SessionError(409, "That attempt has no repair steps.")
            attempt = attempts[number - 1]
            if any(step >= len(attempt["result"]["steps"]) for step in checked):
                raise SessionError(422, "That repair step does not exist.")
            # updated_at stays as it is so ticking a step does not reorder history.
            attempt["checked_steps"] = sorted(set(checked))
            transaction.set(reference, session)
            return public_session(session)

        return apply(self.client.transaction())

    def delete(self, uid, session_id):
        reference = self.collection(uid).document(session_id)

        @firestore.transactional
        def apply(transaction):
            # Attempts, events and feedback all live in this one document.
            if self.read(reference, transaction)["status"] == "running":
                raise SessionError(409, "Wait for the diagnosis to finish before deleting.")
            transaction.delete(reference)

        apply(self.client.transaction())

    def history(self, uid, after=None, category=None, status=None, text=""):
        text = text.casefold()
        sessions = self.collection(uid)
        query = sessions.order_by("updated_at", direction=Query.DESCENDING)
        if after:
            cursor = sessions.document(after).get()
            if not cursor.exists:
                raise SessionError(404, "The history cursor is no longer available.")
            query = query.start_after(cursor)
        if category is None and status is None and not text:
            query = query.limit(31)
        items = []
        for snapshot in query.stream():
            session = snapshot.to_dict()
            release_expired(session, now())
            if category is not None and latest_category(session) != category:
                continue
            if status is not None and (session["status"] == "resolved") != (status == "resolved"):
                continue
            if text and text not in searchable_text(session):
                continue
            items.append({
                "id": snapshot.id, "title": session["problem"][:100],
                "status": session["status"], "updated_at": session["updated_at"],
                "attempt_count": len(session["attempts"]),
            })
            if len(items) > 30:
                break
        return {"items": items[:30], "next_cursor": items[29]["id"] if len(items) > 30 else None}

    def reserve(self, uid, session_id, number, feedback, has_screenshot):
        reference = self.collection(uid).document(session_id)

        @firestore.transactional
        def apply(transaction):
            session = self.read(reference, transaction)
            attempts = session["attempts"]
            if number <= len(attempts):
                return False, public_session(session)
            if session["status"] == "running":
                raise SessionError(409, "An attempt is already running.")
            if session["status"] in CLOSED or len(attempts) >= MAX_ATTEMPTS:
                raise SessionError(409, "This session is closed to new attempts.")
            if number != len(attempts) + 1:
                raise SessionError(409, "Refresh this session and try again.")
            if attempts and attempts[-1]["status"] == "completed" and not feedback:
                raise SessionError(422, "Describe what happened when you tried the previous steps.")
            if has_screenshot:
                account = self.account(uid).get(transaction=transaction).to_dict() or {}
                if access(account) == "free":
                    raise SessionError(403, "Screenshot analysis requires Premium access.")
            timestamp = now()
            attempts.append({
                "number": number, "status": "running", "feedback": feedback,
                "events": [event("attempt_started", f"Attempt {number} started.", timestamp)],
            })
            session.update(status="running", lease_until=timestamp + RUN_WINDOW, updated_at=timestamp)
            transaction.set(reference, session)
            return True, public_session(session)

        return apply(self.client.transaction())

    def edit_running(self, uid, session_id, number, change):
        reference = self.collection(uid).document(session_id)

        @firestore.transactional
        def apply(transaction):
            session = self.read(reference, transaction)
            attempts = session["attempts"]
            if session["status"] != "running" or len(attempts) != number:
                raise SessionError(409, "This attempt is no longer running.")
            timestamp = now()
            change(session, attempts[-1], timestamp)
            session["updated_at"] = timestamp
            transaction.set(reference, session)
            return public_session(session)

        return apply(self.client.transaction())

    def log(self, uid, session_id, number, kind, message):
        def append(session, attempt, timestamp):
            attempt["events"].append(event(kind, message, timestamp))

        self.edit_running(uid, session_id, number, append)

    def finish(self, uid, session_id, number, result=None):
        def finish_attempt(session, attempt, timestamp):
            session["lease_until"] = None
            session["status"] = "exhausted" if number == MAX_ATTEMPTS else "active"
            if result is None:
                attempt.update(status="failed", failure="The diagnosis service could not complete this attempt.")
                attempt["events"].append(event("attempt_failed", attempt["failure"], timestamp))
                return
            attempt.update(status="completed", result=result)
            if result["category"] == "unsupported":
                session["status"] = "unsupported"

        return self.edit_running(uid, session_id, number, finish_attempt)

    def resolve(self, uid, session_id, number, feedback):
        reference = self.collection(uid).document(session_id)

        @firestore.transactional
        def apply(transaction):
            session = self.read(reference, transaction)
            attempts = session["attempts"]
            if session["status"] == "resolved" and len(attempts) == number:
                return public_session(session)
            if (len(attempts) != number or session["status"] not in ("active", "exhausted")
                    or attempts[-1]["status"] != "completed"):
                raise SessionError(409, "Only the latest completed diagnosis can be marked resolved.")
            timestamp = now()
            attempts[-1]["events"].append(event("user_resolved", "You marked the issue resolved.", timestamp))
            session.update(status="resolved", resolution_feedback=feedback, updated_at=timestamp)
            transaction.set(reference, session)
            return public_session(session)

        return apply(self.client.transaction())
