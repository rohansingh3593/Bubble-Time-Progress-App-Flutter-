"""Bounded, owner-scoped task snapshots for the single sync worker."""

import base64
import hashlib
import hmac
import json
import os
import secrets
import sys
import time
from collections import defaultdict
from contextlib import contextmanager
from dataclasses import dataclass

from bson import BSON, ObjectId
from fastapi import HTTPException
from fastapi.encoders import jsonable_encoder
from fastapi.responses import Response

SNAPSHOT_PATH = "/sync/v2/task-snapshot"
RECOVERY_PATH = "/sync/v2/task-recovery"
MAX_CURSOR_CHARS = 4096
SNAPSHOT_TTL_SECONDS = 300
MAX_RECOVERY_REFERENCE_CHARS = 256
MAX_RECOVERY_BYTES = 16 * 1024 * 1024


def _limit(name, default, minimum, maximum):
    value = int(os.getenv(name, str(default)))
    if not minimum <= value <= maximum:
        raise ValueError(f"{name} must be between {minimum} and {maximum}.")
    return value


MAX_PAGE_ROWS = _limit("MOMENTUM_SNAPSHOT_MAX_PAGE_ROWS", 500, 1, 500)
DEFAULT_PAGE_ROWS = _limit(
    "MOMENTUM_SNAPSHOT_PAGE_ROWS", min(200, MAX_PAGE_ROWS), 1, MAX_PAGE_ROWS,
)
MAX_PAGE_BYTES = _limit("MOMENTUM_SNAPSHOT_PAGE_BYTES", 512 * 1024, 8192, 512 * 1024)
MAX_LEGACY_BYTES = _limit("MOMENTUM_LEGACY_SNAPSHOT_BYTES", 8 * 1024 * 1024, 8192, 8 * 1024 * 1024)
MAX_SNAPSHOT_ROWS = 150_000


def public_task(task: dict) -> dict:
    return {**task, "_id": str(task["_id"])}


def _json(value):
    return json.dumps(
        value, ensure_ascii=False, separators=(",", ":"), allow_nan=False,
    ).encode("utf-8")


def _task_bytes(task):
    task = public_task(task)
    try:
        return _json(task)
    except TypeError:
        # Older MongoDB rows can contain values such as BSON dates.
        return _json(jsonable_encoder(task))


def _too_large():
    return HTTPException(413, "The task snapshot exceeds the supported size. Update the sync client or contact the administrator.")


def _recovery_reference(record_id):
    if isinstance(record_id, ObjectId):
        return f"oid-{record_id}"
    if isinstance(record_id, str):
        encoded = base64.urlsafe_b64encode(record_id.encode("utf-8")).decode("ascii")
        reference = f"str-{encoded}"
        if encoded and len(reference) <= MAX_RECOVERY_REFERENCE_CHARS:
            return reference
    return None


def recovery_record_id(reference):
    try:
        if reference.startswith("oid-") and ObjectId.is_valid(reference[4:]):
            return ObjectId(reference[4:])
        if reference.startswith("str-"):
            record_id = base64.b64decode(reference[4:], altchars=b"-_", validate=True).decode("utf-8")
            if _recovery_reference(record_id) == reference:
                return record_id
    except ValueError:
        pass
    raise HTTPException(400, "Invalid task recovery reference.")


def recovery_export(task):
    # Export the stored document losslessly, including legacy BSON types.
    data = BSON.encode(task)
    if len(data) > MAX_RECOVERY_BYTES:
        raise HTTPException(413, "This task needs an administrator-managed recovery export.")
    return Response(data, media_type="application/bson", headers={
        "Cache-Control": "no-store",
        "Content-Disposition": 'attachment; filename="task-backup.bson"',
    })


def _record_too_large(record_id):
    reference = _recovery_reference(record_id)
    return HTTPException(
        413,
        "A stored task exceeds the supported snapshot size. Save its original content before correcting it.",
        headers={"X-Momentum-Task-Recovery": reference} if reference is not None else None,
    )


def _changed():
    return HTTPException(409, "The task snapshot changed or expired. Restart the snapshot.")


def _body(metadata, rows, limit):
    payload = b"[" + b",".join(rows) + b"]"
    if metadata is not None:
        payload = _json(metadata)[:-1] + b',"tasks":' + payload + b"}"
    if len(payload) > limit:
        raise _too_large()
    return Response(payload, media_type="application/json", headers={"Cache-Control": "no-store"})


def _page_metadata(state):
    return {
        "user_id": state["o"], "snapshot_id": state["s"], "revision": state["r"],
        "page": state["p"], "offset": state["i"], "total": state["n"],
        "complete": False, "next_cursor": None,
    }


def _page_row_budget(metadata):
    # Leave room for an encoded continuation cursor in place of null.
    return MAX_PAGE_BYTES - MAX_CURSOR_CHARS - len(_body(metadata, [], MAX_PAGE_BYTES).body)


