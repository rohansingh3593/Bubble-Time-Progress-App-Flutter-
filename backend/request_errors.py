import json
import logging
from datetime import datetime, timezone
from pathlib import PurePath
from traceback import walk_tb
from uuid import uuid4

from fastapi.exceptions import RequestValidationError
from pymongo.errors import AutoReconnect, DuplicateKeyError, PyMongoError, ServerSelectionTimeoutError
from starlette.datastructures import MutableHeaders
from starlette.responses import JSONResponse


logger = logging.getLogger(__name__)


async def invalid_request(_request, error):
    malformed = any(item.get("type") == "json_invalid" for item in error.errors())
    return JSONResponse(
        {"detail": "Malformed JSON." if malformed else "Request contains invalid fields."},
        status_code=422,
    )


def describe_failure(error):
    if isinstance(error, DuplicateKeyError):
        return 409, "database_conflict", "The request conflicts with existing data."
    if isinstance(error, ServerSelectionTimeoutError):
        return 503, "database_unavailable", "Task storage is temporarily unavailable."
    if isinstance(error, TimeoutError) or (isinstance(error, PyMongoError) and error.timeout):
        return 504, "database_timeout", "Task storage did not respond in time."
    if isinstance(error, AutoReconnect) or (
        isinstance(error, PyMongoError)
        and any(error.has_error_label(label) for label in (
            "TransientTransactionError", "UnknownTransactionCommitResult",
        ))
    ):
        return 503, "database_unavailable", "Task storage is temporarily unavailable."
    return 500, "unexpected", "The server could not complete the request."


def log_failure(error, *, operation, category, status=None, request_id=None):
    level = logging.ERROR if status is None or status == 500 else logging.WARNING
    frames = [
        f"{PurePath(frame.f_code.co_filename).name}:{line}:{frame.f_code.co_name}"
        for frame, line in walk_tb(error.__traceback__)
    ]
    logger.log(level, json.dumps({
        "timestamp": datetime.now(timezone.utc).isoformat(),
        "request_id": request_id,
        "operation": operation,
        "category": category,
        "severity": logging.getLevelName(level).lower(),
        "status": status if status is not None else "startup_failed",
        "exception": type(error).__name__,
        "frames": frames[-8:],
    }))


class RequestErrorsMiddleware:
    def __init__(self, app):
        self.app = app

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http":
            return await self.app(scope, receive, send)

        request_id = str(uuid4())
        response_started = False

        async def send_with_id(message):
            nonlocal response_started
            if message["type"] == "http.response.start":
                response_started = True
                MutableHeaders(scope=message)["X-Request-ID"] = request_id
            await send(message)

        try:
            await self.app(scope, receive, send_with_id)
        except Exception as error:
            status, category, detail = describe_failure(error)
            log_failure(
                error, operation=getattr(scope.get("endpoint"), "__name__", "http_request"),
                category=category, status=status, request_id=request_id,
            )
            if response_started:
                # ASGI cannot replace headers that have already been sent.
                raise RuntimeError("HTTP response failed after it started.") from None
            await JSONResponse({"detail": detail}, status_code=status)(scope, receive, send_with_id)


def install_request_errors(app):
    app.add_exception_handler(RequestValidationError, invalid_request)
    app.add_middleware(RequestErrorsMiddleware)
