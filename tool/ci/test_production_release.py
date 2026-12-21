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
from verify_apk import verify_historical, verify_signer, verify_source_commit, verify


BASELINE = {"package": release.PACKAGE, "version": "1.4.8", "code": 257, "signer_sha256": "b" * 64}
COMMIT_A = "a" * 40
COMMIT_B = "b" * 40
BASELINE_APK = "3" * 64
OLDEST_APK = "2" * 64


def historical_fixture(candidate):
    def source(version, code, digest):
        return {"version_name": version, "version_code": code, "application_id": release.PACKAGE,
                "signer_sha256": BASELINE["signer_sha256"], "apk_sha256": digest,
                "schema_version": 1, "provenance": "Synthetic unit test fixture"}

    paths = {
        "oldest-to-candidate": [OLDEST_APK], "previous-to-candidate": [BASELINE_APK],
        "consecutive": [OLDEST_APK, BASELINE_APK], "skipped": [OLDEST_APK],
        "offline": [BASELINE_APK], "pending-sync": [BASELINE_APK],
        "large-with-attachments": [BASELINE_APK], "interrupted-restart": [BASELINE_APK],
        "staging-sync": [BASELINE_APK], "low-storage": [BASELINE_APK],
        "incompatible-signing": [BASELINE_APK], "incompatible-package": [BASELINE_APK],
    }
    return {"schema": 1, "kind": "historical-production", "candidate": candidate,
            "historical_apks": [source("1.4.7", 256, OLDEST_APK), source("1.4.8", 257, BASELINE_APK)],
            "scenarios": {name: {"source_apk_sha256": hashes, "passed": True, "cold_restarts": 2,
                                 "before_data_sha256": "4" * 64, "after_data_sha256": "4" * 64,
                                 "report_sha256": "5" * 64} for name, hashes in paths.items()}}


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
        validate_selection({**selection, "REQUESTED_COMMIT": COMMIT_B, "STAGE_ONLY": "false", "VERIFY_ONLY": "false"})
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
            }}, {"type": "required_status_checks", "parameters": {
                "strict_required_status_checks_policy": True,
                "required_status_checks": [{"context": "Repository quality gate", "integration_id": 15368}],
            }}, {"type": "deletion"}, {"type": "non_fast_forward"}],
            "/rules/branches/android-release-ledger": [
                {"type": rule} for rule in ("update", "deletion", "non_fast_forward")
            ],
            "/rulesets?targets=tag&per_page=100&page=1": [{"id": 43, "enforcement": "active", "target": "tag"}],
            "/rulesets/43": {"target": "tag", "enforcement": "active",
                              "conditions": {"ref_name": {"include": ["refs/tags/android-v*"], "exclude": []}},
                              "rules": [{"type": rule} for rule in ("creation", "update", "deletion")]},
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
                ("/rules/branches/main", responses["/rules/branches/main"][:1]),
                ("/rules/branches/main", responses["/rules/branches/main"][:2]),
                ("/rules/branches/android-release-ledger", [{"type": "deletion"}]),
                ("/rulesets?targets=tag&per_page=100&page=1", []),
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
            self.release["assets"].append({"name": name, "state": "uploaded", "id": len(self.release["assets"]) + 1,
                                           "digest": "sha256:" + hashlib.sha256(content).hexdigest()})
        elif path == "/releases/12" and method == "PATCH":
            if payload.get("draft") is False:
                assert len(self.release["assets"]) == 6
            self.release.update(payload)
        elif not (path == "/releases/12" and method == "GET"):
            raise AssertionError(f"Unexpected GitHub request {method} {path}")
        return copy.deepcopy(self.release)


