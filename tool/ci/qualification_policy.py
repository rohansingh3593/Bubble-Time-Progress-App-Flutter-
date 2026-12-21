"""Source-reviewed requirements for release evidence gates."""

import hashlib
import math
import statistics
from datetime import timedelta

# junit_root caps UTF-8 input and nesting and excludes DTDs and entity declarations.
from xml.etree import ElementTree  # nosec B405

from check_test_results import BACKEND_COVERAGE_FLOORS
from production_release import json_bytes, require, valid_hash


POLICY_VERSION = 1
MAX_AGE = timedelta(days=30)
MAX_REPORT_BYTES = 512 * 1024
MAX_JUNIT_DEPTH = 5
MANUAL_ROLES = {
    "historical-upgrades": "historical-android",
    "physical-device": "device",
    "minimum-api": "device",
    "recent-api": "device",
    "constrained-memory": "device",
    "recovery": "operations",
    "monitoring-alerts": "operations",
    "rollback": "operations",
}
CHECKS = {
    "staging": {"tls-and-readiness", "existing-client", "offline-reconnect", "staging-migration"},
    "physical-device": {"release-device-journey", "offline-sync", "native-runtime", "permissions"},
    "minimum-api": {"release-installation", "release-journey"},
    "recent-api": {"release-installation", "release-journey"},
    "constrained-memory": {"release-journey", "restart-and-data-integrity"},
    "performance": {"paired-median-and-p95", "budget", "result-correctness"},
    "recovery": {"backup-restore", "data-integrity", "measured-rpo-rto"},
    "monitoring-alerts": {"controlled-failure", "delivered-alert", "privacy-review"},
    "rollback": {"backend-recovery", "android-forward-release", "data-integrity"},
}
BACKEND_COVERAGE_FORMAT = 3
BACKEND_COVERAGE_FILES = {
    f"backend/{module}.py" for module in (
        "check_mongo", "database", "health", "main", "models", "request_errors", "security", "serve",
        "task_owner_migration", "task_schedule", "task_snapshot", "websocket_manager",
    )
}

# The hybrid gates require raw execution reports and independent review.
HYBRID_REQUIREMENTS = {
    "staging": {
        "runner": "isolated-staging",
        "files": ("staging-results.xml", "backend-coverage.json"),
        "test_cases": tuple(sorted(CHECKS["staging"])),
        "coverage_floors": BACKEND_COVERAGE_FLOORS,
        "coverage_format": BACKEND_COVERAGE_FORMAT,
        "coverage_files": tuple(sorted(BACKEND_COVERAGE_FILES)),
    },
    "performance": {
        "runner": "physical-android-release-60hz",
        "files": ("performance-correctness.xml", "frame-samples.json"),
        "test_cases": ("result-correctness",),
        "fixture": "release-journey-v1",
        "frame_metric": "FrameTiming.totalSpan",
        "samples": 25,
        "refresh_hz": 60,
        "frame_budget_us": 16_667,
        "relative_regression_percent": 50,
        "absolute_regression_us": 500,
    },
}


def policy_bytes(gate, producers):
    # Bind the effective producer allowlist as well as the code-owned policy.
    role = MANUAL_ROLES.get(gate)
    return json_bytes({
        "version": POLICY_VERSION,
        "gate": gate,
        "mode": "hybrid" if gate in HYBRID_REQUIREMENTS else "manual",
        "max_age_seconds": int(MAX_AGE.total_seconds()),
        "manual_role": role,
        "manual_producers": sorted(set(producers["manual"].get(role, []))),
        "workflow_producers": sorted(set(producers["automated"].get(gate, []))),
        "required_checks": sorted(CHECKS.get(gate, ())),
        "hybrid_requirements": HYBRID_REQUIREMENTS.get(gate),
        "performance_baseline": producers.get("performance_baseline") if gate == "performance" else None,
        "hybrid_execution_schema": 3,
        "hybrid_failure_policy": "deny",
        "hybrid_skip_policy": "deny",
        "max_report_bytes": MAX_REPORT_BYTES,
        "max_junit_depth": MAX_JUNIT_DEPTH,
    })


