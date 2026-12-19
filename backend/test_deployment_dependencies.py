import asyncio
import socket

import pytest
from uvicorn import Config, Server
from websockets.asyncio.client import connect
from websockets.exceptions import ConnectionClosedError


async def echo_websocket(scope, receive, send):
    assert scope["type"] == "websocket"
    assert (await receive())["type"] == "websocket.connect"
    await send({"type": "websocket.accept"})
    message = await receive()
    if message["type"] == "websocket.receive":
        await send({"type": "websocket.send", "text": message["text"]})
        await send({"type": "websocket.close", "code": 1000})


async def check_websocket_transport():
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
        listener.bind(("127.0.0.1", 0))
        port = listener.getsockname()[1]
        server = Server(Config(
            echo_websocket, ws="websockets", ws_max_size=4096, ws_max_queue=4,
            ws_per_message_deflate=False, lifespan="off", log_config=None,
        ))
        task = asyncio.create_task(server.serve(sockets=[listener]))
        try:
            async with asyncio.timeout(5):
                while not server.started:
                    if task.done():
                        await task
                        pytest.fail("Uvicorn stopped before opening the WebSocket listener")
                    await asyncio.sleep(0.01)

                uri = f"ws://127.0.0.1:{port}"
                async with connect(uri, proxy=None) as client:
                    await client.send("synthetic message")
                    assert await client.recv() == "synthetic message"
                async with connect(uri, proxy=None) as client:
                    await client.send("x" * 4097)
                    with pytest.raises(ConnectionClosedError) as closed:
                        await client.recv()
                    assert closed.value.rcvd is not None and closed.value.rcvd.code == 1009
        finally:
            server.should_exit = True
            await asyncio.wait_for(task, timeout=5)


def test_locked_websocket_transport_connects_and_enforces_message_limit():
    asyncio.run(check_websocket_transport())
