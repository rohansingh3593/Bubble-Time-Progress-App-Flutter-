"""Verify local production APK sync using synthetic releases and a fake GitHub client."""

import hashlib
import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import MagicMock, patch

import production_release as release
import sync_production_apk as sync


class SyncProductionApkTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.output = Path(temporary.name).resolve() / "artifacts" / "apk"
        self.baseline = {"package": release.PACKAGE, "version": "1.4.8", "code": 257, "signer_sha256": "b" * 64}
        self.ledger = {"schema": 1, "baseline": self.baseline, "releases": []}
        self.entry, _ = release.allocate(self.ledger, "a" * 40, "patch", "")
        self.apk = b"PK\x03\x04\r\n\x00\xffsynthetic APK"
        self.entry["candidate_sha256"] = hashlib.sha256(self.apk).hexdigest()
        self.metadata = release.receipt(self.entry, self.baseline, self.entry["candidate_sha256"])
        self.provenance = {"schema": 2, "candidate": self.metadata, "workflow": release.RELEASE_WORKFLOW,
                           "run_id": 8, "run_attempt": 2}
        self.payloads = {release.APK: self.apk, release.CHECKSUM: release.checksum(self.entry["candidate_sha256"]),
                         release.RECEIPT: release.json_bytes(self.metadata)}
        self.refresh_provenance()
        self.assets = [{"id": index, "name": name, "state": "uploaded",
                        "digest": f"sha256:{hashlib.sha256(data).hexdigest()}"}
                       for index, (name, data) in enumerate(self.payloads.items(), 1)]
        self.draft = {"id": 123, "draft": True, "target_commitish": self.entry["commit"], "assets": self.assets,
                      "body": "<!-- momentum-android-release " + json.dumps(self.metadata) + " -->\n"}
        self.github = MagicMock(spec=sync.LocalGitHub)
        self.github.load_ledger.return_value = self.ledger, "ledger-sha"
        self.github.release_for.return_value = self.draft
        self.github.request.return_value = self.draft
        self.github.download.side_effect = self.fake_download
        for name in ("verify_identity", "verify_signer", "verify_source_commit"):
            verifier = patch.object(sync, name)
            setattr(self, name, verifier.start())
            self.addCleanup(verifier.stop)
        signer = patch.dict(sync.os.environ, ANDROID_PRODUCTION_CERT_SHA256="")
        signer.start()
        self.addCleanup(signer.stop)

    def refresh_provenance(self):
        data = release.json_bytes(self.provenance)
        self.payloads[release.BUILD_PROVENANCE] = data
        self.entry["build_provenance"] = {"run_id": 8, "run_attempt": 2, "sha256": hashlib.sha256(data).hexdigest()}
        return f"sha256:{self.entry['build_provenance']['sha256']}"

    def fake_download(self, asset, folder):
        (folder / asset["name"]).write_bytes(self.payloads[asset["name"]])

    def download(self):
        return sync.sync_apk(self.github, self.output, "aapt", "apksigner")

    def test_verifies_and_saves_a_versioned_copy_then_reuses_it(self):
        previous = self.output / "android-v1.4.8" / release.APK
        previous.parent.mkdir(parents=True)
        previous.write_bytes(b"previous good version")

        apk = self.download()
        self.assertEqual(apk, self.output / self.entry["tag"] / release.APK)
        self.assertEqual(apk.read_bytes(), self.apk)
        self.assertEqual(previous.read_bytes(), b"previous good version")
        self.assertEqual({file.name for file in apk.parent.iterdir()}, set(self.payloads))
        self.github.verify_build_attempt.assert_called_once_with(self.entry["build_provenance"], self.entry["commit"])
        self.github.require_production_approval.assert_called_once_with(8)
        staged_apk = self.verify_identity.call_args.args[0]
        self.verify_identity.assert_called_once_with(staged_apk, "aapt", release.PACKAGE, "1.4.9", 258, False)
        self.verify_signer.assert_called_once_with(staged_apk, "apksigner", self.baseline["signer_sha256"])
        self.verify_source_commit.assert_called_once_with(staged_apk, "aapt", self.entry["commit"])

        self.assertEqual(self.download(), apk)
        self.assertEqual(self.github.download.call_count, len(self.payloads))

    def test_waits_for_the_newest_reservation_to_be_signed(self):
        release.allocate(self.ledger, "d" * 40, "minor", self.entry["commit"])
        with self.assertRaisesRegex(ValueError, "Waiting for the latest approved"):
            self.download()
        self.github.download.assert_not_called()
        self.assertFalse(self.output.exists())

    def test_rejects_published_or_failed_signing_run_before_download(self):
        self.draft["draft"] = False
        with self.assertRaisesRegex(ValueError, "private draft.*missing or inaccessible"):
            self.download()
        self.draft["draft"] = True
        self.github.verify_build_attempt.side_effect = ValueError("exact signing run did not succeed")
        with self.assertRaisesRegex(ValueError, "exact signing run did not succeed"):
            self.download()
        self.github.download.assert_not_called()

    def test_discard_corrupted_bytes_and_wrong_signing_provenance(self):
        self.payloads[release.APK] = b"wrong APK contents"
        with self.assertRaisesRegex(ValueError, "momentum.apk differs"):
            self.download()
        self.assertEqual(list(self.output.iterdir()), [])
        self.payloads[release.APK] = self.apk
        self.provenance["run_attempt"] = 1
        self.assets[-1]["digest"] = self.refresh_provenance()
        with self.assertRaisesRegex(ValueError, "provenance does not match"):
            self.download()
        self.assertEqual(list(self.output.iterdir()), [])
        self.verify_identity.assert_not_called()

    def test_draft_changes_during_transfer_leave_previous_version_intact(self):
        previous = self.output / "android-v1.4.8" / release.APK
        previous.parent.mkdir(parents=True)
        previous.write_bytes(b"previous good version")
        self.github.load_ledger.side_effect = [(self.ledger, "before"), (self.ledger, "after")]
        with self.assertRaisesRegex(ValueError, "draft changed during download"):
            self.download()
        self.assertEqual(list(self.output.iterdir()), [previous.parent])
        self.assertEqual(previous.read_bytes(), b"previous good version")

    def test_preserves_an_existing_destination_with_mismatched_bytes(self):
        apk = self.download()
        apk.write_bytes(b"existing local file")
        with self.assertRaisesRegex(ValueError, "momentum.apk differs"):
            self.download()
        self.assertEqual(apk.read_bytes(), b"existing local file")
        self.assertEqual(self.github.download.call_count, len(self.payloads))

    def test_asset_download_uses_binary_stream_and_authenticated_asset_id(self):
        github = sync.LocalGitHub.__new__(sync.LocalGitHub)
        github.gh = "gh"
        github.repo_path = f"/repos/{sync.REPOSITORY}"
        self.output.mkdir(parents=True)

        def run(command, *, stdout, stderr, timeout):
            stdout.write(self.apk)
            return subprocess.CompletedProcess(command, 0)

        with patch.object(sync.subprocess, "run", side_effect=run) as cli:
            github.download(self.assets[0], self.output)
        command = cli.call_args.args[0]
        self.assertIn(f"/repos/{sync.REPOSITORY}/releases/assets/1", command)
        self.assertIn("Accept: application/octet-stream", command)
        self.assertEqual((self.output / release.APK).read_bytes(), self.apk)


if __name__ == "__main__":
    unittest.main()
