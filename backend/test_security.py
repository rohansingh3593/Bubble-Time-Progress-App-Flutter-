import asyncio
import json
import logging
from datetime import datetime, timedelta, timezone
from types import SimpleNamespace
from unittest.mock import AsyncMock

import pytest
from fastapi import FastAPI, WebSocketDisconnect
from fastapi.testclient import TestClient

import main
from security import install_transport_policy, load_token_expirations, load_transport_policy
from sync_test_support import ALICE_TOKEN, BOB_TOKEN, TEST_DIGESTS, TaskCollection
from websocket_manager import WebSocketManager


WEB_ORIGIN = "https://app.example.test"
API_ORIGIN = "https://api.example.test"
WS_URL = "wss://api.example.test/ws"


@pytest.fixture
def production_client(monkeypatch):
    monkeypatch.setattr(main, "token_digests", TEST_DIGESTS)
    monkeypatch.setattr(main, "token_expirations", {})
    monkeypatch.setattr(main, "manager", WebSocketManager())
    app = FastAPI()
    app.state.tasks_collection = TaskCollection()
    install_transport_policy(app, {
        "MOMENTUM_ENVIRONMENT": "production",
        "CORS_ALLOWED_ORIGINS": WEB_ORIGIN,
    })
    app.include_router(main.app.router)
    # Requests use the in-process transport without running database startup.
    return TestClient(app, base_url=API_ORIGIN)


@pytest.mark.parametrize("configured", [
    None, "", "*", "null", "http://app.example.test", "https://*.example.test",
    "https://app.example.test/path", "https://app.example.test:65536",
    "https://localhost:8080", "https://[::1]invalid",
])
def test_production_requires_explicit_secure_origins(configured):
    env = {"MOMENTUM_ENVIRONMENT": "production"}
    if configured is not None:
        env["CORS_ALLOWED_ORIGINS"] = configured
    with pytest.raises(ValueError, match="CORS_ALLOWED_ORIGINS"):
        load_transport_policy(env)


def test_environment_defaults_and_explicit_origin_override():
    assert load_transport_policy({}) == (
        False, ("http://localhost:8080", "http://127.0.0.1:8080", "http://[::1]:8080"),
    )
    assert load_transport_policy({"MOMENTUM_ENVIRONMENT": "testing"}) == (
        False, ("http://app.test",),
    )
    assert load_transport_policy({"CORS_ALLOWED_ORIGINS": "http://localhost:9090"}) == (
        False, ("http://localhost:9090",),
    )
    assert load_transport_policy({"CORS_ALLOWED_ORIGINS": ""}) == (False, ())
    with pytest.raises(ValueError, match="MOMENTUM_ENVIRONMENT"):
        load_transport_policy({"MOMENTUM_ENVIRONMENT": "staging"})


def test_browser_origin_on_rest_preflight_read_and_write(production_client):
    approved_headers = {
        "Origin": WEB_ORIGIN,
        "Access-Control-Request-Method": "POST",
        "Access-Control-Request-Headers": "authorization, content-type",
    }
    preflight = production_client.options("/tasks", headers=approved_headers)
    assert preflight.status_code == 200
    assert preflight.headers["access-control-allow-origin"] == WEB_ORIGIN
    assert "Origin" in preflight.headers["vary"]

    denied_headers = {**approved_headers, "Origin": "https://other.example.test"}
    for response in (
        production_client.options("/tasks", headers=denied_headers),
        production_client.post("/tasks", headers={
            "Origin": denied_headers["Origin"], "Authorization": f"Bearer {ALICE_TOKEN}",
        }, json={"task_id": "denied"}),
    ):
        assert response.status_code == 403
        assert "access-control-allow-origin" not in response.headers

    headers = {"Origin": WEB_ORIGIN, "Authorization": f"Bearer {ALICE_TOKEN}"}
    assert production_client.get("/tasks", headers=headers).json() == []
    created = production_client.post("/tasks", headers=headers, json={"task_id": "allowed"})
    assert created.status_code == 200
    assert created.headers["access-control-allow-origin"] == WEB_ORIGIN
    assert "retry-after" in created.headers["access-control-expose-headers"].lower()
    native = production_client.get("/tasks", headers={"Authorization": f"Bearer {ALICE_TOKEN}"})
    assert [task["task_id"] for task in native.json()] == ["allowed"]


