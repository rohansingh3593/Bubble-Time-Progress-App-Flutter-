import asyncio
import hashlib
import json
import logging
from contextlib import contextmanager
from datetime import datetime, timedelta, timezone
from types import SimpleNamespace
from unittest.mock import AsyncMock

import pytest
from fastapi import FastAPI, WebSocketDisconnect
from fastapi.testclient import TestClient
from pymongo.errors import AutoReconnect

import main
from request_errors import install_request_errors
from security import (
    REVOCATION_REFRESH_SECONDS,
    RevokedSyncTokens,
    install_transport_policy,
    load_legacy_token_deadline,
    load_token_expirations,
    load_transport_policy,
)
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
        {"event": "authenticate", "token": revoked_token}, {"event": "ping"},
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


def test_production_missing_expiry_is_rejected_without_transition(production_client, monkeypatch):
    monkeypatch.setenv("MOMENTUM_ENVIRONMENT", "production")
    headers = {"Authorization": f"Bearer {ALICE_TOKEN}"}
    assert production_client.get("/sync/session", headers=headers).status_code == 401


@pytest.mark.parametrize(("expiry", "revocation_path", "error"), [
    (False, False, "expiry for every configured sync owner"),
    (True, False, "valid local MOMENTUM_SYNC_REVOCATIONS_FILE"),
    (True, True, None),
])
def test_production_startup_requires_credential_policy(
        tmp_path, monkeypatch, expiry, revocation_path, error):
    monkeypatch.setenv("MOMENTUM_ENVIRONMENT", "production")
    monkeypatch.setenv("WEB_CONCURRENCY", "1")
    monkeypatch.setenv("MONGO_URL", "mongodb://127.0.0.1:1")
    monkeypatch.setenv("MONGO_DATABASE", "credential_startup_fixture")
    monkeypatch.setattr(main, "legacy_token_deadline", None)
    monkeypatch.setattr(main, "token_digests", TEST_DIGESTS)
    monkeypatch.setattr(main, "token_expirations", {
        owner: datetime.now(timezone.utc) + timedelta(days=1) for owner in TEST_DIGESTS
    } if expiry else {})
    path = tmp_path / "revoked.json"
    path.write_text("[]", encoding="ascii")
    monkeypatch.setattr(main, "revoked_tokens", RevokedSyncTokens(str(path) if revocation_path else None))
    collection = TaskCollection()
    opened = []

    @contextmanager
    def isolated_tasks():
        opened.append(True)
        yield collection

    monkeypatch.setattr(main, "open_tasks_collection", isolated_tasks)
    verify_indexes = AsyncMock()
    monkeypatch.setattr(main, "configure_database_indexes", verify_indexes)
    if error:
        with pytest.raises(RuntimeError, match=error):
            with TestClient(main.app):
                pytest.fail("Started production with incomplete policies")
        assert not opened
    else:
        with TestClient(main.app) as client:
            assert client.get("/").status_code == 200
        verify_indexes.assert_awaited_once_with(collection)


@pytest.mark.parametrize("contents", [None, "[]" * 33, "{}", '["invalid-digest"]'])
def test_unusable_revocation_file_fails_closed(tmp_path, monkeypatch, contents):
    monkeypatch.setattr("security.MAX_REVOCATION_FILE_BYTES", 64)
    path = tmp_path / "revoked.json"
    if contents is not None:
        path.write_text(contents, encoding="ascii")
    policy = RevokedSyncTokens(str(path))
    assert not policy.available()
    assert not policy.allows(TEST_DIGESTS["alice"])


def test_revocation_file_configuration_requires_absolute_path():
    with pytest.raises(ValueError, match="absolute path"):
        RevokedSyncTokens("relative/file.json")


