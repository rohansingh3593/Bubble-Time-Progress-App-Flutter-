import asyncio
import hashlib
import hmac
import json
import logging
import os
import re
from datetime import datetime
from typing import Annotated

from fastapi import Depends, FastAPI, Header, HTTPException, WebSocket, WebSocketDisconnect, status
from fastapi.middleware.cors import CORSMiddleware
from pymongo import ReturnDocument
from pymongo.errors import DuplicateKeyError

from database import tasks_collection
from models import BroadcastEvent, TaskPayload, TaskUpdatePayload, WebSocketEvent
from websocket_manager import WebSocketManager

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

allowed_origins = [
    origin.strip()
    for origin in os.getenv("CORS_ALLOWED_ORIGINS", "*").split(",")
    if origin.strip()
]

app.add_middleware(
    CORSMiddleware,
    allow_origins=allowed_origins,
    allow_methods=["*"],
    allow_headers=["*"],
)

TIME_PATTERN = re.compile(r"^([01]\d|2[0-3]):[0-5]\d$")


@app.on_event("startup")
async def configure_database_indexes():
    await tasks_collection.create_index(
        [("user_id", 1), ("task_id", 1)],
        unique=True,
    )
    owner = os.getenv("MOMENTUM_LEGACY_TASK_OWNER", "").strip()
    if owner:
        if owner not in token_digests:
            raise RuntimeError("MOMENTUM_LEGACY_TASK_OWNER must be a configured sync owner.")
        try:
            result = await tasks_collection.update_many(
                {"user_id": None}, {"$set": {"user_id": owner}}
            )
        except DuplicateKeyError as error:
            raise RuntimeError(
                "Legacy task ownership conflicts with an existing task ID for the configured owner. "
                "Reconcile the records before retrying."
            ) from error
        logger.info("Assigned %d legacy tasks to the configured owner.", result.modified_count)
    elif await tasks_collection.find_one({"user_id": None}, {"_id": 1}):
        logger.warning("Legacy tasks have no owner. Set MOMENTUM_LEGACY_TASK_OWNER to migrate them.")


def utc_now_iso() -> str:
    return datetime.utcnow().isoformat()


def authenticate_token(token: object) -> str | None:
    if not isinstance(token, str) or not 32 <= len(token) <= 512 or not token.isascii():
        return None
    digest = hashlib.sha256(token.encode("ascii")).hexdigest()
    for owner, expected in token_digests.items():
        if hmac.compare_digest(digest, expected):
            return owner
    return None


def resolve_user_id(authorization: Annotated[str | None, Header()] = None) -> str:
    scheme, _, token = (authorization or "").partition(" ")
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
        due_date = task_data["due_date"]
        try:
            if not isinstance(due_date, str):
                raise ValueError
            datetime.fromisoformat(due_date)
        except ValueError:
            raise HTTPException(status_code=422, detail="Invalid task due date.") from None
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
    if "start_time" in task_data or "end_time" in task_data:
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
    return {"user_id": user_id}


@app.get("/tasks")
async def get_tasks(user_id: SyncOwner):
    tasks = []
    async for task in tasks_collection.find({"user_id": user_id}):
        tasks.append(public_task(task))
    return tasks


@app.post("/tasks")
async def create_task(
    task: TaskPayload,
    user_id: SyncOwner,
):
    task_data = task.model_dump(exclude_none=True)
    task_data.pop("user_id", None)
    task_data.pop("_id", None)
    validate_schedule(task_data)
    task_data["user_id"] = user_id
    task_data["updated_at"] = utc_now_iso()

    task_id = task_data["task_id"]
    query = task_identity_filter(user_id, task_id, task_data.get("entity_id"))
    try:
        result = await tasks_collection.update_one(query, {"$set": task_data}, upsert=True)
    except DuplicateKeyError:
        # A simultaneous insert may have claimed this same entity. Apply the
        # update only if the identity still matches.
        result = await tasks_collection.update_one(query, {"$set": task_data})
        if result.matched_count == 0:
            raise task_identity_conflict() from None

    persisted = await tasks_collection.find_one(query)
    if persisted is None:
        raise HTTPException(status_code=409, detail="Task changed before it could be read.")

    event = "task_created" if result.upserted_id is not None else task_event_name(task_data, "task_updated")
    canonical = public_task(persisted)
    await broadcast_task_event(user_id, event, canonical)

    return {"message": "Task saved", "task": canonical}


@app.put("/tasks/{task_id}")
async def update_task(
    task_id: str,
    task: TaskUpdatePayload,
    user_id: SyncOwner,
):
    task_data = task.model_dump(exclude_unset=True)
    task_data.pop("user_id", None)
    task_data.pop("_id", None)
    validate_schedule(task_data)
    task_data["task_id"] = task_id
    task_data["user_id"] = user_id
    task_data["updated_at"] = utc_now_iso()

    query = task_identity_filter(user_id, task_id, task_data.get("entity_id"))
    persisted = await tasks_collection.find_one_and_update(
        query,
        {"$set": task_data},
        return_document=ReturnDocument.AFTER,
    )
    if persisted is None:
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


@app.websocket("/ws")
async def websocket_endpoint(websocket: WebSocket):
    await websocket.accept()
    try:
        credentials = await asyncio.wait_for(websocket.receive_json(), timeout=5)
    except (ValueError, TimeoutError):
        await websocket.close(code=1008)
        return
    except WebSocketDisconnect:
        return

    user_id = None
    if isinstance(credentials, dict) and credentials.get("event") == "authenticate":
        user_id = authenticate_token(credentials.get("token"))
    if not user_id:
        await websocket.close(code=1008)
        return

    manager.connect(user_id, websocket)

    try:
        await websocket.send_json({"event": "authenticated", "data": {}})
        while True:
            raw_data = await websocket.receive_text()
            message = WebSocketEvent.model_validate(json.loads(raw_data))
            if message.event == "ping":
                await websocket.send_text(json.dumps({"event": "pong", "data": {}}))

    except WebSocketDisconnect:
        pass
    except ValueError:
        await websocket.close(code=1008)
    finally:
        manager.disconnect(user_id, websocket)
