import asyncio
import json
import logging
from unittest.mock import AsyncMock, MagicMock, patch

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient
from pymongo import ReadPreference
from pymongo.errors import AutoReconnect, ConfigurationError, InvalidName, OperationFailure

import database
import health
import main
import serve
from request_errors import install_request_errors
from sync_test_support import TEST_DIGESTS
from websocket_manager import WebSocketManager


def make_client(collection=None, *, log_requests=False):
    app = FastAPI()
    if collection is not None:
        app.state.tasks_collection = collection
    install_request_errors(app, log_requests=log_requests)
    health.install_health_routes(app)
    return TestClient(app)


def test_liveness_is_independent_of_startup_readiness():
    client = make_client()
    live = client.get("/health/live")
    not_ready = client.get("/health/ready")
    assert live.status_code == 200 and live.json() == {"status": "live"}
    assert not_ready.status_code == 503 and not_ready.json() == {"status": "not_ready"}
    assert live.headers["Cache-Control"] == not_ready.headers["Cache-Control"] == "no-store"


@pytest.mark.parametrize("failure", [
    AutoReconnect("private MongoDB endpoint"),
    OperationFailure("private MongoDB credential diagnostic"),
])
def test_database_failure_and_recovery_emit_only_safe_state_transitions(failure, caplog):
    collection = MagicMock()
    read = AsyncMock(side_effect=[None, failure, failure, None])
    collection.with_options.return_value.find_one = read
    with caplog.at_level(logging.INFO, logger="health"):
        client = make_client(collection)
        responses = [client.get("/health/ready") for _ in range(4)]
    assert [response.status_code for response in responses] == [200, 503, 503, 200]
    collection.with_options.assert_called_with(read_preference=ReadPreference.PRIMARY)
    read.assert_awaited_with({"_id": None}, projection={"_id": 1})
    assert str(failure) not in caplog.text + "".join(response.text for response in responses)
    events = [json.loads(record.getMessage()) for record in caplog.records if record.name == "health"]
    assert [event["ready"] for event in events] == [True, False, True]
    assert events[1]["request_id"] == responses[1].headers["X-Request-ID"]


def test_readiness_deadline_returns_service_unavailable(monkeypatch):
    cancelled = False

    async def stalled_read(*_args, **_kwargs):
        nonlocal cancelled
        try:
            await asyncio.sleep(60)
        finally:
            cancelled = True

    monkeypatch.setattr(health, "READINESS_TIMEOUT_SECONDS", 0.01)
    collection = MagicMock()
    collection.with_options.return_value.find_one = stalled_read
    assert make_client(collection).get("/health/ready").status_code == 503
    assert cancelled


@pytest.mark.parametrize("enabled", [True, False])
def test_request_observations_are_optional_and_exclude_sensitive_request_values(enabled, caplog):
    client = make_client(log_requests=enabled)
    private = "synthetic-private-task-id"
    with caplog.at_level(logging.INFO, logger="request_errors"):
        response = client.get(
            "/task/" + private, params={"private_query": private},
            headers={"Authorization": f"Bearer {private}", "X-Request-ID": private},
        )
    records = [json.loads(record.getMessage()) for record in caplog.records if record.name == "request_errors"]
    if enabled:
        assert len(records) == 1
        observation = records[0]
        assert observation["event"] == "http.request"
        assert observation["status"] == 404
        assert observation["duration_ms"] >= 0
        assert observation["request_id"] == response.headers["X-Request-ID"]
        assert private not in caplog.text
    else:
        assert records == []


def test_socket_observations_exclude_owner_and_report_connections_once(caplog):
    owner = "synthetic-private-owner"
    socket = MagicMock()
    manager = WebSocketManager(log_connections=True)
    with caplog.at_level(logging.INFO, logger="websocket_manager"):
        assert manager.connect(owner, socket)
        assert manager.connect(owner, socket)
        manager.disconnect(owner, socket)
        manager.disconnect(owner, socket)
    assert owner not in caplog.text
    observations = [json.loads(record.getMessage()) for record in caplog.records]
    assert [(item["event"], item["active_connections"]) for item in observations] == [
        ("sync.socket.connected", 1), ("sync.socket.disconnected", 0),
    ]


@pytest.mark.parametrize(("variable", "value", "message"), [
    ("WEB_CONCURRENCY", "2", "one application worker"),
    ("MONGO_URL", "", "explicit MONGO_URL and MONGO_DATABASE"),
    ("MONGO_DATABASE", "", "explicit MONGO_URL and MONGO_DATABASE"),
    ("MOMENTUM_SYNC_TOKEN_DIGESTS", "", "at least one configured sync owner"),
])
def test_bad_production_configuration_fails_before_connecting_to_storage(variable, value, message, monkeypatch):
    monkeypatch.setenv("MOMENTUM_ENVIRONMENT", "production")
    monkeypatch.setenv("WEB_CONCURRENCY", "1")
    monkeypatch.setenv("MONGO_URL", "mongodb://127.0.0.1:38200")
    monkeypatch.setenv("MONGO_DATABASE", "momentum_fixture")
    if variable == "MOMENTUM_SYNC_TOKEN_DIGESTS":
        monkeypatch.setattr(main, "token_digests", {})
    else:
        monkeypatch.setenv(variable, value)
        monkeypatch.setattr(main, "token_digests", TEST_DIGESTS)
    with patch.object(main, "open_tasks_collection") as open_storage:
        with pytest.raises(RuntimeError, match=message), TestClient(main.app):
            pytest.fail("Production startup accepted invalid configuration.")
        open_storage.assert_not_called()


def test_production_entry_point_always_limits_itself_to_one_local_worker(monkeypatch):
    with patch.object(serve.uvicorn, "run") as run:
        monkeypatch.delenv("MOMENTUM_ENVIRONMENT", raising=False)
        with pytest.raises(SystemExit, match="MOMENTUM_ENVIRONMENT=production"):
            serve.main()
        run.assert_not_called()
        monkeypatch.setenv("MOMENTUM_ENVIRONMENT", "production")
        serve.main()
    assert run.call_args.args == ("main:app",)
    settings = run.call_args.kwargs
    assert settings["workers"] == 1
    assert settings["host"] == settings["forwarded_allow_ips"] == "127.0.0.1"
    assert settings["lifespan"] == "on"
    assert settings["timeout_graceful_shutdown"] == 30
    assert not settings["access_log"]
    assert settings["log_level"] == "warning"


def test_invalid_mongo_client_configuration_is_redacted():
    with (
        patch.object(database, "AsyncIOMotorClient", side_effect=ConfigurationError("private URI")),
        pytest.raises(RuntimeError, match="Invalid MongoDB connection configuration") as result,
        database.open_tasks_collection(),
    ):
        pytest.fail("The application opened storage with invalid MongoDB settings.")
    assert result.value.__suppress_context__
    assert "private URI" not in str(result.value)


def test_invalid_mongo_database_is_redacted_and_client_is_closed():
    client = MagicMock()
    client.__getitem__.side_effect = InvalidName("private database")
    with (
        patch.object(database, "AsyncIOMotorClient", return_value=client),
        pytest.raises(RuntimeError, match="Invalid MongoDB database name") as result,
        database.open_tasks_collection(),
    ):
        pytest.fail("The application opened storage with an invalid MongoDB database.")
    assert result.value.__suppress_context__
    assert "private database" not in str(result.value)
    client.close.assert_called_once_with()
