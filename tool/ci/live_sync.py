"""Run the Flutter sync journey against real FastAPI and disposable MongoDB."""

import argparse
import asyncio
from contextlib import contextmanager
from hashlib import sha256
import json
import os
from pathlib import Path
import secrets
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
from uuid import uuid4

from pymongo import MongoClient
from pymongo.errors import PyMongoError
from uvicorn import Config, Server


ROOT = Path(__file__).resolve().parents[2]
LOOPBACK = "127.0.0.1"
OWNER = "phase10-owner"
TASK = "phase10-live-task"


def mongo_executable():
    executable = shutil.which("mongod")
    if executable:
        return executable
    if sys.platform == "win32":
        root = Path(os.environ.get("ProgramFiles", r"C:\Program Files"))
        candidates = sorted(root.glob("MongoDB/Server/*/bin/mongod.exe"))
        if candidates:
            return candidates[-1]
    return None


def free_port():
    with socket.socket() as listener:
        listener.bind((LOOPBACK, 0))
        return listener.getsockname()[1]


@contextmanager
def mongo(options, workspace, results):
    database_dir = workspace / "mongo"
    process = None
    port = options.mongo_port
    with (results / "mongod.log").open("w", encoding="utf-8") as log:
        if port is None:
            database_dir.mkdir()
            port = free_port()
            process = subprocess.Popen(
                [
                    options.mongod,
                    "--bind_ip", LOOPBACK,
                    "--port", str(port),
                    "--dbpath", str(database_dir),
                ],
                stdout=log,
                stderr=subprocess.STDOUT,
            )
        try:
            uri = f"mongodb://{LOOPBACK}:{port}/?directConnection=true"
            with MongoClient(uri, serverSelectionTimeoutMS=500, timeoutMS=3000) as client:
                deadline = time.monotonic() + 30
                while True:
                    if process is not None and process.poll() is not None:
                        raise RuntimeError("Disposable mongod stopped during startup.")
                    try:
                        topology = client.admin.command("hello")
                        break
                    except PyMongoError:
                        if time.monotonic() >= deadline:
                            raise RuntimeError("Disposable MongoDB did not become ready.") from None
                        time.sleep(0.1)
                if topology.get("setName") or topology.get("msg") == "isdbgrid":
                    raise RuntimeError("The fixture requires standalone MongoDB.")
                if process is not None:
                    config = client.admin.command("getCmdLineOpts")["parsed"]
                    if Path(config["storage"]["dbPath"]).resolve() != database_dir.resolve():
                        raise RuntimeError("MongoDB is not using the isolated fixture directory.")
                database = client[f"momentum_live_ci_{uuid4().hex}"]
                try:
                    yield uri, database
                finally:
                    client.drop_database(database.name)
        finally:
            if process is not None and process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=5)


def flutter_command(sdk):
    arguments = ["test", "--no-pub", "--machine", "tool/ci/live_sync_test.dart"]
    if sdk is not None:
        cache = sdk / "bin" / "cache"
        dart = cache / "dart-sdk" / "bin" / ("dart.exe" if sys.platform == "win32" else "dart")
        snapshot = cache / "flutter_tools.snapshot"
        if not dart.is_file() or not snapshot.is_file():
            raise ValueError("The Flutter SDK must contain a cached Dart SDK and flutter_tools.snapshot.")
        return [str(dart), str(snapshot), *arguments]
    if sys.platform == "win32":
        return [
            "powershell.exe", "-NoProfile", "-NonInteractive", "-Command",
            "flutter test --no-pub --machine tool/ci/live_sync_test.dart; exit $LASTEXITCODE",
        ]
    return ["flutter", *arguments]


async def run_flutter(port, token, results, command, sdk, timeout=180):
    with (
        (results / "flutter.jsonl").open("w", encoding="utf-8") as stdout,
        (results / "flutter.stderr.log").open("w", encoding="utf-8") as stderr,
    ):
        test = await asyncio.create_subprocess_exec(
            *command,
            cwd=ROOT,
            env={
                **os.environ,
                "MOMENTUM_E2E_PORT": str(port),
                "MOMENTUM_E2E_TOKEN": token,
                "NO_PROXY": LOOPBACK,
                **({"FLUTTER_ROOT": str(sdk)} if sdk is not None else {}),
            },
            stdout=stdout,
            stderr=stderr,
            **({} if sys.platform == "win32" else {"start_new_session": True}),
        )
        try:
            status = await asyncio.wait_for(test.wait(), timeout=timeout)
        except TimeoutError:
            await stop_flutter(test)
            raise RuntimeError("Flutter sync fixture timed out.") from None
        except asyncio.CancelledError:
            await stop_flutter(test)
            raise
        if status:
            raise RuntimeError(f"Flutter sync fixture failed. See {results / 'flutter.jsonl'}.")


