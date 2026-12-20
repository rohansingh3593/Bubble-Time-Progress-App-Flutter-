import asyncio
import hashlib
import hmac
import json
import logging
import os
import re
from datetime import datetime, timedelta, timezone
from typing import Annotated

from bson import ObjectId
from fastapi import Depends, FastAPI, Header, HTTPException, Query, WebSocket, WebSocketDisconnect, status
from pymongo import ReadPreference, ReturnDocument
from pymongo.errors import DuplicateKeyError, PyMongoError
from pymongo.read_concern import ReadConcern
from pymongo.write_concern import WriteConcern

from database import tasks_collection
from models import BroadcastEvent, TaskPayload, TaskUpdatePayload, WebSocketEvent
from request_errors import install_request_errors, log_failure
from security import (
    MAX_SOCKET_MESSAGE_BYTES,
    install_transport_policy,
    load_token_expirations,
)
from websocket_manager import SOCKET_SEND_TIMEOUT_SECONDS, WebSocketManager

app = FastAPI(title="Momentum Task Sync Backend")
manager = WebSocketManager()
logger = logging.getLogger(__name__)


def load_token_digests(raw: str) -> dict[str, str]:
    tokens = json.loads(raw)
    if not isinstance(tokens, dict) or any(
        not owner.strip() or owner != owner.strip() or
        not isinstance(digest, str) or not re.fullmatch(r"[0-9a-f]{64}", digest)
        for owner, digest in tokens.items()
    ):
        raise ValueError("MOMENTUM_SYNC_TOKEN_DIGESTS must map owner IDs to lowercase SHA-256 digests.")
    if len(set(tokens.values())) != len(tokens):
        raise ValueError("Each sync owner must have a different token digest.")
    return tokens


token_digests = load_token_digests(os.getenv("MOMENTUM_SYNC_TOKEN_DIGESTS", "{}"))
token_expirations = load_token_expirations(
    os.getenv("MOMENTUM_SYNC_TOKEN_EXPIRATIONS", "{}"), token_digests,
)

install_request_errors(app)
install_transport_policy(app, os.environ)

TIME_PATTERN = re.compile(r"^([01]\d|2[0-3]):[0-5]\d$")
DATE_PATTERN = re.compile(
    r"^\d{4}-\d{2}-\d{2}(?:[T ](?:[01]\d|2[0-3]):[0-5]\d"
    r"(?::[0-5]\d(?:\.\d{1,6})?)?(?:Z|[+-](?:[01]\d|2[0-3]):?[0-5]\d)?)?$"
)
SCHEDULE_FIELDS = {"due_date", "start_time", "end_time", "estimated_minutes"}
LEGACY_TASK_QUERY = {
    "user_id": None,
    # A MongoDB equality query for null also matches arrays containing null.
    "$expr": {"$in": [{"$type": "$user_id"}, ["missing", "null"]]},
}
LEGACY_OWNER_MIGRATION = "legacy-task-owner"


@app.on_event("startup")
async def configure_database_indexes():
    owner = os.getenv("MOMENTUM_LEGACY_TASK_OWNER", "").strip()
    if owner and owner not in token_digests:
        raise RuntimeError("MOMENTUM_LEGACY_TASK_OWNER must be a configured sync owner.")
    try:
        await tasks_collection.create_index(
            [("user_id", 1), ("task_id", 1)],
            unique=True,
        )
    except DuplicateKeyError as error:
        log_failure(error, operation="startup.database.index", category="database_conflict")
        raise RuntimeError(
            "Duplicate task identities prevent creation of the owner/task unique index. "
            "Reconcile the records before retrying."
        ) from None
    except PyMongoError as error:
        log_failure(error, operation="startup.database.index", category="database_setup_failed")
        raise RuntimeError("Could not prepare task storage. Check MongoDB and restart the backend.") from None

    try:
        if owner:
            migrated = await migrate_legacy_task_owner(owner)
            logger.info("Assigned %d legacy tasks to the configured owner.", migrated)
        elif await tasks_collection.find_one({"user_id": None}, {"_id": 1}):
            logger.warning("Legacy tasks have no owner. Set MOMENTUM_LEGACY_TASK_OWNER to migrate them.")
    except PyMongoError as error:
        log_failure(error, operation="startup.database.migrate", category="database_setup_failed")
        raise RuntimeError("Could not verify or migrate task storage. Check MongoDB and restart the backend.") from None