def test_production_accepts_only_secure_asgi_transport(production_client):
    response = production_client.get("http://api.example.test/sync/session", headers={
        "Authorization": f"Bearer {ALICE_TOKEN}", "X-Forwarded-Proto": "https",
    })
    assert response.status_code == 403
    with pytest.raises(WebSocketDisconnect) as denied:
        with production_client.websocket_connect("ws://api.example.test/ws"):
            pytest.fail("Production allowed an insecure socket")
    assert denied.value.code == 1008


@pytest.mark.parametrize("origin", [WEB_ORIGIN, None])
def test_approved_browser_and_native_websockets_authenticate(production_client, origin):
    headers = {"Origin": origin} if origin is not None else {}
    with production_client.websocket_connect(WS_URL, headers=headers) as socket:
        socket.send_json({"event": "authenticate", "token": ALICE_TOKEN})
        assert socket.receive_json() == {"event": "authenticated", "data": {}}
        socket.send_json({"event": "ping"})
        assert socket.receive_json() == {"event": "pong", "data": {}}


def test_unapproved_browser_websocket_is_denied_before_auth(production_client):
    with pytest.raises(WebSocketDisconnect) as denied:
        with production_client.websocket_connect(WS_URL, headers={"Origin": "https://other.example.test"}):
            pytest.fail("Production allowed an unapproved browser socket")
    assert denied.value.code == 1008
    assert main.manager.pending_handshakes == 0
    assert main.manager.active_connections == {}


def test_missing_malformed_and_revoked_credentials_fail_without_echo(production_client, caplog):
    caplog.set_level(logging.DEBUG)
    revoked_token = "revoked-qa-token-" * 3
    for headers in (
        {},
        {"Authorization": "Bearer short"},
        {"Authorization": f"Basic {ALICE_TOKEN}"},
        {"Authorization": f"Bearer {revoked_token}"},
        [("Authorization", f"Bearer {ALICE_TOKEN}"), ("Authorization", f"Bearer {BOB_TOKEN}")],
    ):
        response = production_client.get("/sync/session", headers=headers)
        assert response.status_code == 401
        assert response.json() == {"detail": "A valid sync token is required."}
    for payload in (
        {"event": "authenticate"}, {"event": "authenticate", "token": 7},
        {"event": "authenticate", "token": revoked_token},
    ):
        with production_client.websocket_connect(WS_URL) as socket:
            socket.send_json(payload)
            with pytest.raises(WebSocketDisconnect) as denied:
                socket.receive_json()
            assert denied.value.code == 1008
    assert not any(token in caplog.text for token in (ALICE_TOKEN, BOB_TOKEN, revoked_token))


def test_rest_and_websocket_are_owner_scoped_with_the_same_task_id(production_client):
    alice_headers = {"Authorization": f"Bearer {ALICE_TOKEN}"}
    bob_headers = {"Authorization": f"Bearer {BOB_TOKEN}"}
    with production_client.websocket_connect(WS_URL) as alice, \
            production_client.websocket_connect(WS_URL) as bob:
        alice.send_json({"event": "authenticate", "token": ALICE_TOKEN})
        bob.send_json({"event": "authenticate", "token": BOB_TOKEN, "user_id": "alice"})
        assert alice.receive_json()["event"] == bob.receive_json()["event"] == "authenticated"
        created = production_client.post("/tasks", headers=alice_headers, json={
            "task_id": "shared", "title": "Alice fixture", "user_id": "bob",
        }).json()["task"]
        assert alice.receive_json()["data"] == created
        bob.send_json({"event": "ping"})
        assert bob.receive_json()["event"] == "pong"

        assert [task["task_id"] for task in production_client.get("/tasks", headers=bob_headers).json()] == [
            "existing",
        ]
        assert production_client.put("/tasks/shared", headers=bob_headers, json={
            "title": "Bob update",
        }).status_code == 404
        assert production_client.delete("/tasks/shared", headers=bob_headers).status_code == 404
        assert production_client.delete("/tasks/shared/revision", headers=bob_headers, params={
            "expected_updated_at": created["updated_at"], "expected_record_id": created["_id"],
        }).status_code == 200
        assert production_client.get("/tasks", headers=alice_headers).json() == [created]

        bob_task = production_client.post("/tasks", headers=bob_headers, json={
            "task_id": "shared", "title": "Bob fixture",
        }).json()["task"]
        assert bob.receive_json()["data"] == bob_task
        alice.send_json({"event": "ping"})
        assert alice.receive_json()["event"] == "pong"


