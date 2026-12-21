import asyncio
import json
import logging
from datetime import datetime, timezone

from fastapi import Request
from fastapi.responses import JSONResponse
from pymongo import ReadPreference
from pymongo.errors import PyMongoError


READINESS_TIMEOUT_SECONDS = 2
logger = logging.getLogger(__name__)


async def liveness():
    return JSONResponse({"status": "live"}, headers={"Cache-Control": "no-store"})


async def readiness(request: Request):
    collection = getattr(request.app.state, "tasks_collection", None)
    ready = False
    if collection is not None:
        try:
            # Exercise the runtime credential on the indexed tasks collection.
            # MongoDB's ping command alone does not verify read permissions.
            async with asyncio.timeout(READINESS_TIMEOUT_SECONDS):
                await collection.with_options(read_preference=ReadPreference.PRIMARY).find_one(
                    {"_id": None}, projection={"_id": 1},
                )
            ready = True
        except (PyMongoError, TimeoutError):
            pass
    if ready != getattr(request.app.state, "last_ready", None):
        request.app.state.last_ready = ready
        logger.log(logging.INFO if ready else logging.WARNING, json.dumps({
            "event": "storage.readiness",
            "timestamp": datetime.now(timezone.utc).isoformat(),
            "request_id": getattr(request.state, "request_id", None),
            "ready": ready,
        }))
    return JSONResponse(
        {"status": "ready" if ready else "not_ready"}, status_code=200 if ready else 503,
        headers={"Cache-Control": "no-store"},
    )


def install_health_routes(app):
    app.add_api_route("/health/live", liveness, methods=["GET"], include_in_schema=False)
    app.add_api_route("/health/ready", readiness, methods=["GET"], include_in_schema=False)
