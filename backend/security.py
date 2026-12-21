import ipaddress
import re
from datetime import datetime, timedelta, timezone
from json import JSONDecodeError, loads
from pathlib import Path
from time import monotonic
from urllib.parse import urlsplit

from fastapi import HTTPException
from fastapi.middleware.cors import CORSMiddleware
from starlette.datastructures import Headers
from starlette.responses import JSONResponse


DEFAULT_ORIGINS = {
    "development": ("http://localhost:8080", "http://127.0.0.1:8080", "http://[::1]:8080"),
    "testing": ("http://app.test",),
}
MAX_REQUEST_BYTES = 16 * 1024 * 1024
MAX_SOCKET_MESSAGE_BYTES = 4096
REVOCATION_REFRESH_SECONDS = 1
MAX_REVOCATION_FILE_BYTES = 256 * 1024
MAX_LEGACY_TRANSITION = timedelta(days=30)


def browser_origin(value, *, production):
    if not value.isascii() or not re.fullmatch(r"https?://[a-zA-Z0-9.\[\]:-]+", value):
        raise ValueError
    parsed = urlsplit(value)
    host = parsed.hostname
    port = parsed.port
    if not host or port == 0 or (production and parsed.scheme != "https"):
        raise ValueError
    supplied_host = f"[{host}]" if ":" in host else host
    supplied_authority = supplied_host if port is None else f"{supplied_host}:{port}"
    if parsed.netloc.lower() != supplied_authority:
        raise ValueError
    try:
        address = ipaddress.ip_address(host)
    except ValueError:
        address = None
    if address is None and not all(
        re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", label) for label in host.split(".")
    ):
        raise ValueError
    if production and (
        (address is not None and (address.is_loopback or address.is_unspecified))
        or host == "localhost" or host.endswith(".localhost")
    ):
        raise ValueError
    if address is not None and address.version == 6:
        host = f"[{address.compressed}]"
    default_port = 443 if parsed.scheme == "https" else 80
    authority = f"{host}:{port}" if port is not None and port != default_port else host
    return f"{parsed.scheme}://{authority}"


def load_transport_policy(environ):
    environment = environ.get("MOMENTUM_ENVIRONMENT", "development")
    if environment not in ("development", "testing", "production"):
        raise ValueError("MOMENTUM_ENVIRONMENT must be development, testing, or production.")
    production = environment == "production"
    configured_origins = environ.get("CORS_ALLOWED_ORIGINS")
    if configured_origins is None and not production:
        return production, DEFAULT_ORIGINS[environment]
    if not production and configured_origins is not None and not configured_origins.strip():
        return production, ()
    try:
        return production, tuple(dict.fromkeys(
            browser_origin(origin.strip(), production=production)
            for origin in (configured_origins or "").split(",")
        ))
    except ValueError:
        raise ValueError(
            "CORS_ALLOWED_ORIGINS must list explicit origins, with HTTPS required in production."
        ) from None


def install_transport_policy(app, environ):
    require_tls, allowed_origins = load_transport_policy(environ)
    app.add_middleware(
        CORSMiddleware,
        allow_origins=allowed_origins,
        allow_methods=["GET", "POST", "PUT", "DELETE"],
        allow_headers=["Authorization", "Content-Type"],
        expose_headers=["X-Request-ID", "Retry-After", "X-Momentum-Task-Recovery"],
    )
    app.add_middleware(
        TransportPolicyMiddleware,
        allowed_origins=allowed_origins,
        require_tls=require_tls,
    )


def _parse_expiry(value):
    expiry = datetime.fromisoformat(value)
    if expiry.utcoffset() is None:
        raise ValueError
    return expiry.astimezone(timezone.utc)


