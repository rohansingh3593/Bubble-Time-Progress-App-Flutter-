import asyncio
import hashlib
import hmac
import json
import logging
import os
import re
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager
from datetime import datetime, timedelta, timezone
from typing import Annotated

from bson import ObjectId
from fastapi import (
    Depends,
    FastAPI,
    Header,
    HTTPException,
    Query,
    Request,
    WebSocket,
    WebSocketDisconnect,
    status,
)
from fastapi.responses import Response
from motor.motor_asyncio import AsyncIOMotorCollection
from pymongo import ReturnDocument
from pymongo.errors import DuplicateKeyError, PyMongoError

from database import open_tasks_collection
from health import install_health_routes
from models import BroadcastEvent, TaskPayload, TaskUpdatePayload, WebSocketEvent
from request_errors import install_request_errors, log_failure
from security import (
    MAX_SOCKET_MESSAGE_BYTES,
    REVOCATION_REFRESH_SECONDS,
    RevokedSyncTokens,
    install_transport_policy,
    load_legacy_token_deadline,
    load_token_expirations,
)
from task_owner_migration import migrate_legacy_task_owner
from task_schedule import SCHEDULE_FIELDS, normalize_schedule, validate_schedule
from task_snapshot import (
    MAX_CURSOR_CHARS,
    MAX_PAGE_ROWS,
    MAX_RECOVERY_REFERENCE_CHARS,
    RECOVERY_PATH,
    SNAPSHOT_PATH,
    TaskSnapshots,
    public_task,
    recovery_export,
    recovery_record_id,
)
from websocket_manager import SOCKET_SEND_TIMEOUT_SECONDS, WebSocketManager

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
legacy_token_deadline = load_legacy_token_deadline(
    os.getenv("MOMENTUM_SYNC_LEGACY_UNTIL"), now=datetime.now(timezone.utc),
)
revoked_tokens = RevokedSyncTokens(os.getenv("MOMENTUM_SYNC_REVOCATIONS_FILE"))


async def configure_database_indexes(tasks_collection: AsyncIOMotorCollection) -> None:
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
            migrated = await migrate_legacy_task_owner(tasks_collection, owner)
            logger.info("Assigned %d legacy tasks to the configured owner.", migrated)
        elif await tasks_collection.find_one({"user_id": None}, {"_id": 1}):
            logger.warning("Legacy tasks have no owner. Set MOMENTUM_LEGACY_TASK_OWNER to migrate them.")
    except PyMongoError as error:
        log_failure(error, operation="startup.database.migrate", category="database_setup_failed")
        raise RuntimeError("Could not verify or migrate task storage. Check MongoDB and restart the backend.") from None


@asynccontextmanager
async def lifespan(app: FastAPI) -> AsyncIterator[None]:
    if os.getenv("MOMENTUM_ENVIRONMENT") == "production":
        if os.getenv("WEB_CONCURRENCY", "1") != "1":
            raise RuntimeError("Production synchronization requires one application worker.")
        if not all(os.getenv(name, "").strip() for name in ("MONGO_URL", "MONGO_DATABASE")):
            raise RuntimeError("Production requires explicit MONGO_URL and MONGO_DATABASE settings.")
        if not token_digests:
            raise RuntimeError("Production requires at least one configured sync owner.")
        if legacy_token_deadline is None and token_digests.keys() - token_expirations.keys():
            raise RuntimeError(
                "Production requires an expiry for every configured sync owner "
                "or an approved MOMENTUM_SYNC_LEGACY_UNTIL deadline."
            )
        if not revoked_tokens.available():
            raise RuntimeError("Production requires a valid local MOMENTUM_SYNC_REVOCATIONS_FILE.")
    with open_tasks_collection() as collection:
        await configure_database_indexes(collection)
        app.state.tasks_collection = collection
        try:
            yield
        finally:
            del app.state.tasks_collection
            app.state.last_ready = None


