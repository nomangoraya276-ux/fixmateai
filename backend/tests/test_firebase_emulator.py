import os
from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

import firebase_admin
import httpx
import pytest
from fastapi.testclient import TestClient
from firebase_admin import credentials, firestore
from google.auth.credentials import AnonymousCredentials

from app.main import create_app
from app.sessions import FirestoreSessions


AUTH_HOST = os.environ.get("FIREBASE_AUTH_EMULATOR_HOST")
FIRESTORE_HOST = os.environ.get("FIRESTORE_EMULATOR_HOST")
pytestmark = pytest.mark.skipif(
    not AUTH_HOST or not FIRESTORE_HOST,
    reason="Run through the Firebase Authentication and Firestore emulators.",
)
PROJECT = "demo-fixmate"


class EmulatorCredentials(credentials.Base):
    def get_credential(self):
        return AnonymousCredentials()


def sign_up():
    response = httpx.post(
        f"http://{AUTH_HOST}/identitytoolkit.googleapis.com/v1/accounts:signUp",
        params={"key": "emulator-key"},
        json={"email": f"{uuid4().hex}@example.test", "password": "emulator-test-pass",
              "returnSecureToken": True},
    )
    response.raise_for_status()
    return response.json()["localId"], {"Authorization": f"Bearer {response.json()['idToken']}"}


def test_real_firebase_auth_rules_and_transactional_reservation():
    firebase = firebase_admin.initialize_app(EmulatorCredentials(), {"projectId": PROJECT})
    try:
        store = FirestoreSessions(firestore.client())
        uid, headers = sign_up()
        evaluator, evaluator_headers = sign_up()
        store.account(evaluator).set({"tier": "evaluator"})
        session_id = str(uuid4())
        path = f"/v1/sessions/{session_id}"

        with TestClient(create_app(store)) as client:
            assert client.get("/v1/me", headers=headers).json()["tier"] == "free"
            assert client.get("/v1/me", headers=evaluator_headers).json()["tier"] == "evaluator"
            assert client.put(path, headers=headers, json={"problem": "My laptop cannot join Wi-Fi."}).status_code == 200
            assert client.get(path, headers=evaluator_headers).status_code == 404
            assert client.put(f"{path}/attempts/1", headers=headers, json={"screenshot": "no"}).status_code == 403
            assert len(client.get("/v1/sessions", headers=headers).json()["items"]) == 1

            def reserve(_):
                return store.reserve(uid, session_id, 1, "", False)[0]

            with ThreadPoolExecutor(max_workers=2) as executor:
                assert list(executor.map(reserve, range(2))).count(True) == 1

            store.log(uid, session_id, 1, "test_event", "Verified a persisted event.")
            store.finish(uid, session_id, 1, {"category": "network", "summary": "Test result"})
            assert client.get(path, headers=headers).json()["attempts"][0]["events"][-1]["kind"] == "test_event"

        with TestClient(create_app(store)) as client:
            found = client.post("/v1/sessions/search", headers=headers, json={"query": "wi-fi"}).json()
            assert [item["id"] for item in found["items"]] == [session_id]
            store.account(uid).collection("sessions").document(session_id).update({
                "attempts": [{"number": 1, "status": "completed", "feedback": "", "events": [],
                              "result": {"category": "network", "summary": "Test", "steps": ["One"]}}],
            })
            ticked = client.put(f"{path}/attempts/1/checklist", headers=headers, json={"checked": [0]})
            assert ticked.status_code == 200, ticked.text
            assert client.get(path, headers=headers).json()["attempts"][0]["checked_steps"] == [0]
            spare = f"/v1/sessions/{uuid4()}"
            assert client.put(spare, headers=headers, json={"problem": "Delete this session."}).status_code == 200
            assert client.delete(spare, headers=evaluator_headers).status_code == 404
            assert client.delete(spare, headers=headers).status_code == 204
            assert client.get(spare, headers=headers).status_code == 404

        direct = httpx.get(
            f"http://{FIRESTORE_HOST}/v1/projects/{PROJECT}/databases/(default)/documents/accounts/{uid}/sessions/{session_id}",
            headers=headers,
        )
        assert direct.status_code == 403
    finally:
        firebase_admin.delete_app(firebase)