def _cursor_data(state):
    data = _json(state)
    signed_size = 32 + len(data)
    if ((signed_size + 2) // 3) * 4 > MAX_CURSOR_CHARS:
        raise _too_large()
    return data


@dataclass
class _OwnerRevision:
    revision: int = 0
    writers: int = 0


class TaskSnapshots:
    def __init__(self):
        # A process restart invalidates prior cursors. The signing key never
        # leaves the worker and cursors cannot outlive their original snapshot.
        self._key = secrets.token_bytes(32)
        self._owners = defaultdict(_OwnerRevision)

    @contextmanager
    def mutation(self, owner):
        state = self._owners[owner]
        state.writers += 1
        try:
            yield
        finally:
            state.writers -= 1
            state.revision += 1

    def _revision(self, owner):
        state = self._owners[owner]
        if state.writers:
            raise _changed()
        return state.revision

    def _encode_cursor(self, state):
        data = _cursor_data(state)
        signature = hmac.digest(self._key, data, hashlib.sha256)
        return base64.urlsafe_b64encode(signature + data).decode("ascii")

    def validate_record(self, task):
        # Account for the widest page counters, process revision, and cursor
        # timestamp when validating the prospective stored post-image.
        state = {
            "o": task["user_id"], "r": 2**63 - 1, "s": "0" * 32,
            "t": sys.float_info.max, "n": MAX_SNAPSHOT_ROWS,
            "p": MAX_SNAPSHOT_ROWS, "i": MAX_SNAPSHOT_ROWS,
            "k": task["task_id"], "l": MAX_PAGE_ROWS,
        }
        try:
            _cursor_data(state)
            serialized = _task_bytes(task)
            if len(serialized) > _page_row_budget(_page_metadata(state)):
                raise _too_large()
        except HTTPException:
            raise HTTPException(413, "The task would exceed the sync size limit. Reduce its content and try again.") from None
        except (TypeError, ValueError, RecursionError):
            raise HTTPException(422, "The task contains values the sync protocol cannot serialize.") from None

    def _decode_cursor(self, cursor, owner):
        try:
            raw = base64.b64decode(cursor, altchars=b"-_", validate=True)
            signature, data = raw[:32], raw[32:]
            if (base64.urlsafe_b64encode(raw).decode("ascii") != cursor
                    or not hmac.compare_digest(signature, hmac.digest(self._key, data, hashlib.sha256))):
                raise ValueError
            state = json.loads(data)
            if state["o"] != owner:
                raise ValueError
        except ValueError:
            raise HTTPException(400, "Invalid task snapshot cursor.") from None
        if state["t"] <= time.monotonic():
            raise _changed()
        return state

    async def legacy(self, collection, owner, snapshot):
        revision = self._revision(owner)
        metadata = {"user_id": owner, "complete": True} if snapshot else None
        remaining = MAX_LEGACY_BYTES - (len(_body(metadata, [], MAX_LEGACY_BYTES).body))
        rows = []
        cursor = collection.find({"user_id": owner})
        try:
            async for task in cursor:
                row = _task_bytes(task)
                remaining -= len(row) + bool(rows)
                if remaining < 0:
                    raise _too_large()
                rows.append(row)
        finally:
            if hasattr(cursor, "close"):
                await cursor.close()
        if self._revision(owner) != revision:
            raise _changed()
        return _body(metadata, rows, MAX_LEGACY_BYTES)

    async def page(self, collection, owner, size, cursor):
        revision = self._revision(owner)
        query = {"user_id": owner}
        started = time.monotonic()
        if cursor is None:
            total = await collection.count_documents(query, limit=MAX_SNAPSHOT_ROWS + 1)
            if total > MAX_SNAPSHOT_ROWS:
                raise _too_large()
            state = {
                "o": owner, "r": revision, "s": secrets.token_hex(16),
                "t": started + SNAPSHOT_TTL_SECONDS, "n": total,
                "p": 0, "i": 0, "k": None, "l": size or DEFAULT_PAGE_ROWS,
            }
        else:
            state = self._decode_cursor(cursor, owner)
            if state["r"] != revision:
                raise _changed()
            if size is not None and size != state["l"]:
                raise HTTPException(400, "Page size cannot change during a snapshot.")
            query["task_id"] = {"$gt": state["k"]}

        metadata = _page_metadata(state)
        remaining = _page_row_budget(metadata)
        rows = []
        last = state["k"]
        last_record_id = None
        query_cursor = collection.find(query).sort("task_id", 1).limit(state["l"]).batch_size(16)
        try:
            async for task in query_cursor:
                key = task.get("task_id")
                if not isinstance(key, str) or not key or (last is not None and key <= last):
                    raise HTTPException(409, "Task records have inconsistent identities.")
                row = _task_bytes(task)
                remaining -= len(row) + bool(rows)
                if remaining < 0:
                    if not rows:
                        raise _record_too_large(task["_id"])
                    break
                rows.append(row)
                last = key
                last_record_id = task["_id"]
        finally:
            await query_cursor.close()
        read = state["i"] + len(rows)
        if (self._revision(owner) != revision or time.monotonic() >= state["t"]
                or read > state["n"] or (not rows and read != state["n"])):
            raise _changed()
        complete = read == state["n"]
        metadata["complete"] = complete
        if not complete:
            try:
                metadata["next_cursor"] = self._encode_cursor({
                    **state, "i": read, "p": state["p"] + 1, "k": last,
                })
            except HTTPException:
                raise _record_too_large(last_record_id) from None
        return _body(metadata, rows, MAX_PAGE_BYTES)
