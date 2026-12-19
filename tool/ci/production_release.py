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

from verify_apk import verify, verify_signer


PACKAGE = "com.example.momentum"
BRANCH = "android-release-ledger"
LEDGER = "production/android-ledger.json"
MAX_CODE = 2_100_000_000
APK = "momentum.apk"
CHECKSUM = "SHA256SUMS.txt"
RECEIPT = "release.json"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def version_parts(value):
    require(isinstance(value, str) and re.fullmatch(r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}", value),
            "Expected a production version name in MAJOR.MINOR.PATCH format")
    return tuple(map(int, value.split(".")))


def valid_hash(value, length):
    return isinstance(value, str) and re.fullmatch(rf"[0-9a-f]{{{length}}}", value)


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


def tag_for(version):
    return f"android-v{version}"


def validate_ledger(ledger, baseline):
    require(ledger["schema"] == 1 and ledger["baseline"] == baseline,
            "The production baseline must match the ledger exactly")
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


class GitHub:
    def __init__(self):
        repo = os.environ["GITHUB_REPOSITORY"]
        require(re.fullmatch(r"[\w.-]+/[\w.-]+", repo), "Invalid GitHub repository name")
        self.repo_path = f"/repos/{repo}"
        self.token = os.environ["GH_TOKEN"]

    def request(self, method, path, *, payload=None, upload=None, missing=False):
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
                require(200 <= response.status < 300, f"GitHub {method} request failed with HTTP {response.status}")
                return json.load(response)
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


def expected_digests(metadata):
    apk_hash = metadata["apk_sha256"]
    return {APK: "sha256:" + apk_hash, CHECKSUM: "sha256:" + hashlib.sha256(checksum(apk_hash)).hexdigest(),
            RECEIPT: "sha256:" + hashlib.sha256(json_bytes(metadata)).hexdigest()}


def verify_assets(release, metadata):
    expected = expected_digests(metadata)
    assets = release["assets"]
    actual = {asset["name"]: asset.get("digest") for asset in assets if asset["state"] == "uploaded"}
    require(len(assets) == len(expected) and actual == expected,
            "GitHub release assets differ from the verified APK and receipt")


def verify_draft(github, release_id, entry, baseline, metadata):
    for attempt in range(5):
        draft = github.request("GET", f"/releases/{release_id}")
        require(draft["draft"] and release_receipt(draft, entry, baseline) == metadata,
                "Draft state changed before publication")
        if len(draft["assets"]) == 3 and all(asset.get("digest") for asset in draft["assets"]):
            verify_assets(draft, metadata)
            return
        if attempt < 4:
            time.sleep(2)
    raise ValueError("GitHub asset digests are not ready. Retry the reserved release")


def finalize(github, ledger, file_sha, entry, release):
    github.check_tag(entry)
    require(not release["draft"] and not release["prerelease"], "The reserved release is not a published production release")
    metadata = release_receipt(release, entry, ledger["baseline"])
    verify_assets(release, metadata)
    apk_hash = metadata["apk_sha256"]
    if entry["state"] == "published":
        require(entry["apk_sha256"] == apk_hash and entry["release_id"] == release["id"],
                "Published release no longer matches the recorded ledger receipt")
    else:
        entry.update(state="published", apk_sha256=apk_hash, release_id=release["id"])
        github.save_ledger(ledger, file_sha)
    print(f"Verified production release {entry['tag']} at {release['html_url']}")


def reserve(github, ledger, file_sha, commit, bump, supersede):
    existing = ledger["releases"]
    if supersede and existing and existing[-1]["commit"] == supersede:
        release = github.release_for(existing[-1]["tag"])
        require(not release or release["draft"], "Retry the already-published reservation to reconcile its receipt")
    entry, changed = allocate(ledger, commit, bump, supersede)
    if changed:
        require(github.release_for(entry["tag"]) is None, "Reserved tag already has a GitHub release")
        file_sha = github.save_ledger(ledger, file_sha)
    release = github.release_for(entry["tag"])
    complete = release is not None and not release["draft"]
    if complete:
        finalize(github, ledger, file_sha, entry, release)
    else:
        require(entry["state"] == "reserved", "A published release is missing from GitHub")
    return entry, complete


def publish(github, ledger, file_sha, entry, apk, aapt, apksigner):
    require(entry["state"] == "reserved" and entry == ledger["releases"][-1],
            "Only the newest authorized reservation can publish")
    baseline = ledger["baseline"]
    verified = verify(apk, aapt, True, entry["version"], entry["code"])
    verify_signer(apk, apksigner, baseline["signer_sha256"])
    metadata = receipt(entry, baseline, verified["sha256"])
    github.check_tag(entry, create=True)
    release = github.release_for(entry["tag"])
    if release and not release["draft"]:
        finalize(github, ledger, file_sha, entry, release)
        return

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
        require(all(asset["name"] in {APK, CHECKSUM, RECEIPT} for asset in release["assets"]),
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
    for name, data in ((CHECKSUM, checksum(metadata["apk_sha256"])), (RECEIPT, json_bytes(metadata))):
        github.request("POST", f"{target}?{urlencode({'name': name})}", upload=(data, len(data), "text/plain"))
    verify_draft(github, release["id"], entry, baseline, metadata)
    github.check_tag(entry)
    published = github.request("PATCH", f"/releases/{release['id']}", payload={"draft": False, "make_latest": "true"})
    finalize(github, ledger, file_sha, entry, published)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_subparsers(dest="mode", required=True)
    prepare = modes.add_parser("reserve")
    prepare.add_argument("--bump", choices=("patch", "minor", "major"), default="patch")
    prepare.add_argument("--supersede", default="")
    finish = modes.add_parser("publish")
    finish.add_argument("apk", type=Path)
    finish.add_argument("aapt", type=Path)
    finish.add_argument("apksigner", type=Path)
    args = parser.parse_args()
    try:
        commit = os.environ["GITHUB_SHA"]
        branch = os.environ["RELEASE_DEFAULT_BRANCH"]
        require(os.environ["GITHUB_EVENT_NAME"] == "workflow_dispatch" and os.environ["GITHUB_REF"] == f"refs/heads/{branch}",
                "Production release must be dispatched from the default branch")
        require(valid_hash(commit, 40) and commit == os.environ["RELEASE_COMMIT"] and
                subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip() == commit,
                "Release commit must match the exact approved workflow commit and checkout")
        baseline = baseline_from_env()
        github = GitHub()
        ledger, file_sha = github.load_ledger(baseline)
        validate_ledger(ledger, baseline)
        if args.mode == "reserve":
            require(not args.supersede or valid_hash(args.supersede, 40), "Supersede requires a full commit SHA")
            if not any(row["commit"] == commit for row in ledger["releases"]):
                github.require_current_default_tip(branch, commit)
            entry, complete = reserve(github, ledger, file_sha, commit, args.bump, args.supersede)
            with Path(os.environ["GITHUB_OUTPUT"]).open("a", encoding="utf-8") as output:
                output.write(f"version={entry['version']}\ncode={entry['code']}\ncomplete={str(complete).lower()}\n")
        else:
            entry = next((row for row in ledger["releases"] if row["commit"] == commit), None)
            require(entry, "No production reservation exists for the exact checked-out commit")
            publish(github, ledger, file_sha, entry, args.apk, args.aapt, args.apksigner)
    except (KeyError, OSError, ValueError, HTTPException, subprocess.CalledProcessError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
