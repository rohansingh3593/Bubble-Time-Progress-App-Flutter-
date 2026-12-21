import json
from unittest.mock import AsyncMock, MagicMock, patch
from uuid import UUID

import pytest
from fastapi.testclient import TestClient
from pymongo.errors import AutoReconnect, ConfigurationError, NetworkTimeout, OperationFailure

import main
from check_mongo import check_connection
from sync_test_support import ALICE_TOKEN, TEST_DIGESTS, TaskCollection, use_tasks


def mock_mongo_client(collection):
    client = MagicMock()
    client.__getitem__.return_value = {"tasks": collection}
    return client


def test_database_startup_prepares_storage_before_accepting_requests():
    collections = [TaskCollection(), TaskCollection()]
    clients = [mock_mongo_client(collection) for collection in collections]
    with patch("database.AsyncIOMotorClient", side_effect=clients), patch.dict(
        "os.environ", {"MOMENTUM_LEGACY_TASK_OWNER": ""},
    ):
        for collection, mongo in zip(collections, clients, strict=True):
            with TestClient(main.app) as client:
                collection.create_index.assert_awaited_once_with(
                    [("user_id", 1), ("task_id", 1)], unique=True,
                )
                assert main.app.state.tasks_collection is collection
                assert client.get("/").json() == {"status": "Backend running"}
                mongo.close.assert_not_called()
            mongo.close.assert_called_once_with()
            assert not hasattr(main.app.state, "tasks_collection")


def test_database_startup_error_redacts_driver_context(caplog):
    private = "synthetic-private-database-configuration"
    collection = TaskCollection()
    collection.create_index.side_effect = AutoReconnect(private)
    mongo = mock_mongo_client(collection)
    with (
        patch("database.AsyncIOMotorClient", return_value=mongo),
        patch.dict("os.environ", {"MOMENTUM_LEGACY_TASK_OWNER": ""}),
        pytest.raises(RuntimeError, match="Check MongoDB and restart") as failure,
        TestClient(main.app),
    ):
        pytest.fail("The application accepted requests after index setup failed")
    mongo.close.assert_called_once_with()
    assert not hasattr(main.app.state, "tasks_collection")
    assert failure.value.__suppress_context__
    assert private not in str(failure.value) + caplog.text
    assert json.loads(caplog.records[-1].message)["operation"] == "startup.database.index"


def test_database_migration_probe_failure_blocks_startup_and_closes_client(caplog):
    private = "synthetic-private-migration-diagnostic"
    collection = TaskCollection()
    collection.find_one = AsyncMock(side_effect=AutoReconnect(private))
    mongo = mock_mongo_client(collection)
    with (
        patch("database.AsyncIOMotorClient", return_value=mongo),
        patch.dict("os.environ", {"MOMENTUM_LEGACY_TASK_OWNER": ""}),
        pytest.raises(RuntimeError, match="Could not verify or migrate task storage") as failure,
        TestClient(main.app),
    ):
        pytest.fail("Startup accepted requests against unverified task storage")
    collection.create_index.assert_awaited_once()
    mongo.close.assert_called_once_with()
    assert not hasattr(main.app.state, "tasks_collection")
    assert private not in str(failure.value) + caplog.text
    assert json.loads(caplog.records[-1].message)["operation"] == "startup.database.migrate"


@pytest.mark.parametrize(
    ("failure", "expected_message"),
    [
        (None, None),
        (ConfigurationError("private URI"), "MongoDB configuration is invalid"),
        (OperationFailure("private login"), "MongoDB rejected the connection"),
        (AutoReconnect("private endpoint"), "MongoDB did not respond"),
    ],
)
def test_mongo_preflight_reports_safe_actionable_connection_outcome(monkeypatch, failure, expected_message):
    uri = "mongodb://127.0.0.1:37201"
    monkeypatch.setenv("MONGO_URL", uri)
    client = MagicMock()
    client.admin.command.side_effect = failure
    with patch("pymongo.MongoClient") as connect:
        connect.return_value.__enter__.return_value = client
        message = check_connection()
    assert connect.call_args.args == (uri,)
    client.admin.command.assert_called_once_with("ping")
    connect.return_value.__exit__.assert_called_once()
    if expected_message is None:
        assert message is None
    else:
        assert message.startswith(expected_message)
        assert "private" not in message


