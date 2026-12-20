import asyncio
import json
import logging

from fastapi import WebSocket


MAX_PENDING_HANDSHAKES = 32
MAX_CONNECTIONS = 256
MAX_CONNECTIONS_PER_OWNER = 16
SOCKET_SEND_TIMEOUT_SECONDS = 2

logger = logging.getLogger(__name__)


class WebSocketManager:
    def __init__(self):
        self.active_connections: dict[str, list[WebSocket]] = {}
        self.pending_handshakes = 0

    def begin_handshake(self) -> bool:
        if self.pending_handshakes >= MAX_PENDING_HANDSHAKES:
            return False
        self.pending_handshakes += 1
        return True

    def finish_handshake(self):
        self.pending_handshakes -= 1

    def connect(self, user_id: str, websocket: WebSocket) -> bool:
        if websocket in self.active_connections.get(user_id, ()):
            return True
        if len(self.active_connections.get(user_id, ())) >= MAX_CONNECTIONS_PER_OWNER:
            return False
        if sum(map(len, self.active_connections.values())) >= MAX_CONNECTIONS:
            return False
        self.active_connections.setdefault(user_id, []).append(websocket)
        return True

    def disconnect(self, user_id: str, websocket: WebSocket):
        connections = self.active_connections.get(user_id, [])
        if websocket in connections:
            connections.remove(websocket)
        if not connections:
            self.active_connections.pop(user_id, None)

    async def broadcast(self, user_id: str, message: dict):
        connections = tuple(self.active_connections.get(user_id, ()))
        if not connections:
            return
        payload = json.dumps(message)
        await asyncio.gather(*(self._send(user_id, peer, payload) for peer in connections))

    async def _send(self, user_id: str, connection: WebSocket, payload: str):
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
