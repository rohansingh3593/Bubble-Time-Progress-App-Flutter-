"""Measure task snapshots or owner migration against fresh loopback MongoDB."""

import argparse
import asyncio
import hashlib
import importlib.util
import json
import math
import os
import platform
import shutil
import socket
import statistics
import subprocess
import sys
import tempfile
import time
import tracemalloc
from contextlib import closing, contextmanager
from pathlib import Path
from unittest.mock import patch

import fastapi
import pymongo
import starlette
from bson import ObjectId
from fastapi.testclient import TestClient
from motor.motor_asyncio import AsyncIOMotorClient
from pymongo.errors import ConnectionFailure

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "backend"))

with patch.dict(os.environ, {
    "PYTHON_DOTENV_DISABLED": "1",
    "MOMENTUM_ENVIRONMENT": "testing",
    "CORS_ALLOWED_ORIGINS": "http://app.test",
    "MOMENTUM_SYNC_TOKEN_DIGESTS": "{}",
    "MOMENTUM_SYNC_TOKEN_EXPIRATIONS": "{}",
}):
    import database
    import main

from sync_test_support import ALICE_TOKEN, TEST_DIGESTS


@contextmanager
def disposable_mongo(executable, *, replica_set=False, data_snapshot=None):
    executable = str(Path(executable).resolve(strict=True))
    with tempfile.TemporaryDirectory(prefix="momentum-perf-mongo-") as directory:
        db_path = Path(directory) / "data"
        if data_snapshot is None:
            db_path.mkdir()
        else:
            shutil.copytree(data_snapshot, db_path)
        with socket.socket() as probe:
            probe.bind(("127.0.0.1", 0))
            port = probe.getsockname()[1]
        url = f"mongodb://127.0.0.1:{port}/?directConnection=true&serverSelectionTimeoutMS=500"
        command = [executable, "--bind_ip", "127.0.0.1", "--port", str(port),
                   "--dbpath", str(db_path), "--logpath", str(Path(directory) / "mongo.log")]
        if replica_set:
            command += ["--replSet", "momentum-perf"]
        with subprocess.Popen(command, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) as process:
            try:
                with pymongo.MongoClient(url) as mongo:
                    deadline = time.monotonic() + 25
                    while True:
                        if process.poll() is not None:
                            raise RuntimeError(f"Disposable mongod exited with {process.returncode}")
                        try:
                            options = mongo.admin.command("getCmdLineOpts")["parsed"]
                        except ConnectionFailure:
                            if time.monotonic() >= deadline:
                                raise RuntimeError("Disposable mongod did not start") from None
                            continue
                        if Path(options["storage"]["dbPath"]).resolve() != db_path.resolve():
                            raise RuntimeError("The selected port is serving a different MongoDB instance")
                        break
                    if replica_set:
                        mongo.admin.command("replSetInitiate", {
                            "_id": "momentum-perf",
                            "members": [{"_id": 0, "host": f"127.0.0.1:{port}"}],
                        })
                        while not mongo.admin.command("hello")["isWritablePrimary"]:
                            if time.monotonic() >= deadline:
                                raise RuntimeError("Disposable mongod did not become the primary")
                            time.sleep(0.15)
                    yield url, port, mongo
            finally:
                process.terminate()
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()


def synthetic_task(index, owner):
    completed = index % 3 == 0
    return {
        "_id": ObjectId(f"{index * 2 + (owner == 'alice'):024x}"),
        "task_id": f"task-{index:05d}",
        "entity_id": f"{owner}-{index:05d}",
        "user_id": owner,
        "title": f"Synthetic task {index}",
        "description": "Review the synthetic checklist and notes. Café planning.",
        "category": "Work" if index % 2 == 0 else "Personal",
        "priority": "High" if index % 2 == 0 else "Medium",
        "done": completed,
        "status": "Completed" if completed else "Not Started",
        "repeat_task": index % 5 == 0,
        "repeat_frequency": "Daily" if index % 5 == 0 else None,
        "updated_at": "2026-01-01T00:00:00.000000",
        "steps": [{"id": f"step-{step}", "label": f"Step {step}", "done": completed}
                  for step in range(index % 4)],
    }