def load_token_expirations(raw, owners):
    message = "MOMENTUM_SYNC_TOKEN_EXPIRATIONS must map configured owners to timezone-aware ISO timestamps."
    try:
        configured = loads(raw)
    except JSONDecodeError:
        raise ValueError(message) from None
    if not isinstance(configured, dict) or any(
        owner not in owners or not isinstance(value, str)
        for owner, value in configured.items()
    ):
        raise ValueError(message)
    try:
        return {owner: _parse_expiry(value) for owner, value in configured.items()}
    except (ValueError, OverflowError):
        raise ValueError(message) from None


def load_legacy_token_deadline(raw, *, now):
    if raw is None:
        return None
    message = "MOMENTUM_SYNC_LEGACY_UNTIL must be a timezone-aware ISO deadline at most 30 days ahead."
    try:
        deadline = _parse_expiry(raw)
        if deadline - now > MAX_LEGACY_TRANSITION:
            raise ValueError
    except (ValueError, OverflowError):
        raise ValueError(message) from None
    return deadline


class RevokedSyncTokens:
    """Read a bounded operator-managed revocation list from local storage."""

    def __init__(self, path):
        self.path = Path(path) if path else None
        self._next_read = 0.0
        self._digests = None
        if self.path is not None and not self.path.is_absolute():
            raise ValueError("MOMENTUM_SYNC_REVOCATIONS_FILE must be an absolute path.")

    def available(self):
        if self.path is None:
            return False
        now = monotonic()
        if now >= self._next_read:
            self._digests = self._read()
            self._next_read = now + REVOCATION_REFRESH_SECONDS
        return self._digests is not None

    def allows(self, digest):
        return self.path is None or (self.available() and digest not in self._digests)

    def _read(self):
        try:
            if not self.path.is_file():
                return None
            with self.path.open("rb") as source:
                raw = source.read(MAX_REVOCATION_FILE_BYTES + 1)
            if len(raw) > MAX_REVOCATION_FILE_BYTES:
                return None
            digests = loads(raw)
            if not isinstance(digests, list) or any(
                not isinstance(value, str) or not re.fullmatch(r"[0-9a-f]{64}", value)
                for value in digests
            ):
                return None
            return frozenset(digests)
        except (OSError, UnicodeError, ValueError, RecursionError):
            return None


class TransportPolicyMiddleware:
    """Enforce browser origins and transport before dispatching to sync routes."""

    def __init__(self, app, *, allowed_origins, require_tls):
        self.app = app
        self.allowed_origins = frozenset(allowed_origins)
        self.require_tls = require_tls

    async def __call__(self, scope, receive, send):
        protocol = scope["type"]
        if protocol not in ("http", "websocket"):
            return await self.app(scope, receive, send)

        headers = Headers(scope=scope)
        origins = headers.getlist("origin")
        origin_rejected = bool(origins) and (
            len(origins) != 1 or origins[0] not in self.allowed_origins
        )
        secure_scheme = "https" if protocol == "http" else "wss"
        if origin_rejected or (self.require_tls and scope["scheme"] != secure_scheme):
            if protocol == "websocket":
                await send({"type": "websocket.close", "code": 1008})
            else:
                response = JSONResponse({"detail": "Request origin or transport is not allowed."},
                                        status_code=403)
                await response(scope, receive, send)
            return

        if protocol == "websocket":
            return await self.app(scope, receive, send)

        declared = headers.getlist("content-length")
        if declared and (len(declared) != 1 or not re.fullmatch(r"[0-9]{1,20}", declared[0])):
            response = JSONResponse({"detail": "Invalid request length."}, status_code=400)
            return await response(scope, receive, send)
        if declared and int(declared[0]) > MAX_REQUEST_BYTES:
            response = JSONResponse({"detail": "Request body is too large."}, status_code=413)
            return await response(scope, receive, send)

        received_bytes = 0

        async def receive_limited():
            nonlocal received_bytes
            message = await receive()
            received_bytes += len(message.get("body", b""))
            if received_bytes > MAX_REQUEST_BYTES:
                raise HTTPException(status_code=413, detail="Request body is too large.")
            return message

        await self.app(scope, receive_limited, send)
