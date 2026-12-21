"""Regression tests for rejecting incomplete or skipped mandatory test runs."""

import json
import subprocess
import sys
from pathlib import Path

import pytest


CHECKER = Path(__file__).with_name("check_test_results.py")
SOURCE = "test/native_test.dart"


def run_check(kind, report, *arguments):
    return subprocess.run([sys.executable, str(CHECKER), kind, str(report), *arguments],
                          capture_output=True, text=True, check=False)


def flutter_report(path, terminal=True):
    events = [
        {"type": "start"},
        [{"event": "test.startedProcess", "params": {"vmServiceUri": None}}],
        {"type": "suite", "suite": {"id": 1, "path": "C:\\qa\\test\\native_test.dart"}},
    ]
    for identifier, name, skipped, hidden in (
        (2, "loading native fixture", False, True),
        (3, "checks local input", False, False),
        (4, "opt-in native fixture", True, False),
    ):
        events += [
            {"type": "testStart", "test": {"id": identifier, "suiteID": 1, "name": name}},
            {"type": "testDone", "testID": identifier, "result": "success",
             "skipped": skipped, "hidden": hidden},
        ]
    if terminal:
        events.append({"type": "done", "success": True})
    path.write_text("\n".join(map(json.dumps, events)), encoding="utf-8")


def test_flutter_skip_allowlist_requires_the_exact_source_and_name(tmp_path):
    report = tmp_path / "flutter.jsonl"
    flutter_report(report)

    allowed = run_check("flutter", report, "--allow-skip", SOURCE, "opt-in native fixture")
    assert allowed.returncode == 0, allowed.stderr
    assert "1 passed, 1 expected skips" in allowed.stdout

    rejected = run_check("flutter", report, "--allow-skip", "test/other.dart", "opt-in native fixture")
    assert rejected.returncode == 1
    assert f"Unexpected skipped test: C:/qa/{SOURCE} opt-in native fixture" in rejected.stderr


def test_flutter_report_with_passes_but_no_terminal_event_fails(tmp_path):
    report = tmp_path / "flutter.jsonl"
    flutter_report(report, terminal=False)
    result = run_check("flutter", report)
    assert result.returncode == 1
    assert "missing its start or terminal event" in result.stderr


@pytest.mark.parametrize(("case", "expected"), [
    ("<testcase name='commit' classname='migration'/>", "1 passed, 0 expected skips"),
    ("", "No mandatory test cases passed"),
    ("<testcase name='rollback' classname='migration'><skipped/></testcase>",
     "Unexpected skipped test: migration rollback"),
    ("<testcase name='commit' classname='migration'><failure/></testcase>",
     "JUnit test failed: commit"),
])
def test_junit_requires_reported_passing_cases_and_rejects_skips(tmp_path, case, expected):
    report = tmp_path / "backend.xml"
    control = "<testcase name='startup' classname='migration'/>" if "<skipped" in case else ""
    report.write_text(f"<testsuites><testsuite>{control}{case}</testsuite></testsuites>", encoding="utf-8")
    result = run_check("junit", report)
    if expected.startswith("1 passed"):
        assert result.returncode == 0, result.stderr
        assert expected in result.stdout
    else:
        assert result.returncode == 1
        assert expected in result.stderr


def test_backend_branch_floor_is_independent_of_line_coverage(tmp_path):
    report = tmp_path / "backend.xml"
    report.write_text("<testsuite><testcase name='commit'/></testsuite>", encoding="utf-8")
    coverage = tmp_path / "coverage.json"
    totals = {"covered_lines": 100, "num_statements": 100, "covered_branches": 90, "num_branches": 100}
    coverage.write_text(json.dumps({"totals": totals}), encoding="utf-8")
    result = run_check("junit", report, "--backend-coverage", str(coverage))
    assert result.returncode == 1
    assert "Backend branch coverage is below 91%" in result.stderr

    totals.update(covered_lines=94, covered_branches=91)
    coverage.write_text(json.dumps({"totals": totals}), encoding="utf-8")
    result = run_check("junit", report, "--backend-coverage", str(coverage))
    assert result.returncode == 0, result.stderr
