import base64
import io
from concurrent.futures import ThreadPoolExecutor
from copy import deepcopy
from threading import Lock
from uuid import uuid4

import pytest
from fastapi.testclient import TestClient
from PIL import Image

from app import main, sessions
from app.main import create_app


class Snapshot:
    def __init__(self, path, data):
        self.id = path[-1]
        self.exists = data is not None
        self.data = data

    def to_dict(self):
        return deepcopy(self.data)


class Document:
    def __init__(self, database, path):
        self.database = database
        self.path = path

    def collection(self, name):
        return Collection(self.database, (*self.path, name))

    def get(self, transaction=None):
        return Snapshot(self.path, self.database.docs.get(self.path))


class Collection(Document):
    def document(self, name):
        return Document(self.database, (*self.path, name))

    def order_by(self, field, direction):
        docs = [
            Snapshot(path, data) for path, data in self.database.docs.items()
            if path[:-1] == self.path
        ]
        return MemoryQuery(sorted(docs, key=lambda doc: doc.data[field], reverse=True))


class MemoryQuery:
    def __init__(self, docs):
        self.docs = docs

    def start_after(self, cursor):
        index = next(index for index, doc in enumerate(self.docs) if doc.id == cursor.id)
        return MemoryQuery(self.docs[index + 1:])

    def limit(self, limit):
        return MemoryQuery(self.docs[:limit])

    def stream(self):
        return iter(self.docs)


class MemoryDatabase:
    def __init__(self):
        self.docs = {("accounts", "teacher"): {"tier": "evaluator"}}
        self.lock = Lock()

    def collection(self, name):
        return Collection(self, (name,))

    def transaction(self):
        return self

    def set(self, reference, data):
        self.docs[reference.path] = deepcopy(data)

    def delete(self, reference):
        del self.docs[reference.path]


class RecordedAgent:
    def __init__(self):
        self.calls = []
        self.fail = False

    def run(self, problem, memory, feedback, screenshot, emit):
        self.calls.append((problem, memory, feedback, screenshot))
        emit("tool_completed", "Network evidence check matched zero known codes.")
        if self.fail:
            raise RuntimeError("Test provider failure")
        return {"category": "network", "summary": "Check whether other sites load.",
                "steps": ["Open a different site."], "verification": "Retry the original site.",
                "screenshot_observations": ""}


@pytest.fixture
def fixture(monkeypatch):
    database = MemoryDatabase()

    def transactional(func):
        def run(transaction):
            with transaction.lock:
                return func(transaction)
        return run

    monkeypatch.setattr(sessions.firestore, "transactional", transactional)
    agent = RecordedAgent()

    def verify(token):
        if token not in {"student", "teacher"}:
            raise ValueError("invalid test token")
        return token

    store = sessions.FirestoreSessions(database)
    with TestClient(create_app(store, agent, verify)) as client:
        yield client, store, agent


def auth(user="student"):
    return {"Authorization": f"Bearer {user}"}


def create(client, user="student"):
    path = f"/v1/sessions/{uuid4()}"
    response = client.put(path, headers=auth(user), json={"problem": "My laptop has no internet."})
    assert response.status_code == 200, response.text
    return path


def test_authorization_and_owner_isolation(fixture):
    client, _, _ = fixture
    assert client.get("/health").status_code == 200
    assert client.get("/v1/me").status_code == 401
    assert client.get("/v1/me", headers=auth("invalid")).status_code == 401
    assert client.get("/v1/me", headers=auth()).json()["tier"] == "free"
    assert client.get("/v1/me", headers=auth("teacher")).json()["tier"] == "evaluator"
    path = create(client)
    assert client.get(path, headers=auth("teacher")).status_code == 404
    assert client.get("/v1/sessions", headers=auth("teacher")).json()["items"] == []
    assert len(client.get("/v1/sessions", headers=auth()).json()["items"]) == 1