def verify_legacy_migration_owner(binding: dict | None, owner: str) -> None:
    if binding is not None and binding.get("owner") != owner:
        raise RuntimeError(
            "Legacy task migration is already bound to another owner. "
            "Review MOMENTUM_LEGACY_TASK_OWNER before retrying."
        )


def legacy_task_owner_conflict() -> RuntimeError:
    return RuntimeError(
        "Legacy task ownership conflicts with an existing task ID for the configured owner. "
        "Reconcile the records before retrying."
    )


async def migrate_legacy_task_owner(owner: str) -> int:
    database = tasks_collection.database
    majority_tasks = tasks_collection.with_options(
        read_concern=ReadConcern("majority"), read_preference=ReadPreference.PRIMARY,
    )
    migrations = database["task_owner_migrations"].with_options(
        read_concern=ReadConcern("majority"), read_preference=ReadPreference.PRIMARY,
    )
    pending = await majority_tasks.find_one(LEGACY_TASK_QUERY, {"_id": 1})
    verify_legacy_migration_owner(await migrations.find_one(LEGACY_OWNER_MIGRATION), owner)
    if pending is None:
        return 0

    topology = await database.client.admin.command("hello")
    if not topology.get("setName") and topology.get("msg") != "isdbgrid":
        raise RuntimeError(
            "Legacy task migration requires a MongoDB replica set or sharded cluster for transactions. "
            "Move the database to a transaction-capable deployment before retrying."
        )

    async def migrate(session) -> int:
        binding = await migrations.find_one(LEGACY_OWNER_MIGRATION, session=session)
        verify_legacy_migration_owner(binding, owner)

        # The owner/task unique index already rules out duplicate legacy task IDs.
        # Preflight the destination keys in the same snapshot as the ownership write.
        task_ids = []
        async for task in tasks_collection.find(LEGACY_TASK_QUERY, {"task_id": 1}, session=session):
            task_id = task.get("task_id")
            if not isinstance(task_id, str) or not task_id:
                raise RuntimeError("A legacy task has an invalid task ID. Reconcile the records before retrying.")
            task_ids.append(task_id)
        for start in range(0, len(task_ids), 256):
            if await tasks_collection.find_one(
                {"user_id": owner, "task_id": {"$in": task_ids[start:start + 256]}},
                {"_id": 1},
                session=session,
            ):
                raise legacy_task_owner_conflict()
        if not task_ids:
            return 0

        if binding is None:
            await migrations.insert_one({"_id": LEGACY_OWNER_MIGRATION, "owner": owner}, session=session)
        result = await tasks_collection.update_many(
            LEGACY_TASK_QUERY, {"$set": {"user_id": owner}}, session=session,
        )
        if result.modified_count != len(task_ids):
            raise RuntimeError("The legacy task set changed during migration. Retry startup.")
        return result.modified_count

    async with await database.client.start_session() as session:
        try:
            return await session.with_transaction(
                migrate,
                read_concern=ReadConcern("snapshot"),
                write_concern=WriteConcern("majority"),
                read_preference=ReadPreference.PRIMARY,
            )
        except DuplicateKeyError as error:
            verify_legacy_migration_owner(await migrations.find_one(LEGACY_OWNER_MIGRATION), owner)
            log_failure(error, operation="startup.database.migrate", category="database_conflict")
            raise legacy_task_owner_conflict() from None


def utc_now_iso(previous: object = None) -> str:
    now = datetime.now(timezone.utc).replace(tzinfo=None)
    if isinstance(previous, str):
        try:
            prior = datetime.fromisoformat(previous)
        except ValueError:
            return now.isoformat()
        if prior.tzinfo is not None:
            prior = prior.astimezone(timezone.utc).replace(tzinfo=None)
        # The timestamp is also the revision token, so every write must advance it.
        if now <= prior:
            now = prior + timedelta(microseconds=1)
    return now.isoformat()