def test_expired_token_fails_rest_and_websocket_and_valid_expiry_is_reported(production_client, monkeypatch):
    now = datetime.now(timezone.utc)
    bob_expiry = now + timedelta(hours=1)
    monkeypatch.setattr(main, "token_expirations", {"alice": now - timedelta(hours=1), "bob": bob_expiry})
    expired = production_client.get("/sync/session", headers={"Authorization": f"Bearer {ALICE_TOKEN}"})
    assert expired.status_code == 401
    valid = production_client.get("/sync/session", headers={"Authorization": f"Bearer {BOB_TOKEN}"})
    assert valid.json() == {"user_id": "bob", "expires_at": bob_expiry.isoformat()}
    with production_client.websocket_connect(WS_URL) as socket:
        socket.send_json({"event": "authenticate", "token": ALICE_TOKEN})
        with pytest.raises(WebSocketDisconnect) as denied:
            socket.receive_json()
        assert denied.value.code == 1008


def test_established_websocket_closes_on_token_expiry(production_client, monkeypatch):
    valid = datetime.now(timezone.utc)
    expired = valid + timedelta(hours=1)
    monkeypatch.setattr(main, "token_expirations", {"alice": expired})
    clock = iter((valid, expired))
    monkeypatch.setattr(main, "datetime", SimpleNamespace(now=lambda zone: next(clock)))
    auth_message = json.dumps({"event": "authenticate", "token": ALICE_TOKEN})
    socket = AsyncMock()
    socket.receive.return_value = {"type": "websocket.receive", "text": auth_message}
    asyncio.run(main.websocket_endpoint(socket))
    socket.send_json.assert_awaited_once_with({"event": "authenticated", "data": {}})
    socket.close.assert_awaited_once_with(code=1008)
    assert main.manager.active_connections == {}


@pytest.mark.parametrize("configured", [
    "[]", '{"unknown":"2026-12-31T00:00:00Z"}',
    '{"alice":"2026-12-31T00:00:00"}', '{"alice":"2026-12-31T00:00:00+05:30"}',
])
def test_token_expiration_configuration_requires_known_owner_and_utc(configured):
    with pytest.raises(ValueError, match="MOMENTUM_SYNC_TOKEN_EXPIRATIONS"):
        load_token_expirations(configured, TEST_DIGESTS)


def test_token_owner_configuration_rejects_ambiguous_identity():
    fixture_digest = TEST_DIGESTS["alice"]
    for invalid in (["alice"], {" alice": fixture_digest}, {"alice": 7}):
        with pytest.raises(ValueError, match="must map owner IDs"):
            main.load_token_digests(json.dumps(invalid))
    with pytest.raises(ValueError, match="different token digest"):
        main.load_token_digests(json.dumps({"alice": fixture_digest, "bob": fixture_digest}))
    assert main.load_token_digests(json.dumps(TEST_DIGESTS)) == TEST_DIGESTS


def test_socket_registry_rejects_global_overflow_and_does_not_duplicate_a_peer(monkeypatch):
    monkeypatch.setattr("websocket_manager.MAX_CONNECTIONS", 2)
    registry = WebSocketManager()
    alice = AsyncMock()
    bob = AsyncMock()
    other = AsyncMock()
    assert registry.connect("alice", alice)
    assert registry.connect("alice", alice)
    assert registry.connect("bob", bob)
    assert not registry.connect("other", other)
    assert registry.active_connections == {"alice": [alice], "bob": [bob]}

    registry.disconnect("alice", alice)
    registry.disconnect("alice", alice)
    assert registry.connect("other", other)
    asyncio.run(registry.broadcast("bob", {"event": "task_updated", "user_id": "bob"}))
    assert json.loads(bob.send_text.await_args.args[0]) == {"event": "task_updated", "user_id": "bob"}
    bob.send_text.assert_awaited_once()
    alice.send_text.assert_not_awaited()
    other.send_text.assert_not_awaited()


