"""Report Magic Todo business logic line and branch counts from Flutter LCOV."""

import argparse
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
    for record in path.read_text(encoding="utf-8").splitlines():
        if record.startswith("SF:"):
            filename = record[3:].replace("\\", "/")
            source = sources.setdefault(filename, ({}, {}))
        elif record == "end_of_record":
            source = None
        elif source is not None and record.startswith("DA:"):
            line, hits, *_ = record[3:].split(",")
            source[0][line] = source[0].get(line, False) or int(hits) > 0
        elif source is not None and record.startswith("BRDA:"):
            line, block, branch, hits = record[5:].split(",")
            key = (line, block, branch)
            source[1][key] = source[1].get(key, False) or (
                hits != "-" and int(hits) > 0
            )
    return sources


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("lcov", type=Path)
    parser.add_argument("--minimum", type=float, default=90.0)
    args = parser.parse_args()
    if not 0 <= args.minimum <= 100:
        parser.error("--minimum must be in the range 0 to 100")

    sources = read_coverage(args.lcov)
    line_hits = line_total = branch_hits = branch_total = 0
    for filename in BUSINESS_LOGIC:
        matches = [
            coverage for path, coverage in sources.items()
            if path == filename or path.endswith("/" + filename)
        ]
        if len(matches) != 1 or not matches[0][0]:
            parser.error(f"expected one LCOV entry with line data for {filename}")
        lines, branches = matches[0]
        line_hits += sum(lines.values())
        line_total += len(lines)
        branch_hits += sum(branches.values())
        branch_total += len(branches)
        print(f"{filename}  lines {sum(lines.values())}/{len(lines)}"
              f"  branches {sum(branches.values())}/{len(branches)}")

    percent = 100 * line_hits / line_total
    print(f"Magic Todo line coverage {line_hits}/{line_total} ({percent:.2f}%)")
    if branch_total:
        print(f"Magic Todo branch coverage {branch_hits}/{branch_total}"
              f" ({100 * branch_hits / branch_total:.2f}%)")
    else:
        print("LCOV contains no Magic Todo branch data")
    return int(percent < args.minimum)


if __name__ == "__main__":
    raise SystemExit(main())