def test_screenshot_is_validated_and_premium_is_enforced(fixture):
    client, store, agent = fixture
    image = io.BytesIO()
    Image.new("RGB", (2, 2), "white").save(image, format="PNG")
    payload = {"screenshot": base64.b64encode(image.getvalue()).decode()}
    student = create(client)
    assert client.put(f"{student}/attempts/1", headers=auth(), json=payload).status_code == 403
    assert client.get(student, headers=auth()).json()["attempts"] == []
    teacher = create(client, "teacher")
    assert client.put(f"{teacher}/attempts/1", headers=auth("teacher"),
                      json={"screenshot": "invalid"}).status_code == 422
    assert client.put(f"{teacher}/attempts/1", headers=auth("teacher"), json=payload).status_code == 200
    assert agent.calls[0][3].mime_type == "image/jpeg"
    assert payload["screenshot"] not in str(store.client.docs)


def test_five_attempts_are_idempotent_include_memory_and_can_resolve(fixture):
    client, _, agent = fixture
    path = create(client)
    for attempt in range(1, 6):
        payload = {} if attempt == 1 else {"feedback": f"Step {attempt - 1} did not fix it"}
        response = client.put(f"{path}/attempts/{attempt}", headers=auth(), json=payload)
        assert response.status_code == 200, response.text
        if attempt == 1:
            duplicate = client.put(f"{path}/attempts/{attempt}", headers=auth(), json=payload)
            assert duplicate.json() == response.json()
            assert client.put(f"{path}/attempts/2", headers=auth(), json={}).status_code == 422
    session = response.json()
    assert session["status"] == "exhausted"
    assert len(session["attempts"]) == len(agent.calls) == 5
    assert len(agent.calls[-1][1]) == 4
    assert agent.calls[-1][2] == "Step 4 did not fix it"
    assert session["attempts"][-1]["events"][-1]["kind"] == "tool_completed"
    assert client.put(f"{path}/attempts/6", headers=auth(), json={}).status_code == 422
    response = client.put(f"{path}/attempts/5/resolution", headers=auth(), json={})
    assert response.json()["status"] == "resolved"


def test_failed_provider_attempt_is_saved_and_can_be_retried(fixture):
    client, _, agent = fixture
    path = create(client)
    agent.fail = True
    failed = client.put(f"{path}/attempts/1", headers=auth(), json={}).json()
    assert failed["attempts"][0]["status"] == "failed"
    assert failed["attempts"][0]["events"][-1]["kind"] == "attempt_failed"
    agent.fail = False
    assert client.put(f"{path}/attempts/2", headers=auth(), json={}).json()["attempts"][1]["status"] == "completed"


def test_concurrent_attempt_reservation_and_expiry(fixture):
    client, store, _ = fixture
    session_id = create(client).split("/")[-1]
    original_time = sessions.now()

    with ThreadPoolExecutor(max_workers=4) as executor:
        outcomes = list(executor.map(lambda _: store.reserve("student", session_id, 1, "", False)[0], range(4)))
    assert outcomes.count(True) == 1
    assert store.get("student", session_id)["status"] == "running"
    stored = store.client.docs["accounts", "student", "sessions", session_id]
    stored["lease_until"] = original_time
    assert store.get("student", session_id)["attempts"][0]["status"] == "failed"
    started, second = store.reserve("student", session_id, 2, "", False)
    assert started
    assert second["attempts"][0]["events"][-1]["kind"] == "attempt_interrupted"


def test_history_pages_keep_session_ownership(fixture):
    client, store, _ = fixture
    for index in range(31):
        store.create("student", str(uuid4()), f"Network issue {index}")
    first = client.get("/v1/sessions", headers=auth()).json()
    assert len(first["items"]) == 30
    second = client.get("/v1/sessions", headers=auth(), params={"after": first["next_cursor"]}).json()
    assert len(second["items"]) == 1
    assert second["next_cursor"] is None


def save(store, problem, category=None, status="active", user="student"):
    session_id = str(uuid4())
    store.create(user, session_id, problem)
    stored = store.client.docs["accounts", user, "sessions", session_id]
    stored["status"] = status
    if category:
        stored["attempts"] = [{"number": 1, "status": "completed", "feedback": "", "events": [],
                               "result": {"category": category, "summary": f"About {problem}"}}]
    return session_id


def search(client, user="student", **body):
    response = client.post("/v1/sessions/search", headers=auth(user), json=body)
    assert response.status_code == 200, response.text
    return response.json()