def junit_root(data):
    require(0 < len(data) <= MAX_REPORT_BYTES, "Missing or oversized runner JUnit report")
    source = data.decode("utf-8-sig")
    upper = source.upper()
    require("\0" not in source and "<!DOCTYPE" not in upper and "<!ENTITY" not in upper,
            "Unsupported JUnit declarations or encoding")

    # ZIP members are authenticated before parsing. Restrict the decoded input
    # before it reaches Expat, then check depth while reading each bounded chunk.
    parser = ElementTree.XMLPullParser(events=("start", "end"))
    depth = 0
    root = None
    try:
        for offset in range(0, len(source), 4096):
            parser.feed(source[offset:offset + 4096])
            for event, element in parser.read_events():
                if event == "start":
                    depth += 1
                    require(depth <= MAX_JUNIT_DEPTH, "Runner JUnit nesting exceeds the allowed depth")
                    if root is None:
                        root = element
                else:
                    depth -= 1
        parser.close()
    except ElementTree.ParseError as error:
        raise ValueError("Invalid runner JUnit report") from error
    return root


def junit_annotation(element):
    if element.tag == "properties":
        return all(item.tag == "property" and len(item) == 0 for item in element)
    return element.tag in {"system-out", "system-err"} and len(element) == 0


def passing_cases(data, required):
    root = junit_root(data)
    suites = [root] if root.tag == "testsuite" else list(root)
    require(root.tag in {"testsuite", "testsuites"} and suites
            and all(suite.tag == "testsuite" for suite in suites), "Invalid runner JUnit suites")
    names = []
    for suite in suites:
        cases = suite.findall("testcase")
        require(cases and suite.get("tests") == str(len(cases))
                and all(suite.get(field, "0") == "0" for field in ("skipped", "failures", "errors"))
                and all(child.tag == "testcase" or junit_annotation(child) for child in suite),
                "Runner JUnit totals are missing, skipped, or failed")
        for case in cases:
            require(all(junit_annotation(child) for child in case),
                    "Required runner case failed, was skipped, or contains unsupported markup")
            names.append(case.get("name"))
    if root.tag == "testsuites":
        require(root.get("tests", str(len(names))) == str(len(names))
                and all(root.get(field, "0") == "0" for field in ("skipped", "failures", "errors")),
                "Runner JUnit aggregate totals disagree")
    require(len(names) == len(required) and set(names) == set(required),
            "Runner JUnit does not contain the exact required executed cases")
    return list(required)


def coverage_items(entries, metric):
    require(isinstance(entries, list), "Invalid backend coverage entries")
    if metric == "line":
        require(all(type(entry) is int and entry > 0 for entry in entries), "Invalid backend coverage lines")
        items = set(entries)
    else:
        require(all(isinstance(entry, list) and len(entry) == 2
                    and all(type(line) is int and line != 0 for line in entry) for entry in entries),
                "Invalid backend coverage branches")
        items = {tuple(entry) for entry in entries}
    require(len(items) == len(entries), "Duplicate backend coverage entries")
    return items


