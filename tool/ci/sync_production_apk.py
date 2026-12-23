"""Copy the latest approved Android production draft to the local APK folder."""

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from http.client import HTTPException
from pathlib import Path

import production_release as release
from verify_apk import apk_sha256, verify_identity, verify_signer, verify_source_commit


REPOSITORY = "rohansingh3593/Bubble-Time-Progress-App-Flutter-"
APK_FOLDER = Path(__file__).resolve().parents[2] / "artifacts" / "apk"
POLL_SECONDS = 60


class LocalGitHub(release.GitHub):
    def __init__(self):
        self.gh = shutil.which("gh")
        if not self.gh and os.environ.get("ProgramFiles"):
            installed = Path(os.environ["ProgramFiles"]) / "GitHub CLI" / "gh.exe"
            if installed.is_file():
                self.gh = str(installed)
        release.require(self.gh, "Install the GitHub CLI and run gh auth login")
        auth = subprocess.run([self.gh, "auth", "token", "--hostname", "github.com"],
                              stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, timeout=20)
        self.token = auth.stdout.strip()
        release.require(auth.returncode == 0 and self.token,
                        "Run gh auth login with a GitHub account that can access this project's draft releases")
        self.repo_path = f"/repos/{REPOSITORY}"

    def download(self, asset, folder):
        asset_id = asset["id"]
        release.require(release.positive_id(asset_id), "GitHub release asset has an invalid ID")
        with (folder / asset["name"]).open("xb") as stream:
            result = subprocess.run([self.gh, "api", "--hostname", "github.com",
                                     f"{self.repo_path}/releases/assets/{asset_id}",
                                     "-H", "Accept: application/octet-stream"],
                                    stdout=stream, stderr=subprocess.DEVNULL, timeout=900)
        release.require(result.returncode == 0, f"GitHub download failed for {asset['name']} (exit {result.returncode})")


def android_tools(selected):
    names = ("aapt.exe", "apksigner.bat") if os.name == "nt" else ("aapt", "apksigner")
    if selected is not None:
        paths = tuple(selected.resolve() / name for name in names)
        release.require(all(path.is_file() for path in paths), "--build-tools must contain aapt and apksigner")
        return paths

    sdk_roots = [os.environ.get("ANDROID_HOME"), os.environ.get("ANDROID_SDK_ROOT")]
    if os.environ.get("LOCALAPPDATA"):
        sdk_roots.append(Path(os.environ["LOCALAPPDATA"]) / "Android" / "Sdk")
    for sdk in filter(None, sdk_roots):
        folders = [path for path in (Path(sdk) / "build-tools").glob("*")
                   if re.fullmatch(r"\d+\.\d+\.\d+", path.name)]
        for folder in sorted(folders, key=lambda path: tuple(map(int, path.name.split("."))), reverse=True):
            paths = tuple(folder.resolve() / name for name in names)
            if all(path.is_file() for path in paths):
                return paths
    raise ValueError("Set ANDROID_HOME or pass --build-tools with an installed Android SDK Build-Tools folder")


def verify_files(folder, metadata, proof, digests, aapt, apksigner):
    for name, digest in digests.items():
        path = folder / name
        release.require(path.is_file() and path.resolve() == path and f"sha256:{apk_sha256(path)}" == digest,
                        f"Local {name} differs from the approved draft")

    provenance = json.loads((folder / release.BUILD_PROVENANCE).read_bytes())
    release.require(provenance["schema"] in {1, 2} and provenance["candidate"] == metadata
                    and provenance["workflow"] == release.RELEASE_WORKFLOW
                    and provenance["run_id"] == proof["run_id"] and provenance["run_attempt"] == proof["run_attempt"],
                    "Draft build provenance does not match the approved release and signing run")
    apk = folder / release.APK
    verify_identity(apk, aapt, release.PACKAGE, metadata["version_name"], metadata["version_code"], False)
    verify_signer(apk, apksigner, metadata["signer_sha256"])
    verify_source_commit(apk, aapt, metadata["commit"])


def sync_apk(github, output, aapt, apksigner):
    ledger, ledger_sha = github.load_ledger({})
    release.require(ledger_sha and ledger["releases"], "Waiting for an approved Android production draft")
    baseline = ledger["baseline"]
    release.version_parts(baseline["version"])
    release.require(baseline["package"] == release.PACKAGE and release.positive_id(baseline["code"])
                    and baseline["code"] < release.MAX_CODE and release.valid_hash(baseline["signer_sha256"], 64),
                    "The protected production ledger has an invalid baseline")
    configured_signer = os.environ.get("ANDROID_PRODUCTION_CERT_SHA256", "").lower()
    release.require(not configured_signer or configured_signer == baseline["signer_sha256"],
                    "The production ledger signer differs from ANDROID_PRODUCTION_CERT_SHA256")
    release.validate_ledger(ledger, baseline)
    entry = ledger["releases"][-1]
    proof = entry.get("build_provenance")
    release.require(entry["state"] == "reserved" and proof, "Waiting for the latest approved Android production draft")

    draft = github.release_for(entry["tag"])
    release.require(draft and draft["draft"] and draft["target_commitish"] == entry["commit"],
                    f"The approved private draft {entry['tag']} is missing or inaccessible. Check GitHub draft access")
    metadata = release.release_receipt(draft, entry, baseline)
    release.require(metadata["apk_sha256"] == entry["candidate_sha256"], "The draft APK differs from the protected ledger")
    assets = release.candidate_assets(draft)
    release.verify_assets(assets, metadata, build_digest=proof["sha256"])
    digests = release.expected_digests(metadata, build_digest=proof["sha256"])
    github.verify_build_attempt(proof, entry["commit"])
    github.require_production_approval(proof["run_id"])

    release.require(output.resolve() == output, "The APK folder must be inside the local artifacts directory")
    destination = output / entry["tag"]
    if destination.exists():
        verify_files(destination, metadata, proof, digests, aapt, apksigner)
        return destination / release.APK

    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".download-", dir=output) as temporary:
        staging = Path(temporary) / "verified"
        staging.mkdir()
        for asset in assets["assets"]:
            github.download(asset, staging)
        verify_files(staging, metadata, proof, digests, aapt, apksigner)
        release_id = draft["id"]
        release.require(release.positive_id(release_id), "GitHub release has an invalid ID")
        current = github.request("GET", f"/releases/{release_id}", missing=True)
        _, current_ledger_sha = github.load_ledger({})
        release.require(current and current["draft"] and current_ledger_sha == ledger_sha,
                        "The approved draft changed during download. Retry for the current candidate")
        try:
            staging.rename(destination)
        except OSError:
            if not destination.is_dir():
                raise
            verify_files(destination, metadata, proof, digests, aapt, apksigner)
    return destination / release.APK


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--watch", action="store_true", help="Check for a newly approved draft every minute")
    parser.add_argument("--build-tools", type=Path, help="Android SDK Build-Tools folder containing aapt and apksigner")
    args = parser.parse_args()
    try:
        aapt, apksigner = android_tools(args.build_tools)
        github = LocalGitHub()
        previous = None
        while True:
            try:
                message = f"Verified production APK at {sync_apk(github, APK_FOLDER, aapt, apksigner)}"
                status = 0
            except (HTTPException, KeyError, OSError, ValueError, subprocess.SubprocessError) as error:
                message = str(error)
                status = 1
            if message != previous:
                print(message, file=sys.stderr if status else sys.stdout, flush=True)
                previous = message
            if not args.watch:
                return status
            time.sleep(POLL_SECONDS)
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print(str(error), file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        return 130


if __name__ == "__main__":
    sys.exit(main())
