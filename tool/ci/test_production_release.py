"""Exercise production allocation and reconciliation without writing to GitHub."""

import copy
import hashlib
import io
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit

import production_release as release
from check_android_release_eligibility import validate_protections, validate_selection
from verify_apk import verify_signer


BASELINE = {"package": release.PACKAGE, "version": "1.4.8", "code": 257, "signer_sha256": "b" * 64}
COMMIT_A = "a" * 40
COMMIT_B = "b" * 40


class ReleaseEligibilityTests(unittest.TestCase):
    def test_only_the_reviewed_protected_main_dispatch_qualifies(self):
        selection = {
            "GITHUB_EVENT_NAME": "workflow_dispatch",
            "DEFAULT_BRANCH": "main",
            "GITHUB_REF": "refs/heads/main",
            "GITHUB_REF_PROTECTED": "true",
            "REQUESTED_COMMIT": COMMIT_A,
            "GITHUB_SHA": COMMIT_A,
        }
        validate_selection(selection)
        rejected = (
            ("GITHUB_EVENT_NAME", "push"),
            ("GITHUB_EVENT_NAME", "pull_request"),
            ("GITHUB_REF", "refs/heads/develop"),
            ("GITHUB_REF", "refs/heads/feature/example"),
            ("GITHUB_REF", "refs/tags/main"),
            ("GITHUB_REF_PROTECTED", "false"),
            ("REQUESTED_COMMIT", ""),
            ("REQUESTED_COMMIT", COMMIT_B),
        )
        for name, value in rejected:
            with self.subTest(name=name, value=value):
                with self.assertRaisesRegex(ValueError, "protected main"):
                    validate_selection({**selection, name: value})

    def test_production_protections_must_all_be_present(self):
        responses = {
            "/rules/branches/main": [{"type": "pull_request", "parameters": {
                "required_approving_review_count": 1, "dismiss_stale_reviews_on_push": True,
            }}],
            "/environments/production": {
                "can_admins_bypass": False,
                "deployment_branch_policy": {"custom_branch_policies": True},
                "protection_rules": [{"type": "required_reviewers", "prevent_self_review": True,
                                      "reviewers": [{"type": "Team"}]}],
            },
            "/environments/production/deployment-branch-policies": {
                "total_count": 1, "branch_policies": [{"type": "branch", "name": "main"}],
            },
        }
        github = release.GitHub.__new__(release.GitHub)
        with patch.object(github, "request", side_effect=lambda method, path: responses[path]):
            validate_protections(github)
            for path, change in (
                ("/rules/branches/main", []),
                ("/environments/production", {"can_admins_bypass": True}),
                ("/environments/production", {"protection_rules": []}),
                ("/environments/production", {"deployment_branch_policy": None}),
                ("/environments/production/deployment-branch-policies", {"total_count": 0}),
                ("/environments/production/deployment-branch-policies", {
                    "total_count": 1, "branch_policies": [{"type": "tag", "name": "main"}],
                }),
            ):
                with self.subTest(path=path, change=change):
                    rejected = change
                    if isinstance(change, dict):
                        rejected = {**responses[path], **change}
                    with patch.dict(responses, {path: rejected}), self.assertRaises(ValueError):
                        validate_protections(github)


class LedgerFixture:
    def __init__(self):
        self.ledger = {"schema": 1, "baseline": BASELINE, "releases": []}
        self.file_sha = None
        self.release = None
        self.tag_checked = None

    def load_ledger(self, baseline):
        return copy.deepcopy(self.ledger), self.file_sha

    def save_ledger(self, ledger, file_sha):
        if file_sha != self.file_sha:
            raise ValueError("CAS conflict")
        self.file_sha = "ledger-v1" if self.file_sha is None else "ledger-v2"
        self.ledger = copy.deepcopy(ledger)
        return self.file_sha

    def release_for(self, tag):
        if self.release and self.release["tag_name"] == tag:
            return copy.deepcopy(self.release)
        return None

    def check_tag(self, entry, *, create=False):
        self.tag_checked = (entry["tag"], entry["commit"])