app = FastAPI(title="Momentum Task Sync Backend", lifespan=lifespan)
log_observations = os.getenv("MOMENTUM_OBSERVABILITY_LOGS") == "true"
manager = WebSocketManager(log_connections=log_observations)
install_request_errors(app, log_requests=log_observations)
install_transport_policy(app, os.environ)
install_health_routes(app)


async def get_tasks_collection(request: Request) -> AsyncIOMotorCollection:
    return request.app.state.tasks_collection


TasksCollection = Annotated[AsyncIOMotorCollection, Depends(get_tasks_collection)]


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


def sync_token_digest(token: object) -> str | None:
    if not isinstance(token, str) or not re.fullmatch(r"[!-~]{32,512}", token):
        return None
    return hashlib.sha256(token.encode("ascii")).hexdigest()


def effective_token_expiry(owner: str) -> datetime | None:
    expiry = token_expirations.get(owner)
    if expiry is None and os.getenv("MOMENTUM_ENVIRONMENT") == "production":
        return legacy_token_deadline
    return expiry


def current_sync_credential(owner: str, digest: str) -> bool:
    expected = token_digests.get(owner)
    if expected is None or not hmac.compare_digest(digest, expected) or not revoked_tokens.allows(digest):
        return False
    expiry = effective_token_expiry(owner)
    if expiry is None:
        return os.getenv("MOMENTUM_ENVIRONMENT") != "production"
    return datetime.now(timezone.utc) < expiry


def authenticate_digest(digest: str | None) -> str | None:
    if digest is None:
        return None
    for owner, expected in token_digests.items():
        if hmac.compare_digest(digest, expected):
            return owner if current_sync_credential(owner, digest) else None
    return None


def invalid_sync_credential() -> HTTPException:
    return HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail="A valid sync token is required.",
        headers={"WWW-Authenticate": "Bearer"},
    )


async def resolve_user_id(request: Request, authorization: Annotated[list[str] | None, Header()] = None) -> str:
    if authorization and len(authorization) == 1:
        scheme, _, token = authorization[0].partition(" ")
        digest = sync_token_digest(token) if scheme.lower() == "bearer" else None
        owner = authenticate_digest(digest)
        if owner:
            request.state.sync_digest = digest
            return owner
    raise invalid_sync_credential()


def require_current_sync_credential(request: Request, owner: str) -> None:
    if not current_sync_credential(owner, request.state.sync_digest):
        raise invalid_sync_credential()


async def read_authorized_task(
    request: Request,
    owner: str,
    collection: AsyncIOMotorCollection,
    query: dict,
    projection: dict | None = None,
) -> dict | None:
    require_current_sync_credential(request, owner)
    try:
        task = await collection.find_one(query, projection)
    except PyMongoError:
        require_current_sync_credential(request, owner)
        raise
    require_current_sync_credential(request, owner)
    return task


SyncOwner = Annotated[str, Depends(resolve_user_id)]


task_snapshots = TaskSnapshots()


async def track_task_mutation(user_id: SyncOwner) -> AsyncIterator[None]:
    with task_snapshots.mutation(user_id):
        yield


def task_identity_filter(user_id: str, task_id: str, entity_id: str | None) -> dict:
    query = {"user_id": user_id, "task_id": task_id}
    if entity_id is not None:
        query["$or"] = [{"entity_id": entity_id}, {"entity_id": None}]
    return query


def task_identity_conflict() -> HTTPException:
    return HTTPException(status_code=409, detail="Task ID belongs to another entity.")


def task_write_fields(task: TaskUpdatePayload, user_id: str, *, exclude_none: bool = False) -> dict:
    fields = task.model_dump(exclude_unset=True, exclude_none=exclude_none)
    fields.pop("user_id", None)
    fields.pop("_id", None)
    if any("." in key or key.startswith("$") or "\0" in key for key in fields):
        raise HTTPException(status_code=422, detail="Task field names must be plain names.")
    validate_schedule(fields)
    fields["user_id"] = user_id
    return fields


