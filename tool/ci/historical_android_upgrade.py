"""Collect read-only APK and synthetic fixture evidence for historical Android QA."""

import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import tempfile

from android_upgrade_receipt import CATEGORIES, sha256_string
from verify_apk import PRODUCTION_PACKAGE


HISTORICAL_CATEGORIES = CATEGORIES | {"deletion_markers", "sync_metadata"}
COMMON_CHECKS = {"storage_readback", "credential_behavior", "schema_transition_reviewed"}
SCENARIO_CHECKS = {
    "offline": {"no_default_network_during_install_and_launch"},
    "pending-sync": {"pending_changes_and_deletions_preserved_before_reconnect"},
    "interrupted-restart": {"migration_interrupted", "retry_recovered_from_verified_snapshot"},
    "staging-sync": {"staging_reconnect_and_convergence", "no_duplicate_or_replayed_write"},
    "low-storage": {"controlled_storage_failure", "previous_installation_readable", "retry_after_space_recovered"},
    "incompatible-signing": {"android_rejected_incompatible_signer", "previous_installation_readable"},
    "incompatible-package": {"different_package_rejected_as_update", "previous_installation_readable"},
}


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def scenario_sources(inventory):
    """Return the exact source APK sequence for each required historical exercise."""
    oldest = inventory[0]["apk_sha256"]
    intermediate, previous = (source["apk_sha256"] for source in inventory[-2:])
    paths = {
        "oldest-to-candidate": [oldest], "previous-to-candidate": [previous],
        "consecutive": [intermediate, previous], "skipped": [intermediate],
        "offline": [previous], "pending-sync": [previous],
        "large-with-attachments": [previous], "interrupted-restart": [previous],
        "staging-sync": [previous], "low-storage": [previous],
        "incompatible-signing": [previous], "incompatible-package": [previous],
    }
    for source in inventory:
        if source["apk_sha256"] not in {oldest, intermediate, previous}:
            paths[f"direct-{source['version_code']}"] = [source["apk_sha256"]]
    return paths


def read_json(path):
    def unique_object(pairs):
        result = {}
        for key, value in pairs:
            require(key not in result, "JSON contains duplicate keys")
            result[key] = value
        return result

    return json.loads(path.read_text(encoding="utf-8-sig"), object_pairs_hook=unique_object)


def canonical_json(value):
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False, allow_nan=False).encode()


def digest(value):
    return hashlib.sha256(canonical_json(value)).hexdigest()


def fixture_evidence(manifest):
    require(isinstance(manifest, dict) and manifest.keys() == {"schema", "records"},
            "Expected a records-by-category manifest and a physical schema version")
    schema, records = manifest["schema"], manifest["records"]
    require(type(schema) is int and schema >= 0 and isinstance(records, dict)
            and records.keys() == HISTORICAL_CATEGORIES,
            "Fixture manifest must account for all tracked categories")
    require(all(isinstance(category, dict) and all(key and isinstance(row, dict) and row
                                                  for key, row in category.items())
                for category in records.values()), "Fixture records must be keyed by stable IDs")
    require(records["tasks"] and all(sha256_string(row.get("sha256")) for row in records["attachments"].values()),
            "Fixture must include tasks and a verified digest for each attachment")
    return {"schema_version": schema, "data_sha256": digest(records),
            "counts": {name: len(category) for name, category in records.items()}}


def first_match(pattern, text, field):
    match = re.search(pattern, text, re.M)
    require(match, f"Android did not report {field}")
    return match[1].strip()


def capture(adb, serial, avd, manifest):
    require(re.fullmatch(r"emulator-[0-9]+", serial) and re.fullmatch(r"MomentumHistory[A-Za-z0-9_-]+", avd),
            "Specify a disposable MomentumHistory AVD and its emulator serial")
    command = [str(adb), "-s", serial]

    def query(*args):
        return subprocess.check_output([*command, *args], text=True, timeout=30).strip()

    name = query("emu", "avd", "name").splitlines()
    require(name and name[0] == avd and query("shell", "getprop", "sys.boot_completed") == "1",
            "ADB target does not match the named, fully booted disposable emulator")
    identity = query("shell", "dumpsys", "package", PRODUCTION_PACKAGE)
    first_install = first_match(r"\bfirstInstallTime=(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})\b",
                                identity, "the first install time")
    uid = first_match(r"^\s*(?:userId|appId)=(\d+)\s*$", identity, "the application UID")
    version = int(first_match(r"^\s*versionCode=(\d+)(?:\s|$)", identity, "the version code"))
    pid = query("shell", "pidof", PRODUCTION_PACKAGE)
    require(re.fullmatch(r"[1-9][0-9]*", pid), "Launch the installed APK and wait for it to finish reading storage")
    paths = query("shell", "pm", "path", PRODUCTION_PACKAGE).splitlines()
    require(len(paths) == 1 and re.fullmatch(r"package:/data/app/[A-Za-z0-9._/=~+-]+/base\.apk", paths[0]),
            "Expected the installed standalone production APK in Android's package directory")
    with tempfile.TemporaryDirectory() as directory:
        apk = Path(directory) / "installed.apk"
        subprocess.run([*command, "pull", paths[0].removeprefix("package:"), str(apk)],
                       check=True, capture_output=True, timeout=120)
        require(apk.stat().st_size > 0, "Unable to read the installed APK bytes from the QA emulator")
        with apk.open("rb") as source:
            apk_sha256 = hashlib.file_digest(source, "sha256").hexdigest()
    require(query("shell", "pidof", PRODUCTION_PACKAGE) == pid,
            "The application process changed while the checkpoint was collected")
    return {"evidence_kind": "historical-qa-checkpoint", "avd": avd,
            "android_api": int(query("shell", "getprop", "ro.build.version.sdk")),
            "installation": digest([serial, avd, first_install, uid]), "pid": int(pid),
            "version_code": version, "apk_sha256": apk_sha256, **fixture_evidence(manifest)}


