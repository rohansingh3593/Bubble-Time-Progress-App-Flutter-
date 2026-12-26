"""Validate and retain source reports for the exact staged production APK."""

import base64
import hashlib
import io
import json
import math
import os
import re
import zipfile
from datetime import datetime, timezone
from http.client import HTTPException
from pathlib import Path

from production_release import (
    EVIDENCE_WORKFLOW, MAX_CODE, PACKAGE, QUALIFICATION_GATES, GitHub, json_bytes, main_workflow,
    positive_id, require, tag_for, valid_hash, version_parts,
)
from qualification_policy import (
    CHECKS, HYBRID_REQUIREMENTS, MANUAL_ROLES, MAX_AGE, MAX_REPORT_BYTES, policy_bytes, verify_raw,
)


ARCHIVE_BRANCH = "android-release-evidence"
REVIEW_ENVIRONMENT = "release-evidence-review"
SOURCE_FILE = "source-report.json"
RECEIPT_FILE = "qualification.json"
MAX_ZIP_BYTES = MAX_REPORT_BYTES * (1 + max(len(rule["files"]) for rule in HYBRID_REQUIREMENTS.values())) + 16 * 1024
RECEIPT_SCHEMA = 3


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def unique_object(items):
    result = dict(items)
    require(len(result) == len(items), "Duplicate JSON keys in qualification evidence")
    return result


def read_json(data):
    return json.loads(data, object_pairs_hook=unique_object)


def timestamp(value):
    require(isinstance(value, str) and 0 < len(value) <= 35, "Missing evidence timestamp")
    parsed = datetime.fromisoformat(value)
    require(parsed.utcoffset() is not None, "Evidence timestamp must include its timezone")
    return parsed.astimezone(timezone.utc)


def validate_candidate(candidate, checkout_sha):
    require(isinstance(candidate, dict) and candidate.keys() == {
        "commit", "application_id", "apk_sha256", "signer_sha256", "tag", "version_name", "version_code",
    } and candidate["application_id"] == PACKAGE and candidate["commit"] == checkout_sha
            and valid_hash(candidate["commit"], 40) and valid_hash(candidate["apk_sha256"], 64)
            and valid_hash(candidate["signer_sha256"], 64) and type(candidate["version_code"]) is int
            and 0 < candidate["version_code"] <= MAX_CODE,
            "Candidate metadata does not match the release checkout")
    version_parts(candidate["version_name"])
    require(candidate["tag"] == tag_for(candidate["version_name"]), "Candidate tag disagrees with its reserved version")


def artifact_name(gate, candidate, historical_digest):
    name = f"release-qualification-{gate}-{candidate['apk_sha256']}"
    return f"{name}-{historical_digest}" if gate == "historical-upgrades" else name


def validate_assertion(assertion):
    require(isinstance(assertion, dict) and assertion.keys() == {"name", "operator", "actual", "expected"}
            and isinstance(assertion["name"], str) and 0 < len(assertion["name"]) <= 120,
            "Expected a named test assertion with actual and expected values")
    actual, expected, operator = assertion["actual"], assertion["expected"], assertion["operator"]
    numeric = all(type(value) is int or (type(value) is float and math.isfinite(value))
                  for value in (actual, expected))
    valid = False
    if operator == "eq":
        valid = ((numeric or (type(actual) is type(expected) and type(actual) in (bool, str)))
                 and actual == expected)
    elif operator == "lte":
        valid = numeric and actual <= expected
    elif operator == "gte":
        valid = numeric and actual >= expected
    require(valid, "An underlying qualification assertion failed")


def report_identity(report, checkout_sha, now, metadata):
    candidate = report["candidate"]
    validate_candidate(candidate, checkout_sha)
    require(metadata is None or candidate == metadata, "Source report belongs to a different staged APK")
    started, finished = timestamp(report["started_at"]), timestamp(report["finished_at"])
    require(now - MAX_AGE <= started <= finished <= now, "Qualification source report is expired or has future timestamps")
    return candidate, started, finished