class GitHubTransportTests(unittest.TestCase):
    def setUp(self):
        with patch.dict(os.environ, {"GITHUB_REPOSITORY": "test/project", "GH_TOKEN": "fixture"}):
            self.github = release.GitHub()

    def test_verifies_exact_successful_build_attempt_from_main(self):
        proof = {"run_id": 170, "run_attempt": 2}
        good = {"id": 170, "run_attempt": 2, "head_sha": COMMIT_A, "head_branch": "main",
                "path": release.RELEASE_WORKFLOW + "@main", "event": "workflow_dispatch", "status": "completed",
                "conclusion": "success"}
        with patch.object(self.github, "request", return_value=good) as request:
            self.github.verify_build_attempt(proof, COMMIT_A)
            request.assert_called_once_with("GET", "/actions/runs/170/attempts/2")
        for name, value in (("id", 171), ("run_attempt", 1), ("head_sha", COMMIT_B), ("head_branch", "develop"),
                            ("path", ".github/workflows/other.yml@main"), ("event", "push"),
                            ("status", "in_progress"), ("conclusion", "failure")):
            with self.subTest(name=name), patch.object(self.github, "request", return_value={**good, name: value}):
                with self.assertRaisesRegex(ValueError, "exact build and regression run"):
                    self.github.verify_build_attempt(proof, COMMIT_A)

    def test_artifact_must_bind_genuine_receipt_and_successful_intake(self):
        metadata = {"apk_sha256": "d" * 64, "commit": COMMIT_A}
        history = "e" * 64
        row = {"artifact_id": 31, "artifact_sha256": "c" * 64}
        artifact_name = f"release-qualification-historical-upgrades-{metadata['apk_sha256']}-{history}"
        associated_run = {"id": 55, "repository_id": 23, "head_repository_id": 23,
                          "head_sha": COMMIT_A, "head_branch": "main"}
        artifact = {"id": 31, "expired": False, "size_in_bytes": 20, "name": artifact_name,
                    "digest": "sha256:" + row["artifact_sha256"], "workflow_run": associated_run}
        run = {"head_branch": "main", "head_sha": COMMIT_A, "path": release.EVIDENCE_WORKFLOW + "@main",
               "event": "workflow_dispatch", "status": "completed", "conclusion": "success"}
        with patch.object(self.github, "request", side_effect=[artifact, run]):
            self.github.verify_qualification_artifact("historical-upgrades", row, metadata, history)
        for patch_artifact in ({"name": artifact_name[:-1] + "f"}, {"expired": True}, {"digest": None},
                               {"workflow_run": {**associated_run, "head_repository_id": 24}}):
            with self.subTest(change=patch_artifact), patch.object(self.github, "request",
                                                                   return_value={**artifact, **patch_artifact}):
                with self.assertRaisesRegex(ValueError, "artifact for historical-upgrades"):
                    self.github.verify_qualification_artifact("historical-upgrades", row, metadata, history)
        with patch.object(self.github, "request", side_effect=[artifact, {**run, "conclusion": "cancelled"}]):
            with self.assertRaisesRegex(ValueError, "successful evidence intake run"):
                self.github.verify_qualification_artifact("historical-upgrades", row, metadata, history)

    def test_approval_history_requires_explicit_production_approval(self):
        staging = {"state": "approved", "environments": [{"name": "staging"}]}
        rejected = {"state": "rejected", "environments": [{"name": "Production"}]}
        with patch.object(self.github, "request", return_value=[staging, rejected]):
            with self.assertRaisesRegex(ValueError, "production environment approval"):
                self.github.require_production_approval(170)
        with patch.object(self.github, "request", return_value=[staging, {**rejected, "state": "approved"}]) as request:
            self.github.require_production_approval(170)
            request.assert_called_once_with("GET", "/actions/runs/170/approvals")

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
            with self.assertRaisesRegex(ValueError, "BASELINE_APK_SHA256"):
                release.baseline_apk_hash_from_env()
        with patch.dict(os.environ, {"ANDROID_BASELINE_APPLICATION_ID": release.PACKAGE,
                                    "ANDROID_BASELINE_VERSION_NAME": "1.4.8", "ANDROID_BASELINE_VERSION_CODE": "257",
                                    "ANDROID_PRODUCTION_CERT_SHA256": "B" * 64}, clear=True):
            self.assertEqual(release.baseline_from_env(), BASELINE)
            os.environ["ANDROID_BASELINE_APPLICATION_ID"] = "com.example.momentum.production"
            with self.assertRaisesRegex(ValueError, "distributed APK application ID"):
                release.baseline_from_env()
        with self.assertRaisesRegex(ValueError, "baseline must match"):
            release.validate_ledger(self.ledger, {**BASELINE, "signer_sha256": "c" * 64})
        release.reserve(self.github, self.ledger, self.file_sha, COMMIT_A, "patch", "", BASELINE_APK)
        release.validate_ledger(self.github.ledger, BASELINE, BASELINE_APK)
        with self.assertRaisesRegex(ValueError, "baseline APK digest must match"):
            release.validate_ledger(self.github.ledger, BASELINE, OLDEST_APK)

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
        # Already published before the ledger gained candidate and qualification digests.
        self.github.ledger["releases"][0].update(state="published", apk_sha256="f" * 64, release_id=12)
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
        with self.assertRaisesRegex(ValueError, "Unexpected publication"):
            self.reserve()
        self.assertEqual(self.github.ledger["releases"][0]["state"], "reserved")

    def stage_fixture(self):
        self.github = PublishingFixture()
        entry, _ = self.reserve()
        ledger, file_sha = self.github.load_ledger(BASELINE)
        with tempfile.TemporaryDirectory() as workdir:
            apk = Path(workdir) / "fixture.apk"
            apk.write_bytes(b"synthetic APK bytes")
            expected_hash = hashlib.sha256(apk.read_bytes()).hexdigest()
            with patch("production_release.verify", return_value={"sha256": expected_hash}) as verify, \
                 patch("production_release.verify_signer") as signer, \
                 patch.dict(os.environ, {"GITHUB_RUN_ID": "170", "GITHUB_RUN_ATTEMPT": "2", "FLUTTER_VERSION": "3.50.3",
                                         "ANDROID_BUILD_TOOLS": "36.0.0", "PYTHON_VERSION": "3.12",
                                         "CLOUD_SYNC_ENABLED": "false", "CLOUD_API_URL": "https://example.invalid"}):
                release.stage(self.github, ledger, file_sha, ledger["releases"][0], apk,
                              Path("aapt"), Path("apksigner"))
                verify.assert_called_once_with(apk, Path("aapt"), True, entry["version"], entry["code"], commit=COMMIT_A)
                signer.assert_called_once_with(apk, Path("apksigner"), BASELINE["signer_sha256"])
        self.assertTrue(self.github.release["draft"])
        self.assertIsNone(self.github.tag_checked)
        self.assertEqual(self.github.ledger["releases"][0]["candidate_sha256"], expected_hash)
        self.checks = unittest.mock.Mock(spec=release.GitHub)
        return historical_fixture(release.receipt(entry, BASELINE, expected_hash))

    def qualification_fixture(self, evidence):
        digest = hashlib.sha256(release.json_bytes(evidence)).hexdigest()
        return {"schema": 1, "candidate": evidence["candidate"], "build_run_id": 170, "build_run_attempt": 2,
                "historical_sha256": digest, "gates": {
                    name: {"status": "pass", "artifact_id": index, "artifact_sha256": "e" * 64}
                    for index, name in enumerate(sorted(release.QUALIFICATION_GATES), 1)
                }}

    def publish_fixture(self, evidence, qualification=None):
        ledger, file_sha = self.github.load_ledger(BASELINE)
        if qualification is None:
            qualification = json.dumps(self.qualification_fixture(json.loads(evidence))) if evidence else ""
        release.publish(self.github, ledger, file_sha, ledger["releases"][0], evidence, BASELINE_APK,
                        qualification, self.checks)

    def test_verified_draft_publishes_with_exact_historical_receipt(self):
        evidence = self.stage_fixture()
        self.publish_fixture(json.dumps(evidence))
        self.assertFalse(self.github.release["draft"])
        self.assertIn("Test changelog", self.github.release["body"])
        entry = self.github.ledger["releases"][0]
        self.assertEqual(entry["apk_sha256"], evidence["candidate"]["apk_sha256"])
        self.assertEqual(entry["compatibility_sha256"], hashlib.sha256(release.json_bytes(evidence)).hexdigest())
        self.assertEqual(entry["build_provenance"]["run_id"], 170)
        self.assertEqual(entry["qualification_sha256"],
                         hashlib.sha256(release.json_bytes(self.qualification_fixture(evidence))).hexdigest())
        self.assertTrue(self.reserve()[1])

    def test_stage_retry_reuses_candidate_bytes_without_resigning(self):
        evidence = self.stage_fixture()
        ledger, file_sha = self.github.load_ledger(BASELINE)
        with patch("production_release.verify") as verify, patch.object(self.github, "request") as api:
            release.stage(self.github, ledger, file_sha, ledger["releases"][0], Path("unused.apk"),
                          Path("aapt"), Path("apksigner"))
        verify.assert_not_called()
        api.assert_not_called()
        self.assertEqual(ledger["releases"][0]["candidate_sha256"], evidence["candidate"]["apk_sha256"])

    def test_interrupted_promotion_reuses_archived_historical_evidence(self):
        evidence = self.stage_fixture()
        request = self.github.request

        def interrupt_publication(method, path, *, payload=None, upload=None):
            if method == "PATCH" and payload.get("draft") is False:
                raise OSError("Interrupted publication")
            return request(method, path, payload=payload, upload=upload)

        with patch.object(self.github, "request", side_effect=interrupt_publication):
            with self.assertRaisesRegex(OSError, "Interrupted"):
                self.publish_fixture(json.dumps(evidence))
        self.assertTrue(self.github.release["draft"])
        self.assertEqual(len(self.github.release["assets"]), 6)
        changed = copy.deepcopy(evidence)
        changed["scenarios"]["offline"]["report_sha256"] = "8" * 64
        with self.assertRaisesRegex(ValueError, "differs from the recorded"):
            self.publish_fixture(json.dumps(changed))
        self.publish_fixture(json.dumps(evidence))
        self.assertFalse(self.github.release["draft"])

    def test_promotion_refuses_missing_or_mismatched_historical_evidence(self):
        good = self.stage_fixture()
        invalid = {
            "missing": "",
            "synthetic": json.dumps({**good, "kind": "synthetic"}),
            "wrong_commit": json.dumps({**good, "candidate": {**good["candidate"], "commit": COMMIT_B}}),
            "wrong_apk": json.dumps({**good, "candidate": {**good["candidate"], "apk_sha256": "7" * 64}}),
            "only_one_historical_apk": json.dumps({**good, "historical_apks": good["historical_apks"][1:]}),
            "missing_scenarios": json.dumps({**good, "scenarios": {}}),
        }
        for field, value in (("cold_restarts", 1), ("passed", False), ("after_data_sha256", "9" * 64),
                             ("source_apk_sha256", [OLDEST_APK])):
            altered = copy.deepcopy(good)
            altered["scenarios"]["pending-sync"][field] = value
            invalid[field] = json.dumps(altered)
        for reason, evidence in invalid.items():
            with self.subTest(reason=reason), patch.object(self.github, "request") as api:
                with self.assertRaises(ValueError):
                    self.publish_fixture(evidence)
                api.assert_not_called()
        self.assertTrue(self.github.release["draft"])
        self.assertEqual(len(self.github.release["assets"]), 4)

    def test_promotion_refuses_missing_or_unbound_operational_evidence(self):
        evidence = self.stage_fixture()
        good = self.qualification_fixture(evidence)
        tests = {
            "missing": "",
            "wrong_build_attempt": json.dumps({**good, "build_run_attempt": 1}),
            "wrong_history": json.dumps({**good, "historical_sha256": "7" * 64}),
            "missing_gate": json.dumps({**good, "gates": {}}),
            "skipped_gate": json.dumps({**good, "gates": {**good["gates"], "staging": {
                **good["gates"]["staging"], "status": "skipped",
            }}}),
        }
        for reason, qualification in tests.items():
            with self.subTest(reason=reason), patch.object(self.github, "request") as api:
                with self.assertRaises(ValueError):
                    self.publish_fixture(json.dumps(evidence), qualification)
                api.assert_not_called()
        self.checks.verify_build_attempt.side_effect = ValueError("origin run did not pass")
        with self.assertRaisesRegex(ValueError, "origin run"):
            self.publish_fixture(json.dumps(evidence))
        self.checks.verify_qualification_artifact.assert_not_called()
        self.checks.verify_build_attempt.side_effect = None
        self.checks.verify_qualification_artifact.side_effect = ValueError("expired report")
        with self.assertRaisesRegex(ValueError, "expired report"):
            self.publish_fixture(json.dumps(evidence))
        self.assertTrue(self.github.release["draft"])
        self.assertEqual(len(self.github.release["assets"]), 4)

    def test_promotion_refuses_tampered_staged_asset_and_unverified_baseline(self):
        evidence = self.stage_fixture()
        self.github.release["assets"][0]["digest"] = "sha256:" + "7" * 64
        with self.assertRaisesRegex(ValueError, "assets differ"):
            self.publish_fixture(json.dumps(evidence))
        evidence["historical_apks"][1]["apk_sha256"] = "6" * 64
        with self.assertRaisesRegex(ValueError, "trusted baseline"):
            self.publish_fixture(json.dumps(evidence))
        self.assertTrue(self.github.release["draft"])

    def test_all_additional_supported_inventory_versions_need_direct_upgrade_evidence(self):
        evidence = self.stage_fixture()
        archive = evidence["historical_apks"]
        archive[0] = {**archive[0], "version_name": "1.4.5", "version_code": 254}
        archive[1:1] = [
            {**archive[0], "version_name": "1.4.6", "version_code": 255, "apk_sha256": "6" * 64},
            {**archive[0], "version_name": "1.4.7", "version_code": 256, "apk_sha256": "7" * 64},
        ]
        scenarios = evidence["scenarios"]
        scenarios["consecutive"]["source_apk_sha256"] = ["7" * 64, BASELINE_APK]
        scenarios["skipped"]["source_apk_sha256"] = ["7" * 64]
        with self.assertRaisesRegex(ValueError, "mandatory upgrade scenario"):
            self.publish_fixture(json.dumps(evidence))
        self.assertTrue(self.github.release["draft"])
        scenarios["direct-255"] = {**scenarios["previous-to-candidate"], "source_apk_sha256": ["6" * 64]}
        self.publish_fixture(json.dumps(evidence))
        self.assertFalse(self.github.release["draft"])

    def test_historical_apk_identity_uses_trusted_checksum_and_does_not_require_current_assets(self):
        with tempfile.TemporaryDirectory() as workdir:
            apk = Path(workdir) / "distributed.apk"
            apk.write_bytes(b"historical bytes without current APK assets")
            digest = hashlib.sha256(apk.read_bytes()).hexdigest()
            badging = f"package: name='{release.PACKAGE}' versionCode='257' versionName='1.4.8'\n"
            signer = f"Signer #1 certificate SHA-256 digest: {BASELINE['signer_sha256']}\n"
            args = (apk, Path("aapt"), Path("apksigner"), "1.4.8", 257, BASELINE["signer_sha256"])
            with patch("verify_apk.subprocess.check_output", side_effect=[badging, signer]):
                result = verify_historical(*args, digest)
            self.assertEqual(result, {"application_id": release.PACKAGE, "version_name": "1.4.8", "version_code": 257,
                                      "apk_sha256": digest, "signer_sha256": BASELINE["signer_sha256"]})
            with patch("verify_apk.subprocess.check_output") as tool:
                with self.assertRaisesRegex(ValueError, "checksum"):
                    verify_historical(*args, "0" * 64)
                tool.assert_not_called()

    def test_source_commit_must_be_embedded_once_in_the_apk_manifest(self):
        tree = f'''  E: meta-data (line=32)
    A: android:name(0x01010003)="com.example.momentum.SOURCE_COMMIT" (Raw: "com.example.momentum.SOURCE_COMMIT")
    A: android:value(0x01010024)="{COMMIT_A}" (Raw: "{COMMIT_A}")
  E: activity (line=36)
'''
        apk, aapt = Path("app.apk"), Path("aapt")
        with patch("verify_apk.subprocess.check_output", return_value=tree):
            self.assertEqual(verify_source_commit(apk, aapt, COMMIT_A), COMMIT_A)
        for content in ("", tree + tree, tree.replace(COMMIT_A, COMMIT_B)):
            with patch("verify_apk.subprocess.check_output", return_value=content):
                with self.assertRaisesRegex(ValueError, "approved checkout"):
                    verify_source_commit(apk, aapt, COMMIT_A)

    def test_emulator_only_verification_is_rejected_for_production(self):
        with self.assertRaisesRegex(ValueError, "isolated upgrade flavor"):
            verify(Path("app.apk"), Path("aapt"), True, upgrade_emulator_only=True)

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