def authenticate_token(token: object) -> str | None:
    if not isinstance(token, str) or not re.fullmatch(r"[!-~]{32,512}", token):
        return None
    digest = hashlib.sha256(token.encode("ascii")).hexdigest()
    for owner, expected in token_digests.items():
        if hmac.compare_digest(digest, expected):
            expiry = token_expirations.get(owner)
            return owner if expiry is None or datetime.now(timezone.utc) < expiry else None
    return None


def resolve_user_id(authorization: Annotated[list[str] | None, Header()] = None) -> str:
    if authorization and len(authorization) == 1:
        scheme, _, token = authorization[0].partition(" ")
        owner = authenticate_token(token) if scheme.lower() == "bearer" else None
        if owner:
            return owner
    raise HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail="A valid sync token is required.",
        headers={"WWW-Authenticate": "Bearer"},
    )


SyncOwner = Annotated[str, Depends(resolve_user_id)]


def public_task(task: dict) -> dict:
    task = dict(task)
    task["_id"] = str(task["_id"])
    return task


def validate_schedule(task_data: dict) -> None:
    for field_name in ("start_time", "end_time"):
        value = task_data.get(field_name)
        if value is not None and not TIME_PATTERN.fullmatch(str(value)):
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
                detail=f"{field_name} must use HH:MM 24-hour format.",
            )
    if "due_date" in task_data:
        if parse_task_date(task_data["due_date"]) is None:
            raise HTTPException(status_code=422, detail="Invalid task due date.")
    if "estimated_minutes" in task_data:
        duration = task_data["estimated_minutes"]
        if type(duration) is not int or duration < 0:
            raise HTTPException(status_code=422, detail="Invalid task duration.")
    if "title" in task_data and not (task_data["title"] or "").strip():
        raise HTTPException(status_code=422, detail="A task title is required.")
    if "entity_id" in task_data:
        identifier = task_data["entity_id"]
        if not isinstance(identifier, str) or not identifier.strip():
            raise HTTPException(status_code=422, detail="Invalid task entity ID.")
    if "steps" in task_data:
        steps = task_data["steps"]
        if not isinstance(steps, list) or any(
            not isinstance(step, dict)
            or any(not isinstance(step.get(key), str) or not step[key].strip()
                   for key in ("id", "name"))
            or type(step.get("minutes", 15)) is not int
            or step.get("minutes", 15) < 1
            for step in steps
        ):
            raise HTTPException(status_code=422, detail="Invalid task steps.")


def parse_task_date(value: object) -> datetime | None:
    if not isinstance(value, str) or not DATE_PATTERN.fullmatch(value):
        return None
    try:
        return datetime.fromisoformat(value)
    except ValueError:
        return None


def minutes_between(start: str, end: str) -> int:
    start_hour, start_minute = map(int, start.split(":"))
    end_hour, end_minute = map(int, end.split(":"))
    return (60 * (end_hour - start_hour) + end_minute - start_minute) % 1440


def schedule_end(due: datetime, duration: int) -> str | None:
    if duration == 0:
        return None
    end = (due.hour * 60 + due.minute + duration) % 1440
    return f"{end // 60:02}:{end % 60:02}"