async def stop_flutter(test):
    if test.returncode is not None:
        return
    if sys.platform == "win32":
        # The PowerShell wrapper owns both Flutter's batch process and its SDK children.
        killer = await asyncio.create_subprocess_exec(
            "taskkill.exe", "/PID", str(test.pid), "/T", "/F",
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        if await asyncio.wait_for(killer.wait(), timeout=10) and test.returncode is None:
            test.kill()
    else:
        try:
            os.killpg(test.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    await asyncio.wait_for(test.wait(), timeout=10)


async def run_backend(uri, database, results, command, sdk, flutter_timeout=180):
    token = secrets.token_urlsafe(40)
    os.environ.update({
        "MONGO_URL": uri,
        "MONGO_DATABASE": database.name,
        "MOMENTUM_ENVIRONMENT": "testing",
        "MOMENTUM_SYNC_TOKEN_DIGESTS": json.dumps({OWNER: sha256(token.encode()).hexdigest()}),
        "MOMENTUM_SYNC_TOKEN_EXPIRATIONS": "{}",
        "MOMENTUM_LEGACY_TASK_OWNER": "",
        "CORS_ALLOWED_ORIGINS": "",
        "PYTHON_DOTENV_DISABLED": "1",
    })
    sys.path.insert(0, str(ROOT / "backend"))
    with socket.socket() as listener:
        listener.bind((LOOPBACK, 0))
        port = listener.getsockname()[1]
        server = Server(Config(
            "main:app", host=LOOPBACK, proxy_headers=False, access_log=False,
            ws="websockets", ws_max_size=4096, ws_per_message_deflate=False,
            timeout_graceful_shutdown=5,
        ))
        running = asyncio.create_task(server.serve(sockets=[listener]))
        try:
            async with asyncio.timeout(15):
                while not server.started:
                    if running.done():
                        await running
                        raise RuntimeError("FastAPI stopped during fixture startup.")
                    await asyncio.sleep(0.05)
            await run_flutter(port, token, results, command, sdk, timeout=flutter_timeout)
        finally:
            server.should_exit = True
            await asyncio.wait_for(running, timeout=10)


def verify_persisted(database):
    row, = database.tasks.find({})
    observed = {key: row.get(key) for key in (
        "task_id", "entity_id", "user_id", "title", "description", "estimated_minutes",
    )}
    expected = {
        "task_id": TASK,
        "entity_id": TASK,
        "user_id": OWNER,
        "title": "Online edit",
        "description": "My notes",
        "estimated_minutes": 25,
    }
    steps = [(step["id"], step.get("parent_id"), step["name"]) for step in row["steps"]]
    if observed != expected or steps != [("parent", None, "Prepare"), ("child", "parent", "Review")]:
        raise RuntimeError("Persisted MongoDB rows differ from the reviewed task.")
    return {**observed, "steps": steps, "stored_record_id": str(row["_id"])}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--mongod", default=mongo_executable())
    parser.add_argument("--mongo-port", type=int, help="Port of an existing disposable standalone on loopback")
    parser.add_argument(
        "--flutter-sdk", type=Path,
        help="Use an explicit Flutter SDK's cached tools directly instead of its launcher.",
    )
    parser.add_argument("--results-dir", type=Path, default=ROOT / "coverage/phase10/live-sync")
    options = parser.parse_args()
    if options.mongo_port is None and options.mongod is None:
        parser.error("provide --mongod or --mongo-port")
    if options.mongo_port is not None and not 1 <= options.mongo_port <= 65535:
        parser.error("--mongo-port must be between 1 and 65535")
    sdk = options.flutter_sdk.resolve() if options.flutter_sdk is not None else None
    try:
        command = flutter_command(sdk)
    except ValueError as error:
        parser.error(str(error))
    results = options.results_dir.resolve()
    results.mkdir(parents=True, exist_ok=True)
    report = results / "result.json"
    report.write_text('{"status":"running"}\n', encoding="utf-8")
    started = time.monotonic()
    try:
        with tempfile.TemporaryDirectory(prefix="momentum-live-sync-") as path:
            with mongo(options, Path(path), results) as (uri, database):
                asyncio.run(run_backend(uri, database, results, command, sdk))
                row = verify_persisted(database)
    except Exception as error:
        report.write_text(json.dumps({
            "status": "failed",
            "elapsed_seconds": round(time.monotonic() - started, 3),
            "failure_type": type(error).__name__,
        }, indent=2) + "\n", encoding="utf-8")
        raise
    result = {
        "status": "passed",
        "elapsed_seconds": round(time.monotonic() - started, 3),
        "persisted_mongo_record": row,
    }
    report.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
    print(f"Live Flutter sync passed. Evidence: {results}")


if __name__ == "__main__":
    main()
