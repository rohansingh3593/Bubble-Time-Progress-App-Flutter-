import json

from fastapi import WebSocket


MAX_PENDING_HANDSHAKES = 32
MAX_CONNECTIONS = 256
MAX_CONNECTIONS_PER_OWNER = 16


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
        disconnected = []

        for connection in tuple(self.active_connections.get(user_id, ())):
            try:
                await connection.send_text(json.dumps(message))
            except Exception:
                disconnected.append(connection)

        for connection in disconnected:
            self.disconnect(user_id, connection)
