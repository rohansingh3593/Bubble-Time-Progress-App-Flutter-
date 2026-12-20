"""Validate and archive non-sensitive synthetic Android QA results."""

import argparse
import hashlib
import json
from pathlib import Path
import re
import sys


STAGES = {"A": 101, "B": 102, "C": 103}
SEQUENCES = {"consecutive": ("A", "B", "C"), "direct-offline": ("A", "C")}
CATEGORIES = {
    "tasks", "completed_tasks", "subtasks", "nested_subtasks", "magic_todo",
    "journals_and_drafts", "journey", "productivity", "rank", "rewards",
    "instructions", "habit_and_streak_records", "mottos", "profile",
    "settings", "attachments", "pending_sync", "cloud_account",
    "unknown_legacy_records",
}
PAYLOAD_FIELDS = {
    "schema", "before_schema", "content_sha256", "counts",
    "secure_credential_verified",
}


def sha256_string(value):
    return isinstance(value, str) and bool(re.fullmatch(r"[0-9a-f]{64}", value))


def record(path, stage, boot, apk):
    payload = json.load(sys.stdin)
    if not isinstance(payload, dict) or payload.keys() != PAYLOAD_FIELDS:
        raise ValueError("Unexpected fixture payload fields.")
    counts = payload["counts"]
    if (
        payload["schema"] != (4 if stage == "A" else 5)
        or payload["before_schema"] != 4
        or payload["secure_credential_verified"] is not True
        or not sha256_string(payload["content_sha256"])
        or not isinstance(counts, dict)
        or counts.keys() != CATEGORIES
        or any(type(value) is not int or value <= 0 for value in counts.values())
        or counts["tasks"] < 1500
        or counts["attachments"] != 3
        or counts["pending_sync"] < 2
    ):
        raise ValueError("Fixture schema, integrity, or minimum data coverage failed.")
    with apk.open("rb") as source:
        digest = hashlib.file_digest(source, "sha256").hexdigest()
    with path.open("a", encoding="utf-8") as output:
        output.write(json.dumps({
            "stage": stage,
            "cold_launch": boot,
            "version_name": f"0.0.{STAGES[stage]}",
            "version_code": STAGES[stage],
            "apk_sha256": digest,
            **payload,
        }) + "\n")


def finish(checks, sequence, commit, signer, report, android_api, source_state="checkout", wrong_signer=""):
    if not re.fullmatch(r"[0-9a-f]{40}", commit) or not sha256_string(signer.lower()):
        raise ValueError("Invalid synthetic APK provenance.")
    receipts = [json.loads(line) for line in checks.read_text(encoding="utf-8").splitlines()]
    if wrong_signer and (
        sequence != "consecutive"
        or not sha256_string(wrong_signer.lower())
        or signer.lower() == wrong_signer.lower()
    ):
        raise ValueError("Invalid incompatible signer provenance.")
    boots = {"A": (1,), "B": (1, 2, 3, 4) if wrong_signer else (1, 2, 3), "C": (1, 2, 3)}
    expected = [
        (stage, boot)
        for stage in SEQUENCES[sequence]
        for boot in boots[stage]
    ]
    if [(receipt["stage"], receipt["cold_launch"]) for receipt in receipts] != expected:
        raise ValueError("Required cold launches are missing or out of order.")
    baseline = receipts[0]
    if any(
        receipt["content_sha256"] != baseline["content_sha256"]
        or receipt["counts"] != baseline["counts"]
        for receipt in receipts[1:]
    ):
        raise ValueError("Synthetic content differs from the pre-upgrade manifest.")
    report.write_text(json.dumps({
        "format_version": 1,
        "evidence_kind": "synthetic",
        "sequence": sequence,
        "package_id": "com.example.momentum.upgrade",
        "commit_sha": commit,
        "source_state": source_state,
        "android_api": android_api,
        "signer_sha256": signer.lower(),
        "rejected_signer_sha256": wrong_signer.lower() if wrong_signer else None,
        "same_installation": True,
        "offline": sequence == "direct-offline",
        "result": "pass",
        "checks": receipts,
    }, indent=2) + "\n", encoding="utf-8")


def failure(checks, sequence, commit, source_state, report):
    receipts = [json.loads(line) for line in checks.read_text(encoding="utf-8").splitlines()]
    report.write_text(json.dumps({
        "format_version": 1,
        "evidence_kind": "synthetic",
        "sequence": sequence,
        "package_id": "com.example.momentum.upgrade",
        "commit_sha": commit,
        "source_state": source_state,
        "result": "fail",
        "checks": receipts,
    }, indent=2) + "\n", encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    check = commands.add_parser("record")
    check.add_argument("path", type=Path)
    check.add_argument("stage", choices=STAGES)
    check.add_argument("boot", type=int)
    check.add_argument("apk", type=Path)
    assemble = commands.add_parser("finish")
    assemble.add_argument("checks", type=Path)
    assemble.add_argument("sequence", choices=SEQUENCES)
    assemble.add_argument("commit")
    assemble.add_argument("signer")
    assemble.add_argument("report", type=Path)
    assemble.add_argument("--source-state", choices=("checkout", "working-tree"), required=True)
    assemble.add_argument("--android-api", type=int, required=True)
    assemble.add_argument("--wrong-signer", default="")
    failed = commands.add_parser("failure")
    failed.add_argument("checks", type=Path)
    failed.add_argument("sequence", choices=SEQUENCES)
    failed.add_argument("commit")
    failed.add_argument("source_state", choices=("checkout", "working-tree"))
    failed.add_argument("report", type=Path)
    args = parser.parse_args()
    try:
        if args.command == "record":
            record(args.path, args.stage, args.boot, args.apk)
        elif args.command == "finish":
            finish(args.checks, args.sequence, args.commit, args.signer, args.report,
                   args.android_api, args.source_state, args.wrong_signer)
        else:
            failure(args.checks, args.sequence, args.commit, args.source_state, args.report)
    except (OSError, ValueError, KeyError, TypeError) as error:
        parser.exit(1, f"Synthetic QA receipt failed: {error}\n")


if __name__ == "__main__":
    main()
