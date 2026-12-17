"""Validate Flutter LCOV and enforce Magic Todo line and branch coverage."""

import argparse
import json
from pathlib import Path


BUSINESS_LOGIC = (
    "lib/models/magic_focus_checkpoint.dart",
    "lib/models/magic_focus_timer.dart",
    "lib/models/task_estimate.dart",
    "lib/models/task_step.dart",
    "lib/services/magic_model_tools.dart",
    "lib/services/magic_todo.dart",
)


def read_coverage(path):
    sources = {}
    source = None
    for number, record in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        try:
            if record.startswith("SF:"):
                filename = record[3:].replace("\\", "/").removeprefix("./")
                if source is not None or not filename:
                    raise ValueError("invalid source boundary")
                source = (filename, {}, {})
            elif record == "end_of_record":
                if source is None or not source[1]:
                    raise ValueError("source has no line data")
                filename, lines, branches = source
                merged_lines, merged_branches = sources.setdefault(filename, ({}, {}))
                merge_hits(merged_lines, lines)
                merge_hits(merged_branches, branches)
                source = None
            elif record.startswith(("DA:", "BRDA:")):
                if source is None:
                    raise ValueError("coverage data outside a source record")
                if record.startswith("DA:"):
                    line, hits, *_ = record[3:].split(",")
                    merge_hits(source[1], {positive_line(line): hit_count(hits)})
                else:
                    line, block, branch, hits = record[5:].split(",")
                    if not block or not branch:
                        raise ValueError("missing branch identifier")
                    key = (positive_line(line), block, branch)
                    merge_hits(source[2], {key: hits != "-" and hit_count(hits)})
        except ValueError as error:
            raise ValueError(f"LCOV line {number}: {error}") from error
    if source is not None:
        raise ValueError("LCOV ended before end_of_record")
    return sources


def positive_line(value):
    line = int(value)
    if line < 1:
        raise ValueError("line number must be positive")
    return line


def hit_count(value):
    hits = int(value)
    if hits < 0:
        raise ValueError("negative hit count")
    return hits > 0


def merge_hits(destination, hits):
    for key, covered in hits.items():
        destination[key] = destination.get(key, False) or covered


def summarize(coverage):
    lines = [lines for lines, _ in coverage]
    branches = [branches for _, branches in coverage]
    return {label: {"hit": sum(sum(items.values()) for items in records),
                    "total": sum(map(len, records))}
            for label, records in (("line", lines), ("branch", branches))}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("lcov", type=Path)
    parser.add_argument("--minimum", type=float, default=90.0)
    parser.add_argument("--minimum-branch", type=float, default=95.0)
    parser.add_argument("--json", type=Path, help="Write machine-readable totals")
    args = parser.parse_args()
    if any(not 0 <= minimum <= 100 for minimum in (args.minimum, args.minimum_branch)):
        parser.error("coverage thresholds must be in the range 0 to 100")

    try:
        sources = read_coverage(args.lcov)
    except (OSError, ValueError) as error:
        parser.error(str(error))
    app = [coverage for path, coverage in sources.items()
           if path.startswith("lib/") or "/lib/" in path]
    business = []
    for filename in BUSINESS_LOGIC:
        matches = [
            coverage for path, coverage in sources.items()
            if path == filename or path.endswith("/" + filename)
        ]
        if len(matches) != 1 or not all(matches[0]):
            parser.error(f"expected one LCOV entry with line and branch data for {filename}")
        lines, branches = matches[0]
        business.append(matches[0])
        print(f"{filename}  lines {sum(lines.values())}/{len(lines)}"
              f"  branches {sum(branches.values())}/{len(branches)}")

    report = {"Application": summarize(app), "Magic Todo": summarize(business)}
    for scope, measures in report.items():
        for metric, counts in measures.items():
            hit, total = counts["hit"], counts["total"]
            if not total:
                parser.error(f"LCOV contains no {scope} {metric} data")
            counts["percent"] = 100 * hit / total
            print(f"{scope} {metric} coverage {hit}/{total} ({counts['percent']:.2f}%)")
    if args.json:
        args.json.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")

    failed = False
    for metric, minimum in (("line", args.minimum), ("branch", args.minimum_branch)):
        if report["Magic Todo"][metric]["percent"] < minimum:
            print(f"Magic Todo {metric} coverage is below {minimum:g}%")
            failed = True
    return int(failed)


if __name__ == "__main__":
    raise SystemExit(main())