def normalize_schedule(changes: dict, current: dict | None) -> dict:
    """Use due_date as the canonical timestamp and preserve its wall-clock offset."""
    current = current or {}
    raw = changes.get("due_date", current.get("due_date"))
    due = parse_task_date(raw)
    if due is None:
        # Older API records can have times without a verified calendar day.
        return changes

    old_due = parse_task_date(current.get("due_date"))
    start = changes.get("start_time")
    supplied_timestamp = "due_date" in changes and len(raw) > 10
    if supplied_timestamp and start is not None and start != due.strftime("%H:%M"):
        raise HTTPException(status_code=422, detail="Start time conflicts with task due date.")
    if not supplied_timestamp:
        if start is None and len(raw) == 10:
            previous = current.get("start_time")
            if isinstance(previous, str) and TIME_PATTERN.fullmatch(previous):
                start = previous
            elif old_due is not None:
                start = old_due.strftime("%H:%M")
        if start is not None:
            hour, minute = map(int, start.split(":"))
            due = due.replace(hour=hour, minute=minute, second=0, microsecond=0)
        if len(raw) == 10 and old_due is not None:
            due = due.replace(tzinfo=old_due.tzinfo)

    normalized = {**changes, "due_date": due.isoformat(), "start_time": due.strftime("%H:%M")}
    if "end_time" in changes:
        end = changes["end_time"]
        if "estimated_minutes" in changes:
            if end != schedule_end(due, changes["estimated_minutes"]):
                raise HTTPException(status_code=422, detail="End time conflicts with task duration.")
        elif end is not None:
            normalized["estimated_minutes"] = minutes_between(normalized["start_time"], end)
        elif "estimated_minutes" in current:
            normalized["estimated_minutes"] = 0
    else:
        old_start = old_due.strftime("%H:%M") if old_due else current.get("start_time")
        start_changed = old_start != normalized["start_time"]
        if start_changed or "estimated_minutes" in changes:
            duration = changes.get("estimated_minutes", current.get("estimated_minutes"))
            if duration is None:
                old_end = current.get("end_time")
                if (isinstance(old_start, str) and TIME_PATTERN.fullmatch(old_start)
                        and isinstance(old_end, str) and TIME_PATTERN.fullmatch(old_end)):
                    duration = minutes_between(old_start, old_end)
            if type(duration) is int and duration >= 0:
                normalized["end_time"] = schedule_end(due, duration)
    return normalized


def task_identity_filter(user_id: str, task_id: str, entity_id: str | None) -> dict:
    query = {"user_id": user_id, "task_id": task_id}
    if entity_id is not None:
        query["$or"] = [{"entity_id": entity_id}, {"entity_id": None}]
    return query


def task_identity_conflict() -> HTTPException:
    return HTTPException(status_code=409, detail="Task ID belongs to another entity.")


def task_event_name(task_data: dict, default: str) -> str:
    if task_data.get("done") is True or str(task_data.get("status", "")).lower() == "completed":
        return "task_completed"
    if not SCHEDULE_FIELDS.isdisjoint(task_data):
        return "schedule_changed"
    return default


async def broadcast_task_event(user_id: str, event: str, task_data: dict) -> None:
    message = BroadcastEvent(event=event, user_id=user_id, data=task_data).model_dump()
    await manager.broadcast(user_id, message)


@app.get("/")
async def health_check():
    return {"status": "Backend running"}


@app.get("/sync/session")
async def sync_session(user_id: SyncOwner):
    result = {"user_id": user_id}
    expiry = token_expirations.get(user_id)
    if expiry is not None:
        result["expires_at"] = expiry.isoformat()
    return result


@app.get("/tasks")
async def get_tasks(user_id: SyncOwner, snapshot: bool = False):
    tasks = []
    async for task in tasks_collection.find({"user_id": user_id}):
        tasks.append(public_task(task))
    if snapshot:
        return {"user_id": user_id, "complete": True, "tasks": tasks}
    return tasks


@app.post("/tasks")
async def create_task(
    task: TaskPayload,
    user_id: SyncOwner,
):
    task_data = task.model_dump(exclude_unset=True, exclude_none=True)
    task_data.pop("user_id", None)
    task_data.pop("_id", None)
    validate_schedule(task_data)
    task_data["user_id"] = user_id

    task_id = task_data["task_id"]
    query = task_identity_filter(user_id, task_id, task_data.get("entity_id"))
    schedule_changed = not SCHEDULE_FIELDS.isdisjoint(task_data)
    for _ in range(3):
        current = await tasks_collection.find_one(query)
        previous = current.get("updated_at") if current is not None else None
        changes = normalize_schedule(task_data, current) if schedule_changed else task_data
        revision = utc_now_iso(previous)
        try:
            result = await tasks_collection.update_one(
                {**query, "updated_at": previous},
                {"$set": {**changes, "updated_at": revision}},
                upsert=current is None,
            )
        except DuplicateKeyError:
            if await tasks_collection.find_one(query) is None:
                raise task_identity_conflict() from None
            continue
        if result.matched_count or result.upserted_id is not None:
            break
    else:
        raise HTTPException(status_code=409, detail="The task changed during the update. Retry.")

    persisted = await tasks_collection.find_one(query)
    if persisted is None:
        raise HTTPException(status_code=409, detail="Task changed before it could be read.")

    event = "task_created" if result.upserted_id is not None else task_event_name(task_data, "task_updated")
    canonical = public_task(persisted)
    await broadcast_task_event(user_id, event, canonical)

    # A subsequent read can observe another client's edit or replacement.
    created = (
        result.upserted_id is not None
        and persisted["_id"] == result.upserted_id
        and persisted.get("updated_at") == revision
    )
    return {"message": "Task saved", "task": canonical, "created": created}