def task_event_name(task_data: dict, default: str) -> str:
    if task_data.get("done") is True or str(task_data.get("status", "")).lower() == "completed":
        return "task_completed"
    if not SCHEDULE_FIELDS.isdisjoint(task_data):
        return "schedule_changed"
    return default


async def broadcast_task_event(user_id: str, event: str, task_data: dict) -> None:
    message = BroadcastEvent(event=event, user_id=user_id, data=task_data).model_dump(mode="json")
    await manager.broadcast(user_id, message)


@app.get("/")
async def health_check():
    return {"status": "Backend running"}


@app.get("/sync/session")
async def sync_session(user_id: SyncOwner, task_snapshot: bool = False):
    result = {"user_id": user_id}
    if task_snapshot:
        result["task_snapshot_version"] = 2
    expiry = effective_token_expiry(user_id)
    if expiry is not None:
        result["expires_at"] = expiry.isoformat()
    return result


@app.get("/tasks")
async def get_tasks(
    request: Request, user_id: SyncOwner, tasks_collection: TasksCollection, snapshot: bool = False,
) -> Response:
    response = await task_snapshots.legacy(tasks_collection, user_id, snapshot)
    require_current_sync_credential(request, user_id)
    return response


@app.get(SNAPSHOT_PATH)
async def get_task_snapshot_page(
    request: Request, user_id: SyncOwner, tasks_collection: TasksCollection,
    page_size: Annotated[int | None, Query(ge=1, le=MAX_PAGE_ROWS)] = None,
    cursor: Annotated[str | None, Query(min_length=1, max_length=MAX_CURSOR_CHARS)] = None,
) -> Response:
    try:
        return await task_snapshots.page(tasks_collection, user_id, page_size, cursor)
    finally:
        # A rejected page may also carry an owner-scoped recovery reference.
        require_current_sync_credential(request, user_id)


@app.get(RECOVERY_PATH)
async def export_task_for_recovery(
    request: Request, user_id: SyncOwner, tasks_collection: TasksCollection,
    record: Annotated[str, Query(min_length=1, max_length=MAX_RECOVERY_REFERENCE_CHARS)],
) -> Response:
    task = await tasks_collection.find_one({"user_id": user_id, "_id": recovery_record_id(record)})
    require_current_sync_credential(request, user_id)
    if task is None or task.get("user_id") != user_id:
        raise HTTPException(404, "Task not found.")
    try:
        return recovery_export(task)
    finally:
        require_current_sync_credential(request, user_id)


@app.post("/tasks", dependencies=[Depends(track_task_mutation)])
async def create_task(
    task: TaskPayload,
    request: Request,
    user_id: SyncOwner,
    tasks_collection: TasksCollection,
):
    task_data = task_write_fields(task, user_id, exclude_none=True)
    task_id = task_data["task_id"]
    query = task_identity_filter(user_id, task_id, task_data.get("entity_id"))
    schedule_changed = not SCHEDULE_FIELDS.isdisjoint(task_data)
    for _ in range(3):
        current = await read_authorized_task(request, user_id, tasks_collection, query)
        previous = current.get("updated_at") if current is not None else None
        changes = normalize_schedule(task_data, current) if schedule_changed else task_data
        revision = utc_now_iso(previous)
        changes = {**changes, "updated_at": revision}
        # An exact _id predicate pins the checked record, including on upsert.
        before = current if current is not None else {"_id": ObjectId()}
        committed = {**before, **changes}
        task_snapshots.validate_record(committed)
        require_current_sync_credential(request, user_id)
        try:
            result = await tasks_collection.update_one(
                {**query, "_id": before["_id"], "updated_at": previous},
                {"$set": changes},
                upsert=current is None,
            )
        except DuplicateKeyError:
            if await read_authorized_task(request, user_id, tasks_collection, query) is None:
                raise task_identity_conflict() from None
            continue
        if result.matched_count or result.upserted_id is not None:
            break
    else:
        require_current_sync_credential(request, user_id)
        raise HTTPException(status_code=409, detail="The task changed during the update. Retry.")

    # The committed image is known from the exact CAS filter and literal $set fields.
    # Keep the legacy canonical read for an authorized caller.
    event = "task_created" if result.upserted_id is not None else task_event_name(task_data, "task_updated")
    try:
        persisted = await read_authorized_task(request, user_id, tasks_collection, query)
    except (HTTPException, PyMongoError):
        await broadcast_task_event(user_id, event, public_task(committed))
        require_current_sync_credential(request, user_id)
        raise
    if persisted is None:
        raise HTTPException(status_code=409, detail="Task changed before it could be read.")

    canonical = public_task(persisted)
    await broadcast_task_event(user_id, event, canonical)
    require_current_sync_credential(request, user_id)

    # A subsequent read can observe another client's edit or replacement.
    created = (
        result.upserted_id is not None
        and persisted["_id"] == result.upserted_id
        and persisted.get("updated_at") == revision
    )
    return {"message": "Task saved", "task": canonical, "created": created}