def staging_coverage(report, requirements):
    require(isinstance(report, dict) and isinstance(report.get("totals"), dict)
            and isinstance(report.get("meta"), dict) and report["meta"].get("branch_coverage") is True
            and report["meta"].get("format") == requirements["coverage_format"]
            and isinstance(report.get("files"), dict),
            "Invalid backend coverage report")
    files = {path.replace("\\", "/"): records for path, records in report["files"].items()}
    require(len(files) == len(report["files"]) and files.keys() == set(requirements["coverage_files"])
            and all(isinstance(row, dict) for row in files.values()), "Backend coverage omits required source files")
    coverage = {}
    for name, hits_key, total_key, executed_field, missing_field in (
        ("line", "covered_lines", "num_statements", "executed_lines", "missing_lines"),
        ("branch", "covered_branches", "num_branches", "executed_branches", "missing_branches"),
    ):
        hits, misses = 0, 0
        for records in files.values():
            executed = coverage_items(records.get(executed_field), name)
            missing = coverage_items(records.get(missing_field), name)
            require(executed.isdisjoint(missing), "Backend coverage contains conflicting entries")
            hits += len(executed)
            misses += len(missing)
        total = hits + misses
        require(total > 0 and json_bytes([hits, total]) == json_bytes([
            report["totals"].get(hits_key), report["totals"].get(total_key),
        ]), "Backend coverage totals disagree with per-file execution records")
        require(100 * hits >= total * requirements["coverage_floors"][name],
                f"Backend {name} coverage falls below trusted policy")
        coverage[name] = {"covered": hits, "total": total}
    return coverage


def frame_measurements(report, candidate, requirements, approved_baseline):
    require(isinstance(report, dict) and report.keys() == {"baseline", "candidate"},
            "Expected paired frame samples")
    baseline, measured = report["baseline"], report["candidate"]
    require(isinstance(baseline, dict) and baseline.keys() == {"commit", "environment", "samples_us"}
            and valid_hash(baseline["commit"], 40) and baseline["commit"] != candidate["commit"]
            and isinstance(measured, dict)
            and measured.keys() == {"identity", "environment", "samples_us"}
            and measured["identity"] == candidate,
            "Frame evidence is not bound to the candidate")
    require(approved_baseline is not None and baseline["commit"] == approved_baseline["commit"]
            and hashlib.sha256(json_bytes(baseline)).hexdigest() == approved_baseline["frame_samples_sha256"],
            "Frame comparator differs from the approved performance baseline")
    environment = measured["environment"]
    require(isinstance(environment, dict) and set(environment) == {
        "target", "device", "os", "fixture", "build_mode", "refresh_hz", "frame_metric",
    } and baseline["environment"] == environment
            and environment["target"] == "physical-android" and environment["build_mode"] == "release"
            and type(environment["refresh_hz"]) is int and environment["refresh_hz"] == requirements["refresh_hz"]
            and environment["fixture"] == requirements["fixture"]
            and environment["frame_metric"] == requirements["frame_metric"]
            and all(isinstance(environment[key], str) and 0 < len(environment[key].strip()) <= 128
                    for key in ("device", "os")), "Frame sample environments do not meet policy")

    summaries = {}
    for kind, row in report.items():
        values = row["samples_us"]
        require(isinstance(values, list) and len(values) == requirements["samples"]
                and all(type(value) is int and 0 < value <= 30_000_000 for value in values),
                "Invalid or incomplete frame samples")
        summaries[kind] = {"median_us": statistics.median(values),
                           "p95_us": sorted(values)[math.ceil(len(values) * 0.95) - 1]}
    before, after = summaries["baseline"], summaries["candidate"]
    require(all(value <= requirements["frame_budget_us"] for value in after.values()),
            "Measured performance exceeds the trusted frame budget")
    require(not all(
        after[metric] > max(before[metric] * (1 + requirements["relative_regression_percent"] / 100),
                            before[metric] + requirements["absolute_regression_us"])
        for metric in before
    ), "Measured performance regresses against the trusted paired budget")
    return summaries


def verify_raw(gate, raw, candidate, read_json, approved_baseline):
    requirements = HYBRID_REQUIREMENTS[gate]
    names = requirements["files"]
    require(raw.keys() == set(names), "Missing or unexpected raw runner artifacts")
    cases = passing_cases(raw[names[0]], requirements["test_cases"])
    if gate == "staging":
        return {"test_cases": cases,
                "coverage": staging_coverage(read_json(raw[names[1]]), requirements)}
    return {"test_cases": cases,
            "frames": frame_measurements(read_json(raw[names[1]]), candidate, requirements, approved_baseline)}