def validate_inventory(candidate, inventory):
    require(isinstance(inventory, list) and len(inventory) >= 2,
            "Provide at least two verified distributed APKs in version order")
    require(candidate["application_id"] == PRODUCTION_PACKAGE and sha256_string(candidate["signer_sha256"])
            and sha256_string(candidate["apk_sha256"]) and type(candidate["version_code"]) is int
            and re.fullmatch(r"[0-9a-f]{40}", candidate["commit"]), "Candidate must be the verified release receipt")
    previous_code = 0
    digests = {candidate["apk_sha256"]}
    for row in inventory:
        require(row.keys() == {"version_name", "version_code", "application_id", "signer_sha256", "apk_sha256",
                              "schema_version", "provenance"} and row["application_id"] == PRODUCTION_PACKAGE
                and row["signer_sha256"] == candidate["signer_sha256"] and sha256_string(row["apk_sha256"])
                and row["apk_sha256"] not in digests and type(row["schema_version"]) is int
                and row["schema_version"] >= 0 and type(row["version_code"]) is int
                and previous_code < row["version_code"] < candidate["version_code"]
                and isinstance(row["provenance"], str) and 0 < len(row["provenance"]) <= 300
                and row["provenance"].isprintable(), "Invalid historical APK identity, order, or provenance")
        previous_code = row["version_code"]
        digests.add(row["apk_sha256"])


def assess_scenario(name, sources, candidate, inventory, checkpoints, checks, evidence_files):
    required = COMMON_CHECKS | SCENARIO_CHECKS.get(name, set())
    require(isinstance(checks, dict) and checks.keys() == required and all(value is True for value in checks.values()),
            f"{name}: required device observations are missing or failed")
    require(isinstance(evidence_files, dict) and evidence_files and all(sha256_string(value) for value in evidence_files.values()),
            f"{name}: no archived operator observations")
    if name in {"low-storage", "incompatible-signing", "incompatible-package"}:
        sources = [*sources, sources[-1]]  # Capture the still-readable source after the rejected attempt.
        rejected_attempt = True
    else:
        rejected_attempt = False
    restarts = len(checkpoints) - len(sources) - 1  # The first candidate launch is not a restart.
    require(restarts >= 2 and [row["apk_sha256"] for row in checkpoints] ==
            sources + [candidate["apk_sha256"]] * (restarts + 1), f"{name}: installed APK sequence or restarts differ")
    versions = {row["apk_sha256"]: row["version_code"] for row in [*inventory, candidate]}
    schemas = {row["apk_sha256"]: row["schema_version"] for row in inventory}
    baseline = checkpoints[0]
    candidate_schema = checkpoints[len(sources)]["schema_version"]
    prior_pid = 0
    for row in checkpoints:
        sha = row["apk_sha256"]
        require(row.keys() == {"evidence_kind", "avd", "android_api", "installation", "pid", "version_code",
                              "apk_sha256", "schema_version", "data_sha256", "counts"}
                and row["evidence_kind"] == "historical-qa-checkpoint" and row["version_code"] == versions[sha]
                and type(row["schema_version"]) is int and row["schema_version"] >= 0
                and row["schema_version"] == schemas.get(sha, candidate_schema)
                and re.fullmatch(r"MomentumHistory[A-Za-z0-9_-]+", row["avd"])
                and row["avd"] == baseline["avd"] and type(row["android_api"]) is int and row["android_api"] > 0
                and row["android_api"] == baseline["android_api"] and sha256_string(row["installation"])
                and row["installation"] == baseline["installation"] and type(row["pid"]) is int
                and row["pid"] > 0 and row["pid"] != prior_pid and sha256_string(row["data_sha256"])
                and row["data_sha256"] == baseline["data_sha256"] and row["counts"] == baseline["counts"],
                f"{name}: application identity, data, schema, or cold process readback differs")
        prior_pid = row["pid"]
    counts = baseline["counts"]
    require(isinstance(counts, dict) and counts.keys() == HISTORICAL_CATEGORIES
            and all(type(count) is int and count >= 0 for count in counts.values()) and counts["tasks"] > 0,
            f"{name}: fixture count coverage is missing")
    if name in {"pending-sync", "staging-sync"}:
        require(min(counts[key] for key in ("pending_sync", "deletion_markers", "sync_metadata")) > 0,
                f"{name}: no pending change, deletion marker, or sync metadata in the fixture")
    if name == "large-with-attachments":
        require(counts["tasks"] >= 1500 and counts["attachments"] >= 3,
                f"{name}: at least 1500 tasks and three attachments are required")
    report = {"scenario": name, "candidate": candidate, "checkpoints": checkpoints, "operator_checks": checks,
              "operator_observations_sha256": evidence_files}
    receipt = {"source_apk_sha256": sources[:-1] if rejected_attempt else sources, "passed": True,
               "cold_restarts": restarts, "before_data_sha256": baseline["data_sha256"],
               "after_data_sha256": checkpoints[-1]["data_sha256"], "report_sha256": digest(report)}
    return report, receipt