def validate_report(data, gate, checkout_sha, now, *, metadata=None, historical_digest=None):
    require(0 < len(data) <= MAX_REPORT_BYTES, "Missing or oversized qualification source report")
    report = read_json(data)
    fields = {"schema", "gate", "candidate", "runner", "started_at", "finished_at", "cases"}
    if gate == "historical-upgrades":
        fields.add("historical_receipt")
    require(isinstance(report, dict) and report.keys() == fields and type(report["schema"]) is int
            and report["schema"] == 2 and report["gate"] == gate and gate in MANUAL_ROLES
            and isinstance(report["runner"], str) and 0 < len(report["runner"].strip()) <= 256,
            "Invalid qualification source report")
    candidate, started, finished = report_identity(report, checkout_sha, now, metadata)
    cases = report["cases"]
    require(isinstance(cases, dict) and cases, "Qualification source report has no test results")
    if gate == "historical-upgrades":
        historical = report["historical_receipt"]
        require(isinstance(historical, dict) and type(historical.get("schema")) is int and historical["schema"] == 1
                and historical.get("kind") == "historical-production" and historical.get("candidate") == candidate
                and historical.get("historical_apks") and isinstance(historical.get("scenarios"), dict)
                and historical["scenarios"].keys() == cases.keys(), "Historical report must bind every genuine APK scenario")
        digest = sha256(json_bytes(historical))
        require(historical_digest is None or digest == historical_digest, "Historical source differs from the approved receipt")
        for name, case in cases.items():
            require(historical["scenarios"][name]["report_sha256"] == sha256(json_bytes(case)),
                    "Historical scenario source checksum differs from the receipt")
    else:
        require(cases.keys() == CHECKS[gate], "Source report is missing required qualification test cases")
        digest = None
    for case in cases.values():
        require(isinstance(case, dict) and case.keys() == {"result", "assertions", "observations"}
                and case["result"] == "passed" and isinstance(case["assertions"], list)
                and case["assertions"] and isinstance(case["observations"], str) and case["observations"].strip(),
                "A mandatory qualification test failed or lacks source observations")
        for assertion in case["assertions"]:
            validate_assertion(assertion)
    return candidate, digest, (started, finished)


def validate_hybrid_report(data, raw, gate, checkout_sha, now, policy_digest, execution, *, metadata=None,
                           approved_baseline=None):
    require(0 < len(data) <= MAX_REPORT_BYTES, "Missing or oversized qualification source report")
    report = read_json(data)
    require(isinstance(report, dict) and report.keys() == {
        "schema", "gate", "candidate", "runner", "started_at", "finished_at",
        "policy_sha256", "execution", "raw_sha256", "summary",
    } and type(report["schema"]) is int and report["schema"] == 3 and report["gate"] == gate
            and report["runner"] == HYBRID_REQUIREMENTS[gate]["runner"],
            "Invalid hybrid qualification report schema or execution environment")
    candidate, started, finished = report_identity(report, checkout_sha, now, metadata)
    require(report["policy_sha256"] == policy_digest, "Qualification report uses a different trusted policy")
    require(json_bytes(report["execution"]) == json_bytes(execution),
            "Qualification execution differs from the authenticated workflow run")
    require(report["raw_sha256"] == {name: sha256(contents) for name, contents in raw.items()},
            "Raw runner report checksum differs from the source report")
    require(json_bytes(report["summary"]) == json_bytes(verify_raw(gate, raw, candidate, read_json, approved_baseline)),
            "Qualification summary disagrees with raw runner output")
    return candidate, started, finished


def producer_policy(raw):
    policy = read_json(raw)
    require(isinstance(policy, dict) and {"manual", "automated"} <= policy.keys()
            and policy.keys() <= {"manual", "automated", "performance_baseline"}
            and isinstance(policy["manual"], dict) and isinstance(policy["automated"], dict)
            and policy["manual"].keys() <= set(MANUAL_ROLES.values())
            and policy["automated"].keys() <= HYBRID_REQUIREMENTS.keys(),
            "Invalid Android qualification producer policy")
    for producers in policy["manual"].values():
        require(isinstance(producers, list) and all(positive_id(actor) for actor in producers),
                "Expected authorized GitHub user IDs for manual evidence")
    for workflows in policy["automated"].values():
        require(isinstance(workflows, list) and all(
            isinstance(path, str) and re.fullmatch(r"\.github/workflows/[\w.-]+\.ya?ml", path)
            and path != EVIDENCE_WORKFLOW for path in workflows),
            "Expected approved GitHub workflow paths for automated evidence")
    baseline = policy.get("performance_baseline")
    if "performance_baseline" in policy or policy["automated"].get("performance"):
        require(isinstance(baseline, dict) and baseline.keys() == {"commit", "frame_samples_sha256"}
                and valid_hash(baseline["commit"], 40) and valid_hash(baseline["frame_samples_sha256"], 64),
                "Configure an approved performance baseline commit and raw frame samples digest")
    return policy