class PublishingFixture(LedgerFixture):
    def request(self, method, path, *, payload=None, upload=None):
        if path == "/releases/generate-notes":
            return {"body": "Test changelog"}
        if path == "/releases" and method == "POST":
            assert payload["draft"]
            self.release = {**payload, "id": 12, "assets": [], "html_url": "https://example.invalid/release",
                            "upload_url": "https://uploads.github.com/repos/test/project/releases/12/assets{?name}"}
        elif upload:
            assert self.release["draft"]
            data, size, _ = upload
            content = data.read() if hasattr(data, "read") else data
            assert len(content) == size
            name = parse_qs(urlsplit(path).query)["name"][0]
            self.release["assets"].append({"name": name, "state": "uploaded",
                                           "digest": "sha256:" + hashlib.sha256(content).hexdigest()})
        elif path == "/releases/12" and method == "PATCH":
            assert len(self.release["assets"]) == 3
            self.release.update(payload)
        elif not (path == "/releases/12" and method == "GET"):
            raise AssertionError(f"Unexpected GitHub request {method} {path}")
        return copy.deepcopy(self.release)


class GitHubTransportTests(unittest.TestCase):
    def setUp(self):
        with patch.dict(os.environ, {"GITHUB_REPOSITORY": "test/project", "GH_TOKEN": "fixture"}):
            self.github = release.GitHub()

    def test_asset_upload_streams_to_the_expected_https_repository(self):
        apk = io.BytesIO(b"apk")
        with patch("production_release.HTTPSConnection") as connect:
            connection = connect.return_value
            response = connection.getresponse.return_value.__enter__.return_value
            response.status = 201
            response.read.return_value = b'{"id": 1}'
            result = self.github.request("POST", "https://uploads.github.com/repos/test/project/releases/12/assets?name=app.apk",
                                         upload=(apk, 3, "application/vnd.android.package-archive"))

        self.assertEqual(result, {"id": 1})
        connect.assert_called_once_with("uploads.github.com", timeout=300)
        self.assertEqual(connection.request.call_args.args,
                         ("POST", "/repos/test/project/releases/12/assets?name=app.apk"))
        self.assertIs(connection.request.call_args.kwargs["body"], apk)
        headers = connection.request.call_args.kwargs["headers"]
        self.assertEqual(headers["Content-Length"], "3")
        self.assertEqual(headers["Authorization"], "Bearer fixture")
        self.assertIn("User-Agent", headers)
        connection.close.assert_called_once()

    def test_upload_rejects_unexpected_origins_and_paths_before_sending_credentials(self):
        for destination in ("http://uploads.github.com/repos/test/project/releases/12/assets",
                            "https://example.invalid/repos/test/project/releases/12/assets",
                            "https://uploads.github.com/repos/other/project/releases/12/assets",
                            "https://uploads.github.com/repos/test/project/releases/12"):
            with self.subTest(destination=destination), patch("production_release.HTTPSConnection") as connect:
                with self.assertRaisesRegex(ValueError, "Unexpected GitHub release upload destination"):
                    self.github.request("POST", destination, upload=(b"apk", 3, "application/octet-stream"))
                connect.assert_not_called()

    def test_api_handles_missing_responses_without_following_redirects(self):
        with patch("production_release.HTTPSConnection") as connect:
            connection = connect.return_value
            response = connection.getresponse.return_value.__enter__.return_value
            response.status = 404
            self.assertIsNone(self.github.request("GET", "/releases/12", missing=True))
            response.status = 302
            with self.assertRaisesRegex(ValueError, "failed with HTTP 302"):
                self.github.request("GET", "/releases/12", missing=True)
            self.assertEqual(connect.call_count, 2)
            self.assertEqual(connection.request.call_count, 2)
            self.assertEqual(connection.close.call_count, 2)
            connect.assert_called_with("api.github.com", timeout=30)
            connection.request.assert_called_with("GET", "/repos/test/project/releases/12", body=None,
                                                  headers=connection.request.call_args.kwargs["headers"])
            response.getheader.assert_not_called()


