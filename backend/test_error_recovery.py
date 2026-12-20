import asyncio
import json
from unittest.mock import AsyncMock, patch
from uuid import UUID

from fastapi.testclient import TestClient
from pymongo.errors import AutoReconnect, NetworkTimeout, OperationFailure
import pytest

import main
from test_sync import ALICE_TOKEN, TEST_DIGESTS, TaskCollection


def test_database_startup_error_redacts_driver_context(caplog):
    private = "synthetic-private-database-configuration"
    collection = TaskCollection()
    collection.create_index.side_effect = AutoReconnect(private)
    with patch.object(main, "tasks_collection", collection), patch.dict(
        "os.environ", {"MOMENTUM_LEGACY_TASK_OWNER": ""},
    ), pytest.raises(RuntimeError, match="Check MongoDB and restart") as failure:
        asyncio.run(main.configure_database_indexes())
    assert failure.value.__suppress_context__
    assert private not in str(failure.value) + caplog.text
    assert json.loads(caplog.records[-1].message)["operation"] == "startup.database.index"


def test_validation_error_does_not_echo_rejected_input():
    private = "synthetic-private-description"
    with patch.object(main, "token_digests", TEST_DIGESTS):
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

    with patch.object(main, "token_digests", TEST_DIGESTS), patch.object(
        main, "tasks_collection", collection,
    ):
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
    with patch.object(main, "token_digests", TEST_DIGESTS), patch.object(
        main, "tasks_collection", collection,
    ):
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
