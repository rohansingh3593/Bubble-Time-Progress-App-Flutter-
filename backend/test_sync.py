import hashlib
import json
import unittest
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch

from fastapi import WebSocketDisconnect

import main


ALICE_TOKEN = "alice-test-token-" * 3
BOB_TOKEN = "bob-test-token-" * 3
TEST_DIGESTS = {
    owner: hashlib.sha256(token.encode()).hexdigest()
    for owner, token in {"alice": ALICE_TOKEN, "bob": BOB_TOKEN}.items()
}


class TaskCollection:
    def __init__(self):
        self.rows = [
            {"_id": "1", "task_id": "legacy", "title": "Legacy task"},
            {"_id": "2", "task_id": "existing", "user_id": "bob"},
        ]
        self.create_index = AsyncMock()

    async def update_many(self, query, update):
        matches = [row for row in self.rows if row.get("user_id") == query["user_id"]]
        for row in matches:
            row.update(update["$set"])
        return SimpleNamespace(modified_count=len(matches))

    async def find(self, query):
        for row in self.rows:
            if row.get("user_id") == query["user_id"]:
                yield row


async def get_tasks(headers):
    sent = []

    async def receive():
        return {"type": "http.request", "body": b"", "more_body": False}

    async def send(message):
        sent.append(message)

    await main.app({
        "type": "http", "method": "GET", "scheme": "http", "path": "/tasks",
        "query_string": b"", "headers": headers,
    }, receive, send)
    return sent[0]["status"], json.loads(sent[-1]["body"])


class SyncTests(unittest.IsolatedAsyncioTestCase):
    async def test_owner_backfill_is_idempotent_and_preserves_existing_owners(self):
        collection = TaskCollection()
        with (
            patch.object(main, "tasks_collection", collection),
            patch.object(main, "token_digests", TEST_DIGESTS),
            patch.dict("os.environ", {"MOMENTUM_LEGACY_TASK_OWNER": "alice"}),
        ):
            await main.configure_database_indexes()
            await main.configure_database_indexes()
            self.assertEqual([row["task_id"] for row in await main.get_tasks("alice")], ["legacy"])
            self.assertEqual([row["task_id"] for row in await main.get_tasks("bob")], ["existing"])

    async def test_rest_uses_verified_owner(self):
        collection = TaskCollection()
        with patch.object(main, "tasks_collection", collection), patch.object(main, "token_digests", TEST_DIGESTS):
            status, _ = await get_tasks([(b"x-user-id", b"bob")])
            self.assertEqual(status, 401)
            status, result = await get_tasks([
                (b"x-user-id", b"alice"),
                (b"authorization", f"Bearer {BOB_TOKEN}".encode()),
            ])
            self.assertEqual(status, 200)
            self.assertEqual([row["task_id"] for row in result], ["existing"])

    async def test_websocket_subscribes_only_after_token_verification(self):
        socket = SimpleNamespace(
            accept=AsyncMock(), close=AsyncMock(), send_json=AsyncMock(),
            receive_json=AsyncMock(return_value={"event": "authenticate", "token": BOB_TOKEN}),
            receive_text=AsyncMock(side_effect=WebSocketDisconnect()),
        )
        with patch.object(main, "token_digests", TEST_DIGESTS), patch.object(main.manager, "connect") as connect:
            await main.websocket_endpoint(socket)
            connect.assert_called_once_with("bob", socket)
            socket.send_json.assert_awaited_once_with({"event": "authenticated", "data": {}})

            connect.reset_mock()
            socket.receive_json.return_value = {"event": "authenticate", "user_id": "bob"}
            await main.websocket_endpoint(socket)
            connect.assert_not_called()
            socket.close.assert_awaited_once_with(code=1008)


if __name__ == "__main__":
    unittest.main()