def test_legacy_transition_deadline_is_absolute_and_bounded(production_client, monkeypatch):
    monkeypatch.setenv("MOMENTUM_ENVIRONMENT", "production")
    now = datetime(2030, 1, 1, tzinfo=timezone.utc)
    deadline = load_legacy_token_deadline("2030-01-02T03:00+03:00", now=now)
    monkeypatch.setattr(main, "legacy_token_deadline", deadline)
    clock = SimpleNamespace(now=now)
    monkeypatch.setattr(main, "datetime", SimpleNamespace(now=lambda zone: clock.now))
    headers = {"Authorization": f"Bearer {ALICE_TOKEN}"}
    session = production_client.get("/sync/session", headers=headers)
    assert session.json() == {"user_id": "alice", "expires_at": "2030-01-02T00:00:00+00:00"}
    clock.now = deadline
    assert production_client.get("/sync/session", headers=headers).status_code == 401
    assert production_client.post("/tasks", headers=headers, json={"task_id": "late"}).status_code == 401

    for value in ("2030-02-02T00:00:00Z", "2030-01-02T00:00:00", "malformed", ""):
        with pytest.raises(ValueError, match="MOMENTUM_SYNC_LEGACY_UNTIL"):
            load_legacy_token_deadline(value, now=now)


def test_rotation_keeps_account_identity_and_rejects_previous_token(production_client, monkeypatch):
    token = "rotated-fixture-" * 3
    expiry = datetime.now(timezone.utc) + timedelta(days=1)
    monkeypatch.setattr(main, "token_digests", {
        **TEST_DIGESTS, "alice": hashlib.sha256(token.encode()).hexdigest(),
    })
    monkeypatch.setattr(main, "token_expirations", {"alice": expiry})
    prior = production_client.get("/sync/session", headers={"Authorization": f"Bearer {ALICE_TOKEN}"})
    assert prior.status_code == 401
    rotated = production_client.get("/sync/session", headers={"Authorization": f"Bearer {token}"})
    assert rotated.json() == {"user_id": "alice", "expires_at": expiry.isoformat()}


@pytest.fixture
def hot_revocations(tmp_path, monkeypatch):
    clock = SimpleNamespace(monotonic=1.0)
    path = tmp_path / "revoked.json"
    path.write_text("[]", encoding="ascii")
    monkeypatch.setattr("security.monotonic", lambda: clock.monotonic)
    monkeypatch.setattr(main, "revoked_tokens", RevokedSyncTokens(str(path)))

    def replace(contents):
        incoming = path.with_suffix(".incoming")
        incoming.write_text(contents, encoding="ascii")
        incoming.replace(path)
        clock.monotonic += REVOCATION_REFRESH_SECONDS

    return replace


def test_hot_revocation_denies_rest_and_terminates_idle_socket(production_client, hot_revocations):
    alice = {"Authorization": f"Bearer {ALICE_TOKEN}"}
    bob = {"Authorization": f"Bearer {BOB_TOKEN}"}
    with production_client.websocket_connect(WS_URL) as socket:
        socket.send_json({"event": "authenticate", "token": ALICE_TOKEN})
        assert socket.receive_json()["event"] == "authenticated"
        assert production_client.get("/sync/session", headers=alice).status_code == 200
        hot_revocations(json.dumps([TEST_DIGESTS["alice"]]))
        assert production_client.get("/sync/session", headers=alice).status_code == 401
        assert production_client.post("/tasks", headers=alice, json={"task_id": "revoked"}).status_code == 401
        assert production_client.get("/sync/session", headers=bob).status_code == 200
        with pytest.raises(WebSocketDisconnect) as denied:
            socket.receive_json()
        assert denied.value.code == 1008

    with production_client.websocket_connect(WS_URL) as reconnect:
        reconnect.send_json({"event": "authenticate", "token": ALICE_TOKEN})
        with pytest.raises(WebSocketDisconnect) as denied:
            reconnect.receive_json()
        assert denied.value.code == 1008

    hot_revocations("invalid-json")
    assert production_client.get("/sync/session", headers=bob).status_code == 401


def test_socket_checks_revocation_before_sending_pong(production_client, hot_revocations):
    socket = AsyncMock()

    async def receive():
        if socket.receive.await_count == 1:
            message = {"event": "authenticate", "token": ALICE_TOKEN}
        else:
            hot_revocations(json.dumps([TEST_DIGESTS["alice"]]))
            message = {"event": "ping"}
        return {"type": "websocket.receive", "text": json.dumps(message)}

    socket.receive.side_effect = receive
    asyncio.run(main.websocket_endpoint(socket))
    socket.send_json.assert_awaited_once_with({"event": "authenticated", "data": {}})
    socket.send_text.assert_not_awaited()
    socket.close.assert_awaited_once_with(code=1008)
    assert not main.manager.active_connections


