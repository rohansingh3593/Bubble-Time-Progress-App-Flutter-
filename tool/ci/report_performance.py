"""Summarize synthetic benchmark samples and optionally compare a known baseline."""

import argparse
import json
import math
import platform
import statistics
from pathlib import Path


def summarize(log):
    samples = {}
    for line in log.read_text(encoding="utf-8").splitlines():
        if line.startswith("MAGIC_PERF "):
            row = json.loads(line.removeprefix("MAGIC_PERF "))
            key = f"{row['count']}:{row['metric']}"
            samples.setdefault(key, []).extend(row["values"])
    metrics = {
        "hive_open", "storage_startup", "hive_bucket_read", "hive_put_flush", "task_history_read",
        "today_occurrences", "find_today_task", "find_history_task", "create_task_service", "edit_task_service",
        "task_title_search", "daily_productivity",
    }
    required = {f"{count}:{metric}": 25 for count in (100, 1000, 5000, 10000) for metric in metrics}
    required["0:speech_decode"] = 12
    if set(samples) != set(required):
        raise ValueError(f"Missing or unexpected benchmark metrics: {sorted(samples.keys() ^ required.keys())}")
    summary = {}
    for key, values in sorted(samples.items()):
        if len(values) != required[key] or any(type(value) is not int or value < 0 for value in values):
            raise ValueError(f"Invalid benchmark samples for {key}")
        summary[key] = {"samples_us": values, "median_us": statistics.median(values),
                        "p95_us": sorted(values)[math.ceil(len(values) * 0.95) - 1],
                        "max_us": max(values)}
    return summary


def compare(current, baseline):
    comparable = ("os", "architecture", "processor", "build_mode", "flutter", "dart", "network",
                  "fixture", "storage_warmups", "speech_warmups")
    if any(current["environment"][key] != baseline["environment"][key] for key in comparable):
        raise ValueError("Benchmark reports require matching hosts, SDKs, build modes and fixtures.")
    results = current["metrics"]
    previous = baseline["metrics"]
    if results.keys() != previous.keys():
        raise ValueError("Benchmark reports require matching metrics.")
    regressions = []
    for key, metric in results.items():
        prior = previous[key]
        if len(metric["samples_us"]) != len(prior["samples_us"]):
            raise ValueError(f"Benchmark reports require matching sample counts for {key}.")
        # Require both median and p95 to exceed the relative and absolute budgets.
        median_limit = max(1.5 * prior["median_us"], prior["median_us"] + 500)
        p95_limit = max(1.5 * prior["p95_us"], prior["p95_us"] + 500)
        if metric["median_us"] > median_limit and metric["p95_us"] > p95_limit:
            regressions.append(key)
    return regressions


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("--commit", required=True, help="Commit used to build and run the workload")
    parser.add_argument("--source-state", choices=("committed", "working-tree"), default="committed")
    parser.add_argument("--sdk", required=True, type=Path, help="Output of flutter --version --machine")
    parser.add_argument("--baseline", type=Path, help="Benchmark JSON from the same runner and SDK")
    args = parser.parse_args()
    sdk = json.loads(args.sdk.read_text(encoding="utf-8-sig"))
    report = {
        "environment": {
            "commit": args.commit, "source_state": args.source_state,
            "os": platform.platform(), "architecture": platform.machine(),
            "processor": platform.processor(), "build_mode": "flutter-tester (debug diagnostic)",
            "flutter": sdk["frameworkVersion"], "dart": sdk["dartSdkVersion"],
            "network": "synthetic local storage and bundled PCM, no service requests",
            "fixture": "task_workload and offline voice PCM (Phase 08)", "storage_warmups": 3, "speech_warmups": 0,
        },
        "metrics": summarize(args.log),
    }
    regressions = compare(report, json.loads(args.baseline.read_text(encoding="utf-8"))) if args.baseline else []
    print(json.dumps(report, indent=2))
    if regressions:
        parser.exit(1, "Benchmark regressions: " + ", ".join(regressions) + "\n")


if __name__ == "__main__":
    main()
