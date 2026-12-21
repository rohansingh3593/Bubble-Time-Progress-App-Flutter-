"""Measure Flutter snapshot imports through isolated FastAPI, MongoDB and Hive."""

import argparse
import asyncio
import json
import os
import subprocess
import sys
from datetime import date, timedelta
from pathlib import Path
from unittest.mock import patch

from tool.ci import live_sync
from tool.performance.backend_snapshot import ROOT, disposable_mongo


def _fixtures(count):
    for offset in range(count):
        identity = f"bench-{offset:06d}"
        yield {
            "task_id": identity, "entity_id": identity, "user_id": live_sync.OWNER,
            "title": f"Benchmark task {offset}",
            "description": f"Retained synthetic task notes for {offset}",
            "due_date": (date(2024, 1, 1) + timedelta(days=offset % 256)).isoformat(),
            "done": False, "updated_at": "2026-01-01T00:00:00.000000",
        }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--checkout", type=Path, default=ROOT)
    parser.add_argument("--mongod", required=True)
    parser.add_argument("--flutter-sdk", type=Path, required=True)
    parser.add_argument("--counts", nargs="+", type=int, required=True)
    parser.add_argument("--results-dir", type=Path, required=True)
    parser.add_argument("--warm-local", action="store_true",
                        help="Prepopulate local tasks and measure a steady pull with sparse remote edits")
    parser.add_argument("--timeout", type=int, default=720, help="Per-dataset Flutter timeout in seconds")
    args = parser.parse_args()
    checkout = args.checkout.resolve(strict=True)
    sdk = args.flutter_sdk.resolve(strict=True)
    if not (checkout / ".dart_tool/package_config.json").is_file():
        parser.error("Prepare the checkout with flutter pub get before benchmarking.")
    if any(not 0 < count <= 150_000 for count in args.counts) or args.timeout < 1:
        parser.error("Task counts must be between 1 and 150000.")

    benchmark = ROOT / "tool/performance/cloud_snapshot_client_test.dart"
    command = [*live_sync.flutter_command(sdk)[:-1], str(benchmark)]
    reports = {}
    for count in args.counts:
        results = (args.results_dir / str(count)).resolve()
        results.mkdir(parents=True, exist_ok=True)
        with disposable_mongo(args.mongod) as (url, _, mongo):
            database = mongo["momentum_benchmark_client"]
            database.tasks.insert_many(list(_fixtures(count)))
            with (
                patch.object(live_sync, "ROOT", checkout),
                patch.dict(os.environ, {
                    "MOMENTUM_BENCHMARK_TASKS": str(count),
                    "MOMENTUM_BENCHMARK_WARM_LOCAL": "1" if args.warm_local else "0",
                }),
                patch.object(sys, "path", list(sys.path)),
                patch.dict(sys.modules),
            ):
                # Reload the app and database configuration from the target
                # checkout for this disposable server.
                for module, value in list(sys.modules.items()):
                    path = getattr(value, "__file__", None)
                    if path and Path(path).is_relative_to(ROOT / "backend"):
                        del sys.modules[module]
                asyncio.run(live_sync.run_backend(
                    url, database, results, command, sdk, flutter_timeout=args.timeout,
                ))
        for line in (results / "flutter.jsonl").read_text(encoding="utf-8").splitlines():
            if not line.lstrip().startswith("{"):
                continue
            event = json.loads(line)
            message = event.get("message", "")
            if message.startswith("snapshot_client_benchmark "):
                reports[count] = json.loads(message.split(" ", 1)[1])
                break
        else:
            raise RuntimeError(f"Missing client benchmark measurements for {count} tasks.")
    report = {
        "commit": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=checkout, text=True).strip(),
        "mode": "Flutter host test process, uncompressed loopback FastAPI and MongoDB",
        "warm_local": args.warm_local,
        "results": reports,
    }
    result = json.dumps(report, indent=2) + "\n"
    (args.results_dir / "summary.json").write_text(result, encoding="utf-8")
    print(result, end="")


if __name__ == "__main__":
    main()