def test_revocation_between_rest_authorization_and_mutation_blocks_write(
        production_client, hot_revocations, monkeypatch):
    collection = production_client.app.state.tasks_collection
    find_one = collection.find_one

    async def lookup_with_revocation(*args, **kwargs):
        result = await find_one(*args, **kwargs)
        hot_revocations(json.dumps([TEST_DIGESTS["alice"]]))
        return result

    monkeypatch.setattr(collection, "find_one", lookup_with_revocation)
    headers = {"Authorization": f"Bearer {ALICE_TOKEN}"}
    response = production_client.post("/tasks", headers=headers, json={"task_id": "in-flight"})
    assert response.status_code == 401
    assert asyncio.run(find_one({"user_id": "alice", "task_id": "in-flight"})) is None


def test_revocation_during_snapshot_read_blocks_response(production_client, hot_revocations, monkeypatch):
    snapshot = main.task_snapshots.legacy

    async def snapshot_with_revocation(*args):
        response = await snapshot(*args)
        hot_revocations(json.dumps([TEST_DIGESTS["alice"]]))
        return response

    monkeypatch.setattr(main.task_snapshots, "legacy", snapshot_with_revocation)
    headers = {"Authorization": f"Bearer {ALICE_TOKEN}"}
    assert production_client.get("/tasks", headers=headers).status_code == 401


@pytest.mark.parametrize(("boundary", "transition"), [
    ("before_write", "expiry"),
    ("after_write", "expiry"),
    ("after_write", "revocation"),
    ("after_write", "unavailable"),
    ("after_read", "revocation"),
    ("after_notification", "revocation"),
])
def test_auth_01_task_creation_authorization_lifecycle(
        production_client, hot_revocations, monkeypatch, boundary, transition):
    collection = production_client.app.state.tasks_collection
    find_one = collection.find_one
    update_one = collection.update_one
    expiry = datetime(2030, 1, 1, 12, tzinfo=timezone.utc)
    clock = SimpleNamespace(now=expiry - timedelta(seconds=1))
    alice = {"Authorization": f"Bearer {ALICE_TOKEN}"}
    query = {"user_id": "alice", "task_id": "lifecycle-task"}
    committed = False
    post_write_reads = 0

    class ControlledDateTime(datetime):
        @classmethod
        def now(cls, tz=None):
            return clock.now.astimezone(tz)

    def advance_policy():
        if transition == "expiry":
            clock.now = expiry
        elif transition == "revocation":
            hot_revocations(json.dumps([TEST_DIGESTS["alice"]]))
        else:
            hot_revocations("unavailable")

    async def read_task(*args, **kwargs):
        nonlocal post_write_reads
        task = await find_one(*args, **kwargs)
        if committed:
            post_write_reads += 1
            if boundary == "after_read":
                advance_policy()
        elif boundary == "before_write":
            advance_policy()
        return task

    async def commit_task(*args, **kwargs):
        nonlocal committed
        result = await update_one(*args, **kwargs)
        committed = True
        if boundary == "after_write":
            advance_policy()
            # A same-owner peer can commit its own revision after this write.
            await update_one(query, {"$set": {"title": "Later fixture revision",
                                             "updated_at": "2030-01-01T12:00:05"}})
        return result

    authorized = AsyncMock()
    original_session = AsyncMock()
    other_owner = AsyncMock()
    assert main.manager.connect("alice", authorized, allowed=lambda: True)
    assert main.manager.connect("alice", original_session, allowed=lambda: main.current_sync_credential(
        "alice", TEST_DIGESTS["alice"],
    ))
    assert main.manager.connect("bob", other_owner, allowed=lambda: True)
    broadcast = main.manager.broadcast

    async def publish(*args):
        if boundary == "after_notification":
            advance_policy()
        await broadcast(*args)

    monkeypatch.setattr(main, "datetime", ControlledDateTime)
    monkeypatch.setattr(main, "token_expirations", {"alice": expiry})
    monkeypatch.setattr(collection, "find_one", read_task)
    monkeypatch.setattr(collection, "update_one", commit_task)
    monkeypatch.setattr(main.manager, "broadcast", publish)

    response = production_client.post("/tasks", headers=alice, json={
        "task_id": query["task_id"], "title": "Synthetic private title", "description": "Retained fixture notes",
    })

    assert response.status_code == 401
    assert response.json() == {"detail": "A valid sync token is required."}
    assert response.headers["www-authenticate"] == "Bearer"
    assert post_write_reads == int(boundary in {"after_read", "after_notification"})
    original_session.send_text.assert_not_awaited()
    other_owner.send_text.assert_not_awaited()
    saved = asyncio.run(find_one(query))
    if boundary == "before_write":
        assert not committed
        assert saved is None
        authorized.send_text.assert_not_awaited()
        return

    assert committed
    assert saved["description"] == "Retained fixture notes"
    authorized.send_text.assert_awaited_once()
    event = json.loads(authorized.send_text.await_args.args[0])
    assert event["event"] == "task_created"
    assert event["data"]["_id"] == str(saved["_id"])
    assert event["data"]["title"] == "Synthetic private title"
    if boundary == "after_write" and transition == "revocation":
        hot_revocations("[]")
        monkeypatch.setattr(collection, "find_one", find_one)
        monkeypatch.setattr(collection, "update_one", update_one)
        retry = production_client.post("/tasks", headers=alice, json={"task_id": query["task_id"]})
        assert retry.status_code == 200
        assert retry.json()["created"] is False
        assert retry.json()["task"]["_id"] == str(saved["_id"])
        assert sum(row.get("task_id") == query["task_id"] for row in collection.rows) == 1


