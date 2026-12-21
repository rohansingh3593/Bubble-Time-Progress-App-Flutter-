import base64
import io
import json
import os
import tempfile
import unittest
import zipfile
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import Mock, patch

import production_release as release
import release_evidence as evidence


NOW = datetime(2026, 12, 22, 12, tzinfo=timezone.utc)
ARCHIVE_COMMIT = "4" * 40
SOURCE_WORKFLOW = ".github/workflows/staging-candidate.yml"
CANDIDATE = release.receipt(
    {"commit": "a" * 40, "version": "1.2.3", "code": 24, "tag": "android-v1.2.3"},
    {"signer_sha256": "c" * 64}, "b" * 64,
)


def zip_files(files):
    stream = io.BytesIO()
    with zipfile.ZipFile(stream, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        for name, data in files.items():
            archive.writestr(name, data)
    return stream.getvalue()


class EvidenceFixture:
    def __init__(self, gate="staging"):
        self.gate = gate
        self.candidate = dict(CANDIDATE)
        checks = evidence.CHECKS.get(gate, {"oldest-to-candidate", "consecutive"})
        self.report = {
            "schema": 2, "candidate": self.candidate, "gate": gate, "runner": "isolated integration fixture",
            "started_at": (NOW - timedelta(hours=2)).isoformat(),
            "finished_at": (NOW - timedelta(hours=1)).isoformat(),
            "cases": {name: {
                "result": "passed", "observations": "Fixture completed with observed HTTP 200",
                "assertions": [{"name": "status", "operator": "eq", "actual": 200, "expected": 200}],
            } for name in checks},
        }
        self.historical_digest = None
        if gate == "historical-upgrades":
            history = {"schema": 1, "kind": "historical-production", "candidate": self.candidate,
                       "historical_apks": [{"version_code": 22}, {"version_code": 23}],
                       "scenarios": {name: {"report_sha256": evidence.sha256(release.json_bytes(case))}
                                     for name, case in self.report["cases"].items()}}
            self.report["historical_receipt"] = history
            self.historical_digest = evidence.sha256(release.json_bytes(history))
        self.source = {"archive_commit": ARCHIVE_COMMIT}
        self.source_status = "success"
        self.source_path = SOURCE_WORKFLOW
        self.policy = {"manual": {role: [5] for role in evidence.MANUAL_ROLES.values()},
                       "automated": {"staging": [SOURCE_WORKFLOW]}}
        self.reviewer = 6
        self.producer = 5
        self.run_status = "success"
        self.actor = 5
        self.github = Mock(spec=release.GitHub)
        self.github.request.side_effect = self.request
        self.github.download_artifact.side_effect = self.download
        self.source_missing = False

    def archive(self, artifact_id, name, run_id, payload, created_at):
        self.archives[artifact_id] = payload
        self.artifacts[artifact_id] = {
            "id": artifact_id, "name": name, "digest": "sha256:" + evidence.sha256(payload), "expired": False,
            "created_at": created_at.isoformat(), "size_in_bytes": len(payload),
            "workflow_run": {"id": run_id, "repository_id": 23, "head_repository_id": 23,
                             "head_sha": CANDIDATE["commit"], "head_branch": "main"},
        }

    def prepare(self, *, automated=False, source_checksum=None, records=None):
        self.archives, self.artifacts = {}, {}
        self.data = release.json_bytes(self.report)
        source_sha = evidence.sha256(self.data)
        self.reviews = [{
            "user": {"id": self.reviewer}, "state": "approved", "comment": f"approve sha256:{source_sha}",
            "environments": [{"name": evidence.REVIEW_ENVIRONMENT}],
        }]
        if automated:
            self.producer = 7
            payload = zip_files({evidence.SOURCE_FILE: self.data})
            self.archive(32, f"release-source-{self.gate}-{CANDIDATE['apk_sha256']}", 56,
                         payload, NOW - timedelta(minutes=45))
            self.source = {"artifact_id": 32, "artifact_sha256": evidence.sha256(payload)}
        receipt = {"schema": 2, "candidate": dict(CANDIDATE), "gate": self.gate, "intake_run_id": 55,
                   "source": self.source, "source_sha256": source_checksum or source_sha,
                   "producer_id": self.producer, "reviewer_id": self.reviewer}
        if records is None:
            records = {evidence.RECEIPT_FILE: release.json_bytes(receipt), evidence.SOURCE_FILE: self.data}
        data = zip_files(records)
        self.archive(31, evidence.artifact_name(self.gate, CANDIDATE, self.historical_digest), 55,
                     data, NOW - timedelta(minutes=20))
        self.row = {"artifact_id": 31, "artifact_sha256": evidence.sha256(data)}

    def request(self, method, path):
        assert method == "GET"
        if path.startswith("/actions/artifacts/"):
            return self.artifacts[int(path.rsplit("/", 1)[1])]
        if path in {"/actions/runs/55", "/actions/runs/56"}:
            automated = path.endswith("/56")
            return {
                "id": 56 if automated else 55, "run_attempt": 1, "head_sha": CANDIDATE["commit"],
                "head_branch": "main", "path": self.source_path if automated else release.EVIDENCE_WORKFLOW,
                "event": "workflow_dispatch", "status": "completed",
                "conclusion": self.source_status if automated else self.run_status,
                "actor": {"id": self.producer if automated else self.actor},
                "created_at": (NOW - (timedelta(hours=3) if automated else timedelta(minutes=30))).isoformat(),
            }
        if path == "/actions/runs/55/approvals":
            return self.reviews
        if path == f"/branches/{evidence.ARCHIVE_BRANCH}":
            return {"protected": True, "commit": {"sha": ARCHIVE_COMMIT}}
        if path.startswith("/contents/"):
            if self.source_missing:
                raise ValueError("GitHub GET request failed with HTTP 404")
            return {"type": "file", "path": path.split("?")[0].removeprefix("/contents/"), "encoding": "base64",
                    "size": len(self.data), "content": base64.b64encode(self.data).decode()}
        raise AssertionError(path)

    def download(self, artifact_id, byte_limit):
        assert byte_limit == evidence.MAX_ZIP_BYTES
        return self.archives[artifact_id]

    def verify(self):
        evidence.verify_qualification_artifact(
            self.github, self.gate, self.row, CANDIDATE, self.historical_digest, self.policy, NOW,
        )


class ReleaseEvidenceTests(unittest.TestCase):
    def test_f01_t01_approved_manual_and_automated_producers(self):
        for automated in (False, True):
            with self.subTest(automated=automated):
                fixture = EvidenceFixture()
                fixture.prepare(automated=automated)
                fixture.verify()

    def test_intake_retains_the_exact_report_and_verified_provenance(self):
        fixture = EvidenceFixture()
        fixture.prepare()
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            output = folder / "output"
            env = {
                "EVIDENCE_GATE": fixture.gate, "GITHUB_SHA": CANDIDATE["commit"],
                "REPORT_ARCHIVE_COMMIT": ARCHIVE_COMMIT, "SOURCE_ARTIFACT_ID": "", "SOURCE_ARTIFACT_SHA256": "",
                "ANDROID_QUALIFICATION_PRODUCERS": json.dumps(fixture.policy), "GITHUB_RUN_ID": "55",
                "GITHUB_ACTOR_ID": "5", "GITHUB_RUN_ATTEMPT": "1", "RUNNER_TEMP": directory, "GITHUB_OUTPUT": str(output),
            }
            with patch.dict(os.environ, env), patch.object(evidence, "GitHub", return_value=fixture.github), \
                 patch.object(evidence, "datetime", wraps=datetime) as clock:
                clock.now.return_value = NOW
                evidence.main()
            records = folder / "release-evidence"
            self.assertEqual((records / evidence.SOURCE_FILE).read_bytes(), fixture.data)
            receipt = json.loads((records / evidence.RECEIPT_FILE).read_bytes())
            self.assertEqual(receipt["source"], fixture.source)
            self.assertEqual(receipt["producer_id"], fixture.producer)
            self.assertEqual(receipt["reviewer_id"], fixture.reviewer)
            self.assertEqual(receipt["source_sha256"], evidence.sha256(fixture.data))
            self.assertEqual(output.read_text(), f"artifact=release-qualification-staging-{CANDIDATE['apk_sha256']}\n")

    def test_f01_t02_digests_without_source_files_are_rejected(self):
        fixture = EvidenceFixture()
        fixture.prepare(records={evidence.RECEIPT_FILE: b"{}"})
        with self.assertRaisesRegex(ValueError, "expected source files"):
            fixture.verify()
        fixture.prepare()
        fixture.source_missing = True
        with self.assertRaisesRegex(ValueError, "HTTP 404"):
            fixture.verify()

    def test_f01_t03_report_mutation_after_checksum_is_rejected(self):
        fixture = EvidenceFixture()
        fixture.prepare(source_checksum="d" * 64)
        with self.assertRaisesRegex(ValueError, "source report checksum"):
            fixture.verify()
        fixture.prepare()
        fixture.archives[31] = bytes([fixture.archives[31][0] ^ 1]) + fixture.archives[31][1:]
        with self.assertRaisesRegex(ValueError, "downloaded archive"):
            fixture.verify()

    def test_f01_t04_manual_and_automated_unauthorized_producers_are_rejected(self):
        fixture = EvidenceFixture()
        fixture.actor = 9
        fixture.prepare()
        with self.assertRaisesRegex(ValueError, "Unauthorized manual"):
            fixture.verify()
        fixture.source_path = ".github/workflows/another-workflow.yml"
        fixture.prepare(automated=True)
        with self.assertRaisesRegex(ValueError, "approved first workflow"):
            fixture.verify()

    def test_f01_t05_failed_source_result_is_rejected_despite_passing_summary(self):
        fixture = EvidenceFixture()
        fixture.report["cases"]["existing-client"]["assertions"][0]["actual"] = 500
        fixture.prepare()
        with self.assertRaisesRegex(ValueError, "assertion failed"):
            fixture.verify()
        fixture.report["cases"]["existing-client"]["result"] = "failed"
        fixture.prepare()
        with self.assertRaisesRegex(ValueError, "mandatory qualification test failed"):
            fixture.verify()

    def test_f01_t06_source_for_another_signed_apk_is_rejected(self):
        for field, value in (("apk_sha256", "e" * 64), ("signer_sha256", "d" * 64),
                             ("application_id", "another.package")):
            fixture = EvidenceFixture()
            fixture.candidate[field] = value
            fixture.prepare()
            with self.subTest(field=field), self.assertRaisesRegex(ValueError, "Candidate|different staged APK"):
                fixture.verify()

    def test_f01_t07_source_for_another_commit_is_rejected(self):
        fixture = EvidenceFixture()
        fixture.candidate["commit"] = "f" * 40
        fixture.prepare()
        with self.assertRaisesRegex(ValueError, "release checkout"):
            fixture.verify()

    def test_f01_t08_missing_test_case_is_rejected(self):
        fixture = EvidenceFixture()
        del fixture.report["cases"]["existing-client"]
        fixture.prepare()
        with self.assertRaisesRegex(ValueError, "required qualification test cases"):
            fixture.verify()

    def test_f01_t09_expired_reports_are_rejected_even_in_recent_artifacts(self):
        fixture = EvidenceFixture()
        fixture.report["started_at"] = (NOW - timedelta(days=31)).isoformat()
        fixture.prepare()
        with self.assertRaisesRegex(ValueError, "source report is expired"):
            fixture.verify()
        fixture.prepare()
        fixture.artifacts[31]["expired"] = True
        with self.assertRaisesRegex(ValueError, "artifact is missing, expired"):
            fixture.verify()

    def test_f01_t10_evidence_for_previous_version_cannot_be_reused(self):
        fixture = EvidenceFixture()
        fixture.candidate.update(version_name="1.2.2", version_code=23, tag="android-v1.2.2")
        fixture.prepare()
        with self.assertRaisesRegex(ValueError, "different staged APK"):
            fixture.verify()

    def test_f01_t11_complete_gate_set_passes_source_verification(self):
        for gate in release.QUALIFICATION_GATES:
            fixture = EvidenceFixture(gate)
            fixture.prepare()
            with self.subTest(gate=gate):
                fixture.verify()

    def test_historical_case_bytes_must_match_reviewed_receipt(self):
        fixture = EvidenceFixture("historical-upgrades")
        fixture.report["cases"]["consecutive"]["observations"] = "Modified source report"
        fixture.prepare()
        with self.assertRaisesRegex(ValueError, "scenario source checksum"):
            fixture.verify()

    def test_approval_must_be_independent_and_cover_the_exact_report_digest(self):
        fixture = EvidenceFixture()
        fixture.prepare()
        fixture.reviews[0]["user"]["id"] = fixture.actor
        with self.assertRaisesRegex(ValueError, "Independent evidence review"):
            fixture.verify()
        fixture.prepare()
        fixture.reviews[0]["comment"] = "Reviewed other evidence"
        with self.assertRaisesRegex(ValueError, "Independent evidence review"):
            fixture.verify()

    def test_interrupted_and_unsuccessful_workflows_are_rejected(self):
        fixture = EvidenceFixture()
        fixture.prepare()
        fixture.run_status = "cancelled"
        with self.assertRaisesRegex(ValueError, "approved first workflow"):
            fixture.verify()
        fixture.run_status = "success"
        fixture.source_status = "failure"
        fixture.prepare(automated=True)
        with self.assertRaisesRegex(ValueError, "approved first workflow"):
            fixture.verify()

    def test_producer_policy_requires_explicit_roles_and_workflow_paths(self):
        policy = EvidenceFixture().policy
        self.assertEqual(evidence.producer_policy(json.dumps(policy)), policy)
        for automated in ({"staging": ["staging.yml"]}, {"unknown-gate": []}, {"staging": [release.EVIDENCE_WORKFLOW]}):
            with self.subTest(automated=automated), self.assertRaises(ValueError):
                evidence.producer_policy(json.dumps({**policy, "automated": automated}))


if __name__ == "__main__":
    unittest.main()
