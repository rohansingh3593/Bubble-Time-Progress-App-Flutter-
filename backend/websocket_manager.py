import asyncio
import json
import logging
from collections.abc import Callable
from datetime import datetime, timezone

from fastapi import WebSocket


MAX_PENDING_HANDSHAKES = 32
MAX_CONNECTIONS = 256
MAX_CONNECTIONS_PER_OWNER = 16
SOCKET_SEND_TIMEOUT_SECONDS = 2

logger = logging.getLogger(__name__)


class WebSocketManager:
    def __init__(self, *, log_connections=False):
        self.active_connections: dict[str, list[WebSocket]] = {}
        self._authorizations: dict[int, Callable[[], bool]] = {}
        self.pending_handshakes = 0
        self.log_connections = log_connections

    def log_connection_count(self, event):
        if self.log_connections:
            logger.info(json.dumps({
                "event": event,
                "timestamp": datetime.now(timezone.utc).isoformat(),
                "active_connections": sum(map(len, self.active_connections.values())),
            }))

    def begin_handshake(self) -> bool:
        if self.pending_handshakes >= MAX_PENDING_HANDSHAKES:
            return False
        self.pending_handshakes += 1
        return True

    def finish_handshake(self):
        self.pending_handshakes -= 1

    def connect(
        self, user_id: str, websocket: WebSocket, *, allowed: Callable[[], bool] | None = None,
    ) -> bool:
        if websocket in self.active_connections.get(user_id, ()):
            return True
        if len(self.active_connections.get(user_id, ())) >= MAX_CONNECTIONS_PER_OWNER:
            return False
        if sum(map(len, self.active_connections.values())) >= MAX_CONNECTIONS:
            return False
        self.active_connections.setdefault(user_id, []).append(websocket)
        if allowed is not None:
            self._authorizations[id(websocket)] = allowed
        self.log_connection_count("sync.socket.connected")
        return True

    def disconnect(self, user_id: str, websocket: WebSocket):
        connections = self.active_connections.get(user_id, [])
        if websocket not in connections:
            return
        connections.remove(websocket)
        self._authorizations.pop(id(websocket), None)
        if not connections:
            self.active_connections.pop(user_id, None)
        self.log_connection_count("sync.socket.disconnected")

    async def broadcast(self, user_id: str, message: dict):
        connections = tuple(self.active_connections.get(user_id, ()))
        if not connections:
            return
        payload = json.dumps(message)
        await asyncio.gather(*(self._send(user_id, peer, payload) for peer in connections))

    async def _send(self, user_id: str, connection: WebSocket, payload: str):
        allowed = self._authorizations.get(id(connection))
        if connection not in self.active_connections.get(user_id, ()) or (allowed is not None and not allowed()):
            return
        try:
            await asyncio.wait_for(connection.send_text(payload), SOCKET_SEND_TIMEOUT_SECONDS)
        except Exception as error:
            # Delivery is advisory and the REST mutation has already committed.
            self.disconnect(user_id, connection)
            logger.warning("sync.socket.broadcast_failed type=%s", type(error).__name__)
            try:
                await asyncio.wait_for(connection.close(code=1011), SOCKET_SEND_TIMEOUT_SECONDS)
            except Exception as close_error:
                logger.debug("sync.socket.close_failed type=%s", type(close_error).__name__)