@pytest.mark.parametrize("revoke_during_read", [False, True])
def test_auth_01_committed_create_publishes_when_canonical_read_fails(
        production_client, hot_revocations, monkeypatch, caplog, revoke_during_read):
    install_request_errors(production_client.app)
    collection = production_client.app.state.tasks_collection
    find_one = collection.find_one
    private_diagnostic = "synthetic private driver context"
    body = {"task_id": "committed-fixture", "title": "Synthetic private title"}
    query = {"user_id": "alice", "task_id": body["task_id"]}
    canonical_failures = 0

    async def fail_canonical_read(*args, **kwargs):
        nonlocal canonical_failures
        saved = await find_one(*args, **kwargs)
        if saved is not None:
            canonical_failures += 1
            if revoke_during_read:
                hot_revocations(json.dumps([TEST_DIGESTS["alice"]]))
            raise AutoReconnect(private_diagnostic)
        return saved

    monkeypatch.setattr(collection, "find_one", fail_canonical_read)
    peer = AsyncMock()
    original_session = AsyncMock()
    other_owner = AsyncMock()
    assert main.manager.connect("alice", peer, allowed=lambda: True)
    assert main.manager.connect("alice", original_session, allowed=lambda: main.current_sync_credential(
        "alice", TEST_DIGESTS["alice"],
    ))
    assert main.manager.connect("bob", other_owner, allowed=lambda: True)

    response = production_client.post(
        "/tasks", headers={"Authorization": f"Bearer {ALICE_TOKEN}"}, json=body,
    )
    assert canonical_failures == 1
    assert body["title"] not in response.text + caplog.text
    assert private_diagnostic not in response.text + caplog.text
    if revoke_during_read:
        assert response.status_code == 401
        assert response.json() == {"detail": "A valid sync token is required."}
        assert response.headers["www-authenticate"] == "Bearer"
        original_session.send_text.assert_not_awaited()
    else:
        assert response.status_code == 503
        assert response.json() == {"detail": "Task storage is temporarily unavailable."}
        original_session.send_text.assert_awaited_once()

    other_owner.send_text.assert_not_awaited()
    peer.send_text.assert_awaited_once()
    saved = asyncio.run(find_one(query))
    assert saved["title"] == body["title"]
    event = json.loads(peer.send_text.await_args.args[0])
    assert event["event"] == "task_created"
    assert event["data"] == {**saved, "_id": str(saved["_id"])}