@app.put("/tasks/{task_id}")
async def update_task(
    task_id: str,
    task: TaskUpdatePayload,
    user_id: SyncOwner,
    expected_updated_at: str | None = None,
):
    return await apply_task_update(task_id, task, user_id, expected_updated_at)


@app.put("/tasks/{task_id}/revision")
async def update_task_revision(
    task_id: str,
    task: TaskUpdatePayload,
    user_id: SyncOwner,
    expected_updated_at: Annotated[str, Query(min_length=1)],
    expected_record_id: Annotated[str, Query(min_length=1)],
):
    return await apply_task_update(
        task_id, task, user_id, expected_updated_at, expected_record_id
    )


async def apply_task_update(
    task_id: str,
    task: TaskUpdatePayload,
    user_id: str,
    expected_updated_at: str | None,
    expected_record_id: str | None = None,
):
    task_data = task.model_dump(exclude_unset=True)
    task_data.pop("user_id", None)
    task_data.pop("_id", None)
    validate_schedule(task_data)
    task_data["task_id"] = task_id
    task_data["user_id"] = user_id

    identity = task_identity_filter(user_id, task_id, task_data.get("entity_id"))
    query = identity
    if expected_updated_at is not None:
        # An empty expectation represents a legacy row without a timestamp.
        query = {**identity, "updated_at": expected_updated_at or None}
    if expected_record_id is not None:
        record_id = (
            ObjectId(expected_record_id)
            if ObjectId.is_valid(expected_record_id)
            else expected_record_id
        )
        query = {**query, "_id": record_id}
    schedule_changed = not SCHEDULE_FIELDS.isdisjoint(task_data)
    persisted = None
    for _ in range(3):
        current = await tasks_collection.find_one(query)
        if current is None:
            break
        previous = current.get("updated_at")
        changes = normalize_schedule(task_data, current) if schedule_changed else task_data
        persisted = await tasks_collection.find_one_and_update(
            {**query, "_id": current["_id"], "updated_at": previous},
            {"$set": {**changes, "updated_at": utc_now_iso(previous)}},
            return_document=ReturnDocument.AFTER,
        )
        if persisted is not None:
            break
    else:
        raise HTTPException(status_code=409, detail="The task changed during the update. Retry.")
    if persisted is None:
        if expected_updated_at is not None and await tasks_collection.find_one(identity, {"_id": 1}):
            raise HTTPException(status_code=409, detail="The task has changed since it was read.")
        if "entity_id" in task_data and await tasks_collection.find_one(
            {"user_id": user_id, "task_id": task_id}, {"_id": 1}
        ):
            raise task_identity_conflict()
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Task not found.")

    event = task_event_name(task_data, "task_updated")
    canonical = public_task(persisted)
    await broadcast_task_event(user_id, event, canonical)
    return {"message": "Task updated", "task": canonical}


@app.delete("/tasks/{task_id}")
async def delete_task(
    task_id: str,
    user_id: SyncOwner,
    entity_id: str | None = None,
):
    result = await tasks_collection.delete_one(task_identity_filter(user_id, task_id, entity_id))
    if result.deleted_count == 0:
        if entity_id is not None and await tasks_collection.find_one(
            {"user_id": user_id, "task_id": task_id}, {"_id": 1}
        ):
            raise task_identity_conflict()
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Task not found.")

    data = {"task_id": task_id, "user_id": user_id, "updated_at": utc_now_iso()}
    await broadcast_task_event(user_id, "task_deleted", data)
    return {"message": "Task deleted", "task_id": task_id}


