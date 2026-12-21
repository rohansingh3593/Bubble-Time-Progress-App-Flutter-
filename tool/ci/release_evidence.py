"""Check the shape and checkout binding of a sanitized release qualification report."""

import hashlib
import json
import os
import re
from pathlib import Path

from production_release import MAX_CODE, PACKAGE, json_bytes, tag_for, valid_hash, version_parts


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


def artifact_name(evidence, checkout_sha):
    if (not isinstance(evidence, dict) or evidence.keys() != {"schema", "gate", "candidate", "report"}
            or type(evidence["schema"]) is not int or evidence["schema"] != 1):
        raise ValueError("Invalid evidence envelope")
    candidate = evidence["candidate"]
    if (not isinstance(candidate, dict) or candidate.keys() != {
            "commit", "application_id", "apk_sha256", "signer_sha256", "tag", "version_name", "version_code",
        } or candidate["application_id"] != PACKAGE or candidate["commit"] != checkout_sha
            or not valid_hash(candidate["commit"], 40) or not valid_hash(candidate["apk_sha256"], 64)
            or not valid_hash(candidate["signer_sha256"], 64) or type(candidate["version_code"]) is not int
            or not 0 < candidate["version_code"] <= MAX_CODE):
        raise ValueError("Candidate metadata does not match the release checkout")
    version_parts(candidate["version_name"])
    if candidate["tag"] != tag_for(candidate["version_name"]):
        raise ValueError("Candidate tag disagrees with the reserved version name")
    gate, report = evidence["gate"], evidence["report"]
    if not isinstance(gate, str) or not isinstance(report, dict):
        raise ValueError("Invalid qualification gate or report")
    name = f"release-qualification-{gate}-{candidate['apk_sha256']}"
    if gate == "historical-upgrades":
        if (report.get("kind") != "historical-production" or report.get("candidate") != candidate
                or not report.get("historical_apks") or not report.get("scenarios")):
            raise ValueError("Historical qualification requires a candidate-bound production receipt")
        return f"{name}-{hashlib.sha256(json_bytes(report)).hexdigest()}"
    else:
        checks = report.get("checks")
        digests = report.get("source_reports_sha256")
        if (gate not in CHECKS or report.keys() != {"checks", "source_reports_sha256"}
                or not isinstance(checks, dict) or checks.keys() != CHECKS[gate]
                or any(passed is not True for passed in checks.values())
                or not isinstance(digests, list) or not 1 <= len(digests) <= 32
                or not all(isinstance(digest, str) and re.fullmatch(r"[0-9a-f]{64}", digest)
                           for digest in digests)):
            raise ValueError("A passing result and archived report digests are required for every gate check")
    return name


def main():
    try:
        evidence = json.loads(os.environ["RELEASE_EVIDENCE"])
        name = artifact_name(evidence, os.environ["GITHUB_SHA"])
    except (KeyError, TypeError, ValueError):
        raise SystemExit("Release evidence rejected. Verify the candidate, gate and report schema.") from None
    path = Path(os.environ["RUNNER_TEMP"]) / "qualification.json"
    path.write_text(json.dumps(evidence, sort_keys=True, indent=2) + "\n", encoding="utf-8")
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        print(f"artifact={name}", file=output)


if __name__ == "__main__":
    main()
