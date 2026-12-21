import asyncio
import json
import os
import unittest
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from datetime import datetime, timedelta, timezone
from threading import Barrier
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch
from urllib.parse import urlencode
from uuid import uuid4

from bson import BSON, ObjectId
from fastapi import HTTPException
from fastapi.testclient import TestClient
from motor.motor_asyncio import AsyncIOMotorClient
from pymongo import MongoClient
from pymongo.errors import DuplicateKeyError

import database as task_database
import main
import task_snapshot
from sync_test_support import ALICE_TOKEN, BOB_TOKEN, TEST_DIGESTS, TaskCollection, use_tasks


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
    def test_snapshot_limit_settings_and_final_envelope_are_bounded(self):
        with patch.dict(os.environ, {"MOMENTUM_SNAPSHOT_PAGE_BYTES": "524289"}):
            with self.assertRaisesRegex(ValueError, "MOMENTUM_SNAPSHOT_PAGE_BYTES"):
                task_snapshot._limit("MOMENTUM_SNAPSHOT_PAGE_BYTES", 8192, 8192, 524288)
        with self.assertRaises(HTTPException) as oversized:
            task_snapshot._body({"complete": True}, [b'{"task_id":"sample"}'], 30)
        self.assertEqual(oversized.exception.status_code, 413)

    async def test_legacy_snapshot_does_not_claim_authority_after_overlapping_write(self):
        snapshots = task_snapshot.TaskSnapshots()

        class ConcurrentCollection(TaskCollection):
            async def find(self, query):
                async for row in super().find(query):
                    yield row
                with snapshots.mutation(query["user_id"]):
                    pass

        with (
            patch.object(main, "task_snapshots", snapshots),
            patch.object(main, "token_digests", TEST_DIGESTS),
            use_tasks(main.app, ConcurrentCollection()),
        ):
            status, body = await request(
                [(b"authorization", f"Bearer {ALICE_TOKEN}".encode())],
                query=b"snapshot=true",
            )
        self.assertEqual(status, 409)
        self.assertNotIn("complete", body)

    async def test_legacy_snapshot_refuses_oversize_without_truncation(self):
        alice = [(b"authorization", f"Bearer {ALICE_TOKEN}".encode())]
        collection = TaskCollection()
        collection.rows.append({
            "_id": "legacy-alice", "task_id": "task", "user_id": "alice",
            "title": "☀" * 3000,
        })
        with (
            patch.object(task_snapshot, "MAX_LEGACY_BYTES", 8192),
            use_tasks(main.app, collection),
            patch.object(main, "token_digests", TEST_DIGESTS),
        ):
            for query in (b"", b"snapshot=true"):
                status, payload = await request(alice, query=query)
                self.assertEqual(status, 413)
                self.assertNotIn("tasks", payload)
                self.assertNotIn("complete", payload)

    async def test_data_01_rejects_new_task_above_snapshot_budget(self):
        collection = TaskCollection()
        alice = [(b"authorization", f"Bearer {ALICE_TOKEN}".encode())]
        with (
            patch.object(task_snapshot, "MAX_PAGE_BYTES", 8192),
            patch.object(main, "token_digests", TEST_DIGESTS),
            use_tasks(main.app, collection),
        ):
            status, body = await request(alice, "POST", body={
                "task_id": "large-task", "title": "Size limit fixture", "description": "a" * 8192,
            })
        self.assertEqual(status, 413)
        self.assertNotIn("task", body)
        self.assertIsNone(await collection.find_one({"user_id": "alice", "task_id": "large-task"}))

    async def test_data_01_partial_update_validates_merged_document(self):
        collection = TaskCollection()
        alice = [(b"authorization", f"Bearer {ALICE_TOKEN}".encode())]
        baseline = {
            "_id": ObjectId(), "task_id": "merged-size", "user_id": "alice",
            "title": "Merge fixture", "description": "a" * 2500, "updated_at": "2025-01-01T10:00:00",
        }
        collection.rows.append(dict(baseline))
        with (
            patch.object(task_snapshot, "MAX_PAGE_BYTES", 8192),
            patch.object(main, "token_digests", TEST_DIGESTS),
            use_tasks(main.app, collection),
        ):
            status, _ = await request(alice, "PUT", "/tasks/merged-size", {
                "subtasks": [{"text": "a" * 2500}],
            })
        self.assertEqual(status, 413)
        self.assertEqual(
            await collection.find_one({"user_id": "alice", "task_id": "merged-size"}),
            baseline,
        )

    async def test_data_01_checks_encoded_unicode_and_escaped_fields(self):
        collection = TaskCollection()
        alice = [(b"authorization", f"Bearer {ALICE_TOKEN}".encode())]
        with (
            patch.object(task_snapshot, "MAX_PAGE_BYTES", 8192),
            patch.object(main, "token_digests", TEST_DIGESTS),
            use_tasks(main.app, collection),
        ):
            for name, text in (("unicode", "\u2600" * 1500), ("escaped", "\n" * 2200)):
                status, _ = await request(alice, "POST", body={
                    "task_id": name, "title": name, "description": text,
                })
                self.assertEqual(status, 413)
                self.assertIsNone(await collection.find_one({"user_id": "alice", "task_id": name}))

    async def test_data_01_concurrent_updates_recheck_size_against_winning_revision(self):
        collection = TaskCollection()
        alice = [(b"authorization", f"Bearer {ALICE_TOKEN}".encode())]
        original = {
            "_id": ObjectId(), "task_id": "size-race", "user_id": "alice", "title": "Size check",
            "updated_at": "2025-01-01T10:00:00",
        }
        collection.rows.append(dict(original))
        find_one = collection.find_one
        both_read = asyncio.Event()
        reads = 0

        async def overlapping_read(query, projection=None):
            nonlocal reads
            result = await find_one(query, projection)
            if query["task_id"] == "size-race" and reads < 2:
                reads += 1
                if reads == 2:
                    both_read.set()
                await asyncio.wait_for(both_read.wait(), timeout=2)
            return result

        with (
            patch.object(collection, "find_one", overlapping_read),
            patch.object(task_snapshot, "MAX_PAGE_BYTES", 8192),
            patch.object(main, "token_digests", TEST_DIGESTS),
            use_tasks(main.app, collection),
        ):
            responses = await asyncio.gather(
                request(alice, "PUT", "/tasks/size-race", {"description": "a" * 2500}),
                request(alice, "PUT", "/tasks/size-race", {
                    "steps": [{"id": "detail", "name": "a" * 2500, "minutes": 15}],
                }),
            )
            self.assertCountEqual([status for status, _ in responses], [200, 413])
            saved = await find_one({"user_id": "alice", "task_id": "size-race"})
            main.task_snapshots.validate_record(saved)
        self.assertEqual(saved["_id"], original["_id"])
        self.assertEqual(len({"description", "steps"} & set(saved)), 1)

    async def test_create_recovers_from_a_competing_insert_without_duplicating_task(self):
        collection = TaskCollection()
        headers = [(b"authorization", f"Bearer {ALICE_TOKEN}".encode())]
        original_write = collection.update_one
        task = {"task_id": "raced-create", "entity_id": "stable", "title": "Offline edit"}
        competing_revision = "2099-01-01T00:00:00+00:00"
        competing = {
            **task, "user_id": "alice", "description": "Peer notes",
            "updated_at": competing_revision,
        }
        attempted_revisions = []

        async def insert_before_first_write(query, changes, upsert=False):
            attempted_revisions.append(query["updated_at"])
            if len(attempted_revisions) == 1:
                await original_write(query, {"$set": competing}, upsert=True)
            return await original_write(query, changes, upsert=upsert)

        with (
            use_tasks(main.app, collection),
            patch.object(main, "token_digests", TEST_DIGESTS),
            patch.object(collection, "update_one", side_effect=insert_before_first_write),
            patch.object(main.manager, "broadcast", new_callable=AsyncMock) as broadcast,
            patch.object(main, "datetime", wraps=datetime) as clock,
        ):
            clock.now.return_value = datetime(2026, 12, 17, tzinfo=timezone.utc)
            code, response = await request(headers, "POST", body=task)
            self.assertEqual(code, 200)
            self.assertIs(response["created"], False)
            self.assertEqual(attempted_revisions, [None, competing_revision])
            saved = response["task"]
            expected_revision = "2099-01-01T00:00:00.000001"
            self.assertEqual(saved, {
                **competing, "_id": str(collection.rows[-1]["_id"]), "updated_at": expected_revision,
            })
            self.assertEqual(await request(headers), (200, [saved]))
            broadcast.assert_awaited_once_with("alice", {
                "event": "task_updated", "user_id": "alice", "data": saved,
            })

    async def test_create_limits_concurrent_retries_and_never_broadcasts_uncommitted_data(self):
        collection = TaskCollection()
        headers = [(b"authorization", f"Bearer {ALICE_TOKEN}".encode())]
        before = {
            "_id": ObjectId(), "user_id": "alice", "task_id": "busy",
            "title": "Last committed", "updated_at": "2026-12-17T12:00:00",
        }
        collection.rows.append(before.copy())
        with (
            use_tasks(main.app, collection),
            patch.object(main, "token_digests", TEST_DIGESTS),
            patch.object(collection, "update_one", new_callable=AsyncMock) as write,
            patch.object(main.manager, "broadcast", new_callable=AsyncMock) as broadcast,
        ):
            write.return_value = SimpleNamespace(matched_count=0, upserted_id=None)
            self.assertEqual(
                await request(headers, "POST", body={"task_id": "busy", "title": "Uncommitted"}),
                (409, {"detail": "The task changed during the update. Retry."}),
            )
            self.assertEqual(write.await_count, 3)
            self.assertEqual(await request(headers), (200, [{**before, "_id": str(before["_id"])}]))
            broadcast.assert_not_awaited()

    async def test_create_does_not_acknowledge_a_record_deleted_before_readback(self):
        collection = TaskCollection()
        headers = [(b"authorization", f"Bearer {ALICE_TOKEN}".encode())]
        before = [row.copy() for row in collection.rows]
        original_write = collection.update_one

        async def insert_then_delete(query, changes, upsert=False):
            result = await original_write(query, changes, upsert=upsert)
            self.assertIsNotNone(result.upserted_id)
            await collection.delete_one({"_id": result.upserted_id})
            return result

        with (
            use_tasks(main.app, collection),
            patch.object(main, "token_digests", TEST_DIGESTS),
            patch.object(collection, "update_one", side_effect=insert_then_delete) as write,
            patch.object(main.manager, "broadcast", new_callable=AsyncMock) as broadcast,
        ):
            self.assertEqual(
                await request(headers, "POST", body={"task_id": "peer-deleted", "title": "Synthetic task"}),
                (409, {"detail": "Task changed before it could be read."}),
            )
            write.assert_awaited_once()
            self.assertEqual(collection.rows, before)
            broadcast.assert_not_awaited()

    async def test_create_acknowledges_only_its_own_inserted_revision(self):
        collection = TaskCollection()
        alice = [(b"authorization", f"Bearer {ALICE_TOKEN}".encode())]
        original_update = collection.update_one

        async def update_then_edit(query, update, upsert=False):
            result = await original_update(query, update, upsert=upsert)
            if query["task_id"] == "raced" and result.upserted_id is not None:
                await original_update(
                    {"_id": result.upserted_id},
                    {"$set": {"title": "Newer edit", "updated_at": "2030-01-01T00:00:00Z"}},
                )
            return result

        with (
            use_tasks(main.app, collection),
            patch.object(main, "token_digests", TEST_DIGESTS),
            patch.object(collection, "update_one", side_effect=update_then_edit),
        ):
            for task_id, expected in (("new", True), ("raced", False), ("new", False)):
                code, body = await request(alice, "POST", body={
                    "task_id": task_id, "entity_id": task_id, "title": "From client",
                })
                self.assertEqual(code, 200)
                self.assertEqual(body["created"], expected)
                title = "Newer edit" if task_id == "raced" else "From client"
                self.assertEqual(body["task"]["title"], title)

    async def test_legacy_client_round_trip_after_backend_upgrade(self):
        collection = TaskCollection()
        alice = [(b"authorization", f"Bearer {ALICE_TOKEN}".encode())]
        bob = [(b"authorization", f"Bearer {BOB_TOKEN}".encode())]
        stored = {
            "_id": ObjectId(),
            "user_id": "alice",
            "task_id": "legacy-plan",
            "title": "Before deploy",
            "due_date": "2026-12-10T09:15:00+05:30",
            "updated_at": "2026-12-10T04:00:00",
            "steps": [
                {"id": "root", "name": "Plan", "minutes": 20},
                {"id": "child", "name": "Review", "minutes": 7, "parentId": "root"},
            ],
        }
        collection.rows.append(stored)
        before = {**stored, "_id": str(stored["_id"])}
        with (
            use_tasks(main.app, collection),
            patch.object(main, "token_digests", TEST_DIGESTS),
            patch.object(main, "token_expirations", {"alice": datetime(2099, 1, 1, tzinfo=timezone.utc)}),
        ):
            # The previous client reads only user_id and requests a plain task list.
            status, session = await request(alice, path="/sync/session")
            self.assertEqual((status, session["user_id"]), (200, "alice"))
            self.assertIn("expires_at", session)
            self.assertEqual(await request(alice), (200, [before]))

            query = urlencode({"expected_updated_at": before["updated_at"]}).encode()
            update = {"title": "Edited offline"}
            status, result = await request(alice, "PUT", "/tasks/legacy-plan", update, query)
            self.assertEqual(status, 200)
            after = result["task"]
            self.assertNotEqual(after["updated_at"], before["updated_at"])
            self.assertEqual(after, {**before, **update, "updated_at": after["updated_at"]})
            self.assertEqual((await request(alice, "PUT", "/tasks/legacy-plan", update, query))[0], 409)
            self.assertEqual(await request(alice), (200, [after]))
            self.assertEqual(await request(bob), (200, collection.rows[1:2]))

    async def test_task_metadata_and_revision_are_checked(self):
        collection = TaskCollection()
        headers = [(b"authorization", f"Bearer {ALICE_TOKEN}".encode())]
        task = {"task_id": "revision", "title": "Original", "category": "Work"}
        with (
            use_tasks(main.app, collection),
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

    async def test_resolution_update_requires_reviewed_owner_record_and_revision(self):
        alice = [(b"authorization", f"Bearer {ALICE_TOKEN}".encode())]
        bob = [(b"authorization", f"Bearer {BOB_TOKEN}".encode())]
        path = "/tasks/review/revision"
        task = {"task_id": "review", "entity_id": "stable-id", "title": "Before review"}
        changes = {"entity_id": "stable-id", "title": "Resolved"}
        with (
            use_tasks(main.app, TaskCollection()),
            patch.object(main, "token_digests", TEST_DIGESTS),
            patch.object(main.manager, "broadcast", new_callable=AsyncMock) as broadcast,
        ):
            status, created = await request(alice, "POST", body=task)
            self.assertEqual(status, 200)
            record = created["task"]
            guards = {
                "expected_record_id": record["_id"],
                "expected_updated_at": record["updated_at"],
            }
            query = urlencode(guards).encode()
            broadcast.reset_mock()
            self.assertEqual((await request(bob, "PUT", path, changes, query))[0], 404)
            self.assertEqual((await request(alice, "PUT", path, changes,
                                            b"expected_updated_at=only"))[0], 422)
            wrong_record = urlencode({**guards, "expected_record_id": "replacement"}).encode()
            self.assertEqual((await request(alice, "PUT", path, changes, wrong_record))[0], 409)
            self.assertEqual(await request(alice), (200, [record]))
            broadcast.assert_not_awaited()
            status, response = await request(alice, "PUT", path, changes, query)
            self.assertEqual(status, 200)
            self.assertEqual(response["task"]["_id"], record["_id"])
            self.assertEqual(response["task"]["title"], "Resolved")
            self.assertEqual((await request(alice, "PUT", path, changes, query))[0], 409)
            broadcast.assert_awaited_once()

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

    async def test_stalled_broadcast_closes_socket_without_blocking_owner_peer(self):
        manager = main.WebSocketManager()

        async def stall(_message):
            await asyncio.Future()

        first = SimpleNamespace(send_text=AsyncMock(side_effect=stall), close=AsyncMock())
        peer = SimpleNamespace(send_text=AsyncMock())
        other_owner = SimpleNamespace(send_text=AsyncMock())
        manager.connect("alice", first)
        manager.connect("alice", peer)
        manager.connect("bob", other_owner)
        with patch("websocket_manager.SOCKET_SEND_TIMEOUT_SECONDS", 0.01):
            await asyncio.wait_for(manager.broadcast("alice", {"event": "task_updated"}), 0.5)
        first.close.assert_awaited_once_with(code=1011)
        peer.send_text.assert_awaited_once()
        other_owner.send_text.assert_not_awaited()
        self.assertEqual(manager.active_connections["alice"], [peer])

    async def test_startup_without_configured_legacy_owner_preserves_records(self):
        collection = TaskCollection()
        with (
            use_tasks(main.app, collection),
            patch.object(main, "token_digests", TEST_DIGESTS),
            patch.dict(os.environ, {"MOMENTUM_LEGACY_TASK_OWNER": ""}),
        ):
            await main.configure_database_indexes(collection)
            self.assertEqual(await request([(b"authorization", f"Bearer {ALICE_TOKEN}".encode())]), (200, []))
            code, rows = await request([(b"authorization", f"Bearer {BOB_TOKEN}".encode())])
            self.assertEqual(code, 200)
            self.assertEqual([row["task_id"] for row in rows], ["existing"])
            self.assertIsNone((await collection.find_one({"task_id": "legacy"})).get("user_id"))

    async def test_rest_uses_verified_owner(self):
        collection = TaskCollection()
        with use_tasks(main.app, collection), patch.object(main, "token_digests", TEST_DIGESTS):
            status, _ = await request([(b"x-user-id", b"bob")])
            self.assertEqual(status, 401)
            status, result = await request([
                (b"x-user-id", b"alice"),
                (b"authorization", f"Bearer {BOB_TOKEN}".encode()),
            ])
            self.assertEqual(status, 200)
            self.assertEqual([row["task_id"] for row in result], ["existing"])

    async def test_websocket_subscribes_only_after_token_verification(self):
        valid = {"type": "websocket.receive", "text": json.dumps({
            "event": "authenticate", "token": BOB_TOKEN,
        })}
        missing = {"type": "websocket.receive", "text": '{"event":"authenticate","user_id":"bob"}'}
        socket = SimpleNamespace(
            accept=AsyncMock(), close=AsyncMock(), send_json=AsyncMock(),
            receive=AsyncMock(side_effect=[valid, {"type": "websocket.disconnect"}, missing]),
        )
        with patch.object(main, "token_digests", TEST_DIGESTS), \
                patch.object(main.manager, "connect", wraps=main.manager.connect) as connect:
            await main.websocket_endpoint(socket)
            connect.assert_called_once()
            self.assertEqual(connect.call_args.args, ("bob", socket))
            self.assertTrue(connect.call_args.kwargs["allowed"]())
            socket.send_json.assert_awaited_once_with({"event": "authenticated", "data": {}})

            connect.reset_mock()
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
            use_tasks(main.app, TaskCollection()),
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
            use_tasks(main.app, TaskCollection()),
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
            use_tasks(main.app, collection),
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
                code, response = await request(headers, "PUT", "/tasks/owned", {"done": True})
                self.assertEqual(code, 500)
                self.assertEqual(response, {"detail": "The server could not complete the request."})
            broadcast.assert_not_awaited()

    async def test_complete_snapshot_is_opt_in_and_owner_scoped(self):
        alice = [(b"authorization", f"Bearer {ALICE_TOKEN}".encode())]
        bob = [(b"authorization", f"Bearer {BOB_TOKEN}".encode())]
        collection = TaskCollection()
        collection.rows.append({
            "_id": "undated-fixture", "task_id": "undated", "user_id": "alice",
            "title": "Legacy schedule",
            "start_time": "08:15", "end_time": "08:30",
            "metadata": {"logged_at": datetime(2026, 1, 1, tzinfo=timezone.utc), "note": b"legacy"},
        })
        with (
            use_tasks(main.app, collection),
            patch.object(main, "token_digests", TEST_DIGESTS),
        ):
            status, rows = await request(alice)
            self.assertEqual(status, 200)
            self.assertEqual([row["task_id"] for row in rows], ["undated"])
            self.assertNotIn("due_date", rows[0])
            self.assertEqual(rows[0]["metadata"], {"logged_at": "2026-01-01T00:00:00+00:00", "note": "legacy"})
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
            use_tasks(main.app, TaskCollection()),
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

    async def test_sync_session_rejects_bad_credentials_and_ignores_owner_header(self):
        with patch.object(main, "token_digests", TEST_DIGESTS):
            self.assertEqual(await request([], path="/"), (200, {"status": "Backend running"}))
            for value in (b"", b"Basic " + BOB_TOKEN.encode(), b"Bearer " + b"x" * 31,
                          b"Bearer " + b"x" * 513, b"Bearer unknown-token" + b"x" * 32):
                with self.subTest(value=value):
                    status, error = await request(
                        [(b"authorization", value), (b"x-user-id", b"bob")],
                        path="/sync/session",
                    )
                    self.assertEqual(status, 401)
                    self.assertEqual(error["detail"], "A valid sync token is required.")
            self.assertEqual(await request([
                (b"authorization", f"bEaReR {ALICE_TOKEN}".encode()),
                (b"x-user-id", b"bob"),
            ], path="/sync/session"), (200, {"user_id": "alice"}))

    async def test_schedule_boundaries_and_invalid_mutations_leave_last_committed_state(self):
        headers = [(b"authorization", f"Bearer {ALICE_TOKEN}".encode())]
        collection = TaskCollection()
        with (
            use_tasks(main.app, collection),
            patch.object(main, "token_digests", TEST_DIGESTS),
            patch.object(main.manager, "broadcast", new_callable=AsyncMock) as broadcast,
        ):
            task = {
                "task_id": "midnight", "title": "Leap day",
                "due_date": "2028-02-29T23:59:00+05:30",
                "start_time": "23:59", "end_time": "00:00", "estimated_minutes": 1,
                "steps": [{"id": "one", "name": "Smallest valid step", "minutes": 1}],
                "user_id": "bob", "_id": "client-controlled",
            }
            status, response = await request(headers, "POST", body=task)
            self.assertEqual(status, 200)
            saved = response["task"]
            self.assertEqual(saved["user_id"], "alice")
            self.assertNotEqual(saved["_id"], task["_id"])
            for field in ("start_time", "end_time", "estimated_minutes", "due_date", "steps"):
                self.assertEqual(saved[field], task[field])

            broadcast.reset_mock()
            for changes in (
                {"start_time": "24:00"}, {"end_time": "00:60"},
                {"due_date": "2027-02-29T00:00:00"}, {"estimated_minutes": True},
                {"estimated_minutes": -1}, {"entity_id": " "},
                {"steps": [{"id": "one", "name": "Invalid", "minutes": 0}]},
                {"steps": [{"id": "one", "name": " "}]}, {"steps": {}},
            ):
                with self.subTest(changes=changes):
                    self.assertEqual(
                        (await request(headers, "PUT", "/tasks/midnight", changes))[0], 422,
                    )
            self.assertEqual(await request(headers), (200, [saved]))
            broadcast.assert_not_awaited()

            status, response = await request(headers, "PUT", "/tasks/midnight", {"end_time": None})
            self.assertEqual(status, 200)
            self.assertEqual(response["task"]["estimated_minutes"], 0)
            self.assertIsNone(response["task"]["end_time"])

    async def test_concurrent_update_retries_with_new_revision_and_broadcasts_once(self):
        headers = [(b"authorization", f"Bearer {ALICE_TOKEN}".encode())]
        collection = TaskCollection()
        update = collection.find_one_and_update
        competing_revision = (datetime.now(timezone.utc) + timedelta(hours=1)).replace(
            tzinfo=None,
        ).isoformat()
        attempted_revisions = []

        async def race(query, changes, *, return_document):
            attempted_revisions.append(query["updated_at"])
            if len(attempted_revisions) == 1:
                row = await collection.find_one(query)
                self.assertIsNotNone(row)
                await update(query, {"$set": {
                    "description": "Peer notes", "updated_at": competing_revision,
                }}, return_document=return_document)
            return await update(query, changes, return_document=return_document)

        with (
            use_tasks(main.app, collection),
            patch.object(main, "token_digests", TEST_DIGESTS),
            patch.object(collection, "find_one_and_update", side_effect=race) as writes,
            patch.object(main.manager, "broadcast", new_callable=AsyncMock) as broadcast,
        ):
            status, response = await request(headers, "POST", body={
                "task_id": "racing", "title": "Before", "description": "Original notes",
            })
            self.assertEqual(status, 200)
            original_revision = response["task"]["updated_at"]
            broadcast.reset_mock()

            status, response = await request(headers, "PUT", "/tasks/racing", {"title": "After"})
            self.assertEqual(status, 200)
            saved = response["task"]
            self.assertEqual(attempted_revisions, [original_revision, competing_revision])
            self.assertEqual(saved["description"], "Peer notes")
            self.assertEqual(saved["title"], "After")
            self.assertGreater(datetime.fromisoformat(saved["updated_at"]),
                               datetime.fromisoformat(competing_revision))
            broadcast.assert_awaited_once_with("alice", {
                "event": "task_updated", "user_id": "alice", "data": saved,
            })

            writes.reset_mock(side_effect=True)
            writes.return_value = None
            broadcast.reset_mock()
            status, error = await request(headers, "PUT", "/tasks/racing", {"title": "Lost"})
            self.assertEqual(status, 409)
            self.assertIn("Retry", error["detail"])
            self.assertEqual(writes.await_count, 3)
            self.assertEqual(await request(headers), (200, [saved]))
            broadcast.assert_not_awaited()

    async def test_delete_is_owner_scoped_and_failed_retries_do_not_publish(self):
        alice = [(b"authorization", f"Bearer {ALICE_TOKEN}".encode())]
        bob = [(b"authorization", f"Bearer {BOB_TOKEN}".encode())]
        with (
            use_tasks(main.app, TaskCollection()),
            patch.object(main, "token_digests", TEST_DIGESTS),
            patch.object(main.manager, "broadcast", new_callable=AsyncMock) as broadcast,
        ):
            self.assertEqual((await request(alice, "POST", body={
                "task_id": "shared", "entity_id": "alice-entity", "title": "Alice's task",
            }))[0], 200)
            self.assertEqual((await request(bob, "POST", body={
                "task_id": "shared", "entity_id": "bob-entity", "title": "Bob's task",
            }))[0], 200)
            broadcast.reset_mock()
            self.assertEqual((await request(
                alice, "DELETE", "/tasks/shared", query=b"entity_id=bob-entity",
            ))[0], 409)
            self.assertEqual(await request(
                alice, "DELETE", "/tasks/shared", query=b"entity_id=alice-entity",
            ), (200, {"message": "Task deleted", "task_id": "shared"}))
            self.assertEqual((await request(alice, "DELETE", "/tasks/shared"))[0], 404)
            self.assertEqual(await request(alice), (200, []))
            self.assertIn("shared", [row["task_id"] for row in (await request(bob))[1]])
            broadcast.assert_awaited_once()
            owner, event = broadcast.await_args.args
            self.assertEqual((owner, event["event"]), ("alice", "task_deleted"))
            self.assertEqual(event["data"]["task_id"], "shared")
            self.assertEqual(event["data"]["user_id"], "alice")
            datetime.fromisoformat(event["data"]["updated_at"])

    async def test_offline_delete_cannot_remove_a_newer_task_or_replay_on_recreation(self):
        headers = [(b"authorization", f"Bearer {ALICE_TOKEN}".encode())]
        path = "/tasks/offline-delete"
        task = {"task_id": "offline-delete", "entity_id": "original", "title": "Original"}

        def deletion_query(record):
            return urlencode({
                "entity_id": record["entity_id"],
                "expected_updated_at": record["updated_at"],
                "expected_record_id": record["_id"],
            }).encode()

        with (
            use_tasks(main.app, TaskCollection()),
            patch.object(main, "token_digests", TEST_DIGESTS),
            patch.object(main.manager, "broadcast", new_callable=AsyncMock) as broadcast,
        ):
            status, created = await request(headers, "POST", body=task)
            self.assertEqual(status, 200)
            offline_request = deletion_query(created["task"])
            status, updated = await request(headers, "PUT", path, {"title": "Peer edit"})
            self.assertEqual(status, 200)
            broadcast.reset_mock()

            for _ in range(2):
                status, _ = await request(headers, "DELETE", path + "/revision",
                                          query=offline_request)
                self.assertEqual(status, 409)
            status, _ = await request(headers, "DELETE", path + "/revision",
                                      query=b"expected_updated_at=missing-record-id")
            self.assertEqual(status, 422)
            self.assertEqual(await request(headers), (200, [updated["task"]]))
            broadcast.assert_not_awaited()

            confirmed_request = deletion_query(updated["task"])
            for _ in range(2):
                status, _ = await request(headers, "DELETE", path + "/revision",
                                          query=confirmed_request)
                self.assertEqual(status, 200)
            self.assertEqual(await request(headers), (200, []))
            broadcast.assert_awaited_once()
            self.assertEqual(broadcast.await_args.args[1]["data"]["entity_id"], "original")

            # Recreate even the entity and timestamp to simulate a clock rollback.
            with patch.object(main, "utc_now_iso", return_value=updated["task"]["updated_at"]):
                status, recreated = await request(headers, "POST", body=task)
            self.assertEqual(status, 200)
            self.assertNotEqual(recreated["task"]["_id"], updated["task"]["_id"])
            broadcast.reset_mock()
            status, _ = await request(headers, "DELETE", path + "/revision",
                                      query=confirmed_request)
            self.assertEqual(status, 409)
            self.assertEqual(await request(headers), (200, [recreated["task"]]))
            broadcast.assert_not_awaited()

    async def test_owner_migration_validates_configuration_and_duplicate_index(self):
        collection = TaskCollection()
        collection.create_index.side_effect = DuplicateKeyError("fixture conflict")
        with (
            patch.object(main, "token_digests", TEST_DIGESTS),
            patch.dict(os.environ, {"MOMENTUM_LEGACY_TASK_OWNER": "unknown"}),
            patch.object(main, "migrate_legacy_task_owner", new_callable=AsyncMock) as backfill,
        ):
            with self.assertRaisesRegex(RuntimeError, "configured sync owner"):
                await main.configure_database_indexes(collection)
            collection.create_index.assert_not_awaited()
            backfill.assert_not_awaited()

            os.environ["MOMENTUM_LEGACY_TASK_OWNER"] = "alice"
            with self.assertRaisesRegex(RuntimeError, "Reconcile the records"):
                await main.configure_database_indexes(collection)
            collection.create_index.assert_awaited_once()
            backfill.assert_not_awaited()
            self.assertIsNone((await collection.find_one({"task_id": "legacy"})).get("user_id"))

    async def test_websocket_protocol_cleans_up_after_invalid_message(self):
        messages = (
            json.dumps({"event": "authenticate", "token": ALICE_TOKEN}),
            '{"event":"ping"}',
            '{"event":"delete_task"}',
        )
        socket = SimpleNamespace(
            accept=AsyncMock(), close=AsyncMock(), send_json=AsyncMock(), send_text=AsyncMock(),
            receive=AsyncMock(side_effect=[{"type": "websocket.receive", "text": text} for text in messages]),
        )
        manager = main.WebSocketManager()
        with patch.object(main, "token_digests", TEST_DIGESTS), patch.object(main, "manager", manager):
            await main.websocket_endpoint(socket)
        socket.send_json.assert_awaited_once_with({"event": "authenticated", "data": {}})
        socket.send_text.assert_awaited_once()
        self.assertEqual(json.loads(socket.send_text.await_args.args[0]), {"event": "pong", "data": {}})
        socket.close.assert_awaited_once_with(code=1008)
        self.assertEqual(manager.active_connections, {})


@unittest.skipUnless(os.getenv("MOMENTUM_TEST_MONGO") == "1", "requires disposable MongoDB")
class MongoSyncTests(unittest.TestCase):
    def test_auth_01_committed_task_reconciles_after_authorization_refresh(self):
        port = int(os.getenv("MOMENTUM_TEST_MONGO_PORT", "27017"))
        mongo = self.enterContext(MongoClient("127.0.0.1", port, serverSelectionTimeoutMS=3000))
        database = mongo[f"momentum_auth_contract_{uuid4().hex}"]
        self.addCleanup(mongo.drop_database, database.name)
        self.enterContext(patch.object(task_database, "MONGO_URL", f"mongodb://127.0.0.1:{port}"))
        self.enterContext(patch.object(task_database, "MONGO_DATABASE", database.name))
        self.enterContext(patch.object(main, "token_digests", TEST_DIGESTS))
        self.enterContext(patch.dict(os.environ, {"MOMENTUM_LEGACY_TASK_OWNER": ""}))
        client = self.enterContext(TestClient(main.app))
        allowed = True
        original_policy = main.current_sync_credential
        original_write = main.AsyncIOMotorCollection.update_one
        admitted_digest = TEST_DIGESTS["alice"]

        def current_credential(owner, digest):
            return (allowed or digest != admitted_digest) and original_policy(owner, digest)

        async def finish_write(collection, *args, **kwargs):
            nonlocal allowed
            result = await original_write(collection, *args, **kwargs)
            if collection.database.name == database.name and result.upserted_id is not None:
                allowed = False
            return result

        self.enterContext(patch.object(main, "current_sync_credential", side_effect=current_credential))
        self.enterContext(patch.object(main.AsyncIOMotorCollection, "update_one", finish_write))
        alice = {"Authorization": f"Bearer {ALICE_TOKEN}"}
        payload = {"task_id": "recovery-fixture", "title": "Retained task"}
        response = client.post("/tasks", headers=alice, json=payload)
        self.assertEqual(response.status_code, 401)
        self.assertEqual(response.json(), {"detail": "A valid sync token is required."})
        saved = database.tasks.find_one({"task_id": payload["task_id"], "user_id": "alice"})
        self.assertEqual(saved["title"], payload["title"])

        allowed = True
        records = client.get("/tasks", headers=alice).json()
        self.assertEqual([row["_id"] for row in records], [str(saved["_id"])])
        retry = client.post("/tasks", headers=alice, json=payload)
        self.assertEqual(retry.status_code, 200)
        self.assertIs(retry.json()["created"], False)
        self.assertEqual(retry.json()["task"]["_id"], str(saved["_id"]))
        self.assertEqual(database.tasks.count_documents({"task_id": payload["task_id"]}), 1)

    def test_bounded_snapshot_pages_and_safe_restart(self):
        port = int(os.getenv("MOMENTUM_TEST_MONGO_PORT", "27017"))
        url = f"mongodb://127.0.0.1:{port}/?serverSelectionTimeoutMS=3000"
        alice = {"Authorization": f"Bearer {ALICE_TOKEN}"}
        bob = {"Authorization": f"Bearer {BOB_TOKEN}"}
        path = "/sync/v2/task-snapshot"
        with MongoClient(url) as mongo:
            db = mongo[f"momentum_paged_{uuid4().hex}"]
            try:
                with (
                    patch.object(task_database, "MONGO_URL", url),
                    patch.object(task_database, "MONGO_DATABASE", db.name),
                    patch.object(main, "token_digests", TEST_DIGESTS),
                    patch.object(main, "task_snapshots", task_snapshot.TaskSnapshots()),
                    patch.dict(os.environ, {"MOMENTUM_LEGACY_TASK_OWNER": ""}),
                    TestClient(main.app) as client,
                ):
                    self.assertEqual(client.get("/sync/session", params={"task_snapshot": True},
                                                headers=alice).json()["task_snapshot_version"], 2)
                    empty = client.get(path, headers=alice).json()
                    self.assertEqual((empty["tasks"], empty["complete"], empty["total"]), ([], True, 0))
                    for invalid_size in (0, task_snapshot.MAX_PAGE_ROWS + 1, "bad"):
                        self.assertEqual(client.get(path, headers=alice,
                                                    params={"page_size": invalid_size}).status_code, 422)
                    for key in ("d", "b", "c", "a"):
                        self.assertEqual(client.post("/tasks", headers=alice,
                                                     json={"task_id": key, "title": key}).status_code, 200)
                    self.assertEqual(client.post("/tasks", headers=bob,
                                                 json={"task_id": "d", "title": "other owner"}).status_code, 200)
                    single = client.get(path, headers=bob).json()
                    self.assertEqual([(row["task_id"], row["title"]) for row in single["tasks"]],
                                     [("d", "other owner")])
                    self.assertTrue(single["complete"])
                    first = client.get(path, headers=alice, params={"page_size": 2}).json()
                    token = first["next_cursor"]
                    params = {"cursor": token}
                    self.assertEqual(client.get(path, headers=bob, params=params).status_code, 400)
                    self.assertEqual(client.get(path, headers=alice,
                                                params={"cursor": "!" + token}).status_code, 400)
                    changed = ("B" if token.startswith("A") else "A") + token[1:]
                    self.assertEqual(client.get(path, headers=alice,
                                                params={"cursor": changed}).status_code, 400)
                    self.assertEqual(client.get(path, headers=alice,
                                                params={**params, "page_size": 1}).status_code, 400)
                    with main.task_snapshots.mutation("alice"):
                        self.assertEqual(client.get(path, headers=alice, params=params).status_code, 409)
                    # Advancing the local clock rejects the cursor even when no
                    # records changed. Match the mutation revision again below.
                    now = 100
                    with patch.object(task_snapshot, "time", SimpleNamespace(monotonic=lambda: now)):
                        expiring = client.get(path, headers=alice, params={"page_size": 2}).json()
                        now += task_snapshot.SNAPSHOT_TTL_SECONDS
                        self.assertEqual(client.get(path, headers=alice, params={
                            "cursor": expiring["next_cursor"],
                        }).status_code, 409)
                    with patch.object(task_snapshot, "MAX_CURSOR_CHARS", 64):
                        self.assertEqual(client.get(path, headers=alice,
                                                    params={"page_size": 2}).status_code, 413)
                    clock_values = iter([0, task_snapshot.SNAPSHOT_TTL_SECONDS])
                    with patch.object(task_snapshot, "time", SimpleNamespace(
                        monotonic=lambda: next(clock_values),
                    )):
                        self.assertEqual(client.get(path, headers=alice).status_code, 409)
                    first = client.get(path, headers=alice, params={"page_size": 2}).json()
                    params = {"cursor": first["next_cursor"]}
                    second = client.get(path, headers=alice, params=params).json()
                    self.assertTrue(second["complete"])
                    self.assertEqual(first["snapshot_id"], second["snapshot_id"])
                    self.assertEqual(first["revision"], second["revision"])
                    self.assertEqual((second["page"], second["offset"], second["total"]), (1, 2, 4))
                    self.assertEqual([row["task_id"] for page in (first, second) for row in page["tasks"]],
                                     ["a", "b", "c", "d"])

                    self.assertEqual(client.post("/tasks", headers=alice, json={
                        "task_id": "new", "title": "New row",
                    }).status_code, 200)
                    self.assertEqual(client.get(path, headers=alice, params=params).status_code, 409)
                    fresh = client.get(path, headers=alice, params={"page_size": 2}).json()
                    self.assertEqual(fresh["total"], 5)
                    self.assertEqual(client.delete("/tasks/d", headers=alice).status_code, 200)
                    self.assertEqual(client.get(path, headers=alice, params={
                        "cursor": fresh["next_cursor"],
                    }).status_code, 409)
                    final = client.get(path, headers=alice).json()
                    self.assertEqual([row["task_id"] for row in final["tasks"]], ["a", "b", "c", "new"])

                    with patch.object(task_snapshot, "MAX_PAGE_BYTES", 8192):
                        for key in ("a", "b"):
                            client.put(f"/tasks/{key}", headers=alice,
                                       json={"description": "☀" * 1000}).raise_for_status()
                        response = client.get(path, headers=alice)
                        self.assertEqual(response.status_code, 200)
                        self.assertLessEqual(len(response.content), 8192)
                        self.assertEqual([row["task_id"] for row in response.json()["tasks"]], ["a"])
                        rejected = client.put("/tasks/a", headers=alice, json={"description": "☀" * 3000})
                        self.assertEqual(rejected.status_code, 413)
                        self.assertEqual(db.tasks.find_one({"user_id": "alice", "task_id": "a"})["description"],
                                         "☀" * 1000)

                    with patch.object(task_snapshot, "MAX_SNAPSHOT_ROWS", 3):
                        self.assertEqual(client.get(path, headers=alice).status_code, 413)
                    db.tasks.insert_one({"user_id": "alice", "title": "Legacy row without an identity"})
                    self.assertEqual(client.get(path, headers=alice).status_code, 409)
            finally:
                mongo.drop_database(db.name)

    def test_data_01_bounded_page_and_lossless_owner_recovery(self):
        port = int(os.getenv("MOMENTUM_TEST_MONGO_PORT", "27017"))
        url = f"mongodb://127.0.0.1:{port}/?serverSelectionTimeoutMS=3000"
        alice = {"Authorization": f"Bearer {ALICE_TOKEN}"}
        bob = {"Authorization": f"Bearer {BOB_TOKEN}"}
        legacy = {
            "_id": ObjectId(), "task_id": "z-original", "user_id": "alice",
            "title": "Historical task", "description": "☀" * 3000,
            "steps": [{"id": "kept-step", "name": "Nested content", "minutes": 15, "done": False}],
        }
        with MongoClient(url) as mongo:
            db = mongo[f"momentum_recovery_{uuid4().hex}"]
            try:
                with (
                    patch.object(task_database, "MONGO_URL", url),
                    patch.object(task_database, "MONGO_DATABASE", db.name),
                    patch.object(main, "token_digests", TEST_DIGESTS),
                    patch.object(main, "task_snapshots", task_snapshot.TaskSnapshots()),
                    patch.object(task_snapshot, "MAX_PAGE_BYTES", 8192),
                    patch.object(task_snapshot, "MAX_LEGACY_BYTES", 8192),
                    patch.dict(os.environ, {"MOMENTUM_LEGACY_TASK_OWNER": ""}),
                    TestClient(main.app) as client,
                ):
                    revision = "2025-01-01T10:00:00.000001"
                    boundary = {
                        "_id": ObjectId(), "task_id": "a-boundary", "title": "Boundary task",
                        "user_id": "alice", "updated_at": revision, "description": "",
                    }
                    maximum = task_snapshot._page_row_budget({
                        "user_id": "alice", "snapshot_id": "0" * 32, "revision": 2**63 - 1,
                        "page": task_snapshot.MAX_SNAPSHOT_ROWS, "offset": task_snapshot.MAX_SNAPSHOT_ROWS,
                        "total": task_snapshot.MAX_SNAPSHOT_ROWS, "complete": False, "next_cursor": None,
                    })
                    length = maximum - len(task_snapshot._task_bytes(boundary))
                    with patch.object(main, "utc_now_iso", return_value=revision):
                        for count, expected in ((length + 1, 413), (length, 200)):
                            response = client.post("/tasks", headers=alice, json={
                                "task_id": boundary["task_id"], "title": boundary["title"],
                                "description": "a" * count,
                            })
                            self.assertEqual(response.status_code, expected)
                            if expected == 200:
                                self.assertEqual(len(task_snapshot._task_bytes(response.json()["task"])), maximum)
                    db.tasks.insert_one(legacy.copy())

                    first = client.get(task_snapshot.SNAPSHOT_PATH, headers=alice, params={"page_size": 1})
                    self.assertEqual(first.status_code, 200)
                    self.assertLessEqual(len(first.content), 8192)
                    self.assertFalse(first.json()["complete"])
                    self.assertEqual(first.json()["tasks"][0]["task_id"], boundary["task_id"])
                    blocked = client.get(task_snapshot.SNAPSHOT_PATH, headers=alice,
                                         params={"cursor": first.json()["next_cursor"]})
                    self.assertEqual(blocked.status_code, 413)
                    self.assertNotIn("tasks", blocked.json())
                    legacy_snapshot = client.get("/tasks", headers=alice, params={"snapshot": True})
                    self.assertEqual(legacy_snapshot.status_code, 413)
                    self.assertNotIn("tasks", legacy_snapshot.json())

                    reference = blocked.headers["X-Momentum-Task-Recovery"]
                    self.assertEqual(reference, f"oid-{legacy['_id']}")
                    for invalid in ("oid-invalid", "str-ab"):
                        self.assertEqual(client.get(task_snapshot.RECOVERY_PATH, headers=alice,
                                                    params={"record": invalid}).status_code, 400)
                    self.assertEqual(client.get(task_snapshot.RECOVERY_PATH, headers=bob,
                                                params={"record": reference}).status_code, 404)
                    exported = client.get(task_snapshot.RECOVERY_PATH, headers=alice, params={"record": reference})
                    self.assertEqual(exported.status_code, 200)
                    self.assertEqual(exported.headers["Cache-Control"], "no-store")
                    self.assertEqual(BSON(exported.content).decode(), legacy)
                    with patch.object(task_snapshot, "MAX_RECOVERY_BYTES", len(exported.content) - 1):
                        self.assertEqual(client.get(task_snapshot.RECOVERY_PATH, headers=alice,
                                                    params={"record": reference}).status_code, 413)
                    self.assertEqual(db.tasks.find_one({"_id": legacy["_id"]}), legacy)

                    correction_path = "/tasks/z-original/revision"
                    expected = {"expected_updated_at": "", "expected_record_id": str(legacy["_id"])}
                    corrected = client.put(correction_path, headers=alice, params=expected,
                                           json={"description": "Reviewed replacement"})
                    self.assertEqual(corrected.status_code, 200)
                    self.assertEqual(corrected.json()["task"]["_id"], str(legacy["_id"]))
                    self.assertEqual(corrected.json()["task"]["steps"], legacy["steps"])
                    self.assertEqual(BSON(exported.content).decode(), legacy)
                    self.assertEqual(client.put(correction_path, headers=alice, params=expected,
                                                json={"description": "Stale edit"}).status_code, 409)

                    fresh = client.get(task_snapshot.SNAPSHOT_PATH, headers=alice, params={"page_size": 1}).json()
                    last = client.get(task_snapshot.SNAPSHOT_PATH, headers=alice,
                                      params={"cursor": fresh["next_cursor"]}).json()
                    self.assertTrue(last["complete"])
                    self.assertEqual(last["tasks"][0]["description"], "Reviewed replacement")
                    self.assertEqual(last["tasks"][0]["steps"], legacy["steps"])
            finally:
                mongo.drop_database(db.name)

    def test_standalone_startup_blocks_pending_migration_without_changing_rows(self):
        async def run():
            port = int(os.getenv("MOMENTUM_TEST_MONGO_PORT", "27017"))
            with closing(AsyncIOMotorClient("127.0.0.1", port, serverSelectionTimeoutMS=3000)) as mongo:
                topology = await mongo.admin.command("hello")
                if topology.get("setName") or topology.get("msg") == "isdbgrid":
                    self.skipTest("requires disposable standalone MongoDB")
                database = mongo[f"momentum_owner_standalone_{uuid4().hex}"]
                try:
                    with (
                        patch.object(main, "token_digests", TEST_DIGESTS),
                        patch.dict(os.environ, {"MOMENTUM_LEGACY_TASK_OWNER": "alice"}),
                    ):
                        await main.configure_database_indexes(database.tasks)
                        original = {"_id": "legacy", "task_id": "legacy"}
                        await database.tasks.insert_one(dict(original))
                        with self.assertRaisesRegex(RuntimeError, "requires a MongoDB replica set"):
                            await main.configure_database_indexes(database.tasks)
                        self.assertEqual(await database.tasks.find({}).to_list(None), [original])
                finally:
                    await mongo.drop_database(database.name)

        asyncio.run(run())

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
                patch.object(task_database, "MONGO_URL", f"mongodb://127.0.0.1:{port}/?serverSelectionTimeoutMS=3000"),
                patch.object(task_database, "MONGO_DATABASE", database.name),
                patch.object(main, "token_digests", TEST_DIGESTS),
                patch.dict(os.environ, {"MOMENTUM_LEGACY_TASK_OWNER": ""}),
                TestClient(main.app) as client,
            ):
                try:
                    self.assertEqual(client.get("/health/live").json(), {"status": "live"})
                    self.assertEqual(client.get("/health/ready").json(), {"status": "ready"})
                    self.assertEqual(client.get("/tasks").status_code, 401)
                    self.assertEqual(client.post("/tasks", headers=alice, content="{").status_code, 422)
                    with client.websocket_connect("/ws") as socket:
                        socket.send_json({"event": "authenticate", "token": ALICE_TOKEN})
                        self.assertEqual(socket.receive_json()["event"], "authenticated")
                        response = client.post("/tasks", headers=alice, json=task)
                        self.assertEqual(response.status_code, 200)
                        self.assertIs(response.json()["created"], True)
                        original = response.json()["task"]
                        self.assertEqual(socket.receive_json()["data"], original)
                    self.assertEqual(client.get("/tasks", headers=bob).json(), [])
                    self.assertEqual(client.put("/tasks/shared", headers=bob, json={"title": "Other"}).status_code, 404)
                    revision = {"expected_updated_at": original["updated_at"]}
                    guarded_update = {**revision, "expected_record_id": original["_id"]}
                    self.assertEqual(client.put("/tasks/shared/revision", headers=bob,
                                                params=guarded_update,
                                                json={"title": "Other"}).status_code, 404)
                    self.assertEqual(client.put("/tasks/shared/revision", headers=alice,
                                                params=guarded_update,
                                                json={"title": "Revised"}).status_code, 200)
                    self.assertEqual(client.put("/tasks/shared/revision", headers=alice,
                                                params=guarded_update,
                                                json={"title": "Stale"}).status_code, 409)
                    self.assertEqual(client.put("/tasks/shared", headers=alice, params=revision,
                                                json={"title": "Stale"}).status_code, 409)
                    self.assertEqual(client.post("/tasks", headers=alice,
                                                 json={**task, "entity_id": "different"}).status_code, 409)
                    bob_task = {**task, "entity_id": "bob-id"}
                    bob_create = client.post("/tasks", headers=bob, json=bob_task)
                    bob_replay = client.post("/tasks", headers=bob, json=bob_task)
                    self.assertEqual((bob_create.status_code, bob_replay.status_code), (200, 200))
                    self.assertIs(bob_create.json()["created"], True)
                    self.assertIs(bob_replay.json()["created"], False)
                    self.assertEqual(bob_create.json()["task"]["_id"], bob_replay.json()["task"]["_id"])
                    guarded_delete = {**revision, "expected_record_id": original["_id"],
                                      "entity_id": task["entity_id"]}
                    self.assertEqual(client.delete("/tasks/shared/revision", headers=alice,
                                                    params=guarded_delete).status_code, 409)
                    visible = client.get("/tasks", headers=alice).json()
                    self.assertEqual([row["title"] for row in visible], ["Revised"])
                    guarded_delete["expected_updated_at"] = visible[0]["updated_at"]
                    for _ in range(2):
                        self.assertEqual(client.delete("/tasks/shared/revision", headers=alice,
                                                       params=guarded_delete).status_code, 200)
                    self.assertEqual(client.get("/tasks", headers=alice).json(), [])
                    self.assertEqual([row["entity_id"] for row in client.get("/tasks", headers=bob).json()],
                                     ["bob-id"])
                finally:
                    client.portal.call(mongo.drop_database, database.name)

    def test_two_guarded_writes_publish_one_winner_and_reconnect_reads_committed_snapshot(self):
        port = int(os.getenv("MOMENTUM_TEST_MONGO_PORT", "27017"))
        mongo = self.enterContext(MongoClient("127.0.0.1", port, serverSelectionTimeoutMS=3000))
        database = mongo[f"momentum_ci_{uuid4().hex}"]
        self.addCleanup(mongo.drop_database, database.name)
        self.enterContext(patch.object(task_database, "MONGO_URL", f"mongodb://127.0.0.1:{port}"))
        self.enterContext(patch.object(task_database, "MONGO_DATABASE", database.name))
        self.enterContext(patch.object(main, "token_digests", TEST_DIGESTS))
        manager = self.enterContext(patch.object(main, "manager", main.WebSocketManager()))
        self.enterContext(patch.dict(os.environ, {"MOMENTUM_LEGACY_TASK_OWNER": ""}))
        client = self.enterContext(TestClient(main.app))
        headers = {"Authorization": f"Bearer {ALICE_TOKEN}"}
        task = {
            "task_id": "two-writers", "entity_id": "stable", "title": "Original",
            "steps": [
                {"id": "parent", "name": "Design", "minutes": 15},
                {"id": "child", "name": "Review", "minutes": 5, "parentId": "parent"},
            ],
        }
        created = client.post("/tasks", headers=headers, json=task)
        self.assertEqual(created.status_code, 200)
        original = created.json()["task"]
        self.assertTrue(database.tasks.index_information()["user_id_1_task_id_1"]["unique"])
        with self.assertRaises(DuplicateKeyError):
            database.tasks.insert_one({**task, "user_id": "alice"})

        alice_event = {"event": "authenticate", "token": ALICE_TOKEN}
        authenticated = {"event": "authenticated", "data": {}}
        pong = {"event": "pong", "data": {}}
        params = {"expected_record_id": original["_id"], "expected_updated_at": original["updated_at"]}
        start = Barrier(2, timeout=10)

        def commit(title):
            start.wait()
            return client.put("/tasks/two-writers/revision", headers=headers, params=params, json={"title": title})

        with (
            client.websocket_connect("/ws") as first,
            client.websocket_connect("/ws") as second,
            client.websocket_connect("/ws") as outsider,
        ):
            for socket in (first, second):
                socket.send_json(alice_event)
                self.assertEqual(socket.receive_json(), authenticated)
                for _ in range(2):
                    socket.send_json({"event": "subscribe"})
                socket.send_json({"event": "ping"})
                self.assertEqual(socket.receive_json(), pong)
            outsider.send_json({"event": "authenticate", "token": BOB_TOKEN})
            self.assertEqual(outsider.receive_json(), authenticated)

            with ThreadPoolExecutor(max_workers=2) as writers:
                responses = list(writers.map(commit, ("First edit", "Second edit")))
            accepted, rejected = sorted(responses, key=lambda response: response.status_code)
            self.assertEqual((accepted.status_code, rejected.status_code), (200, 409))
            self.assertEqual(rejected.json(), {"detail": "The task has changed since it was read."})
            saved = accepted.json()["task"]
            self.assertEqual(saved, {
                **original, "title": "First edit" if accepted is responses[0] else "Second edit",
                "updated_at": saved["updated_at"],
            })
            self.assertGreater(datetime.fromisoformat(saved["updated_at"]), datetime.fromisoformat(original["updated_at"]))
            notification = {"event": "task_updated", "user_id": "alice", "data": saved}
            for socket in (first, second):
                socket.send_json({"event": "ping"})
                self.assertEqual(socket.receive_json(), notification)
                self.assertEqual(socket.receive_json(), pong)
            outsider.send_json({"event": "ping"})
            self.assertEqual(outsider.receive_json(), pong)

        with client.websocket_connect("/ws") as reconnected:
            reconnected.send_json(alice_event)
            self.assertEqual(reconnected.receive_json(), authenticated)
            reconnected.send_json({"event": "ping"})
            self.assertEqual(reconnected.receive_json(), pong)
            snapshot = client.get("/tasks", headers=headers, params={"snapshot": True})
            self.assertEqual(snapshot.status_code, 200)
            self.assertEqual(snapshot.json(), {"user_id": "alice", "complete": True, "tasks": [saved]})
        self.assertEqual(list(database.tasks.find({})), [{**saved, "_id": ObjectId(original["_id"])}])
        self.assertEqual(manager.active_connections, {})


