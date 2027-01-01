import json
import logging
import re
from pathlib import Path

import pytest

from app.app import app

MONITORING_TF = Path(__file__).parent.parent / "terraform" / "modules" / "monitoring" / "main.tf"


@pytest.fixture
def client():
    app.config["TESTING"] = True
    with app.test_client() as client:
        yield client


def parse_events(caplog):
    """Return every JSON log line the app wrote during the test, as dictionaries."""
    return [json.loads(record.getMessage()) for record in caplog.records]


def test_health_returns_200_and_json(client):
    response = client.get("/health")

    assert response.status_code == 200
    assert response.get_json() == {
        "status": "healthy",
        "message": "azure-appsec-pipeline is running",
    }


def test_health_logs_structured_event(client, caplog):
    with caplog.at_level(logging.INFO):
        client.get("/health")

    events = parse_events(caplog)
    assert events[-1]["event"] == "health_check"
    assert events[-1]["status"] == 200


def test_unknown_path_logs_not_found(client, caplog):
    with caplog.at_level(logging.INFO):
        response = client.get("/admin")

    assert response.status_code == 404
    event = parse_events(caplog)[-1]
    assert event["event"] == "not_found"
    assert event["path"] == "/admin"


def test_wrong_method_logs_method_not_allowed(client, caplog):
    with caplog.at_level(logging.INFO):
        response = client.post("/health")

    assert response.status_code == 405
    event = parse_events(caplog)[-1]
    assert event["event"] == "method_not_allowed"
    assert event["method"] == "POST"


def test_client_ip_trusts_only_last_forwarded_value(client, caplog):
    # A client can send its own fake X-Forwarded-For. The ingress appends the real IP last.
    headers = {"X-Forwarded-For": "1.2.3.4, 203.0.113.7"}
    with caplog.at_level(logging.INFO):
        client.get("/does-not-exist", headers=headers)

    assert parse_events(caplog)[-1]["client_ip"] == "203.0.113.7"


def test_user_agent_is_truncated(client, caplog):
    with caplog.at_level(logging.INFO):
        client.get("/health", headers={"User-Agent": "A" * 5000})

    assert len(parse_events(caplog)[-1]["user_agent"]) == 200


def test_client_ip_falls_back_to_the_connection_address(client, caplog):
    with caplog.at_level(logging.INFO):
        client.get("/health", environ_base={"REMOTE_ADDR": "198.51.100.9"})

    assert parse_events(caplog)[-1]["client_ip"] == "198.51.100.9"


def test_newline_in_path_cannot_fake_a_second_log_line(client, caplog):
    # %0A is a newline. If it reached the log as-is, an attacker could write their own event.
    with caplog.at_level(logging.INFO):
        client.get('/x%0A{"event":"health_check"}')

    assert len(caplog.records) == 1
    assert "\n" not in caplog.records[0].getMessage()
    assert parse_events(caplog)[0]["event"] == "not_found"


def test_logs_match_what_the_sentinel_query_reads(client, caplog):
    # The app and the detection rule live in different files. If someone renames an event or a
    # field in one of them, nothing crashes, the alert just never fires again.
    query = MONITORING_TF.read_text()
    fields_read = set(re.findall(r"AppEvent\.(\w+)", query))
    events_read = set(re.findall(r'"(\w+)"', re.search(r"EventName in \((.*?)\)", query).group(1)))

    with caplog.at_level(logging.INFO):
        client.get("/admin")
        client.post("/health")
    events = parse_events(caplog)

    assert fields_read and events_read
    assert {event["event"] for event in events} == events_read
    for event in events:
        assert fields_read <= event.keys()