@app.put("/tasks/{task_id}", dependencies=[Depends(track_task_mutation)])
async def update_task(
    task_id: str,
    task: TaskUpdatePayload,
    request: Request,
    user_id: SyncOwner,
    tasks_collection: TasksCollection,
    expected_updated_at: str | None = None,
):
    return await apply_task_update(request, tasks_collection, task_id, task, user_id, expected_updated_at)


@app.put("/tasks/{task_id}/revision", dependencies=[Depends(track_task_mutation)])
async def update_task_revision(
    task_id: str,
    task: TaskUpdatePayload,
    request: Request,
    user_id: SyncOwner,
    tasks_collection: TasksCollection,
    # An explicitly empty expectation matches historical records without a
    # revision. The record ID remains a mandatory compare-and-set condition.
    expected_updated_at: Annotated[str, Query()],
    expected_record_id: Annotated[str, Query(min_length=1)],
):
    return await apply_task_update(
        request, tasks_collection, task_id, task, user_id, expected_updated_at, expected_record_id
    )


async def apply_task_update(
    request: Request,
    tasks_collection: AsyncIOMotorCollection,
    task_id: str,
    task: TaskUpdatePayload,
    user_id: str,
    expected_updated_at: str | None,
    expected_record_id: str | None = None,
):
    task_data = task_write_fields(task, user_id)
    task_data["task_id"] = task_id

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
        current = await read_authorized_task(request, user_id, tasks_collection, query)
        if current is None:
            break
        previous = current.get("updated_at")
        changes = normalize_schedule(task_data, current) if schedule_changed else task_data
        changes = {**changes, "updated_at": utc_now_iso(previous)}
        task_snapshots.validate_record({**current, **changes})
        require_current_sync_credential(request, user_id)
        persisted = await tasks_collection.find_one_and_update(
            {**query, "_id": current["_id"], "updated_at": previous},
            {"$set": changes},
            return_document=ReturnDocument.AFTER,
        )
        if persisted is not None:
            break
    else:
        require_current_sync_credential(request, user_id)
        raise HTTPException(status_code=409, detail="The task changed during the update. Retry.")
    if persisted is None:
        if expected_updated_at is not None and await read_authorized_task(
            request, user_id, tasks_collection, identity, {"_id": 1},
        ):
            raise HTTPException(status_code=409, detail="The task has changed since it was read.")
        if "entity_id" in task_data and await read_authorized_task(
            request, user_id, tasks_collection, {"user_id": user_id, "task_id": task_id}, {"_id": 1},
        ):
            raise task_identity_conflict()
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Task not found.")

    event = task_event_name(task_data, "task_updated")
    canonical = public_task(persisted)
    await broadcast_task_event(user_id, event, canonical)
    require_current_sync_credential(request, user_id)
    return {"message": "Task updated", "task": canonical}