def test_history_filters_cover_every_page_and_only_the_owner(fixture):
    client, store, _ = fixture
    oldest = save(store, "Old printer software fault", "software", "resolved")
    for index in range(31):
        save(store, f"Network issue {index}", "network")
    draft = save(store, "Nothing diagnosed yet", status="draft")
    save(store, "Teacher software fault", "software", "resolved", "teacher")

    assert [item["id"] for item in search(client, category="software")["items"]] == [oldest]
    assert [item["id"] for item in search(client, status="resolved")["items"]] == [oldest]
    assert search(client, category="software", status="unresolved")["items"] == []
    first = search(client, category="network")
    second = search(client, category="network", after=first["next_cursor"])
    assert (len(first["items"]), len(second["items"]), second["next_cursor"]) == (30, 1, None)
    assert search(client, status="unresolved")["items"][0]["id"] == draft
    assert client.post("/v1/sessions/search", json={}).status_code == 401
    assert client.post("/v1/sessions/search", headers=auth(), json={"status": "x"}).status_code == 422


def test_history_search_covers_every_page_and_only_the_owner(fixture):
    client, store, _ = fixture
    oldest = save(store, "The PRINTER shows offline", "software")
    for index in range(31):
        save(store, f"Network issue {index}", "network")
    save(store, "Teacher printer problem", "software", user="teacher")

    assert [item["id"] for item in search(client, query="  printer ")["items"]] == [oldest]
    assert search(client, query="about the printer")["items"][0]["id"] == oldest
    assert search(client, query="printer", category="network")["items"] == []
    assert len(search(client, query="network issue")["items"]) == 30
    assert client.post("/v1/sessions/search", headers=auth(), json={"query": "x" * 201}).status_code == 422


def test_delete_removes_only_the_owners_finished_session(fixture):
    client, store, _ = fixture
    session_id = save(store, "Printer is offline", "network")
    path = f"/v1/sessions/{session_id}"
    assert client.delete(path).status_code == 401
    assert client.delete(path, headers=auth("teacher")).status_code == 404
    assert client.get(path, headers=auth()).status_code == 200

    store.reserve("student", session_id, 2, "Still offline", False)
    assert client.delete(path, headers=auth()).status_code == 409
    store.finish("student", session_id, 2)

    assert client.delete(path, headers=auth()).status_code == 204
    assert client.get(path, headers=auth()).status_code == 404
    assert client.delete(path, headers=auth()).status_code == 404
    assert not any(session_id in key for key in store.client.docs)


def test_ticked_steps_are_saved_for_the_owner_only(fixture):
    client, _, _ = fixture
    path = create(client)
    client.put(f"{path}/attempts/1", headers=auth(), json={})
    before = client.get(path, headers=auth()).json()
    checklist = f"{path}/attempts/1/checklist"

    assert client.put(checklist, json={"checked": [0]}).status_code == 401
    assert client.put(checklist, headers=auth("teacher"), json={"checked": [0]}).status_code == 404
    assert client.put(checklist, headers=auth(), json={"checked": [1]}).status_code == 422
    assert client.put(f"{path}/attempts/2/checklist", headers=auth(), json={"checked": []}).status_code == 409
    assert client.put(checklist, headers=auth(), json={"checked": [0, 0]}).status_code == 200

    after = client.get(path, headers=auth()).json()
    assert after["attempts"][0]["checked_steps"] == [0]
    assert after["updated_at"] == before["updated_at"]
    assert client.put(checklist, headers=auth(), json={"checked": []}).json()["attempts"][0]["checked_steps"] == []


def test_hosted_admin_key_comes_from_a_setting(monkeypatch):
    monkeypatch.setattr(main.credentials, "Certificate", lambda account: account)
    monkeypatch.delenv("FIREBASE_SERVICE_ACCOUNT", raising=False)
    assert main.firebase_credential() is None
    monkeypatch.setenv("FIREBASE_SERVICE_ACCOUNT", '{"type": "service_account"}')
    assert main.firebase_credential() == {"type": "service_account"}
    monkeypatch.setenv("FIREBASE_SERVICE_ACCOUNT", "private text, not JSON")
    with pytest.raises(RuntimeError) as error:
        main.firebase_credential()
    assert "private text" not in str(error.value)
