"""Copy a write-locked synthetic MongoDB fixture and verify an isolated restore."""

import argparse
import hashlib
import json
import os
import shutil
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path
from time import monotonic
from unittest.mock import patch

from bson.json_util import CANONICAL_JSON_OPTIONS, dumps
from fastapi.testclient import TestClient
from pymongo.errors import DuplicateKeyError

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))

from tool.performance.backend_snapshot import disposable_mongo, database, main, synthetic_task
from sync_test_support import ALICE_TOKEN, BOB_TOKEN, TEST_DIGESTS
from task_owner_migration import LEGACY_OWNER_MIGRATION


def signature(value):
    return hashlib.sha256(dumps(
        value, json_options=CANONICAL_JSON_OPTIONS, sort_keys=True,
    ).encode()).hexdigest()


def read_state(mongo, database_name):
    data = mongo[database_name]
    return {
        "tasks_sha256": signature(list(data.tasks.find().sort("_id"))),
        "tasks_count": data.tasks.count_documents({}),
        "tasks_indexes_sha256": signature(data.tasks.index_information()),
        "migration_state_sha256": signature(list(data.task_owner_migrations.find().sort("_id"))),
    }


def check_sync(url, database_name):
    snapshots = {}
    with (
        patch.object(database, "MONGO_URL", url),
        patch.object(database, "MONGO_DATABASE", database_name),
        patch.object(main, "token_digests", TEST_DIGESTS),
        patch.object(main, "token_expirations", {}),
        patch.dict(os.environ, {
            "MOMENTUM_ENVIRONMENT": "testing", "MOMENTUM_LEGACY_TASK_OWNER": "",
        }),
        TestClient(main.app) as client,
    ):
        if client.get("/health/ready").status_code != 200:
            raise RuntimeError("The restored backend never became ready.")
        for owner, token in (("alice", ALICE_TOKEN), ("bob", BOB_TOKEN)):
            response = client.get(
                "/tasks?snapshot=true", headers={"Authorization": f"Bearer {token}"},
            )
            response.raise_for_status()
            snapshot = response.json()
            if (snapshot["user_id"] != owner or not snapshot["complete"]
                    or not snapshot["tasks"]
                    or any(task["user_id"] != owner for task in snapshot["tasks"])):
                raise RuntimeError("The synthetic snapshot violated account ownership.")
            snapshots[owner] = signature(sorted(snapshot["tasks"], key=lambda task: task["_id"]))
    return snapshots


def run(mongod):
    database_name = "momentum_recovery_fixture"
    with tempfile.TemporaryDirectory(prefix="momentum-recovery-") as directory:
        snapshot_directory = Path(directory) / "snapshot"
        with disposable_mongo(mongod) as (url, _, mongo):
            data = mongo[database_name]
            tasks = [synthetic_task(i, owner) for i in range(3) for owner in ("alice", "bob")]
            tasks[0]["created_at"] = datetime(2024, 9, 8, tzinfo=timezone.utc)
            tasks[0].pop("entity_id")
            data.tasks.insert_many(tasks)
            data.task_owner_migrations.insert_one({
                "_id": LEGACY_OWNER_MIGRATION, "owner": "alice",
            })
            sync_before = check_sync(url, database_name)
            before = read_state(mongo, database_name)
            source_path = Path(mongo.admin.command("getCmdLineOpts")["parsed"]["storage"]["dbPath"])
            mongo.admin.command({"fsync": 1, "lock": True})
            try:
                shutil.copytree(source_path, snapshot_directory, ignore=shutil.ignore_patterns(
                    "mongod.lock", "WiredTiger.lock", "_tmp",
                ))
            finally:
                mongo.admin.command("fsyncUnlock")
            version = mongo.server_info()["version"]
            # A write after the copy must not exist at the backup's recovery point.
            data.tasks.insert_one(synthetic_task(999, "alice"))

        restore_started = monotonic()
        with disposable_mongo(mongod, data_snapshot=snapshot_directory) as (url, _, restored):
            after = read_state(restored, database_name)
            if after != before or check_sync(url, database_name) != sync_before:
                raise RuntimeError("Restored MongoDB data or owner-scoped sync state differs from the backup.")
            try:
                restored[database_name].tasks.insert_one({
                    "task_id": tasks[0]["task_id"], "user_id": tasks[0]["user_id"],
                })
            except DuplicateKeyError:
                pass
            else:
                raise RuntimeError("The restored unique task index did not enforce ownership and identity.")
            return {
                "scope": "synthetic isolated standalone MongoDB filesystem restore",
                "mongodb_version": version,
                "record_comparison": after,
                "account_snapshot_comparison": "pass",
                "duplicate_identity_rejection": "pass",
                "recover_seconds": round(monotonic() - restore_started, 2),
            }


def cli():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--mongod", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    evidence = run(args.mongod)
    args.output.write_text(json.dumps(evidence, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    cli()