@pytest.mark.parametrize(
    ("accept_failure", "close_code"),
    [(TimeoutError(), 1013), (WebSocketDisconnect(), None), (None, 1008)],
)
def test_failed_socket_handshake_releases_capacity_even_when_close_fails(
    monkeypatch, caplog, accept_failure, close_code,
):
    registry = WebSocketManager()
    monkeypatch.setattr(main, "manager", registry)
    socket = AsyncMock()
    socket.accept.side_effect = accept_failure
    socket.receive.side_effect = TimeoutError()
    socket.close.side_effect = OSError("synthetic-private-socket-context")
    with caplog.at_level(logging.DEBUG, logger="main"):
        asyncio.run(main.websocket_endpoint(socket))
    assert registry.active_connections == {}
    assert registry.pending_handshakes == 0
    socket.send_json.assert_not_awaited()
    if close_code is None:
        socket.close.assert_not_awaited()
    else:
        socket.close.assert_awaited_once_with(code=close_code)
        assert "sync.socket.close_failed type=OSError" in caplog.messages
    assert "synthetic-private-socket-context" not in caplog.text


def test_request_body_limit_applies_to_fixed_and_streaming_lengths(production_client, monkeypatch):
    monkeypatch.setattr("security.MAX_REQUEST_BYTES", 128)
    headers = {"Authorization": f"Bearer {ALICE_TOKEN}", "Content-Type": "application/json"}
    body = b'{"task_id":"fixture","description":"' + b"a" * 128 + b'"}'
    for content in (body, iter((body[:70], body[70:]))):
        assert production_client.post("/tasks", headers=headers, content=content).status_code == 413
    assert production_client.get("/tasks", headers=headers).json() == []


def test_websocket_frame_limit_and_handshake_capacity(production_client, monkeypatch):
    monkeypatch.setattr("main.MAX_SOCKET_MESSAGE_BYTES", 128)
    with production_client.websocket_connect(WS_URL) as socket:
        socket.send_json({"event": "authenticate", "token": ALICE_TOKEN})
        assert socket.receive_json()["event"] == "authenticated"
        socket.send_json({"event": "ping", "data": {"note": "a" * 128}})
        with pytest.raises(WebSocketDisconnect) as oversized:
            socket.receive_json()
        assert oversized.value.code == 1008

    monkeypatch.setattr("websocket_manager.MAX_PENDING_HANDSHAKES", 1)
    socket = AsyncMock()
    assert main.manager.begin_handshake()
    asyncio.run(main.websocket_endpoint(socket))
    socket.accept.assert_not_awaited()
    socket.close.assert_awaited_once_with(code=1013)
    main.manager.finish_handshake()
    assert main.manager.pending_handshakes == 0
    assert main.manager.active_connections == {}


def test_owner_socket_capacity_releases_after_disconnect(production_client, monkeypatch):
    monkeypatch.setattr("websocket_manager.MAX_CONNECTIONS_PER_OWNER", 1)
    with production_client.websocket_connect(WS_URL) as first:
        first.send_json({"event": "authenticate", "token": ALICE_TOKEN})
        assert first.receive_json()["event"] == "authenticated"
        with production_client.websocket_connect(WS_URL) as second:
            second.send_json({"event": "authenticate", "token": ALICE_TOKEN})
            with pytest.raises(WebSocketDisconnect) as excess:
                second.receive_json()
            assert excess.value.code == 1013
    with production_client.websocket_connect(WS_URL) as replacement:
        replacement.send_json({"event": "authenticate", "token": ALICE_TOKEN})
        assert replacement.receive_json()["event"] == "authenticated"
