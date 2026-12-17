"""Validate Flutter LCOV, enforce coverage floors, and inventory Dart sources."""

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
MAGIC_TODO_LINE_FLOOR = 100 * 366 / 369
MAGIC_TODO_BRANCH_FLOOR = 100 * 126 / 129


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


def application_sources(sources, project_root):
    result = {}
    for filename, (lines, branches) in sources.items():
        path = Path(filename)
        if path.is_absolute():
            try:
                path = path.relative_to(project_root)
            except ValueError:
                continue
        if path.parts[:1] != ("lib",) or ".." in path.parts or path.suffix != ".dart":
            continue
        merged_lines, merged_branches = result.setdefault(path.as_posix(), ({}, {}))
        merge_hits(merged_lines, lines)
        merge_hits(merged_branches, branches)
    return result


def inventory(app, project_root):
    dart_sources = {path.relative_to(project_root).as_posix()
                    for path in (project_root / "lib").rglob("*.dart")}
    present = dart_sources & app.keys()
    return {
        "library_sources": len(dart_sources),
        "instrumented_library_sources": len(present),
        "omitted_sources": sorted(dart_sources - present),
        "sources_without_branch_records": sorted(path for path in present if not app[path][1]),
        "lcov_sources_missing_from_checkout": sorted(app.keys() - dart_sources),
        "per_source": {path: summarize([app[path]]) for path in sorted(app)},
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("lcov", type=Path)
    parser.add_argument("--minimum", type=float, default=MAGIC_TODO_LINE_FLOOR,
                        help="Magic Todo line coverage floor (default: 366/369)")
    parser.add_argument("--minimum-branch", type=float, default=MAGIC_TODO_BRANCH_FLOOR,
                        help="Magic Todo branch coverage floor (default: 126/129)")
    parser.add_argument("--minimum-app-line", type=float, default=0,
                        help="Application line coverage floor as a percentage")
    parser.add_argument("--minimum-app-branch", type=float, default=0,
                        help="Application branch coverage floor as a percentage")
    parser.add_argument("--project-root", type=Path, default=Path(__file__).resolve().parents[1],
                        help="Checkout used to inventory lib Dart sources")
    parser.add_argument("--json", type=Path, help="Write machine-readable totals")
    args = parser.parse_args()
    gates = {
        "Application": {"line": args.minimum_app_line, "branch": args.minimum_app_branch},
        "Magic Todo": {"line": args.minimum, "branch": args.minimum_branch},
    }
    if any(not 0 <= minimum <= 100 for floors in gates.values() for minimum in floors.values()):
        parser.error("coverage thresholds must be in the range 0 to 100")
    project_root = args.project_root.resolve()
    if not (project_root / "lib").is_dir():
        parser.error("project root must contain a lib directory")

    try:
        sources = read_coverage(args.lcov)
    except (OSError, ValueError) as error:
        parser.error(str(error))
    app = application_sources(sources, project_root)
    business = []
    for filename in BUSINESS_LOGIC:
        coverage = app.get(filename)
        if not coverage or not all(coverage):
            parser.error(f"expected LCOV line and branch data for {filename}")
        lines, branches = coverage
        business.append(coverage)
        print(f"{filename}  lines {sum(lines.values())}/{len(lines)}"
              f"  branches {sum(branches.values())}/{len(branches)}")

    report = {"Application": summarize(list(app.values())), "Magic Todo": summarize(business)}
    failed = False
    for scope, measures in report.items():
        for metric, counts in measures.items():
            hit, total = counts["hit"], counts["total"]
            if not total:
                parser.error(f"LCOV contains no {scope} {metric} data")
            counts["percent"] = 100 * hit / total
            floor = gates[scope][metric]
            print(f"{scope} {metric} coverage {hit}/{total} ({counts['percent']:.2f}%)"
                  f" | floor {floor:.2f}%")
            if counts["percent"] < floor:
                print(f"{scope} {metric} coverage is below {floor:.2f}%")
                failed = True
    instrumentation = inventory(app, project_root)
    print(f"Instrumented Dart sources {instrumentation['instrumented_library_sources']}"
          f"/{instrumentation['library_sources']}")
    for label, key in (
        ("Dart sources omitted from LCOV", "omitted_sources"),
        ("Dart sources without BRDA records", "sources_without_branch_records"),
        ("LCOV sources missing from checkout", "lcov_sources_missing_from_checkout"),
    ):
        paths = instrumentation[key]
        print(f"{label} ({len(paths)})")
        for path in paths:
            print(f"- {path}")
    report["Instrumentation"] = instrumentation
    report["Coverage floors"] = gates
    if args.json:
        args.json.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    return int(failed or bool(instrumentation["lcov_sources_missing_from_checkout"]))


if __name__ == "__main__":
    raise SystemExit(main())