def archive_report(github, gate, checkout_sha, commit):
    require(valid_hash(commit, 40), "Expected a full qualification report archive commit")
    branch = github.request("GET", f"/branches/{ARCHIVE_BRANCH}")
    tip = branch["commit"]["sha"]
    require(branch["protected"] is True and valid_hash(tip, 40), "Qualification report archive must be protected")
    if commit != tip:
        comparison = github.request("GET", f"/compare/{commit}...{tip}?per_page=1")
        require(comparison["status"] == "ahead", "Qualification report commit is outside the protected archive")
    path = f"qualification/{checkout_sha}/{gate}.json"
    file = github.request("GET", f"/contents/{path}?ref={commit}")
    require(file["type"] == "file" and file["path"] == path and file["encoding"] == "base64"
            and type(file["size"]) is int and 0 < file["size"] <= MAX_REPORT_BYTES
            and len(file["content"]) <= 2 * MAX_REPORT_BYTES, "Missing or oversized archived source report")
    data = base64.b64decode(file["content"].replace("\n", ""), validate=True)
    require(len(data) == file["size"], "Archived qualification source report is incomplete")
    return data


def artifact_records(github, artifact, artifact_id, checkout_sha, now, names):
    run = artifact["workflow_run"]
    digest = artifact.get("digest")
    require(artifact["id"] == artifact_id and artifact["expired"] is False
            and type(artifact["size_in_bytes"]) is int and 0 < artifact["size_in_bytes"] <= MAX_ZIP_BYTES
            and isinstance(digest, str) and digest.startswith("sha256:") and valid_hash(digest[7:], 64)
            and run["repository_id"] == run["head_repository_id"] and run["head_sha"] == checkout_sha
            and run["head_branch"] == "main" and positive_id(run["id"])
            and now - MAX_AGE <= timestamp(artifact["created_at"]) <= now,
            "Qualification artifact is missing, expired, oversized, or for a different candidate")
    archive = github.download_artifact(artifact_id, MAX_ZIP_BYTES)
    require(len(archive) == artifact["size_in_bytes"] and sha256(archive) == digest[7:],
            "Qualification artifact checksum differs from the downloaded archive")
    try:
        with zipfile.ZipFile(io.BytesIO(archive)) as bundle:
            members = bundle.infolist()
            require(len(members) == len(names) and {member.filename for member in members} == names,
                    "Qualification artifact lacks exactly the expected source files")
            require(all(not member.is_dir() and 0 < member.file_size <= MAX_REPORT_BYTES for member in members),
                    "Qualification artifact contains an invalid source file")
            return {member.filename: bundle.read(member) for member in members}
    except (zipfile.BadZipFile, RuntimeError, NotImplementedError) as error:
        raise ValueError("Invalid qualification artifact ZIP") from error


def verified_run(github, run_id, checkout_sha, paths):
    require(positive_id(run_id) and paths, "Qualification source has no approved workflow identity")
    run = github.request("GET", f"/actions/runs/{run_id}")
    require(run["id"] == run_id and type(run["run_attempt"]) is int and run["run_attempt"] == 1
            and run["head_sha"] == checkout_sha and run["status"] == "completed" and run["conclusion"] == "success"
            and any(main_workflow(run, path) for path in paths) and positive_id(run["actor"]["id"]),
            "Qualification source or intake did not complete in an approved first workflow attempt")
    return run