@pytest.mark.parametrize(
    ("method", "path", "body", "expected_detail"),
    [
        ("POST", "/tasks", "{", "Malformed JSON."),
        ("POST", "/tasks", '{"title":"Task without identity"}', "Request contains invalid fields."),
        ("POST", "/tasks", '{"task_id":"existing","done":"false"}', "Request contains invalid fields."),
        ("PUT", "/tasks/existing/revision?expected_record_id=2", '{"title":"No revision"}',
         "Request contains invalid fields."),
        ("DELETE", "/tasks/existing/revision?expected_updated_at=sample", "",
         "Request contains invalid fields."),
    ],
)
def test_invalid_mutation_contract_keeps_stored_records_and_emits_no_event(method, path, body, expected_detail):
    collection = TaskCollection()
    before = [row.copy() for row in collection.rows]
    headers = {"Authorization": f"Bearer {ALICE_TOKEN}", "Content-Type": "application/json"}
    with (
        use_tasks(main.app, collection),
        patch.object(main, "token_digests", TEST_DIGESTS),
        patch.object(main.manager, "broadcast", new_callable=AsyncMock) as broadcast,
    ):
        response = TestClient(main.app).request(method, path, headers=headers, content=body)
        assert response.status_code == 422
        assert response.json() == {"detail": expected_detail}
        assert collection.rows == before
        broadcast.assert_not_awaited()


def test_validation_error_does_not_echo_rejected_input():
    private = "synthetic-private-description"
    with patch.object(main, "token_digests", TEST_DIGESTS), use_tasks(main.app, TaskCollection()):
        response = TestClient(main.app).post(
            "/tasks",
            headers={"Authorization": f"Bearer {ALICE_TOKEN}"},
            json={"task_id": "new-task", "description": {"value": private}},
        )
    assert response.status_code == 422
    assert private not in response.text
    assert UUID(response.headers["X-Request-ID"]).version == 4


def test_database_failure_does_not_retry_create_and_allows_manual_recovery(caplog):
    private = "synthetic-private-driver-context"
    collection = TaskCollection()
    original_write = collection.update_one
    collection.update_one = AsyncMock(side_effect=AutoReconnect(private))
    body = {"task_id": "new-task", "title": "Synthetic task"}
    headers = {"Authorization": f"Bearer {ALICE_TOKEN}"}

    with patch.object(main, "token_digests", TEST_DIGESTS), use_tasks(main.app, collection):
        client = TestClient(main.app)
        failed = client.post("/tasks", json=body, headers=headers)
        assert failed.status_code == 503
        collection.update_one.assert_awaited_once()
        assert all(row["task_id"] != "new-task" for row in collection.rows)
        collection.update_one = original_write
        assert client.post("/tasks", json=body, headers=headers).status_code == 200

    assert sum(row["task_id"] == "new-task" for row in collection.rows) == 1
    assert private not in failed.text + caplog.text
    diagnostic = json.loads(caplog.records[-1].message)
    assert diagnostic["request_id"] == failed.headers["X-Request-ID"]
    assert diagnostic["operation"] == "create_task"
    assert diagnostic["category"] == "database_unavailable"


def test_database_timeout_and_unexpected_database_error_are_distinct():
    collection = TaskCollection()
    collection.find_one = AsyncMock(side_effect=[
        NetworkTimeout("private-network-diagnostic"),
        OperationFailure("private-driver-diagnostic"),
    ])
    with patch.object(main, "token_digests", TEST_DIGESTS), use_tasks(main.app, collection):
        client = TestClient(main.app)
        responses = [
            client.post(
                "/tasks", json={"task_id": "new-task"},
                headers={"Authorization": f"Bearer {ALICE_TOKEN}"},
            )
            for _ in range(2)
        ]
    assert [response.status_code for response in responses] == [504, 500]
    assert all("private-" not in response.text for response in responses)
