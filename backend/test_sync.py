import asyncio
import hashlib
import json
import os
import unittest
from contextlib import closing
from datetime import datetime, timedelta, timezone
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch
from urllib.parse import urlencode
from uuid import uuid4

from fastapi import WebSocketDisconnect
from fastapi.testclient import TestClient
from motor.motor_asyncio import AsyncIOMotorClient
from pymongo.errors import DuplicateKeyError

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

    @staticmethod
    def matches(row, query):
        return all(
            any(TaskCollection.matches(row, option) for option in value)
            if key == "$or"
            else row.get(key) == value
            for key, value in query.items()
        )

    async def find_one(self, query, projection=None):
        for row in self.rows:
            if self.matches(row, query):
                return dict(row)
        return None

    async def update_one(self, query, update, upsert=False):
        changes = update["$set"]
        for row in self.rows:
            if self.matches(row, query):
                row.update(changes)
                return SimpleNamespace(matched_count=1, upserted_id=None)
        if not upsert:
            return SimpleNamespace(matched_count=0, upserted_id=None)
        if await self.find_one({key: changes[key] for key in ("task_id", "user_id")}):
            raise DuplicateKeyError("simulated unique task key")
        row = {"_id": f"fixture-{len(self.rows) + 1}", **changes}
        self.rows.append(row)
        return SimpleNamespace(matched_count=0, upserted_id=row["_id"])

    async def find_one_and_update(self, query, update, *, return_document):
        assert return_document == main.ReturnDocument.AFTER
        for row in self.rows:
            if self.matches(row, query):
                row.update(update["$set"])
                return dict(row)
        return None

    async def delete_one(self, query):
        for index, row in enumerate(self.rows):
            if self.matches(row, query):
                self.rows.pop(index)
                return SimpleNamespace(deleted_count=1)
        return SimpleNamespace(deleted_count=0)


async def request(headers, method="GET", path="/tasks", body=None, query=b""):
    sent = []

    async def receive():
        return {"type": "http.request", "body": json.dumps(body).encode(), "more_body": False}

    async def send(message):
        sent.append(message)

    await main.app({
        "type": "http", "method": method, "scheme": "http", "path": path,
        "query_string": query, "headers": headers + [(b"content-type", b"application/json")],
    }, receive, send)
    return sent[0]["status"], json.loads(sent[-1]["body"])