class ProductionReleaseTests(unittest.TestCase):
    def setUp(self):
        self.github = LedgerFixture()
        self.ledger, self.file_sha = self.github.load_ledger(BASELINE)

    def reserve(self, commit=COMMIT_A, bump="patch", supersede=""):
        self.ledger, self.file_sha = self.github.load_ledger(BASELINE)
        return release.reserve(self.github, self.ledger, self.file_sha, commit, bump, supersede)

    def hosted_release(self, entry, apk_hash="f" * 64):
        metadata = release.receipt(entry, BASELINE, apk_hash)
        marker = json.dumps(metadata, separators=(",", ":"))
        return {"id": 12, "tag_name": entry["tag"], "body": f"<!-- momentum-android-release {marker} -->\n",
                "draft": False, "prerelease": False, "html_url": "https://example.invalid/release",
                "assets": [{"name": name, "digest": digest, "state": "uploaded"}
                           for name, digest in release.expected_digests(metadata).items()]}

    def test_baseline_must_be_set_and_match_authoritative_ledger(self):
        with patch.dict(os.environ, {}, clear=True):
            with self.assertRaisesRegex(ValueError, "version name"):
                release.baseline_from_env()
        with patch.dict(os.environ, {"ANDROID_BASELINE_APPLICATION_ID": release.PACKAGE,
                                    "ANDROID_BASELINE_VERSION_NAME": "1.4.8", "ANDROID_BASELINE_VERSION_CODE": "257",
                                    "ANDROID_PRODUCTION_CERT_SHA256": "B" * 64}, clear=True):
            self.assertEqual(release.baseline_from_env(), BASELINE)
            os.environ["ANDROID_BASELINE_APPLICATION_ID"] = "com.example.momentum.production"
            with self.assertRaisesRegex(ValueError, "distributed APK application ID"):
                release.baseline_from_env()
        with self.assertRaisesRegex(ValueError, "baseline must match"):
            release.validate_ledger(self.ledger, {**BASELINE, "signer_sha256": "c" * 64})

    def test_allocate_above_baseline_and_retry_the_same_commit(self):
        first, complete = self.reserve()
        self.assertEqual((first["version"], first["code"], complete), ("1.4.9", 258, False))
        self.assertEqual(self.reserve(bump="major"), (first, False))
        self.assertEqual(len(self.github.ledger["releases"]), 1)

    def test_new_commit_requires_explicit_supersede_and_never_reuses_code(self):
        first, _ = self.reserve()
        with self.assertRaisesRegex(ValueError, "Retry the outstanding release"):
            self.reserve(COMMIT_B)
        second, _ = self.reserve(COMMIT_B, "minor", COMMIT_A)
        self.assertEqual((second["version"], second["code"]), ("1.5.0", first["code"] + 1))
        self.assertEqual(self.github.ledger["releases"][0]["state"], "abandoned")
        with self.assertRaisesRegex(ValueError, "abandoned release"):
            self.reserve()
        release.validate_ledger(self.github.ledger, BASELINE)

    def test_compare_and_set_blocks_stale_ledger_write(self):
        stale, stale_sha = self.github.load_ledger(BASELINE)
        self.reserve()
        with self.assertRaisesRegex(ValueError, "CAS conflict"):
            self.github.save_ledger(stale, stale_sha)

    def test_missing_ledger_cannot_reinitialize_after_existing_history(self):
        with patch.dict(os.environ, {"GITHUB_REPOSITORY": "test/project", "GH_TOKEN": "fixture"}):
            github = release.GitHub()
        with patch.object(github, "request", side_effect=[None, {"ref": "refs/heads/android-release-ledger"},
                                                          [{"sha": COMMIT_A}]]):
            with self.assertRaisesRegex(ValueError, "previously existed"):
                github.load_ledger(BASELINE)

    def test_old_workflow_cannot_reserve_a_new_version_after_default_branch_moves(self):
        with patch.dict(os.environ, {"GITHUB_REPOSITORY": "test/project", "GH_TOKEN": "fixture"}):
            github = release.GitHub()
        with patch.object(github, "request", return_value={"object": {"type": "commit", "sha": COMMIT_B}}):
            with self.assertRaisesRegex(ValueError, "current default-branch tip"):
                github.require_current_default_tip("main", COMMIT_A)

    def test_draft_waits_for_github_asset_digests(self):
        entry, _ = self.reserve()
        ready = {**self.hosted_release(entry), "draft": True}
        pending = copy.deepcopy(ready)
        pending["assets"][0]["digest"] = None
        with patch.object(PublishingFixture, "request", side_effect=[pending, ready]) as request, \
             patch("production_release.time.sleep") as wait:
            release.verify_draft(PublishingFixture(), ready["id"], entry, BASELINE,
                                 release.receipt(entry, BASELINE, "f" * 64))
        self.assertEqual(request.call_count, 2)
        wait.assert_called_once_with(2)

    def test_duplicate_and_decreasing_codes_fail_validation(self):
        first, _ = self.reserve()
        second, _ = self.reserve(COMMIT_B, "patch", COMMIT_A)
        for code in (first["code"], BASELINE["code"]):
            with self.subTest(code=code):
                tampered = copy.deepcopy(self.github.ledger)
                tampered["releases"][1] = {**second, "code": code}
                with self.assertRaisesRegex(ValueError, "duplicate, decreasing"):
                    release.validate_ledger(tampered, BASELINE)

    def test_publish_retry_reconciles_remote_commit_and_checksum_once(self):
        entry, _ = self.reserve()
        self.github.release = self.hosted_release(entry)
        with self.assertRaisesRegex(ValueError, "retry|Retry"):
            self.reserve(COMMIT_B, "patch", COMMIT_A)
        published, complete = self.reserve()
        self.assertTrue(complete)
        self.assertEqual(published["state"], "published")
        self.assertEqual(published["apk_sha256"], "f" * 64)
        self.assertEqual(self.github.tag_checked, (entry["tag"], COMMIT_A))
        subsequent, _ = self.reserve(COMMIT_B)
        self.assertEqual(subsequent["code"], 259)
        self.assertEqual(self.reserve(), (published, True))

    def test_remote_artifact_change_does_not_mark_release_as_published(self):
        entry, _ = self.reserve()
        self.github.release = self.hosted_release(entry)
        self.github.release["assets"][0]["digest"] = "sha256:" + "a" * 64
        with self.assertRaisesRegex(ValueError, "assets differ"):
            self.reserve()
        self.assertEqual(self.github.ledger["releases"][0]["state"], "reserved")

    def test_verified_assets_are_uploaded_to_a_draft_before_publication(self):
        self.github = PublishingFixture()
        entry, _ = self.reserve()
        ledger, file_sha = self.github.load_ledger(BASELINE)
        with tempfile.TemporaryDirectory() as workdir:
            apk = Path(workdir) / "fixture.apk"
            apk.write_bytes(b"synthetic APK bytes")
            expected_hash = hashlib.sha256(apk.read_bytes()).hexdigest()
            with patch("production_release.verify", return_value={"sha256": expected_hash}) as verify, \
                 patch("production_release.verify_signer") as signer:
                release.publish(self.github, ledger, file_sha, ledger["releases"][0], apk,
                                Path("aapt"), Path("apksigner"))
                verify.assert_called_once_with(apk, Path("aapt"), True, entry["version"], entry["code"])
                signer.assert_called_once_with(apk, Path("apksigner"), BASELINE["signer_sha256"])
        self.assertFalse(self.github.release["draft"])
        self.assertIn("Test changelog", self.github.release["body"])
        self.assertEqual(self.github.ledger["releases"][0]["apk_sha256"], expected_hash)

    def test_apk_signer_pin_rejects_wrong_and_multiple_signers(self):
        apk = Path(tempfile.gettempdir()) / "fixture.apk"
        approved = BASELINE["signer_sha256"]
        correct_output = f"Signer #1 certificate SHA-256 digest: {approved}\n"
        with patch("verify_apk.subprocess.check_output", return_value=correct_output):
            self.assertEqual(verify_signer(apk, Path("apksigner"), approved), approved)
        for bad_output in (correct_output.replace(approved, "a" * 64), correct_output * 2, ""):
            with self.subTest(bad_output=bad_output):
                with patch("verify_apk.subprocess.check_output", return_value=bad_output):
                    with self.assertRaisesRegex(ValueError, "exactly one signer"):
                        verify_signer(apk, Path("apksigner"), approved)


if __name__ == "__main__":
    unittest.main()