def describe(values):
    return {
        "samples_us": values,
        "median_us": statistics.median(values),
        "p95_us": sorted(values)[math.ceil(len(values) * 0.95) - 1],
    }


def execution_stats(mongo, name, query, **options):
    plan = mongo[name].command(
        "explain", {"find": "tasks", "filter": query, **options}, verbosity="executionStats",
    )
    stats = plan["executionStats"]
    counts = {key: stats[key] for key in (
        "nReturned", "totalKeysExamined", "totalDocsExamined", "executionTimeMillis",
    )}
    winning = plan["queryPlanner"]["winningPlan"]
    winning = winning.get("queryPlan", winning)
    stages = []
    while winning:
        stages.append({key: winning[key] for key in ("stage", "indexName") if key in winning})
        winning = winning.get("inputStage")
    return {**counts, "stages": stages}


def measure(client, collection, count, warmup, samples):
    expected = [synthetic_task(index, "alice") for index in range(count)]
    collection.insert_many(expected)
    collection.insert_many([synthetic_task(index, "bob") for index in range(count)])
    expected_by_id = {task["task_id"]: {**task, "_id": str(task["_id"])} for task in expected}
    wall, cpu = [], []
    for iteration in range(warmup + samples):
        started = time.perf_counter_ns()
        cpu_started = time.process_time_ns()
        response = client.get("/tasks", params={"snapshot": "true"},
                              headers={"Authorization": f"Bearer {ALICE_TOKEN}"})
        elapsed = (time.perf_counter_ns() - started) // 1000
        cpu_elapsed = (time.process_time_ns() - cpu_started) // 1000
        response.raise_for_status()
        payload = response.json()
        if (payload["user_id"] != "alice" or payload["complete"] is not True
                or len(payload["tasks"]) != count
                or {row["task_id"]: row for row in payload["tasks"]} != expected_by_id):
            raise RuntimeError("Snapshot changed owners, identities, or contents")
        if iteration >= warmup:
            wall.append(elapsed)
            cpu.append(cpu_elapsed)

    collection.delete_many({})
    return {"latency": describe(wall), "python_process_cpu": describe(cpu),
            "response_bytes": len(response.content), "matching_records_verified": count}


def measure_snapshots(url, mongo, args):
    reports = {}
    db_name = "momentum_synthetic_snapshot"
    collection = mongo[db_name].tasks
    with (
        patch.object(database, "MONGO_URL", url),
        patch.object(database, "MONGO_DATABASE", db_name),
        patch.object(main, "token_digests", TEST_DIGESTS),
        patch.object(main, "token_expirations", {}),
        patch.dict(os.environ, {"MOMENTUM_LEGACY_TASK_OWNER": ""}),
        TestClient(main.app) as client,
    ):
        for count in args.counts:
            reports[count] = measure(client, collection, count, args.warmup, args.samples)
        count = max(args.counts)
        collection.insert_many([synthetic_task(i, owner) for i in range(count)
                                for owner in ("alice", "bob")])
        plans = {
            "tasks_per_owner": count,
            "owner_snapshot": execution_stats(mongo, db_name, {"user_id": "alice"}),
            "owner_task": execution_stats(mongo, db_name, {"user_id": "alice", "task_id": "task-00000"}),
        }
    return {"execution_stats": plans, "snapshot_by_tasks_per_owner": reports}


def _read_snapshot(client, expected, paged):
    headers = {"Authorization": f"Bearer {ALICE_TOKEN}"}
    path = "/sync/v2/task-snapshot" if paged else "/tasks"
    params = {} if paged else {"snapshot": "true"}
    started = time.perf_counter_ns()
    first = peak_response = count = pages = 0
    while True:
        response = client.get(path, headers=headers, params=params)
        response.raise_for_status()
        pages += 1
        if pages == 1:
            first = (time.perf_counter_ns() - started) // 1000
        peak_response = max(peak_response, len(response.content))
        payload = response.json()
        if payload["user_id"] != "alice":
            raise RuntimeError("Snapshot changed owner")
        for row in payload["tasks"]:
            if row != expected[count]:
                raise RuntimeError(f"Snapshot changed or reordered row {count}")
            count += 1
        if payload["complete"]:
            break
        params = {"cursor": payload["next_cursor"]}
    if count != len(expected):
        raise RuntimeError("Snapshot ended before all expected records arrived")
    return {
        "first_response_us": first, "total_us": (time.perf_counter_ns() - started) // 1000,
        "max_response_bytes": peak_response, "pages": pages, "matching_records_verified": count,
    }


