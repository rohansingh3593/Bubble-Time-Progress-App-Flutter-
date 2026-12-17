"""Summarize synthetic benchmark samples and optionally compare a known baseline."""

import argparse
import json
import math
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
                        "p95_us": sorted(values)[math.ceil(len(values) * 0.95) - 1]}
    return summary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("--baseline", type=Path, help="Benchmark JSON from the same runner and SDK")
    args = parser.parse_args()
    results = summarize(args.log)
    regressions = []
    if args.baseline:
        baseline = json.loads(args.baseline.read_text(encoding="utf-8"))
        for key, current in results.items():
            previous = baseline[key]
            # Require a large shift in both median and tail beyond timer noise.
            median_limit = max(1.5 * previous["median_us"], previous["median_us"] + 500)
            p95_limit = max(1.5 * previous["p95_us"], previous["p95_us"] + 500)
            if current["median_us"] > median_limit and current["p95_us"] > p95_limit:
                regressions.append(key)
    print(json.dumps(results, indent=2))
    if regressions:
        parser.exit(1, "Benchmark regressions: " + ", ".join(regressions) + "\n")


if __name__ == "__main__":
    main()
