import json
import subprocess
import sys
from pathlib import Path

import pytest

from tool.check_magic_todo_coverage import BUSINESS_LOGIC


CHECKER = Path(__file__).parents[1] / "check_magic_todo_coverage.py"


def check_coverage(tmp_path, records, *, sources=(), gates=()):
    lcov = tmp_path / "lcov.info"
    report = tmp_path / "report.json"
    for filename in (*BUSINESS_LOGIC, *sources):
        path = tmp_path / filename
        path.parent.mkdir(parents=True, exist_ok=True)
        path.touch()
    lcov.write_text("".join(records), encoding="utf-8")
    result = subprocess.run(
        [sys.executable, str(CHECKER), str(lcov), "--project-root", str(tmp_path),
         "--json", str(report), *gates], check=False, capture_output=True, text=True,
    )
    return result, json.loads(report.read_text(encoding="utf-8")) if report.exists() else None


def record(path, line_hits=1, branch="1,0,0,1"):
    branches = f"BRDA:{branch}\n" if branch else ""
    return f"SF:{path}\nDA:1,{line_hits}\n{branches}end_of_record\n"


@pytest.mark.parametrize("branch, missing_file, expected", [
    ("1,0,0,1", False, 0), ("1,0,0,-", False, 1), ("", False, 2),
    ("1,0,0,-2", False, 2), ("1,0,0,1", True, 2),
])
def test_branch_gate_and_coverage_report(tmp_path, branch, missing_file, expected):
    records = [record(path, branch=branch) for path in BUSINESS_LOGIC]
    if missing_file:
        records[0] = record(BUSINESS_LOGIC[0], branch="")
    records.append(record("lib/screen.dart", line_hits=0, branch=""))
    result, coverage = check_coverage(tmp_path, records, sources=("lib/screen.dart",))
    assert result.returncode == expected
    if expected in (0, 1):
        assert coverage["Magic Todo"]["line"]["percent"] == 100
        assert coverage["Application"]["line"]["total"] == len(BUSINESS_LOGIC) + 1


@pytest.mark.parametrize("line_floor, branch_floor, failure", [
    ("85", "85", None),
    ("86", "85", "Application line coverage is below 86.00%"),
    ("85", "86", "Application branch coverage is below 86.00%"),
])
def test_application_floors_are_independent(tmp_path, line_floor, branch_floor, failure):
    records = [record(path) for path in BUSINESS_LOGIC]
    records.append(record("lib/screen.dart", line_hits=0, branch="1,0,0,-"))
    result, coverage = check_coverage(
        tmp_path, records, sources=("lib/screen.dart",),
        gates=("--minimum-app-line", line_floor, "--minimum-app-branch", branch_floor),
    )
    assert result.returncode == int(failure is not None)
    if failure:
        assert failure in result.stdout
    assert coverage["Magic Todo"]["branch"]["percent"] == 100


def test_inventory_resolves_absolute_records_and_reports_missing_sources(tmp_path):
    records = [record(path) for path in BUSINESS_LOGIC]
    records.extend([
        record("lib/screen.dart", line_hits=0, branch=""),
        record(tmp_path / "lib/screen.dart", branch=""),
        record(tmp_path.parent / "dependency/lib/unrelated.dart"),
    ])
    result, coverage = check_coverage(
        tmp_path, records, sources=("lib/screen.dart", "lib/platform_unloaded.dart"),
    )
    assert result.returncode == 0
    assert coverage["Application"]["line"]["total"] == len(BUSINESS_LOGIC) + 1
    inventory = coverage["Instrumentation"]
    assert inventory["library_sources"] == len(BUSINESS_LOGIC) + 2
    assert inventory["instrumented_library_sources"] == len(BUSINESS_LOGIC) + 1
    assert inventory["omitted_sources"] == ["lib/platform_unloaded.dart"]
    assert inventory["sources_without_branch_records"] == ["lib/screen.dart"]
    assert inventory["per_source"]["lib/screen.dart"]["line"] == {"hit": 1, "total": 1}


def test_stale_source_record_fails_the_gate(tmp_path):
    records = [record(path) for path in BUSINESS_LOGIC]
    records.append(record("lib/deleted.dart"))
    result, coverage = check_coverage(tmp_path, records)
    assert result.returncode == 1
    assert coverage["Instrumentation"]["lcov_sources_missing_from_checkout"] == ["lib/deleted.dart"]