def compare_snapshots(url, mongo, args):
    source = subprocess.check_output(
        ["git", "show", f"{args.compare_from}:backend/main.py"], cwd=ROOT,
    )
    with tempfile.TemporaryDirectory(prefix="momentum-snapshot-baseline-") as directory:
        module_path = Path(directory) / "snapshot_baseline.py"
        module_path.write_bytes(source)
        spec = importlib.util.spec_from_file_location("snapshot_baseline", module_path)
        baseline = importlib.util.module_from_spec(spec)
        with patch.dict(os.environ, {
            "MOMENTUM_ENVIRONMENT": "testing", "CORS_ALLOWED_ORIGINS": "http://app.test",
            "MOMENTUM_SYNC_TOKEN_DIGESTS": "{}", "MOMENTUM_SYNC_TOKEN_EXPIRATIONS": "{}",
        }):
            spec.loader.exec_module(baseline)

    db_name = "momentum_synthetic_snapshot_comparison"
    collection = mongo[db_name].tasks
    reports = {}
    with (
        patch.object(database, "MONGO_URL", url),
        patch.object(database, "MONGO_DATABASE", db_name),
        patch.object(baseline, "token_digests", TEST_DIGESTS),
        patch.object(baseline, "token_expirations", {}),
        patch.object(main, "token_digests", TEST_DIGESTS),
        patch.object(main, "token_expirations", {}),
        patch.dict(os.environ, {"MOMENTUM_LEGACY_TASK_OWNER": ""}),
        TestClient(baseline.app) as old_client,
        TestClient(main.app) as new_client,
    ):
        for count in args.counts:
            original = [synthetic_task(index, "alice") for index in range(count)]
            collection.insert_many(original)
            collection.insert_many([synthetic_task(index, "bob") for index in range(count)])
            expected = [{**row, "_id": str(row["_id"])} for row in original]
            runs = {}
            for label, client, paged in (("before", old_client, False), ("after", new_client, True)):
                samples = [_read_snapshot(client, expected, paged)
                           for _ in range(args.warmup + args.samples)][args.warmup:]
                tracemalloc.start()
                try:
                    _read_snapshot(client, expected, paged)
                    _, peak = tracemalloc.get_traced_memory()
                finally:
                    tracemalloc.stop()
                runs[label] = {
                    "first_response_us": describe([sample["first_response_us"] for sample in samples]),
                    "total_us": describe([sample["total_us"] for sample in samples]),
                    "max_response_bytes": max(sample["max_response_bytes"] for sample in samples),
                    "traced_python_peak_bytes": peak, "pages": samples[0]["pages"],
                    "matching_records_verified": samples[0]["matching_records_verified"],
                }
            runs["queries"] = {
                "before": execution_stats(mongo, db_name, {"user_id": "alice"}),
                "continuation": execution_stats(mongo, db_name,
                    {"user_id": "alice", "task_id": {"$gt": f"task-{count // 2:05d}"}},
                    sort={"task_id": 1}, limit=200),
            }
            headers = {"Authorization": f"Bearer {ALICE_TOKEN}"}
            path = "/sync/v2/task-snapshot"
            trial = new_client.get(path, headers=headers, params={"page_size": 1}).json()
            updated = new_client.put("/tasks/task-00000", headers=headers, json={
                "title": original[0]["title"],
            })
            updated.raise_for_status()
            retry_started = time.perf_counter_ns()
            invalidated = new_client.get(path, headers=headers, params={"cursor": trial["next_cursor"]})
            if invalidated.status_code != 409:
                raise RuntimeError("A task mutation did not invalidate an in-progress snapshot")
            expected[0] = updated.json()["task"]
            _read_snapshot(new_client, expected, True)
            runs["retry_status"] = invalidated.status_code
            runs["retry_recovery_us"] = (time.perf_counter_ns() - retry_started) // 1000
            reports[count] = runs
            collection.delete_many({})
    return {"baseline_commit": args.compare_from, "snapshot_comparison": reports}