def load_source(github, gate, checkout_sha, source, submitter_id, policy, now):
    require(isinstance(source, dict), "Missing qualification source reference")
    if source.keys() == {"archive_commit"}:
        require(gate in MANUAL_ROLES, "This qualification gate requires authenticated hybrid runner output")
        require(positive_id(submitter_id) and submitter_id in policy["manual"].get(MANUAL_ROLES[gate], []),
                "Unauthorized manual qualification producer")
        return archive_report(github, gate, checkout_sha, source["archive_commit"]), submitter_id, None, {}
    require(source.keys() == {"artifact_id", "artifact_sha256"} and positive_id(source["artifact_id"])
            and valid_hash(source["artifact_sha256"], 64), "Invalid automated qualification source reference")
    require(gate in HYBRID_REQUIREMENTS, "This qualification gate requires manual review of archived evidence")
    artifact_id = source["artifact_id"]
    artifact = github.request("GET", f"/actions/artifacts/{artifact_id}")
    require(artifact["digest"] == "sha256:" + source["artifact_sha256"],
            "Automated source artifact checksum differs from the reviewed reference")
    run = verified_run(github, artifact["workflow_run"]["id"], checkout_sha, policy["automated"].get(gate, []))
    records = artifact_records(github, artifact, artifact_id, checkout_sha, now,
                               {SOURCE_FILE, *HYBRID_REQUIREMENTS[gate]["files"]})
    return records.pop(SOURCE_FILE), run["actor"]["id"], (artifact, run), records


def verify_source(github, gate, checkout_sha, source, submitter_id, policy, now, **expected):
    data, producer, origin, raw = load_source(github, gate, checkout_sha, source, submitter_id, policy, now)
    policy_digest = sha256(policy_bytes(gate, policy))
    if origin is None:
        candidate, digest, (_, finished) = validate_report(data, gate, checkout_sha, now, **expected)
        return data, producer, candidate, digest, finished, {"mode": "manual", "policy_sha256": policy_digest}
    artifact, run = origin
    workflow = next(path for path in policy["automated"][gate] if main_workflow(run, path))
    execution = {"workflow": workflow, "run_id": run["id"], "attempt": run["run_attempt"]}
    candidate, started, finished = validate_hybrid_report(
        data, raw, gate, checkout_sha, now, policy_digest, execution, metadata=expected.get("metadata"),
        approved_baseline=policy.get("performance_baseline"),
    )
    require(artifact["name"] == f"release-source-{gate}-{candidate['apk_sha256']}"
            and timestamp(run["created_at"]) <= started <= finished <= timestamp(artifact["created_at"]),
            "Automated source report does not match its workflow execution")
    provenance = {"mode": "hybrid", "policy_sha256": policy_digest, "execution": execution,
                  "raw_sha256": {name: sha256(contents) for name, contents in raw.items()}}
    return data, producer, candidate, None, finished, provenance


def independent_review(github, run_id, source_digest, submitter, producer):
    approvals = github.request("GET", f"/actions/runs/{run_id}/approvals")
    for review in approvals:
        reviewer = review["user"]["id"]
        if (review["state"] == "approved" and positive_id(reviewer) and reviewer not in {submitter, producer}
                and isinstance(review["comment"], str) and review["comment"].strip() == f"approve sha256:{source_digest}"
                and any(env["name"].lower() == REVIEW_ENVIRONMENT for env in review["environments"])):
            return reviewer
    raise ValueError("Independent evidence review must approve the exact source report SHA-256")