@app.delete("/tasks/{task_id}", dependencies=[Depends(track_task_mutation)])
async def delete_task(
    task_id: str,
    request: Request,
    user_id: SyncOwner,
    tasks_collection: TasksCollection,
    entity_id: str | None = None,
):
    require_current_sync_credential(request, user_id)
    result = await tasks_collection.delete_one(task_identity_filter(user_id, task_id, entity_id))
    if result.deleted_count == 0:
        require_current_sync_credential(request, user_id)
        if entity_id is not None and await read_authorized_task(
            request, user_id, tasks_collection, {"user_id": user_id, "task_id": task_id}, {"_id": 1},
        ):
            raise task_identity_conflict()
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Task not found.")

    data = {"task_id": task_id, "user_id": user_id, "updated_at": utc_now_iso()}
    await broadcast_task_event(user_id, "task_deleted", data)
    require_current_sync_credential(request, user_id)
    return {"message": "Task deleted", "task_id": task_id}


@app.delete("/tasks/{task_id}/revision", dependencies=[Depends(track_task_mutation)])
async def delete_task_revision(
    task_id: str,
    request: Request,
    user_id: SyncOwner,
    tasks_collection: TasksCollection,
    expected_updated_at: Annotated[str, Query(min_length=1)],
    expected_record_id: Annotated[str, Query(min_length=1)],
    entity_id: str | None = None,
):
    record_id = ObjectId(expected_record_id) if ObjectId.is_valid(expected_record_id) else expected_record_id
    identity = task_identity_filter(user_id, task_id, entity_id)
    require_current_sync_credential(request, user_id)
    deleted = await tasks_collection.find_one_and_delete({
        **identity, "_id": record_id, "updated_at": expected_updated_at,
    })
    if deleted is None:
        if await read_authorized_task(
            request, user_id, tasks_collection, {"user_id": user_id, "task_id": task_id}, {"_id": 1},
        ):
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
    require_current_sync_credential(request, user_id)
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

    digest = None
    if isinstance(credentials, dict) and credentials.get("event") == "authenticate":
        digest = sync_token_digest(credentials.get("token"))
    del credentials
    user_id = authenticate_digest(digest)
    if not user_id:
        await close_sync_socket(websocket, 1008)
        return

    def allowed():
        return current_sync_credential(user_id, digest)

    if not manager.connect(user_id, websocket, allowed=allowed):
        await close_sync_socket(websocket, 1013)
        return

    try:
        await asyncio.wait_for(
            websocket.send_json({"event": "authenticated", "data": {}}),
            SOCKET_SEND_TIMEOUT_SECONDS,
        )
        while True:
            if not allowed():
                manager.disconnect(user_id, websocket)
                await close_sync_socket(websocket, 1008)
                return
            expiry = effective_token_expiry(user_id)
            remaining = (expiry - datetime.now(timezone.utc)).total_seconds() if expiry else None
            if revoked_tokens.path is not None:
                remaining = (
                    REVOCATION_REFRESH_SECONDS if remaining is None
                    else min(remaining, REVOCATION_REFRESH_SECONDS)
                )
            try:
                payload = await receive_socket_message(websocket, remaining)
            except TimeoutError:
                continue
            if not allowed():
                manager.disconnect(user_id, websocket)
                await close_sync_socket(websocket, 1008)
                return
            message = WebSocketEvent.model_validate(payload)
            if message.event == "ping":
                await asyncio.wait_for(
                    websocket.send_text(json.dumps({"event": "pong", "data": {}})),
                    SOCKET_SEND_TIMEOUT_SECONDS,
                )

    except WebSocketDisconnect:
        pass
    except TimeoutError:
        await close_sync_socket(websocket, 1011)
    except (ValueError, RecursionError):
        await close_sync_socket(websocket, 1008)
    finally:
        manager.disconnect(user_id, websocket)
