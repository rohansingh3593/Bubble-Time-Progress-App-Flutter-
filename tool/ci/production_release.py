"""Reserve and publish Android versions using a GitHub-hosted, append-only ledger."""

import argparse
import base64
import hashlib
import json
import os
import re
import subprocess
import time
from http.client import HTTPException, HTTPSConnection
from pathlib import Path
from urllib.parse import quote, urlencode, urlsplit

from historical_android_upgrade import scenario_sources
from verify_apk import PRODUCTION_PACKAGE, verify, verify_signer, verify_unsigned


PACKAGE = PRODUCTION_PACKAGE
BRANCH = "android-release-ledger"
LEDGER = "production/android-ledger.json"
MAX_CODE = 2_100_000_000
APK = "momentum.apk"
CHECKSUM = "SHA256SUMS.txt"
RECEIPT = "release.json"
HISTORICAL_EVIDENCE = "historical-upgrade.json"
BUILD_PROVENANCE = "build-provenance.json"
QUALIFICATION = "release-qualification.json"
RELEASE_WORKFLOW = ".github/workflows/production-release.yml"
EVIDENCE_WORKFLOW = ".github/workflows/release-evidence.yml"
QUALIFICATION_GATES = {
    "historical-upgrades", "staging", "physical-device", "minimum-api", "recent-api",
    "constrained-memory", "performance", "recovery", "monitoring-alerts", "rollback",
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def version_parts(value):
    require(isinstance(value, str) and re.fullmatch(r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}", value),
            "Expected a production version name in MAJOR.MINOR.PATCH format")
    return tuple(map(int, value.split(".")))


def valid_hash(value, length):
    return isinstance(value, str) and re.fullmatch(rf"[0-9a-f]{{{length}}}", value)


def positive_id(value):
    return type(value) is int and 0 < value <= 2**63 - 1


def approval_excluded_reviewers(env):
    if not env.get("RELEASE_MERGE_PR"):
        return None
    try:
        reviewers = json.loads(env.get("EXCLUDED_REVIEWER_IDS", "[]"))
    except json.JSONDecodeError:
        reviewers = None
    require(isinstance(reviewers, list) and len(reviewers) == 2 and all(positive_id(user_id) for user_id in reviewers),
            "Automated staging requires verified PR author and merger IDs for production approval")
    return set(reviewers)


def main_workflow(run, path):
    return (run["head_branch"] == "main" and run["path"] in {path, f"{path}@main", f"{path}@refs/heads/main"}
            and run["event"] == "workflow_dispatch")


def baseline_from_env():
    package = os.environ.get("ANDROID_BASELINE_APPLICATION_ID", "")
    version = os.environ.get("ANDROID_BASELINE_VERSION_NAME", "")
    code = os.environ.get("ANDROID_BASELINE_VERSION_CODE", "")
    signer = os.environ.get("ANDROID_PRODUCTION_CERT_SHA256", "").lower()
    version_parts(version)
    require(package == PACKAGE, f"The verified distributed APK application ID must be {PACKAGE}")
    require(re.fullmatch(r"[1-9][0-9]{0,9}", code) and int(code) < MAX_CODE,
            "Set ANDROID_BASELINE_VERSION_CODE to the highest verified distributed Android version code")
    require(valid_hash(signer, 64), "Set ANDROID_PRODUCTION_CERT_SHA256 to the verified certificate fingerprint")
    return {"package": package, "version": version, "code": int(code), "signer_sha256": signer}


def baseline_apk_hash_from_env():
    digest = os.environ.get("ANDROID_BASELINE_APK_SHA256", "").lower()
    require(valid_hash(digest, 64), "Set ANDROID_BASELINE_APK_SHA256 from the trusted distributed APK")
    return digest


def tag_for(version):
    return f"android-v{version}"


def validate_ledger(ledger, baseline, baseline_digest=None):
    require(ledger["schema"] == 1 and ledger["baseline"] == baseline,
            "The production baseline must match the ledger exactly")
    if "baseline_apk_sha256" in ledger:
        digest = ledger["baseline_apk_sha256"]
        require(valid_hash(digest, 64) and (baseline_digest is None or digest == baseline_digest),
                "The trusted baseline APK digest must match the ledger exactly")
    prior = baseline
    known_commits = set()
    for entry in ledger["releases"]:
        commit = entry["commit"]
        require(valid_hash(commit, 40) and commit not in known_commits, "Release ledger contains an invalid commit")
        require(type(entry["code"]) is int and entry["code"] == prior["code"] + 1 and entry["code"] <= MAX_CODE,
                "Release ledger contains a duplicate, decreasing, or invalid Android version code")
        require(version_parts(entry["version"]) > version_parts(prior["version"]) and
                entry["tag"] == tag_for(entry["version"]), "Release ledger contains an invalid version or tag")
        require(entry["state"] in {"reserved", "published", "abandoned"} and prior.get("state") != "reserved",
                "Release ledger contains an invalid reservation state")
        if entry["state"] == "published":
            require(valid_hash(entry["apk_sha256"], 64) and type(entry["release_id"]) is int and entry["release_id"] > 0,
                    "Release ledger contains an invalid publication receipt")
        if "candidate_sha256" in entry:
            require(valid_hash(entry["candidate_sha256"], 64), "Release ledger contains an invalid candidate digest")
        if "build_provenance" in entry:
            proof = entry["build_provenance"]
            require(isinstance(proof, dict) and set(proof) == {"run_id", "run_attempt", "sha256"}
                    and positive_id(proof["run_id"]) and positive_id(proof["run_attempt"])
                    and valid_hash(proof["sha256"], 64) and "candidate_sha256" in entry,
                    "Release ledger contains invalid build provenance")
            if entry["state"] == "published" or "qualification_sha256" in entry:
                require(valid_hash(entry.get("qualification_sha256"), 64) and "compatibility_sha256" in entry,
                        "Release ledger contains invalid promotion qualification")
        if "compatibility_sha256" in entry or (entry["state"] == "published" and "candidate_sha256" in entry):
            require(valid_hash(entry.get("compatibility_sha256"), 64) and "candidate_sha256" in entry,
                    "Release ledger contains an invalid compatibility receipt digest")
        if entry["state"] == "published" and "candidate_sha256" in entry:
            require(entry["candidate_sha256"] == entry["apk_sha256"],
                    "Published APK differs from the verified candidate")
        known_commits.add(commit)
        prior = entry


def allocate(ledger, commit, bump, supersede):
    releases = ledger["releases"]
    for entry in releases:
        if entry["commit"] == commit:
            require(entry["state"] != "abandoned", "An abandoned release cannot be reserved again")
            return entry, False

    prior = releases[-1] if releases else ledger["baseline"]
    if prior.get("state") == "reserved":
        require(supersede == prior["commit"], f"Retry the outstanding release for {prior['commit']} first")
    else:
        require(not supersede, "No outstanding release matches the supersede request")
    code = prior["code"] + 1
    require(code <= MAX_CODE, "Android production version code range exhausted")
    parts = list(version_parts(prior["version"]))
    increment = ("major", "minor", "patch").index(bump)
    parts[increment] += 1
    parts[increment + 1:] = [0] * (2 - increment)
    version = ".".join(map(str, parts))
    entry = {"commit": commit, "version": version, "code": code, "tag": tag_for(version), "state": "reserved"}
    if supersede:
        prior["state"] = "abandoned"
    releases.append(entry)
    return entry, True


def json_bytes(value):
    return (json.dumps(value, sort_keys=True, indent=2) + "\n").encode()


def historical_evidence(raw, ledger, entry, metadata, baseline_digest):
    require(raw, "Missing protected ANDROID_HISTORICAL_UPGRADE_EVIDENCE")
    evidence = json.loads(raw)
    require(isinstance(evidence, dict) and set(evidence) == {"schema", "kind", "candidate", "historical_apks", "scenarios"}
            and type(evidence["schema"]) is int and evidence["schema"] == 1
            and evidence["kind"] == "historical-production" and evidence["candidate"] == metadata,
            "Historical evidence must identify the exact verified candidate APK")
    inventory = evidence["historical_apks"]
    require(isinstance(inventory, list) and len(inventory) >= 2,
            "Historical evidence requires at least two trusted distributed APKs for the consecutive path")
    baseline = ledger["baseline"]
    previous_code = 0
    by_code = {}
    seen_checksums = set()
    for source in inventory:
        require(isinstance(source, dict) and set(source) == {
            "version_name", "version_code", "application_id", "signer_sha256", "apk_sha256", "schema_version", "provenance",
        }, "Historical APK inventory entry is incomplete")
        code = source["version_code"]
        version_parts(source["version_name"])
        require(
            type(code) is int and previous_code < code < entry["code"]
            and source["application_id"] == PACKAGE and source["signer_sha256"] == baseline["signer_sha256"]
            and valid_hash(source["apk_sha256"], 64) and source["apk_sha256"] not in seen_checksums
            and type(source["schema_version"]) is int and source["schema_version"] >= 0
            and isinstance(source["provenance"], str) and 0 < len(source["provenance"]) <= 300
            and source["provenance"].isprintable(),
            "Historical APK inventory has invalid provenance, identity, or version order",
        )
        by_code[code] = source
        seen_checksums.add(source["apk_sha256"])
        previous_code = code
    prior = [row for row in ledger["releases"] if row["state"] == "published" and row["code"] < entry["code"]]
    expected = [(baseline["code"], baseline["version"], baseline_digest)]
    expected += [(row["code"], row["version"], row["apk_sha256"]) for row in prior]
    for code, version, digest in expected:
        require(code in by_code and by_code[code]["version_name"] == version and by_code[code]["apk_sha256"] == digest,
                "Historical inventory omits or differs from the trusted baseline or a ledger publication")
    require(inventory[-1]["version_code"] == expected[-1][0],
            "Historical inventory includes a newer release than the production ledger recognizes")

    paths = scenario_sources(inventory)
    scenarios = evidence["scenarios"]
    require(isinstance(scenarios, dict) and set(scenarios) == set(paths),
            "Historical evidence is missing a mandatory upgrade scenario")
    for name, sources in paths.items():
        row = scenarios[name]
        require(isinstance(row, dict) and set(row) == {
            "source_apk_sha256", "passed", "cold_restarts", "before_data_sha256", "after_data_sha256", "report_sha256",
        } and row["source_apk_sha256"] == sources and row["passed"] is True
            and type(row["cold_restarts"]) is int and row["cold_restarts"] >= 2
            and valid_hash(row["before_data_sha256"], 64) and row["before_data_sha256"] == row["after_data_sha256"]
            and valid_hash(row["report_sha256"], 64),
            f"Historical scenario {name} lacks matching data manifests or passing restart evidence")
    return evidence


def build_provenance(metadata, env):
    run_id = int(env["GITHUB_RUN_ID"])
    run_attempt = int(env["GITHUB_RUN_ATTEMPT"])
    require(positive_id(run_id) and positive_id(run_attempt), "Invalid GitHub Actions build run identity")
    toolchain = {name: env[name] for name in ("FLUTTER_VERSION", "ANDROID_BUILD_TOOLS", "PYTHON_VERSION")}
    require(all(re.fullmatch(r"[0-9]+(?:\.[0-9]+){1,2}", version) for version in toolchain.values()),
            "Build provenance requires pinned toolchain versions")
    inputs = {}
    for name in ("pubspec.lock", "android/gradle/wrapper/gradle-wrapper.properties", "android/gradle.properties",
                 "assets/offline_voice/manifest.json", RELEASE_WORKFLOW):
        with Path(name).open("rb") as source:
            inputs[name] = hashlib.file_digest(source, "sha256").hexdigest()
    defines = {name: env[name] for name in ("CLOUD_SYNC_ENABLED", "CLOUD_API_URL")}
    require(defines["CLOUD_SYNC_ENABLED"] in {"true", "false"}, "Build provenance requires an explicit sync setting")
    return {"schema": 1, "candidate": metadata, "workflow": RELEASE_WORKFLOW, "run_id": run_id,
            "run_attempt": run_attempt, "toolchain": toolchain, "inputs_sha256": inputs,
            "build_defines_sha256": hashlib.sha256(json_bytes(defines)).hexdigest()}


def unsigned_build_provenance(apk_hash, env, *, attempt=None):
    commit = env["RELEASE_COMMIT"]
    version = env["MOMENTUM_RELEASE_VERSION_NAME"]
    code = int(env["MOMENTUM_RELEASE_VERSION_CODE"])
    require(valid_hash(commit, 40) and valid_hash(apk_hash, 64) and 1 <= code <= MAX_CODE,
            "Invalid unsigned APK reservation or digest")
    version_parts(version)
    return build_provenance({"application_id": PACKAGE, "commit": commit, "version_name": version,
                             "version_code": code, "apk_sha256": apk_hash},
                            dict(env, GITHUB_RUN_ATTEMPT=attempt or env["GITHUB_RUN_ATTEMPT"]))


def record_unsigned_build(apk, aapt, report, env):
    verified = verify_unsigned(apk, aapt, env["MOMENTUM_RELEASE_VERSION_NAME"],
                               int(env["MOMENTUM_RELEASE_VERSION_CODE"]), env["RELEASE_COMMIT"])
    data = json_bytes(unsigned_build_provenance(verified["sha256"], env))
    report.write_bytes(data)
    with Path(env["GITHUB_OUTPUT"]).open("a", encoding="utf-8") as output:
        output.write(f"apk_sha256={verified['sha256']}\nreport_sha256={hashlib.sha256(data).hexdigest()}\n"
                     f"run_attempt={env['GITHUB_RUN_ATTEMPT']}\n")


def read_unsigned_provenance(report, env):
    require(report.stat().st_size <= 16_384, "Unsigned build provenance exceeds its size limit")
    data = report.read_bytes()
    provenance_digest = hashlib.sha256(data).hexdigest()
    build_attempt = env["UNSIGNED_BUILD_ATTEMPT"]
    artifact_id = int(env["UNSIGNED_ARTIFACT_ID"])
    require(positive_id(artifact_id) and 1 <= int(build_attempt) <= int(env["GITHUB_RUN_ATTEMPT"])
            and provenance_digest == env["UNSIGNED_PROVENANCE_SHA256"],
            "Unsigned build provenance differs from the approved workflow output")
    approved = unsigned_build_provenance(env["UNSIGNED_APK_SHA256"], env, attempt=build_attempt)
    require(data == json_bytes(approved), "Unsigned build provenance does not match the signing inputs")
    return approved, artifact_id, provenance_digest


def verify_unsigned_build(apk, aapt, report, env):
    approved, _, _ = read_unsigned_provenance(report, env)
    candidate = approved["candidate"]
    verify_unsigned(apk, aapt, candidate["version_name"], candidate["version_code"], candidate["commit"],
                    candidate["apk_sha256"])


def qualification_evidence(raw, metadata, proof, historical_digest):
    require(raw, "Missing protected ANDROID_RELEASE_QUALIFICATION")
    evidence = json.loads(raw)
    require(isinstance(evidence, dict) and set(evidence) == {
        "schema", "candidate", "build_run_id", "build_run_attempt", "historical_sha256", "gates",
    } and type(evidence["schema"]) is int and evidence["schema"] == 1 and evidence["candidate"] == metadata
            and positive_id(evidence["build_run_id"]) and evidence["build_run_id"] == proof["run_id"]
            and positive_id(evidence["build_run_attempt"]) and evidence["build_run_attempt"] == proof["run_attempt"]
            and evidence["historical_sha256"] == historical_digest,
            "Release qualification must identify the exact staged candidate, build attempt, and historical receipt")
    gates = evidence["gates"]
    require(isinstance(gates, dict) and gates.keys() == QUALIFICATION_GATES,
            "Release qualification is missing a mandatory gate")
    for name, row in gates.items():
        require(isinstance(row, dict) and set(row) == {"status", "artifact_id", "artifact_sha256"}
                and row["status"] == "pass" and positive_id(row["artifact_id"])
                and valid_hash(row["artifact_sha256"], 64), f"Release qualification gate {name} requires passing evidence")
    return evidence


class GitHub:
    def __init__(self, *, token=None):
        repo = os.environ["GITHUB_REPOSITORY"]
        require(re.fullmatch(r"[\w.-]+/[\w.-]+", repo), "Invalid GitHub repository name")
        self.repo_path = f"/repos/{repo}"
        self.token = os.environ["GH_TOKEN"] if token is None else token

    def request(self, method, path, *, payload=None, upload=None, missing=False, artifact_redirect=False):
        headers = {"Authorization": f"Bearer {self.token}", "Accept": "application/vnd.github+json",
                   "X-GitHub-Api-Version": "2022-11-28", "User-Agent": "Momentum-Android-Release"}
        data = json_bytes(payload) if payload is not None else None
        if upload is not None:
            host = "uploads.github.com"
            destination = urlsplit(path)
            upload_path = re.escape(self.repo_path) + r"/releases/[1-9][0-9]*/assets"
            require(destination.scheme == "https" and destination.netloc == host and
                    re.fullmatch(upload_path, destination.path) and not destination.fragment,
                    "Unexpected GitHub release upload destination")
            target = destination.path + ("?" + destination.query if destination.query else "")
            data, size, mime = upload
            headers.update({"Content-Type": mime, "Content-Length": str(size)})
        else:
            host = "api.github.com"
            require(path.startswith("/") and not path.startswith("//"), "Expected a repository-relative GitHub API path")
            target = self.repo_path + path
            if data is not None:
                headers["Content-Type"] = "application/json"

        # Send the token only to the selected HTTPS origin and reject redirects.
        connection = HTTPSConnection(host, timeout=300 if upload is not None else 30)
        try:
            connection.request(method, target, body=data, headers=headers)
            with connection.getresponse() as response:
                if response.status == 204 or (missing and response.status == 404):
                    return None
                if artifact_redirect:
                    require(response.status == 302, f"GitHub artifact download failed with HTTP {response.status}")
                    return response.getheader("Location")
                require(200 <= response.status < 300, f"GitHub {method} request failed with HTTP {response.status}")
                return json.load(response)
        finally:
            connection.close()

    def download_artifact(self, artifact_id, byte_limit):
        require(positive_id(artifact_id), "Invalid GitHub Actions artifact identity")
        location = self.request("GET", f"/actions/artifacts/{artifact_id}/zip", artifact_redirect=True)
        require(isinstance(location, str), "GitHub artifact download URL is unavailable")
        destination = urlsplit(location)
        host = destination.hostname or ""
        require(destination.scheme == "https" and destination.netloc == host and not destination.fragment
                and host.endswith((".blob.core.windows.net", ".actions.githubusercontent.com")),
                "GitHub artifact download redirected to an unexpected host")
        target = destination.path + ("?" + destination.query if destination.query else "")
        # The signed download URL carries its own short-lived authorization.
        connection = HTTPSConnection(host, timeout=30)
        try:
            connection.request("GET", target)
            with connection.getresponse() as response:
                require(response.status == 200, f"GitHub artifact storage returned HTTP {response.status}")
                data = response.read(byte_limit + 1)
                require(0 < len(data) <= byte_limit, "GitHub artifact download exceeds the archive size limit")
                return data
        finally:
            connection.close()

    def load_ledger(self, baseline):
        info = self.request("GET", f"/contents/{LEDGER}?ref={BRANCH}", missing=True)
        if info:
            return json.loads(base64.b64decode(info["content"])), info["sha"]
        branch = self.request("GET", f"/git/ref/heads/{BRANCH}", missing=True)
        require(branch, f"Create and protect the {BRANCH} branch before initializing the Android ledger")
        history = self.request("GET", "/commits?" + urlencode({"sha": BRANCH, "path": LEDGER, "per_page": 1}))
        require(not history, "The production ledger previously existed. Restore it from the protected branch history")
        return {"schema": 1, "baseline": baseline, "releases": []}, None

    def save_ledger(self, ledger, file_sha):
        payload = {"message": "Record Android production release state", "branch": BRANCH,
                   "content": base64.b64encode(json_bytes(ledger)).decode()}
        if file_sha:
            payload["sha"] = file_sha
        return self.request("PUT", f"/contents/{LEDGER}", payload=payload)["content"]["sha"]

    def require_current_default_tip(self, branch, commit):
        ref = self.request("GET", f"/git/ref/heads/{quote(branch)}")
        require(ref["object"]["type"] == "commit" and ref["object"]["sha"] == commit,
                "A new production version requires the current default-branch tip. Dispatch its reviewed SHA")

    def verify_build_attempt(self, proof, commit):
        run = self.request("GET", f"/actions/runs/{proof['run_id']}/attempts/{proof['run_attempt']}")
        require(run["id"] == proof["run_id"] and run["run_attempt"] == proof["run_attempt"]
                and run["head_sha"] == commit and main_workflow(run, RELEASE_WORKFLOW)
                and run["status"] == "completed" and run["conclusion"] == "success",
                "The production candidate's exact build and regression run must have completed successfully")

    def verify_qualification_artifact(self, name, row, metadata, historical_digest):
        from datetime import datetime, timezone
        from release_evidence import producer_policy, verify_qualification_artifact

        policy = producer_policy(os.environ["ANDROID_QUALIFICATION_PRODUCERS"])
        verify_qualification_artifact(self, name, row, metadata, historical_digest, policy, datetime.now(timezone.utc))

    def require_production_approval(self, run_id, *, excluded_reviewer_ids=None):
        require(positive_id(run_id), "Invalid approval workflow run identity")
        reviews = self.request("GET", f"/actions/runs/{run_id}/approvals")
        for review in reviews:
            if review["state"] != "approved" or not any(
                environment["name"].lower() == "production" for environment in review["environments"]
            ):
                continue
            if excluded_reviewer_ids is None:
                return
            user = review.get("user")
            if (isinstance(user, dict) and user.get("type") == "User"
                and positive_id(user.get("id")) and user["id"] not in excluded_reviewer_ids):
                return
        if excluded_reviewer_ids is None:
            raise ValueError("A recorded GitHub production environment approval is required")
        raise ValueError("Automated staging requires production environment approval from a human other than the PR author and merger")

    def release_for(self, tag):
        # Authenticated listings include drafts, unlike the published-release-by-tag endpoint.
        page = 1
        while True:
            releases = self.request("GET", f"/releases?per_page=100&page={page}")
            matches = [release for release in releases if release["tag_name"] == tag]
            require(len(matches) <= 1, "Several GitHub releases claim the reserved tag")
            if matches:
                return matches[0]
            if len(releases) < 100:
                return None
            page += 1

    def check_tag(self, entry, *, create=False):
        tag = entry["tag"]
        ref = self.request("GET", f"/git/ref/tags/{quote(tag)}", missing=True)
        if ref is None and create:
            ref = self.request("POST", "/git/refs", payload={"ref": f"refs/tags/{tag}", "sha": entry["commit"]})
        require(ref and ref["object"]["type"] == "commit" and ref["object"]["sha"] == entry["commit"],
                "Release tag must point to the exact reserved commit")


def receipt(entry, baseline, apk_hash):
    return {"application_id": PACKAGE, "signer_sha256": baseline["signer_sha256"], "apk_sha256": apk_hash,
            "commit": entry["commit"], "version_name": entry["version"], "version_code": entry["code"],
            "tag": entry["tag"]}


def checksum(apk_hash):
    return f"{apk_hash}  {APK}\n".encode()


def release_receipt(release, entry, baseline):
    marker = re.search(r"\A<!-- momentum-android-release (\{[^\n]*\}) -->\n", release["body"] or "")
    require(marker, "GitHub release lacks the production workflow receipt")
    actual = json.loads(marker[1])
    apk_hash = actual["apk_sha256"]
    require(valid_hash(apk_hash, 64) and actual == receipt(entry, baseline, apk_hash),
            "GitHub release differs from the reserved commit, package, version, or signer")
    return actual


def expected_digests(metadata, compatibility_digest=None, *, build_digest=None, qualification_digest=None):
    apk_hash = metadata["apk_sha256"]
    expected = {APK: "sha256:" + apk_hash, CHECKSUM: "sha256:" + hashlib.sha256(checksum(apk_hash)).hexdigest(),
                RECEIPT: "sha256:" + hashlib.sha256(json_bytes(metadata)).hexdigest()}
    for name, digest in ((BUILD_PROVENANCE, build_digest), (HISTORICAL_EVIDENCE, compatibility_digest),
                         (QUALIFICATION, qualification_digest)):
        if digest:
            expected[name] = "sha256:" + digest
    return expected


def verify_assets(release, metadata, compatibility_digest=None, **digests):
    expected = expected_digests(metadata, compatibility_digest, **digests)
    assets = release["assets"]
    actual = {asset["name"]: asset.get("digest") for asset in assets if asset["state"] == "uploaded"}
    require(len(assets) == len(expected) and actual == expected,
            "GitHub release assets differ from the verified APK and receipt")


def verify_draft(github, release_id, entry, baseline, metadata, compatibility_digest=None, **digests):
    for attempt in range(5):
        draft = github.request("GET", f"/releases/{release_id}")
        require(draft["draft"] and release_receipt(draft, entry, baseline) == metadata,
                "Draft state changed before publication")
        if len(draft["assets"]) == len(expected_digests(metadata, compatibility_digest, **digests)) and all(
                asset.get("digest") for asset in draft["assets"]):
            verify_assets(draft, metadata, compatibility_digest, **digests)
            return
        if attempt < 4:
            time.sleep(2)
    raise ValueError("GitHub asset digests are not ready. Retry the reserved release")


def finalize(github, ledger, file_sha, entry, release):
    github.check_tag(entry)
    require(not release["draft"] and not release["prerelease"], "The reserved release is not a published production release")
    metadata = release_receipt(release, entry, ledger["baseline"])
    apk_hash = metadata["apk_sha256"]
    compatibility_digest = entry.get("compatibility_sha256")
    if "candidate_sha256" in entry:
        require(apk_hash == entry["candidate_sha256"] and compatibility_digest,
                "Published release lacks the staged candidate or verified compatibility receipt")
    proof = entry.get("build_provenance")
    qualification_digest = entry.get("qualification_sha256")
    if proof:
        require(qualification_digest, "Published release lacks a verified qualification receipt")
    verify_assets(release, metadata, compatibility_digest, build_digest=proof["sha256"] if proof else None,
                  qualification_digest=qualification_digest)
    if entry["state"] == "published":
        require(entry["apk_sha256"] == apk_hash and entry["release_id"] == release["id"],
                "Published release no longer matches the recorded ledger receipt")
    else:
        entry.update(state="published", apk_sha256=apk_hash, release_id=release["id"])
        github.save_ledger(ledger, file_sha)
    print(f"Verified production release {entry['tag']} at {release['html_url']}")


def reserve(github, ledger, file_sha, commit, bump, supersede, baseline_digest=None):
    existing = ledger["releases"]
    if supersede and existing and existing[-1]["commit"] == supersede:
        release = github.release_for(existing[-1]["tag"])
        require(not release or release["draft"], "Retry the already-published reservation to reconcile its receipt")
    entry, changed = allocate(ledger, commit, bump, supersede)
    if changed:
        require(github.release_for(entry["tag"]) is None, "Reserved tag already has a GitHub release")
        if baseline_digest is not None:
            ledger["baseline_apk_sha256"] = baseline_digest
        file_sha = github.save_ledger(ledger, file_sha)
    release = github.release_for(entry["tag"])
    complete = release is not None and not release["draft"]
    if complete:
        require(entry["state"] == "published" or {"candidate_sha256", "compatibility_sha256"} <= entry.keys(),
                "Unexpected publication for a reservation without candidate and compatibility receipts")
        finalize(github, ledger, file_sha, entry, release)
    else:
        require(entry["state"] == "reserved", "A published release is missing from GitHub")
    return entry, complete


def require_newest_candidate(ledger, entry):
    require(entry["state"] == "reserved" and entry == ledger["releases"][-1],
            "Only the newest authorized reservation can stage or publish")


def stage(github, ledger, file_sha, entry, apk, aapt, apksigner, unsigned_provenance=None):
    require_newest_candidate(ledger, entry)
    baseline = ledger["baseline"]
    release = github.release_for(entry["tag"])
    require(release is None or release["draft"], "The reservation already has a published release")
    if "candidate_sha256" in entry:
        require(release, "The staged candidate is missing. Preserve its bytes and retry promotion after recovery")
        metadata = release_receipt(release, entry, baseline)
        require(metadata["apk_sha256"] == entry["candidate_sha256"], "The staged candidate digest changed")
        proof = entry.get("build_provenance")
        require(proof, "The staged candidate predates required build provenance. Supersede the reservation to qualify a new candidate")
        verify_assets(candidate_assets(release), metadata, build_digest=proof["sha256"])
        print(f"Verified existing draft candidate {entry['tag']} SHA-256 {entry['candidate_sha256']}")
        return

    require(unsigned_provenance is not None, "New candidates require independently verified unsigned build provenance")
    approved, artifact_id, provenance_digest = read_unsigned_provenance(unsigned_provenance, os.environ)
    verified = verify(apk, aapt, True, entry["version"], entry["code"], commit=entry["commit"])
    verify_signer(apk, apksigner, baseline["signer_sha256"])
    metadata = receipt(entry, baseline, verified["sha256"])
    require(metadata["apk_sha256"] == os.environ["SIGNED_APK_SHA256"]
            and all(metadata[field] == approved["candidate"][field]
                    for field in ("commit", "application_id", "version_name", "version_code")),
            "Signed APK differs from the verified signing output or reservation")
    provenance = build_provenance(metadata, os.environ)
    provenance.update(schema=2, unsigned_apk_sha256=approved["candidate"]["apk_sha256"],
                      unsigned_build_run_attempt=approved["run_attempt"], unsigned_artifact_id=artifact_id,
                      unsigned_provenance_sha256=provenance_digest)
    proof = {"run_id": provenance["run_id"], "run_attempt": provenance["run_attempt"],
             "sha256": hashlib.sha256(json_bytes(provenance)).hexdigest()}
    note_request = {"tag_name": entry["tag"], "target_commitish": entry["commit"]}
    previous = next((row for row in reversed(ledger["releases"]) if row["state"] == "published"), None)
    if previous:
        note_request["previous_tag_name"] = previous["tag"]
    notes = github.request("POST", "/releases/generate-notes", payload=note_request)["body"]
    marker = json.dumps(metadata, sort_keys=True, separators=(",", ":"))
    body = f"<!-- momentum-android-release {marker} -->\n"
    body += (f"Momentum {entry['version']} (Android build {entry['code']})\n\n"
             f"Commit `{entry['commit']}`\n\n{notes}")
    if release:
        release_receipt(release, entry, baseline)
        require(all(asset["name"] in {APK, CHECKSUM, RECEIPT, BUILD_PROVENANCE} for asset in release["assets"]),
                "The reserved draft contains unexpected assets")
        for asset in release["assets"]:
            github.request("DELETE", f"/releases/assets/{asset['id']}")
        release = github.request("PATCH", f"/releases/{release['id']}", payload={"body": body})
    else:
        release = github.request("POST", "/releases", payload={"tag_name": entry["tag"],
                                 "name": f"Momentum {entry['version']}", "target_commitish": entry["commit"],
                                 "draft": True, "prerelease": False, "body": body})
    target = release["upload_url"].split("{")[0]
    with apk.open("rb") as stream:
        github.request("POST", f"{target}?{urlencode({'name': APK})}",
                       upload=(stream, apk.stat().st_size, "application/vnd.android.package-archive"))
    for name, data in ((CHECKSUM, checksum(metadata["apk_sha256"])), (RECEIPT, json_bytes(metadata)),
                       (BUILD_PROVENANCE, json_bytes(provenance))):
        github.request("POST", f"{target}?{urlencode({'name': name})}", upload=(data, len(data), "text/plain"))
    verify_draft(github, release["id"], entry, baseline, metadata, build_digest=proof["sha256"])
    entry.update(candidate_sha256=metadata["apk_sha256"], build_provenance=proof)
    github.save_ledger(ledger, file_sha)
    print(f"Verified private draft candidate {entry['tag']} SHA-256 {entry['candidate_sha256']}")


def candidate_assets(release):
    return {"assets": [asset for asset in release["assets"] if asset["name"] not in {HISTORICAL_EVIDENCE, QUALIFICATION}]}


def publish(github, ledger, file_sha, entry, raw_evidence, baseline_digest, raw_qualification, checks):
    require_newest_candidate(ledger, entry)
    require("candidate_sha256" in entry, "Stage the verified production candidate before promotion")
    release = github.release_for(entry["tag"])
    require(release and release["draft"], "The verified production candidate draft is missing")
    baseline = ledger["baseline"]
    metadata = release_receipt(release, entry, baseline)
    require(metadata["apk_sha256"] == entry["candidate_sha256"], "The staged candidate digest changed")
    proof = entry.get("build_provenance")
    require(proof, "The staged candidate lacks required build provenance")
    build_digest = proof["sha256"]
    evidence = json_bytes(historical_evidence(raw_evidence, ledger, entry, metadata, baseline_digest))
    digest = hashlib.sha256(evidence).hexdigest()
    qualification = qualification_evidence(raw_qualification, metadata, proof, digest)
    qualification_bytes = json_bytes(qualification)
    qualification_digest = hashlib.sha256(qualification_bytes).hexdigest()
    verify_assets(candidate_assets(release), metadata, build_digest=build_digest)
    require(entry.get("compatibility_sha256", digest) == digest,
            "Approved historical evidence differs from the recorded promotion attempt")
    require(entry.get("qualification_sha256", qualification_digest) == qualification_digest,
            "Approved release qualification differs from the recorded promotion attempt")
    checks.verify_build_attempt(proof, metadata["commit"])
    for name, row in qualification["gates"].items():
        checks.verify_qualification_artifact(name, row, metadata, digest)
    target = release["upload_url"].split("{")[0]
    for name, data in ((HISTORICAL_EVIDENCE, evidence), (QUALIFICATION, qualification_bytes)):
        matches = [asset for asset in release["assets"] if asset["name"] == name]
        require(len(matches) <= 1, "Draft contains duplicate qualification evidence assets")
        if not matches:
            github.request("POST", f"{target}?{urlencode({'name': name})}", upload=(data, len(data), "application/json"))
    verify_draft(github, release["id"], entry, baseline, metadata, digest, build_digest=build_digest,
                 qualification_digest=qualification_digest)
    if "qualification_sha256" not in entry:
        entry.update(compatibility_sha256=digest, qualification_sha256=qualification_digest)
        file_sha = github.save_ledger(ledger, file_sha)
    github.check_tag(entry, create=True)
    github.check_tag(entry)
    github.request("PATCH", f"/releases/{release['id']}", payload={"draft": False, "make_latest": "true"})
    published = github.request("GET", f"/releases/{release['id']}")
    finalize(github, ledger, file_sha, entry, published)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_subparsers(dest="mode", required=True)
    prepare = modes.add_parser("reserve")
    prepare.add_argument("--bump", choices=("patch", "minor", "major"), default="patch")
    prepare.add_argument("--supersede", default="")
    candidate = modes.add_parser("stage")
    candidate.add_argument("apk", type=Path)
    candidate.add_argument("aapt", type=Path)
    candidate.add_argument("apksigner", type=Path)
    candidate.add_argument("--unsigned-provenance", type=Path)
    for action in ("record-unsigned", "verify-unsigned"):
        unsigned = modes.add_parser(action)
        unsigned.add_argument("apk", type=Path)
        unsigned.add_argument("aapt", type=Path)
        unsigned.add_argument("provenance", type=Path)
    modes.add_parser("publish")
    modes.add_parser("check-baseline")
    modes.add_parser("check-approval")
    args = parser.parse_args()
    try:
        if args.mode == "check-approval":
            run_id = int(os.environ["GITHUB_RUN_ID"])
            excluded = approval_excluded_reviewers(os.environ)
            GitHub().require_production_approval(run_id, excluded_reviewer_ids=excluded)
            print(f"Verified production environment approval for workflow run {run_id}")
            return
        if args.mode == "check-baseline":
            baseline_from_env()
            baseline_apk_hash_from_env()
            return
        workflow_sha = os.environ["GITHUB_SHA"]
        commit = os.environ["RELEASE_COMMIT"]
        branch = os.environ["RELEASE_DEFAULT_BRANCH"]
        require(os.environ["GITHUB_EVENT_NAME"] == "workflow_dispatch" and os.environ["GITHUB_REF"] == f"refs/heads/{branch}",
                "Production release must be dispatched from the default branch")
        require(valid_hash(workflow_sha, 40) and valid_hash(commit, 40) and
                subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip() == workflow_sha,
                "The protected release workflow commit must match its exact checkout")
        if args.mode == "publish":
            require(subprocess.run(["git", "merge-base", "--is-ancestor", commit, workflow_sha], check=False).returncode == 0,
                    "Promotion candidate must be an ancestor of the approved workflow revision")
        else:
            require(commit == workflow_sha, "Candidate build commit must match the exact approved workflow commit")
        if args.mode == "record-unsigned":
            record_unsigned_build(args.apk, args.aapt, args.provenance, os.environ)
            return
        if args.mode == "verify-unsigned":
            verify_unsigned_build(args.apk, args.aapt, args.provenance, os.environ)
            return
        baseline = baseline_from_env()
        baseline_digest = baseline_apk_hash_from_env()
        github = GitHub()
        ledger, file_sha = github.load_ledger(baseline)
        validate_ledger(ledger, baseline, baseline_digest)
        if args.mode == "reserve":
            require(not args.supersede or valid_hash(args.supersede, 40), "Supersede requires a full commit SHA")
            if not any(row["commit"] == commit for row in ledger["releases"]):
                github.require_current_default_tip(branch, commit)
            entry, complete = reserve(github, ledger, file_sha, commit, args.bump, args.supersede, baseline_digest)
            with Path(os.environ["GITHUB_OUTPUT"]).open("a", encoding="utf-8") as output:
                output.write(f"version={entry['version']}\ncode={entry['code']}\ncomplete={str(complete).lower()}\n"
                             f"staged={str('candidate_sha256' in entry).lower()}\n")
        else:
            entry = next((row for row in ledger["releases"] if row["commit"] == commit), None)
            require(entry, "No production reservation exists for the exact checked-out commit")
            if args.mode == "stage":
                stage(github, ledger, file_sha, entry, args.apk, args.aapt, args.apksigner, args.unsigned_provenance)
            else:
                release = github.release_for(entry["tag"])
                if release and not release["draft"]:
                    require("candidate_sha256" in entry, "This release predates the historical compatibility gate")
                    finalize(github, ledger, file_sha, entry, release)
                else:
                    checks = GitHub(token=os.environ["RELEASE_ACTIONS_READ_TOKEN"])
                    publish(github, ledger, file_sha, entry, os.environ.get("ANDROID_HISTORICAL_UPGRADE_EVIDENCE"),
                            baseline_digest, os.environ.get("ANDROID_RELEASE_QUALIFICATION"), checks)
    except (KeyError, TypeError, OSError, ValueError, HTTPException, subprocess.CalledProcessError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