def verify_qualification_artifact(github, gate, row, metadata, historical_digest, policy, now):
    artifact_id = row["artifact_id"]
    artifact = github.request("GET", f"/actions/artifacts/{artifact_id}")
    require(artifact["name"] == artifact_name(gate, metadata, historical_digest)
            and artifact["digest"] == "sha256:" + row["artifact_sha256"],
            f"Release qualification artifact for {gate} differs from the approved candidate")
    run_id = artifact["workflow_run"]["id"]
    run = verified_run(github, run_id, metadata["commit"], [EVIDENCE_WORKFLOW])
    records = artifact_records(github, artifact, artifact_id, metadata["commit"], now, {RECEIPT_FILE, SOURCE_FILE})
    receipt = read_json(records[RECEIPT_FILE])
    require(isinstance(receipt, dict) and receipt.keys() == {
        "schema", "gate", "candidate", "source", "source_sha256", "intake_run_id", "producer_id", "reviewer_id",
        "review_verified_at", "provenance",
    } and type(receipt["schema"]) is int and receipt["schema"] == RECEIPT_SCHEMA
            and receipt["gate"] == gate and receipt["candidate"] == metadata and receipt["intake_run_id"] == run_id,
            "Qualification artifact does not contain a verified candidate receipt")
    require(timestamp(run["created_at"]) <= timestamp(receipt["review_verified_at"])
            <= timestamp(artifact["created_at"]), "Qualification review has an invalid verification timestamp")
    source_sha = sha256(records[SOURCE_FILE])
    require(source_sha == receipt["source_sha256"], "Retained source report checksum differs from the intake receipt")
    actor = run["actor"]["id"]
    data, producer, _, _, finished, provenance = verify_source(
        github, gate, metadata["commit"], receipt["source"], actor, policy, now,
        metadata=metadata, historical_digest=historical_digest,
    )
    require(data == records[SOURCE_FILE] and producer == receipt["producer_id"]
            and finished <= timestamp(run["created_at"]),
            "Retained source report or producer differs from the approved evidence")
    require(json_bytes(provenance) == json_bytes(receipt["provenance"]),
            "Qualification provenance differs from the current trusted policy or runner")
    reviewer = independent_review(github, run_id, source_sha, actor, producer)
    require(reviewer == receipt["reviewer_id"], "Qualification reviewer differs from the verified receipt")


def main():
    try:
        gate, checkout_sha = os.environ["EVIDENCE_GATE"], os.environ["GITHUB_SHA"]
        require(gate in QUALIFICATION_GATES and valid_hash(checkout_sha, 40), "Invalid gate or release commit")
        archive = os.environ["REPORT_ARCHIVE_COMMIT"]
        artifact = os.environ["SOURCE_ARTIFACT_ID"]
        artifact_sha = os.environ["SOURCE_ARTIFACT_SHA256"]
        require((archive and not artifact and not artifact_sha) or (not archive and artifact and artifact_sha),
                "Select exactly one archived manual report or automated source artifact")
        source = {"archive_commit": archive} if archive else {"artifact_id": int(artifact), "artifact_sha256": artifact_sha}
        policy = producer_policy(os.environ["ANDROID_QUALIFICATION_PRODUCERS"])
        github = GitHub()
        now = datetime.now(timezone.utc)
        run_id, actor = int(os.environ["GITHUB_RUN_ID"]), int(os.environ["GITHUB_ACTOR_ID"])
        require(positive_id(run_id) and positive_id(actor) and os.environ["GITHUB_RUN_ATTEMPT"] == "1",
                "Invalid qualification intake workflow identity")
        intake = github.request("GET", f"/actions/runs/{run_id}")
        require(intake["id"] == run_id and intake["run_attempt"] == 1 and intake["head_sha"] == checkout_sha
                and intake["actor"]["id"] == actor and main_workflow(intake, EVIDENCE_WORKFLOW),
                "Intake must run on its exact protected main workflow revision")
        data, producer, candidate, digest, finished, provenance = verify_source(
            github, gate, checkout_sha, source, actor, policy, now,
        )
        require(finished <= timestamp(intake["created_at"]), "Source report must finish before the intake is dispatched")
        source_sha = sha256(data)
        reviewer = independent_review(github, run_id, source_sha, actor, producer)
        folder = Path(os.environ["RUNNER_TEMP"]) / "release-evidence"
        folder.mkdir()
        (folder / SOURCE_FILE).write_bytes(data)
        (folder / RECEIPT_FILE).write_bytes(json_bytes({
            "schema": RECEIPT_SCHEMA, "gate": gate, "candidate": candidate, "source": source, "source_sha256": source_sha,
            "intake_run_id": run_id, "producer_id": producer, "reviewer_id": reviewer,
            "review_verified_at": datetime.now(timezone.utc).isoformat(timespec="seconds"), "provenance": provenance,
        }))
        with Path(os.environ["GITHUB_OUTPUT"]).open("a", encoding="utf-8") as output:
            print(f"artifact={artifact_name(gate, candidate, digest)}", file=output)
    except (KeyError, TypeError, OSError, ValueError, HTTPException) as error:
        raise SystemExit(f"Release evidence rejected: {error}") from None


if __name__ == "__main__":
    main()
