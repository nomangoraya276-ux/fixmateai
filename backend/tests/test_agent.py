from types import SimpleNamespace

import pytest

from app.agent import DiagnosticAgent, Diagnosis, Gemini, Screenshot, Selection


class RecordedGemini:
    def __init__(self, category="network", tool="network_triage"):
        self.category = category
        self.tool = tool
        self.calls = []

    def generate(self, schema, instruction, payload, screenshot=None):
        self.calls.append((payload, screenshot))
        if schema is Selection:
            return Selection(category=self.category, tool=self.tool,
                             screenshot_observations="DNS_PROBE_FINISHED_NXDOMAIN")
        return Diagnosis(summary="Name resolution issue.", steps=["Check a second site."],
                         verification="Reload the original site.")


def test_agent_runs_selected_tool_and_uses_memory_and_image():
    model = RecordedGemini()
    events = []
    image = Screenshot(b"image fixture", "image/png")
    memory = [{"attempt": 1, "summary": "Checked connectivity"}]
    result = DiagnosticAgent(model).run(
        "Site unreachable", memory, "Other sites open", image,
        lambda event, detail: events.append(event),
    )
    assert result["category"] == "network"
    assert model.calls[0][1] is image
    assert model.calls[1][0]["memory"] == memory
    assert model.calls[1][0]["feedback"] == "Other sites open"
    assert model.calls[1][0]["tool_evidence"]["matched_codes"][0]["code"] == "DNS_PROBE_FINISHED_NXDOMAIN"
    assert events == ["gemini_started", "screenshot_reviewed", "scope_checked", "tool_completed",
                      "diagnosis_started", "diagnosis_completed"]


def test_out_of_scope_never_runs_tool_or_diagnosis():
    model = RecordedGemini("unsupported")
    result = DiagnosticAgent(model).run("Unrelated request", [], "", None, lambda *_: None)
    assert result["category"] == "unsupported"
    assert len(model.calls) == 1


def test_mismatched_tool_is_not_executed():
    model = RecordedGemini("software", "network_triage")
    DiagnosticAgent(model).run("App fails", [], "", None, lambda *_: None)
    assert model.calls[1][0]["tool_evidence"] == {}
    assert model.calls[1][0]["screenshot_observations"] == ""


@pytest.mark.parametrize(
    ("category", "tool", "code"),
    [
        ("software", "software_triage", "0XC000007B"),
        ("operating_system", "os_triage", "0X80070070"),
    ],
)
def test_selected_tool_matches_software_and_os_error_codes(category, tool, code):
    model = RecordedGemini(category, tool)
    result = DiagnosticAgent(model).run(
        f"I received error {code.lower()}.", [], "", None, lambda *_: None
    )
    assert result["category"] == category
    assert model.calls[1][0]["tool_evidence"]["matched_codes"][0]["code"] == code


def test_sdk_adapter_builds_multimodal_structured_request(monkeypatch):
    gemini = Gemini("test-key", "test-model")

    def generate(**kwargs):
        assert kwargs["model"] == "test-model"
        assert kwargs["contents"][1].inline_data.mime_type == "image/png"
        assert kwargs["contents"][1].inline_data.data == b"example"
        assert kwargs["config"].response_json_schema["title"] == "Selection"
        return SimpleNamespace(text='{"category":"network","tool":"none","screenshot_observations":""}')

    monkeypatch.setattr(gemini.client.models, "generate_content", generate)
    selection = gemini.generate(Selection, "Classify", {}, Screenshot(b"example", "image/png"))
    assert selection.category == "network"