@unittest.skipUnless(
    os.getenv("MOMENTUM_TEST_MONGO") == "1" and os.getenv("MOMENTUM_TEST_MONGO_REPLICA_PORT"),
    "requires a disposable MongoDB replica set",
)
class MongoOwnerMigrationTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        port = int(os.environ["MOMENTUM_TEST_MONGO_REPLICA_PORT"])
        self.mongo = AsyncIOMotorClient("127.0.0.1", port, serverSelectionTimeoutMS=3000)
        self.addCleanup(self.mongo.close)
        self.database = self.mongo[f"momentum_owner_migration_{uuid4().hex}"]
        self.addAsyncCleanup(self.mongo.drop_database, self.database.name)
        self.tasks = self.database.tasks

    async def test_conflicting_identity_keeps_all_legacy_rows_unchanged(self):
        before = [
            {"_id": "01", "task_id": "01-free", "title": "First legacy task"},
            {"_id": "02", "task_id": "02-taken", "user_id": None, "title": "Legacy conflict"},
            {"_id": "03", "task_id": "02-taken", "user_id": "alice", "title": "Owned conflict"},
        ]
        await self.tasks.insert_many([dict(row) for row in before])
        with (
            patch.object(main, "token_digests", TEST_DIGESTS),
            patch.dict(os.environ, {"MOMENTUM_LEGACY_TASK_OWNER": "alice"}),
        ):
            with self.assertRaisesRegex(RuntimeError, "Reconcile the records"):
                await main.configure_database_indexes(self.tasks)
            self.assertEqual(await self.tasks.find({}).sort("_id").to_list(None), before)

    async def test_invalid_legacy_identity_aborts_migration_without_changing_records_or_binding(self):
        before = [
            {"_id": "01", "task_id": "valid", "details": {"steps": ["parent", "child"]}},
            {"_id": "02", "user_id": None, "details": {"notes": "Missing historical ID"}},
        ]
        await self.tasks.insert_many([row.copy() for row in before])
        await self.tasks.create_index([("user_id", 1), ("task_id", 1)], unique=True)
        with self.assertRaisesRegex(RuntimeError, "legacy task has an invalid task ID"):
            await main.migrate_legacy_task_owner(self.tasks, "alice")
        self.assertEqual(await self.tasks.find({}).sort("_id").to_list(None), before)
        self.assertEqual(await self.database.task_owner_migrations.find({}).to_list(None), [])

    async def test_large_migration_checks_later_batches_and_can_retry_after_reconciliation(self):
        legacy = [
            {"_id": f"{index:04d}", "task_id": f"task-{index:04d}",
             "details": {"step": index, "parent": index // 2}}
            for index in range(258)
        ]
        unrelated = {"_id": "unrelated", "task_id": "old-owner", "user_id": [None, "bob"]}
        competing = {"_id": "competing", "task_id": legacy[-1]["task_id"], "user_id": "alice"}
        before = [*legacy, competing, unrelated]
        await self.tasks.insert_many([row.copy() for row in before])
        await self.tasks.create_index([("user_id", 1), ("task_id", 1)], unique=True)
        with self.assertRaisesRegex(RuntimeError, "conflicts with an existing task ID"):
            await main.migrate_legacy_task_owner(self.tasks, "alice")
        self.assertEqual(await self.tasks.find({}).sort("_id").to_list(None), before)
        self.assertEqual(await self.database.task_owner_migrations.find({}).to_list(None), [])

        await self.tasks.update_one({"_id": "competing"}, {"$set": {"user_id": "bob"}})
        self.assertEqual(await main.migrate_legacy_task_owner(self.tasks, "alice"), len(legacy))
        self.assertEqual(await self.tasks.find({}).sort("_id").to_list(None), [
            *[{**row, "user_id": "alice"} for row in legacy], {**competing, "user_id": "bob"}, unrelated,
        ])
        self.assertEqual(await self.database.task_owner_migrations.find({}).to_list(None), [
            {"_id": "legacy-task-owner", "owner": "alice"},
        ])
        self.assertEqual(await main.migrate_legacy_task_owner(self.tasks, "alice"), 0)

    async def test_interruption_rolls_back_and_retry_preserves_existing_owners(self):
        before = [
            {"_id": "01", "task_id": "shared", "title": "Legacy", "details": {"minutes": [1, 2]}},
            {"_id": "02", "task_id": "shared", "user_id": "bob", "title": "Bob's original"},
            {"_id": "03", "task_id": "other", "user_id": None, "title": "Second legacy task"},
        ]
        await self.tasks.insert_many([dict(row) for row in before])
        update_many = self.tasks.update_many

        async def interrupt_after_write(*args, **kwargs):
            await update_many(*args, **kwargs)
            raise RuntimeError("simulated interruption before commit")

        with (
            patch.object(main, "token_digests", TEST_DIGESTS),
            patch.dict(os.environ, {"MOMENTUM_LEGACY_TASK_OWNER": "alice"}),
        ):
            with patch.object(self.tasks, "update_many", side_effect=interrupt_after_write):
                with self.assertRaisesRegex(RuntimeError, "simulated interruption"):
                    await main.configure_database_indexes(self.tasks)
            self.assertEqual(await self.tasks.find({}).sort("_id").to_list(None), before)
            self.assertEqual(await self.database.task_owner_migrations.count_documents({}), 0)

            expected = [{**before[0], "user_id": "alice"}, before[1], {**before[2], "user_id": "alice"}]
            for _ in range(2):
                await main.configure_database_indexes(self.tasks)
                self.assertEqual(await self.tasks.find({}).sort("_id").to_list(None), expected)

        port = int(os.environ["MOMENTUM_TEST_MONGO_REPLICA_PORT"])
        with closing(AsyncIOMotorClient("127.0.0.1", port, serverSelectionTimeoutMS=3000)) as restarted:
            self.assertEqual(await restarted[self.database.name].tasks.find({}).sort("_id").to_list(None),
                             expected)

    async def test_concurrent_migrations_bind_legacy_records_to_one_owner(self):
        await self.tasks.insert_many([{"task_id": "first"}, {"task_id": "second"}])
        await self.tasks.create_index([("user_id", 1), ("task_id", 1)], unique=True)
        owners = ("alice", "bob")
        results = await asyncio.gather(
            *(main.migrate_legacy_task_owner(self.tasks, owner) for owner in owners),
            return_exceptions=True,
        )
        assigned = [owner for owner, result in zip(owners, results) if result == 2]
        self.assertEqual(len(assigned), 1, results)
        rejected = [result for result in results if isinstance(result, RuntimeError)]
        self.assertEqual(len(rejected), 1, results)
        self.assertIn("already bound to another owner", str(rejected[0]))
        self.assertEqual(await self.tasks.count_documents({"user_id": assigned[0]}), 2)
        self.assertEqual(await self.tasks.count_documents({}), 2)
        self.assertEqual(await main.migrate_legacy_task_owner(self.tasks, assigned[0]), 0)

    async def test_owner_collision_during_migration_rolls_back_updates(self):
        before = [{"_id": "01", "task_id": "first"}, {"_id": "02", "task_id": "second"}]
        await self.tasks.insert_many([dict(row) for row in before])
        competing = {"_id": "03", "task_id": "second", "user_id": "alice"}
        update_many = self.tasks.update_many

        async def add_competitor(*args, **kwargs):
            await self.tasks.insert_one(dict(competing))
            return await update_many(*args, **kwargs)

        with (
            patch.object(main, "token_digests", TEST_DIGESTS),
            patch.dict(os.environ, {"MOMENTUM_LEGACY_TASK_OWNER": "alice"}),
            patch.object(self.tasks, "update_many", side_effect=add_competitor),
        ):
            with self.assertRaisesRegex(RuntimeError, "Reconcile the records"):
                await main.configure_database_indexes(self.tasks)
        self.assertEqual(await self.tasks.find({}).sort("_id").to_list(None), [*before, competing])
        self.assertEqual(await self.database.task_owner_migrations.count_documents({}), 0)


if __name__ == "__main__":
    unittest.main()