def test_task_notification_matches_snapshot_for_a_historical_bson_date(production_client):
    collection = production_client.app.state.tasks_collection
    due_date = datetime(2025, 1, 2, 3, 4, 5, 678000)
    legacy = {"user_id": "alice", "task_id": "legacy-date", "_id": "legacy-record", "due_date": due_date}
    collection.rows.append(legacy.copy())
    peer = AsyncMock()
    assert main.manager.connect("alice", peer, allowed=lambda: True)
    headers = {"Authorization": f"Bearer {ALICE_TOKEN}"}

    response = production_client.post(
        "/tasks", headers=headers, json={"task_id": legacy["task_id"], "title": "Reviewed title"},
    )
    snapshot = production_client.get("/tasks?snapshot=true", headers=headers)

    assert response.status_code == snapshot.status_code == 200
    assert response.json()["created"] is False
    task = response.json()["task"]
    assert task["due_date"] == due_date.isoformat()
    assert snapshot.json()["tasks"] == [task]
    peer.send_text.assert_awaited_once()
    event = json.loads(peer.send_text.await_args.args[0])
    assert event["event"] == "task_updated"
    assert event["data"] == task
    saved = asyncio.run(collection.find_one({"_id": legacy["_id"]}))
    assert saved["due_date"] == due_date


@pytest.mark.parametrize(("method", "suffix"), [
    ("PUT", ""), ("PUT", "/revision"), ("DELETE", ""), ("DELETE", "/revision"),
])
def test_auth_01_other_task_mutations_recheck_before_disclosure(
        production_client, hot_revocations, monkeypatch, method, suffix):
    collection = production_client.app.state.tasks_collection
    alice = {"Authorization": f"Bearer {ALICE_TOKEN}"}
    query = {"user_id": "alice", "task_id": "lifecycle-task"}
    old = {**query, "_id": "record-id", "updated_at": "2025-01-01T10:00:00",
           "title": "Synthetic private title"}
    collection.rows.append(dict(old))
    operation = "find_one_and_update" if method == "PUT" else "find_one_and_delete"
    write = getattr(collection, operation)

    async def finish_write(*args, **kwargs):
        saved = await write(*args, **kwargs)
        hot_revocations(json.dumps([TEST_DIGESTS["alice"]]))
        return saved

    monkeypatch.setattr(collection, operation, finish_write)
    subscriber = AsyncMock()
    assert main.manager.connect("alice", subscriber, allowed=lambda: True)
    params = {"expected_updated_at": old["updated_at"], "expected_record_id": old["_id"]} if suffix else None
    response = production_client.request(
        method, f"/tasks/{query['task_id']}{suffix}", headers=alice, params=params,
        json={"title": "Committed update"} if method == "PUT" else None,
    )
    saved = asyncio.run(collection.find_one(query))
    if method == "PUT":
        assert saved["title"] == "Committed update"
        assert saved["_id"] == old["_id"]
    else:
        assert saved is None
    subscriber.send_text.assert_awaited_once()
    assert response.status_code == 401
    assert response.json() == {"detail": "A valid sync token is required."}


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
    '{"alice":"2026-12-31T00:00:00"}', '{"alice":"invalid"}',
])
def test_token_expiration_configuration_requires_known_owner_and_explicit_timezone(configured):
    with pytest.raises(ValueError, match="MOMENTUM_SYNC_TOKEN_EXPIRATIONS"):
        load_token_expirations(configured, TEST_DIGESTS)


def test_token_expiration_configuration_normalizes_explicit_timezone():
    assert load_token_expirations(
        '{"alice":"2026-12-31T00:00:00+05:30"}', TEST_DIGESTS,
    ) == {"alice": datetime(2026, 12, 30, 18, 30, tzinfo=timezone.utc)}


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


def test_socket_registry_skips_notifications_for_a_revoked_connection():
    registry = WebSocketManager()
    revoked = AsyncMock()
    allowed = AsyncMock()
    assert registry.connect("alice", revoked, allowed=lambda: False)
    assert registry.connect("alice", allowed, allowed=lambda: True)
    asyncio.run(registry.broadcast("alice", {"event": "task_updated"}))
    revoked.send_text.assert_not_awaited()
    allowed.send_text.assert_awaited_once()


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