def assemble(candidate, inventory, config, output):
    validate_inventory(candidate, inventory)
    scenarios = scenario_sources(inventory)
    plan = read_json(config)
    require(isinstance(plan, dict) and plan.keys() == scenarios.keys(), "Historical scenario matrix is incomplete")
    reports = {}
    receipts = {}
    installations = set()
    for name, sources in scenarios.items():
        row = plan[name]
        require(row.keys() == {"checkpoints", "checks", "observations"}, f"{name}: unexpected scenario inputs")
        checkpoints = [read_json(config.parent / path) for path in row["checkpoints"]]
        observations = {}
        for source in row["observations"]:
            path = config.parent / source
            require(re.fullmatch(r"[a-z0-9_-]+\.[a-z0-9]+", path.name) and path.name not in observations,
                    f"{name}: use unique sanitized observation filenames")
            with path.open("rb") as stream:
                require(path.stat().st_size > 0, f"{name}: operator observations are empty")
                observations[path.name] = hashlib.file_digest(stream, "sha256").hexdigest()
        reports[name], receipts[name] = assess_scenario(name, sources, candidate, inventory, checkpoints, row["checks"], observations)
        installation = checkpoints[0]["installation"]
        require(installation not in installations, f"{name}: create a fresh disposable installation for each scenario")
        installations.add(installation)
    output.mkdir()
    for name, report in reports.items():
        (output / f"{name}.json").write_bytes(canonical_json(report))
    (output / "historical-upgrade.json").write_bytes(canonical_json({
        "schema": 1, "kind": "historical-production", "candidate": candidate,
        "historical_apks": inventory, "scenarios": receipts,
    }))


def plan(candidate, inventory):
    validate_inventory(candidate, inventory)
    return {name: {"checkpoints": [], "checks": dict.fromkeys(COMMON_CHECKS | SCENARIO_CHECKS.get(name, set()), False),
                   "observations": []} for name in scenario_sources(inventory)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    subcommands = parser.add_subparsers(dest="command", required=True)
    probe = subcommands.add_parser("capture", help="Read one QA checkpoint without writing to the emulator")
    probe.add_argument("--adb", default="adb")
    probe.add_argument("--serial", required=True)
    probe.add_argument("--avd", required=True)
    probe.add_argument("--manifest", type=Path, required=True)
    probe.add_argument("--output", type=Path, required=True)
    build = subcommands.add_parser("assemble", help="Validate the full candidate matrix and archive sanitized reports")
    build.add_argument("--candidate", type=Path, required=True)
    build.add_argument("--inventory", type=Path, required=True)
    build.add_argument("--scenarios", type=Path, required=True)
    build.add_argument("--output", type=Path, required=True)
    planner = subcommands.add_parser("plan", help="Generate a scenario checklist with every observation pending")
    planner.add_argument("--candidate", type=Path, required=True)
    planner.add_argument("--inventory", type=Path, required=True)
    planner.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    try:
        if args.command == "capture":
            checkpoint = capture(args.adb, args.serial, args.avd, read_json(args.manifest))
            with args.output.open("xb") as target:
                target.write(canonical_json(checkpoint))
        elif args.command == "plan":
            checklist = plan(read_json(args.candidate), read_json(args.inventory))
            with args.output.open("x", encoding="utf-8") as target:
                json.dump(checklist, target, sort_keys=True, indent=2)
                target.write("\n")
        else:
            assemble(read_json(args.candidate), read_json(args.inventory), args.scenarios, args.output)
    except (OSError, ValueError, KeyError, TypeError, AttributeError, subprocess.SubprocessError) as error:
        parser.exit(1, f"Historical Android QA evidence blocked ({type(error).__name__}).\n"
                       + (f"{error}\n" if type(error) is ValueError else "Check inputs and Android tooling.\n"))


if __name__ == "__main__":
    main()