class SyncTests(unittest.IsolatedAsyncioTestCase):
    async def test_task_metadata_and_revision_are_checked(self):
        collection = TaskCollection()
        headers = [(b"authorization", f"Bearer {ALICE_TOKEN}".encode())]
        task = {"task_id": "revision", "title": "Original", "category": "Work"}
        with (
            patch.object(main, "tasks_collection", collection),
            patch.object(main, "token_digests", TEST_DIGESTS),
            patch.object(main, "datetime", wraps=datetime) as clock,
        ):
            instant = datetime(2026, 12, 17, 12, tzinfo=timezone.utc)
            clock.utcnow.return_value = instant.replace(tzinfo=None)
            clock.now.return_value = instant
            self.assertEqual((await request(headers, "POST", body={**task, "category": 42}))[0], 422)
            status, created = await request(headers, "POST", body=task)
            self.assertEqual(status, 200)
            query = urlencode({"expected_updated_at": created["task"]["updated_at"]}).encode()
            status, updated = await request(headers, "PUT", "/tasks/revision", {"title": "New"}, query)
            self.assertEqual(status, 200)
            self.assertEqual((await request(headers, "PUT", "/tasks/revision", {"title": "Stale"}, query))[0], 409)
            self.assertEqual((await collection.find_one({"task_id": "revision"}))["title"], "New")

            clock.now.return_value -= timedelta(seconds=1)
            previous = updated["task"]["updated_at"]
            for method, path, changes in (
                ("PUT", "/tasks/revision", {"start_time": "09:00"}),
                ("POST", "/tasks", {**task, "title": "Saved again"}),
            ):
                status, saved = await request(headers, method, path, changes)
                self.assertEqual(status, 200)
                current = saved["task"]["updated_at"]
                self.assertGreater(datetime.fromisoformat(current), datetime.fromisoformat(previous))
                query = urlencode({"expected_updated_at": previous}).encode()
                self.assertEqual((await request(headers, "PUT", "/tasks/revision", {"title": "Stale"}, query))[0], 409)
                previous = current

    async def test_disconnect_during_broadcast_keeps_next_peer(self):
        manager = main.WebSocketManager()
        first_send = asyncio.Event()
        proceed = asyncio.Event()

        async def send(_message):
            first_send.set()
            await proceed.wait()

        first = SimpleNamespace(send_text=AsyncMock(side_effect=send))
        second = SimpleNamespace(send_text=AsyncMock())
        manager.connect("alice", first)
        manager.connect("alice", second)
        broadcast = asyncio.create_task(manager.broadcast("alice", {"event": "task_updated"}))
        await asyncio.wait_for(first_send.wait(), 2)
        manager.disconnect("alice", first)
        proceed.set()
        await asyncio.wait_for(broadcast, 2)
        second.send_text.assert_awaited_once()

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
            status, _ = await request([(b"x-user-id", b"bob")])
            self.assertEqual(status, 401)
            status, result = await request([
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

    async def test_completion_broadcasts_persisted_task_to_its_owner(self):
        headers = [(b"authorization", f"Bearer {ALICE_TOKEN}".encode())]
        task = {
            "task_id": "move-key", "entity_id": "entity-1",
            "title": "Keep this", "due_date": "2026-12-13T13:00:00",
            "category": "Work", "description": "Keep notes",
            "steps": [{"id": "step-1", "name": "First step", "minutes": 5}],
        }
        with (
            patch.object(main, "tasks_collection", TaskCollection()),
            patch.object(main, "token_digests", TEST_DIGESTS),
            patch.object(main.manager, "broadcast", new_callable=AsyncMock) as broadcast,
        ):
            self.assertEqual((await request(headers, "POST", body=task))[0], 200)
            for _ in range(2):
                status, result = await request(
                    headers, "PUT", "/tasks/move-key", {"done": True, "status": "completed"}
                )
                self.assertEqual(status, 200)
                owner, event = broadcast.await_args.args
                self.assertEqual(owner, "alice")
                self.assertEqual(event["event"], "task_completed")
                self.assertEqual(event["data"], result["task"])
                for field, value in task.items():
                    self.assertEqual(event["data"][field], value)
                self.assertTrue(event["data"]["done"])
            status, rows = await request(headers)
            self.assertEqual(status, 200)
            self.assertEqual(rows, [result["task"]])

    async def test_entity_collisions_preserve_the_existing_task(self):
        headers = [(b"authorization", f"Bearer {ALICE_TOKEN}".encode())]
        task = {"task_id": "taken", "entity_id": "first", "title": "First"}
        with (
            patch.object(main, "tasks_collection", TaskCollection()),
            patch.object(main, "token_digests", TEST_DIGESTS),
            patch.object(main.manager, "broadcast", new_callable=AsyncMock) as broadcast,
        ):
            self.assertEqual((await request(headers, "POST", body=task))[0], 200)
            broadcast.reset_mock()
            second = {**task, "entity_id": "second", "title": "Second"}
            self.assertEqual((await request(headers, "POST", body=second))[0], 409)
            self.assertEqual((await request(headers, "PUT", "/tasks/taken", second))[0], 409)
            self.assertEqual((await request(
                headers, "DELETE", "/tasks/taken", query=b"entity_id=second"
            ))[0], 409)
            broadcast.assert_not_awaited()
            self.assertEqual((await request(headers))[1][0]["title"], "First")

    async def test_invalid_or_missing_update_does_not_broadcast(self):
        headers = [(b"authorization", f"Bearer {ALICE_TOKEN}".encode())]
        collection = TaskCollection()
        collection.rows.append({"_id": "3", "task_id": "owned", "user_id": "alice"})
        with (
            patch.object(main, "tasks_collection", collection),
            patch.object(main, "token_digests", TEST_DIGESTS),
            patch.object(main.manager, "broadcast", new_callable=AsyncMock) as broadcast,
        ):
            self.assertEqual((await request(
                headers, "PUT", "/tasks/missing", {"done": True}
            ))[0], 404)
            for patch_body in (
                {"due_date": "bad-date"}, {"title": " "},
                {"steps": [{"id": "step", "name": "Step", "minutes": -1}]},
            ):
                self.assertEqual((await request(
                    headers, "PUT", "/tasks/legacy", patch_body
                ))[0], 422)
            with patch.object(collection, "find_one_and_update",
                              side_effect=RuntimeError("fixture write failure")):
                with self.assertRaisesRegex(RuntimeError, "fixture write failure"):
                    await request(headers, "PUT", "/tasks/owned", {"done": True})
            broadcast.assert_not_awaited()

    async def test_complete_snapshot_is_opt_in_and_owner_scoped(self):
        alice = [(b"authorization", f"Bearer {ALICE_TOKEN}".encode())]
        bob = [(b"authorization", f"Bearer {BOB_TOKEN}".encode())]
        collection = TaskCollection()
        collection.rows.append({
            "_id": "undated-fixture", "task_id": "undated", "user_id": "alice",
            "title": "Legacy schedule",
            "start_time": "08:15", "end_time": "08:30",
        })
        with (
            patch.object(main, "tasks_collection", collection),
            patch.object(main, "token_digests", TEST_DIGESTS),
        ):
            status, rows = await request(alice)
            self.assertEqual(status, 200)
            self.assertEqual([row["task_id"] for row in rows], ["undated"])
            self.assertNotIn("due_date", rows[0])
            self.assertEqual(await request(alice, query=b"snapshot=true"), (
                200, {"user_id": "alice", "complete": True, "tasks": rows},
            ))
            status, snapshot = await request(bob, query=b"snapshot=true")
            self.assertEqual((status, snapshot["user_id"]), (200, "bob"))
            self.assertEqual([row["task_id"] for row in snapshot["tasks"]], ["existing"])

    async def test_schedule_updates_persist_before_broadcast_and_preserve_metadata(self):
        headers = [(b"authorization", f"Bearer {ALICE_TOKEN}".encode())]
        task = {
            "task_id": "schedule", "entity_id": "stable", "title": "Schedule",
            "description": "Keep notes", "category": "Work",
            "due_date": "2026-12-13T09:00:00+05:30", "estimated_minutes": 75,
        }
        with (
            patch.object(main, "tasks_collection", TaskCollection()),
            patch.object(main, "token_digests", TEST_DIGESTS),
            patch.object(main.manager, "broadcast", new_callable=AsyncMock) as broadcast,
        ):
            self.assertEqual((await request(headers, "POST", body=task))[0], 200)
            cases = (
                ({"start_time": "14:30"}, "2026-12-13T14:30:00+05:30", "14:30", "15:45"),
                ({"due_date": "2026-12-14"}, "2026-12-14T14:30:00+05:30", "14:30", "15:45"),
                ({"due_date": "2026-12-15T23:30:00-04:00", "start_time": "23:30"},
                 "2026-12-15T23:30:00-04:00", "23:30", "00:45"),
                ({"estimated_minutes": 0}, "2026-12-15T23:30:00-04:00", "23:30", None),
                ({"end_time": "00:05"}, "2026-12-15T23:30:00-04:00", "23:30", "00:05"),
            )
            for changes, due, start, end in cases:
                status, result = await request(headers, "PUT", "/tasks/schedule", changes)
                self.assertEqual(status, 200)
                saved = result["task"]
                self.assertEqual((saved["due_date"], saved["start_time"], saved["end_time"]),
                                 (due, start, end))
                for field in ("entity_id", "title", "description", "category"):
                    self.assertEqual(saved[field], task[field])
                owner, event = broadcast.await_args.args
                self.assertEqual((owner, event["data"]), ("alice", saved))
                self.assertEqual(event["event"], "schedule_changed")
                self.assertEqual(await request(headers), (200, [saved]))
            self.assertEqual(saved["estimated_minutes"], 35)

            broadcast.reset_mock()
            for changes in (
                {"due_date": "2026-02-30"},
                {"due_date": "2026-12-15T12:30:00Z", "start_time": "11:30"},
                {"end_time": "00:05", "estimated_minutes": 15},
            ):
                self.assertEqual((await request(headers, "PUT", "/tasks/schedule", changes))[0], 422)
            broadcast.assert_not_awaited()
            self.assertEqual(await request(headers), (200, [saved]))


@unittest.skipUnless(os.getenv("MOMENTUM_TEST_MONGO") == "1", "requires disposable MongoDB")
class MongoSyncTests(unittest.TestCase):
    def test_rest_and_websocket_use_real_mongo_isolation_and_revisions(self):
        # Use a unique database on the job's loopback service. The application's
        # database configuration and any local credentials are irrelevant here.
        port = int(os.getenv("MOMENTUM_TEST_MONGO_PORT", "27017"))
        with closing(AsyncIOMotorClient("127.0.0.1", port, serverSelectionTimeoutMS=3000)) as mongo:
            database = mongo[f"momentum_ci_{uuid4().hex}"]
            alice = {"Authorization": f"Bearer {ALICE_TOKEN}"}
            bob = {"Authorization": f"Bearer {BOB_TOKEN}"}
            task = {"task_id": "shared", "entity_id": "alice-id", "title": "Alice task"}
            with (
                patch.object(main, "tasks_collection", database.tasks),
                patch.object(main, "token_digests", TEST_DIGESTS),
                patch.dict(os.environ, {"MOMENTUM_LEGACY_TASK_OWNER": ""}),
                TestClient(main.app) as client,
            ):
                try:
                    self.assertEqual(client.get("/tasks").status_code, 401)
                    self.assertEqual(client.post("/tasks", headers=alice, content="{").status_code, 422)
                    with client.websocket_connect("/ws") as socket:
                        socket.send_json({"event": "authenticate", "token": ALICE_TOKEN})
                        self.assertEqual(socket.receive_json()["event"], "authenticated")
                        response = client.post("/tasks", headers=alice, json=task)
                        self.assertEqual(response.status_code, 200)
                        original = response.json()["task"]
                        self.assertEqual(socket.receive_json()["data"], original)
                    self.assertEqual(client.get("/tasks", headers=bob).json(), [])
                    self.assertEqual(client.put("/tasks/shared", headers=bob, json={"title": "Other"}).status_code, 404)
                    revision = {"expected_updated_at": original["updated_at"]}
                    self.assertEqual(client.put("/tasks/shared", headers=alice, params=revision,
                                                json={"title": "Revised"}).status_code, 200)
                    self.assertEqual(client.put("/tasks/shared", headers=alice, params=revision,
                                                json={"title": "Stale"}).status_code, 409)
                    self.assertEqual(client.post("/tasks", headers=alice,
                                                 json={**task, "entity_id": "different"}).status_code, 409)
                    self.assertEqual(client.post("/tasks", headers=bob,
                                                 json={**task, "entity_id": "bob-id"}).status_code, 200)
                    self.assertEqual([row["title"] for row in client.get("/tasks", headers=alice).json()], ["Revised"])
                finally:
                    client.portal.call(mongo.drop_database, database.name)


if __name__ == "__main__":
    unittest.main()
