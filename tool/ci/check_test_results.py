"""Validate a mandatory CI suite and reject unexpected skipped cases."""

import argparse
import json
from pathlib import Path


BACKEND_COVERAGE_FLOORS = {"line": 94, "branch": 91}


def flutter_cases(report):
    events = []
    for line in report.read_text(encoding="utf-8-sig").splitlines():
        if not line.strip():
            continue
        event = json.loads(line)
        # The Flutter CLI wraps runner process notifications in a JSON array.
        if isinstance(event, list) and all(isinstance(item, dict) and item.get("event") == "test.startedProcess"
                                           for item in event):
            continue
        if not isinstance(event, dict):
            raise ValueError("Unexpected Flutter machine output")
        events.append(event)
    if not events or events[0].get("type") != "start" or events[-1].get("type") != "done":
        raise ValueError("Flutter report is missing its start or terminal event")
    if events[-1].get("success") is not True:
        raise ValueError("Flutter runner reported failure")

    suites = {}
    tests = {}
    cases = []
    for event in events:
        match event.get("type"):
            case "suite":
                suite = event["suite"]
                suites[suite["id"]] = suite["path"].replace("\\", "/")
            case "testStart":
                test = event["test"]
                tests[test["id"]] = test
            case "testDone":
                test = tests.pop(event["testID"])
                if event["result"] != "success":
                    raise ValueError(f"Flutter test failed: {test['name']}")
                if not event["hidden"]:
                    cases.append((suites[test["suiteID"]], test["name"], event["skipped"]))
    if tests:
        raise ValueError("Flutter report has unfinished tests")
    return cases


def junit_cases(report):
    from defusedxml import ElementTree
    from defusedxml.common import DefusedXmlException

    try:
        root = ElementTree.parse(report).getroot()
    except (ElementTree.ParseError, DefusedXmlException) as error:
        raise ValueError(f"Invalid JUnit XML: {error}") from error
    if root.tag not in {"testsuite", "testsuites"}:
        raise ValueError("Expected a JUnit testsuite or testsuites element")
    for suite in root.iter("testsuite"):
        if any(int(suite.get(field, 0)) for field in ("failures", "errors")):
            raise ValueError(f"JUnit suite failed: {suite.get('name', '<unnamed>')}")
    cases = []
    for case in root.iter("testcase"):
        name = case.attrib["name"]
        if case.find("failure") is not None or case.find("error") is not None:
            raise ValueError(f"JUnit test failed: {name}")
        cases.append((case.get("classname", ""), name, case.find("skipped") is not None))
    return cases


def check_backend_coverage(report):
    totals = json.loads(report.read_text(encoding="utf-8"))["totals"]
    for metric, hit_key, total_key in (
        ("line", "covered_lines", "num_statements"),
        ("branch", "covered_branches", "num_branches"),
    ):
        floor = BACKEND_COVERAGE_FLOORS[metric]
        hit, total = totals[hit_key], totals[total_key]
        if not 0 <= hit <= total or total == 0:
            raise ValueError(f"Invalid backend {metric} coverage counts: {hit}/{total}")
        percent = hit * 100 / total
        print(f"Backend {metric} coverage {hit}/{total} ({percent:.2f}%) | floor {floor}%")
        if hit * 100 < total * floor:
            raise ValueError(f"Backend {metric} coverage is below {floor}%")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("format", choices=("flutter", "junit"))
    parser.add_argument("report", type=Path)
    parser.add_argument("--allow-skip", nargs=2, action="append", default=[],
                        metavar=("SOURCE", "TEST"), help="Allow this exact named case to skip")
    parser.add_argument("--backend-coverage", type=Path, help="Validate coverage.py backend line and branch totals")
    args = parser.parse_args()
    try:
        cases = (flutter_cases if args.format == "flutter" else junit_cases)(args.report)
        if not any(not skipped for _, _, skipped in cases):
            raise ValueError("No mandatory test cases passed")
        skipped = [(source, name) for source, name, skipped in cases if skipped]
        for source, name in skipped:
            if not any(name == test and (source == path or source.endswith("/" + path))
                       for path, test in args.allow_skip):
                raise ValueError(f"Unexpected skipped test: {source} {name}")
        if args.backend_coverage:
            check_backend_coverage(args.backend_coverage)
    except (OSError, ValueError, KeyError, TypeError) as error:
        parser.exit(1, f"Invalid test results: {error}\n")
    print(f"{len(cases) - len(skipped)} passed, {len(skipped)} expected skips")


if __name__ == "__main__":
    main()