async def measure_owner_migration(url, count, warmup, samples):
    wall = []
    with closing(AsyncIOMotorClient(url)) as mongo:
        db = mongo["momentum_synthetic_migration"]
        expected = [synthetic_task(index, "alice") for index in range(count)]
        legacy = [{key: value for key, value in row.items() if key != "user_id"} for row in expected]
        expected.sort(key=lambda row: row["task_id"])
        for iteration in range(warmup + samples):
            await db.tasks.create_index([("user_id", 1), ("task_id", 1)], unique=True)
            await db.tasks.insert_many(legacy)
            started = time.perf_counter_ns()
            migrated = await main.migrate_legacy_task_owner(db.tasks, "alice")
            elapsed = (time.perf_counter_ns() - started) // 1000
            if migrated != count or await db.tasks.find().sort("task_id", 1).to_list(None) != expected:
                raise RuntimeError("Owner migration changed task contents or identities")
            await mongo.drop_database(db.name)
            if iteration >= warmup:
                wall.append(elapsed)
    return {"owner_migration": {"legacy_tasks": count, "latency_including_commit": describe(wall)}}


def main_cli():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--mongod", required=True, help="Path to the mongod binary")
    parser.add_argument("--label", required=True, help="Label for this source snapshot")
    parser.add_argument("--counts", type=int, nargs="+", default=[100, 1000, 5000, 10000])
    parser.add_argument("--migration-tasks", type=int, help="Benchmark this many ownerless tasks instead")
    parser.add_argument("--warmup", type=int, default=5)
    parser.add_argument("--samples", type=int, default=25)
    parser.add_argument("--output", type=Path, help="Write the sanitized raw results to a JSON file")
    parser.add_argument("--compare-from", help="Compare this exact Git baseline SHA with current pagination")
    args = parser.parse_args()
    counts = args.counts if args.migration_tasks is None else [args.migration_tasks]
    if args.warmup < 0 or args.samples < 1 or any(count < 1 for count in counts):
        parser.error("Counts and samples must be positive and warmup must be nonnegative")
    if args.compare_from and (
        len(args.compare_from) != 40 or any(char not in "0123456789abcdef" for char in args.compare_from)
        or args.migration_tasks is not None or min(counts) < 2
    ):
        parser.error("Comparison requires a full lowercase commit SHA and at least two tasks per dataset")

    replica = args.migration_tasks is not None
    with disposable_mongo(args.mongod, replica_set=replica) as (url, _, mongo):
        if replica:
            report = asyncio.run(measure_owner_migration(url, args.migration_tasks, args.warmup, args.samples))
        elif args.compare_from:
            report = compare_snapshots(url, mongo, args)
        else:
            report = measure_snapshots(url, mongo, args)
        mongo_version = mongo.server_info()["version"]

    result = json.dumps({
        "environment": {
            "label": args.label,
            "commit": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip(),
            "route_source_sha256": hashlib.sha256((ROOT / "backend" / "main.py").read_bytes()).hexdigest(),
            "build_mode": ("Python Motor host benchmark" if replica else
                           "Python FastAPI in-process host test client"),
            "network": "MongoDB loopback only" if replica else "ASGI in-process; MongoDB loopback only",
            "os": platform.platform(),
            "cpu": platform.processor(),
            "logical_cpus": os.cpu_count(),
            "python": platform.python_version(),
            "fastapi": fastapi.__version__,
            "starlette": starlette.__version__,
            "pymongo": pymongo.version,
            "mongodb": mongo_version,
            "warmup_samples": args.warmup,
            "measured_samples": args.samples,
            "fixture": ("Ownerless tasks on a single-node replica set" if replica else
                        "Equal counts of Alice and Bob tasks with completion, recurrence, and checklist fields"),
        },
        **report,
    }, indent=2) + "\n"
    if args.output:
        args.output.write_text(result, encoding="utf-8")
    else:
        print(result, end="")


if __name__ == "__main__":
    main_cli()