@app.delete("/tasks/{task_id}/revision")
async def delete_task_revision(
    task_id: str,
    user_id: SyncOwner,
    expected_updated_at: Annotated[str, Query(min_length=1)],
    expected_record_id: Annotated[str, Query(min_length=1)],
    entity_id: str | None = None,
):
    record_id = ObjectId(expected_record_id) if ObjectId.is_valid(expected_record_id) else expected_record_id
    identity = task_identity_filter(user_id, task_id, entity_id)
    deleted = await tasks_collection.find_one_and_delete({
        **identity, "_id": record_id, "updated_at": expected_updated_at,
    })
    if deleted is None:
        if await tasks_collection.find_one({"user_id": user_id, "task_id": task_id}, {"_id": 1}):
            raise HTTPException(status_code=409, detail="The task changed since the deletion was queued.")
    else:
        data = {
            "task_id": task_id,
            "user_id": user_id,
            "entity_id": deleted.get("entity_id"),
            "_id": str(deleted["_id"]),
            "deleted_updated_at": deleted["updated_at"],
            "updated_at": utc_now_iso(deleted["updated_at"]),
        }
        await broadcast_task_event(user_id, "task_deleted", data)
    return {"message": "Task deleted", "task_id": task_id}


async def receive_socket_message(websocket: WebSocket, timeout: float | None):
    message = await asyncio.wait_for(websocket.receive(), timeout=timeout)
    if message["type"] == "websocket.disconnect":
        raise WebSocketDisconnect(message.get("code", 1000))
    text = message.get("text")
    if (text is None or len(text) > MAX_SOCKET_MESSAGE_BYTES
            or len(text.encode("utf-8")) > MAX_SOCKET_MESSAGE_BYTES):
        raise ValueError("Expected a small text frame.")
    return json.loads(text)


async def close_sync_socket(websocket: WebSocket, code: int):
    try:
        await asyncio.wait_for(websocket.close(code=code), SOCKET_SEND_TIMEOUT_SECONDS)
    except (TimeoutError, WebSocketDisconnect, OSError, RuntimeError) as error:
        logger.debug("sync.socket.close_failed type=%s", type(error).__name__)


@app.websocket("/ws")
async def websocket_endpoint(websocket: WebSocket):
    if not manager.begin_handshake():
        await close_sync_socket(websocket, 1013)
        return
    try:
        await asyncio.wait_for(websocket.accept(), SOCKET_SEND_TIMEOUT_SECONDS)
        try:
            credentials = await receive_socket_message(websocket, timeout=5)
        except (ValueError, TimeoutError, RecursionError):
            await close_sync_socket(websocket, 1008)
            return
    except WebSocketDisconnect:
        return
    except TimeoutError:
        await close_sync_socket(websocket, 1013)
        return
    finally:
        manager.finish_handshake()

    user_id = None
    if isinstance(credentials, dict) and credentials.get("event") == "authenticate":
        user_id = authenticate_token(credentials.get("token"))
    if not user_id:
        await close_sync_socket(websocket, 1008)
        return

    if not manager.connect(user_id, websocket):
        await close_sync_socket(websocket, 1013)
        return

    expiry = token_expirations.get(user_id)
    try:
        await asyncio.wait_for(
            websocket.send_json({"event": "authenticated", "data": {}}),
            SOCKET_SEND_TIMEOUT_SECONDS,
        )
        while True:
            remaining = (expiry - datetime.now(timezone.utc)).total_seconds() if expiry else None
            if remaining is not None and remaining <= 0:
                await close_sync_socket(websocket, 1008)
                return
            message = WebSocketEvent.model_validate(await receive_socket_message(websocket, remaining))
            if message.event == "ping":
                await asyncio.wait_for(
                    websocket.send_text(json.dumps({"event": "pong", "data": {}})),
                    SOCKET_SEND_TIMEOUT_SECONDS,
                )

    except WebSocketDisconnect:
        pass
    except TimeoutError:
        expired = expiry is not None and expiry <= datetime.now(timezone.utc)
        await close_sync_socket(websocket, 1008 if expired else 1011)
    except (ValueError, RecursionError):
        await close_sync_socket(websocket, 1008)
    finally:
        manager.disconnect(user_id, websocket)
