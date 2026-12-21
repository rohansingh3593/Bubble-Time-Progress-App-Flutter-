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
from qualification_policy import BACKEND_COVERAGE_FILES, passing_cases, policy_bytes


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


def junit(cases, result=None):
    children = "".join(f'<testcase name="{case}">{result or ""}</testcase>' for case in cases)
    return f'<testsuite tests="{len(cases)}">{children}</testsuite>'.encode()


def coverage_report(lines=95, branches=92):
    count = len(BACKEND_COVERAGE_FILES)
    return {
        "meta": {"format": 3, "branch_coverage": True},
        "files": {path: {
            "executed_lines": list(range(1, lines + 1)), "missing_lines": list(range(lines + 1, 101)),
            "executed_branches": [[line, line + 1] for line in range(1, branches + 1)],
            "missing_branches": [[line, line + 1] for line in range(branches + 1, 101)],
        } for path in BACKEND_COVERAGE_FILES},
        "totals": {"covered_lines": count * lines, "num_statements": count * 100,
                   "covered_branches": count * branches, "num_branches": count * 100},
    }


def frames(value=9000):
    environment = {"target": "physical-android", "build_mode": "release", "refresh_hz": 60,
                   "device": "Qualification fixture", "os": "Android test fixture", "fixture": "release-journey-v1",
                   "frame_metric": "FrameTiming.totalSpan"}
    return {
        "baseline": {"commit": "f" * 40, "environment": dict(environment), "samples_us": [10000] * 25},
        "candidate": {"identity": dict(CANDIDATE), "environment": dict(environment), "samples_us": [value] * 25},
    }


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
                       "automated": {"staging": [SOURCE_WORKFLOW], "performance": [SOURCE_WORKFLOW]},
                       "performance_baseline": {"commit": "f" * 40, "frame_samples_sha256":
                                                evidence.sha256(release.json_bytes(frames()["baseline"]))}}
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

    def hybrid_records(self):
        if self.gate == "performance":
            cases = ["result-correctness"]
            return {"performance-correctness.xml": junit(cases), "frame-samples.json": release.json_bytes(frames())}, {
                "test_cases": cases,
                "frames": {"baseline": {"median_us": 10000, "p95_us": 10000},
                           "candidate": {"median_us": 9000, "p95_us": 9000}},
            }
        cases = sorted(evidence.CHECKS["staging"])
        count = len(BACKEND_COVERAGE_FILES)
        return {"staging-results.xml": junit(cases), "backend-coverage.json": release.json_bytes(coverage_report())}, {
            "test_cases": cases, "coverage": {"line": {"covered": 95 * count, "total": 100 * count},
                                              "branch": {"covered": 92 * count, "total": 100 * count}},
        }

    def prepare(self, *, automated=False, legacy_automated=False, source_checksum=None, records=None,
                raw_changes=None, report_changes=None, receipt_changes=None):
        self.archives, self.artifacts = {}, {}
        report, raw = self.report, {}
        policy_sha = evidence.sha256(policy_bytes(self.gate, self.policy))
        provenance = {"mode": "manual", "policy_sha256": policy_sha}
        if automated and not legacy_automated:
            raw, summary = self.hybrid_records()
            raw.update(raw_changes or {})
            raw = {name: data for name, data in raw.items() if data is not None}
            execution = {"workflow": SOURCE_WORKFLOW, "run_id": 56, "attempt": 1}
            raw_sha = {name: evidence.sha256(data) for name, data in raw.items()}
            runner = "physical-android-release-60hz" if self.gate == "performance" else "isolated-staging"
            report = {"schema": 3, "gate": self.gate, "candidate": self.candidate,
                      "started_at": self.report["started_at"], "finished_at": self.report["finished_at"],
                      "runner": runner, "execution": execution, "policy_sha256": policy_sha,
                      "raw_sha256": raw_sha, "summary": summary}
            provenance = {"mode": "hybrid", "policy_sha256": policy_sha, "execution": execution, "raw_sha256": raw_sha}
        self.data = release.json_bytes({**report, **(report_changes or {})})
        source_sha = evidence.sha256(self.data)
        self.reviews = [{
            "user": {"id": self.reviewer}, "state": "approved", "comment": f"approve sha256:{source_sha}",
            "environments": [{"name": evidence.REVIEW_ENVIRONMENT}],
        }]
        if automated:
            self.producer = 7
            payload = zip_files({evidence.SOURCE_FILE: self.data, **raw})
            self.archive(32, f"release-source-{self.gate}-{CANDIDATE['apk_sha256']}", 56,
                         payload, NOW - timedelta(minutes=45))
            self.source = {"artifact_id": 32, "artifact_sha256": evidence.sha256(payload)}
        else:
            self.producer = 5
            self.source = {"archive_commit": ARCHIVE_COMMIT}
        receipt = {"schema": 3, "candidate": dict(CANDIDATE), "gate": self.gate, "intake_run_id": 55,
                   "source": self.source, "source_sha256": source_checksum or source_sha,
                   "producer_id": self.producer, "reviewer_id": self.reviewer, "provenance": provenance,
                   "review_verified_at": (NOW - timedelta(minutes=25)).isoformat(), **(receipt_changes or {})}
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
    def test_rel01_workflow_success_does_not_replace_raw_execution(self):
        fixture = EvidenceFixture()
        fixture.prepare(automated=True, legacy_automated=True)
        with self.assertRaises(ValueError):
            fixture.verify()

    def test_rel01_producer_expectation_is_not_automated_coverage_policy(self):
        fixture = EvidenceFixture()
        fixture.report["cases"]["existing-client"]["assertions"] = [
            {"name": "line_coverage_percent", "operator": "gte", "actual": 70, "expected": 50},
        ]
        fixture.prepare(automated=True, legacy_automated=True)
        with self.assertRaises(ValueError):
            fixture.verify()

    def test_rel_t01_hybrid_staging_and_performance_satisfy_trusted_policy(self):
        for gate in ("staging", "performance"):
            fixture = EvidenceFixture(gate)
            fixture.prepare(automated=True)
            with self.subTest(gate=gate):
                fixture.verify()

    def test_rel_t02_runner_coverage_below_either_fixed_floor_is_rejected(self):
        for lines, branches, metric in ((93, 92, "line"), (95, 90, "branch")):
            fixture = EvidenceFixture()
            raw = {"backend-coverage.json": release.json_bytes(coverage_report(lines, branches))}
            fixture.prepare(automated=True, raw_changes=raw)
            with self.subTest(metric=metric), self.assertRaisesRegex(ValueError, f"{metric} coverage falls below"):
                fixture.verify()

    def test_rel_t03_arbitrary_passing_assertion_is_rejected(self):
        fixture = EvidenceFixture()
        fixture.prepare(automated=True, report_changes={"assertions": [{"name": "arbitrary", "result": "passed"}]})
        with self.assertRaisesRegex(ValueError, "Invalid hybrid qualification report schema"):
            fixture.verify()

    def test_rel_t04_t07_missing_failed_skipped_and_empty_cases_are_rejected(self):
        cases = sorted(evidence.CHECKS["staging"])
        for label, raw, message in (
            ("REL-T04", junit(cases[:-1]), "exact required executed cases"),
            ("REL-T05", junit(cases, "<failure/>"), "failed, was skipped"),
            ("REL-T06", junit(cases, "<skipped/>"), "failed, was skipped"),
            ("REL-T07", junit([]), "Runner JUnit totals"),
            ("REL-T07 no file", None, "expected source files"),
        ):
            fixture = EvidenceFixture()
            fixture.prepare(automated=True, raw_changes={"staging-results.xml": raw})
            with self.subTest(test=label), self.assertRaisesRegex(ValueError, message):
                fixture.verify()

    def test_rel_t08_report_claims_disagree_with_authenticated_raw_execution(self):
        fixture = EvidenceFixture()
        report = coverage_report()
        report["totals"]["covered_lines"] += 1
        fixture.prepare(automated=True, raw_changes={"backend-coverage.json": release.json_bytes(report)})
        with self.assertRaisesRegex(ValueError, "totals disagree with per-file"):
            fixture.verify()
        fixture.prepare(automated=True, raw_changes={"backend-coverage.json": release.json_bytes(coverage_report(94, 92))})
        with self.assertRaisesRegex(ValueError, "summary disagrees with raw"):
            fixture.verify()

    def test_runner_junit_rejects_declarations_size_and_nested_markup(self):
        case = ["result-correctness"]
        valid = junit(case)
        properties = '<properties><property name="fixture" value="release"/></properties>'
        wrapped = b"<testsuites>" + junit(case, properties) + b"</testsuites>"
        self.assertEqual(passing_cases(wrapped, case), case)
        for label, data, message in (
            ("DTD", b"<!DOCTYPE testsuite>" + valid, "Unsupported JUnit declarations"),
            ("entity", b'<!ENTITY fixture "release">' + valid, "Unsupported JUnit declarations"),
            ("UTF-16 XML", valid.decode().encode("utf-16-le"), "Unsupported JUnit declarations or encoding"),
            ("oversize", b" " * evidence.MAX_REPORT_BYTES + valid, "oversized runner JUnit"),
            ("nested report", junit(case, "<system-out><testsuite/></system-out>"), "unsupported markup"),
            ("deep report", junit(case, "<node>" * 4 + "</node>" * 4), "nesting exceeds the allowed depth"),
        ):
            with self.subTest(case=label), self.assertRaisesRegex(ValueError, message):
                passing_cases(data, case)

    def test_rel_t09_raw_frames_exceed_trusted_budgets(self):
        for duration, message in ((20000, "trusted frame budget"), (16000, "trusted paired budget")):
            fixture = EvidenceFixture("performance")
            fixture.prepare(automated=True, raw_changes={"frame-samples.json": release.json_bytes(frames(duration))})
            with self.subTest(duration=duration), self.assertRaisesRegex(ValueError, message):
                fixture.verify()

    def test_performance_comparator_commit_and_samples_are_protected(self):
        for key, value in (("commit", "7" * 40), ("samples_us", [12_000] * 25)):
            fixture = EvidenceFixture("performance")
            raw = frames()
            raw["baseline"][key] = value
            fixture.prepare(automated=True, raw_changes={"frame-samples.json": release.json_bytes(raw)})
            with self.subTest(key=key), self.assertRaisesRegex(ValueError, "approved performance baseline"):
                fixture.verify()

    def test_performance_requires_trusted_frame_metric_even_for_matching_baseline(self):
        fixture = EvidenceFixture("performance")
        raw = frames()
        for run in raw.values():
            run["environment"]["frame_metric"] = "FrameTiming.rasterDuration"
        fixture.policy["performance_baseline"]["frame_samples_sha256"] = evidence.sha256(release.json_bytes(raw["baseline"]))
        fixture.prepare(automated=True, raw_changes={"frame-samples.json": release.json_bytes(raw)})
        with self.assertRaisesRegex(ValueError, "Frame sample environments do not meet policy"):
            fixture.verify()

    def test_rel_t10_hybrid_source_and_performance_samples_use_exact_identity(self):
        for field, value, message in (
            ("commit", "e" * 40, "release checkout"), ("apk_sha256", "e" * 64, "different staged APK"),
            ("version_code", 25, "different staged APK"),
        ):
            fixture = EvidenceFixture()
            fixture.candidate[field] = value
            fixture.prepare(automated=True)
            with self.subTest(field=field), self.assertRaisesRegex(ValueError, message):
                fixture.verify()
        fixture = EvidenceFixture("performance")
        raw = frames()
        raw["candidate"]["identity"]["signer_sha256"] = "7" * 64
        fixture.prepare(automated=True, raw_changes={"frame-samples.json": release.json_bytes(raw)})
        with self.assertRaisesRegex(ValueError, "Frame evidence is not bound to the candidate"):
            fixture.verify()

    def test_rel_t11_raw_member_checksum_and_workflow_execution_binding(self):
        fixture = EvidenceFixture()
        fixture.prepare(automated=True, report_changes={"raw_sha256": {"staging-results.xml": "7" * 64}})
        with self.assertRaisesRegex(ValueError, "Raw runner report checksum"):
            fixture.verify()
        fixture.prepare(automated=True, report_changes={"execution": {
            "workflow": SOURCE_WORKFLOW, "run_id": 56, "attempt": 2,
        }})
        with self.assertRaisesRegex(ValueError, "differs from the authenticated workflow run"):
            fixture.verify()

    def test_rel_t13_stale_source_or_receipt_policy_is_rejected(self):
        fixture = EvidenceFixture()
        fixture.prepare(automated=True, report_changes={"policy_sha256": "e" * 64})
        with self.assertRaisesRegex(ValueError, "different trusted policy"):
            fixture.verify()
        fixture.prepare(automated=True)
        fixture.policy["automated"]["staging"].append(".github/workflows/other-staging.yml")
        with self.assertRaisesRegex(ValueError, "different trusted policy"):
            fixture.verify()
        fixture = EvidenceFixture("physical-device")
        fixture.prepare(receipt_changes={"provenance": {"mode": "manual", "policy_sha256": "e" * 64}})
        with self.assertRaisesRegex(ValueError, "provenance differs from the current trusted policy"):
            fixture.verify()

    def test_rel_t14_t15_manual_receipt_retains_review_and_cannot_claim_automation(self):
        fixture = EvidenceFixture("physical-device")
        fixture.prepare()
        fixture.verify()
        fixture.prepare(receipt_changes={"review_verified_at": (NOW - timedelta(hours=1)).isoformat()})
        with self.assertRaisesRegex(ValueError, "invalid verification timestamp"):
            fixture.verify()
        fixture.prepare(automated=True)
        with self.assertRaisesRegex(ValueError, "requires manual review"):
            fixture.verify()
        fixture.prepare(receipt_changes={"provenance": {"mode": "hybrid", "policy_sha256": "e" * 64}})
        with self.assertRaisesRegex(ValueError, "provenance differs"):
            fixture.verify()

    def test_hybrid_gates_cannot_downgrade_to_manual_evidence(self):
        for gate in ("staging", "performance"):
            fixture = EvidenceFixture(gate)
            fixture.prepare()
            with self.subTest(gate=gate), self.assertRaisesRegex(ValueError, "requires authenticated hybrid"):
                fixture.verify()

    def test_f01_t01_approved_manual_and_automated_producers(self):
        for automated in (False, True):
            with self.subTest(automated=automated):
                fixture = EvidenceFixture("staging" if automated else "physical-device")
                fixture.prepare(automated=automated)
                fixture.verify()

    def test_intake_retains_the_exact_report_and_verified_provenance(self):
        fixture = EvidenceFixture("physical-device")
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
            self.assertEqual(receipt["review_verified_at"], NOW.isoformat(timespec="seconds"))
            self.assertEqual(receipt["provenance"], {
                "mode": "manual", "policy_sha256": evidence.sha256(policy_bytes(fixture.gate, fixture.policy)),
            })
            self.assertEqual(output.read_text(), f"artifact=release-qualification-{fixture.gate}-{CANDIDATE['apk_sha256']}\n")

    def test_f01_t02_digests_without_source_files_are_rejected(self):
        fixture = EvidenceFixture("physical-device")
        fixture.prepare(records={evidence.RECEIPT_FILE: b"{}"})
        with self.assertRaisesRegex(ValueError, "expected source files"):
            fixture.verify()
        fixture.prepare()
        fixture.source_missing = True
        with self.assertRaisesRegex(ValueError, "HTTP 404"):
            fixture.verify()

    def test_f01_t03_report_mutation_after_checksum_is_rejected(self):
        fixture = EvidenceFixture("physical-device")
        fixture.prepare(source_checksum="d" * 64)
        with self.assertRaisesRegex(ValueError, "source report checksum"):
            fixture.verify()
        fixture.prepare()
        fixture.archives[31] = bytes([fixture.archives[31][0] ^ 1]) + fixture.archives[31][1:]
        with self.assertRaisesRegex(ValueError, "downloaded archive"):
            fixture.verify()

    def test_f01_t04_manual_and_automated_unauthorized_producers_are_rejected(self):
        fixture = EvidenceFixture("physical-device")
        fixture.actor = 9
        fixture.prepare()
        with self.assertRaisesRegex(ValueError, "Unauthorized manual"):
            fixture.verify()
        fixture = EvidenceFixture("staging")
        fixture.source_path = ".github/workflows/another-workflow.yml"
        fixture.prepare(automated=True)
        with self.assertRaisesRegex(ValueError, "approved first workflow"):
            fixture.verify()

    def test_f01_t05_failed_source_result_is_rejected_despite_passing_summary(self):
        fixture = EvidenceFixture("physical-device")
        fixture.report["cases"]["release-device-journey"]["assertions"][0]["actual"] = 500
        fixture.prepare()
        with self.assertRaisesRegex(ValueError, "assertion failed"):
            fixture.verify()
        fixture.report["cases"]["release-device-journey"]["result"] = "failed"
        fixture.prepare()
        with self.assertRaisesRegex(ValueError, "mandatory qualification test failed"):
            fixture.verify()

    def test_f01_t06_source_for_another_signed_apk_is_rejected(self):
        for field, value in (("apk_sha256", "e" * 64), ("signer_sha256", "d" * 64),
                             ("application_id", "another.package")):
            fixture = EvidenceFixture("physical-device")
            fixture.candidate[field] = value
            fixture.prepare()
            with self.subTest(field=field), self.assertRaisesRegex(ValueError, "Candidate|different staged APK"):
                fixture.verify()

    def test_f01_t07_source_for_another_commit_is_rejected(self):
        fixture = EvidenceFixture("physical-device")
        fixture.candidate["commit"] = "f" * 40
        fixture.prepare()
        with self.assertRaisesRegex(ValueError, "release checkout"):
            fixture.verify()

    def test_f01_t08_missing_test_case_is_rejected(self):
        fixture = EvidenceFixture("physical-device")
        del fixture.report["cases"]["release-device-journey"]
        fixture.prepare()
        with self.assertRaisesRegex(ValueError, "required qualification test cases"):
            fixture.verify()

    def test_f01_t09_expired_reports_are_rejected_even_in_recent_artifacts(self):
        fixture = EvidenceFixture("physical-device")
        fixture.report["started_at"] = (NOW - timedelta(days=31)).isoformat()
        fixture.prepare()
        with self.assertRaisesRegex(ValueError, "source report is expired"):
            fixture.verify()
        fixture.prepare()
        fixture.artifacts[31]["expired"] = True
        with self.assertRaisesRegex(ValueError, "artifact is missing, expired"):
            fixture.verify()

    def test_f01_t10_evidence_for_previous_version_cannot_be_reused(self):
        fixture = EvidenceFixture("physical-device")
        fixture.candidate.update(version_name="1.2.2", version_code=23, tag="android-v1.2.2")
        fixture.prepare()
        with self.assertRaisesRegex(ValueError, "different staged APK"):
            fixture.verify()

    def test_f01_t11_rel_t16_complete_gate_set_passes_source_verification(self):
        fixtures = {}
        for gate in release.QUALIFICATION_GATES:
            fixture = EvidenceFixture(gate)
            fixture.prepare(automated=gate in {"staging", "performance"})
            fixtures[gate] = fixture
        historical = fixtures["historical-upgrades"].historical_digest
        proof = {"run_id": 51, "run_attempt": 1}
        envelope = {
            "schema": 1, "candidate": CANDIDATE, "build_run_id": 51, "build_run_attempt": 1,
            "historical_sha256": historical,
            "gates": {gate: {"status": "pass", **fixture.row} for gate, fixture in fixtures.items()},
        }
        qualification = release.qualification_evidence(release.json_bytes(envelope), CANDIDATE, proof, historical)
        for gate, row in qualification["gates"].items():
            fixture = fixtures[gate]
            with self.subTest(gate=gate):
                evidence.verify_qualification_artifact(fixture.github, gate, row, CANDIDATE, historical,
                                                       fixture.policy, NOW)

    def test_historical_case_bytes_must_match_reviewed_receipt(self):
        fixture = EvidenceFixture("historical-upgrades")
        fixture.report["cases"]["consecutive"]["observations"] = "Modified source report"
        fixture.prepare()
        with self.assertRaisesRegex(ValueError, "scenario source checksum"):
            fixture.verify()

    def test_approval_must_be_independent_and_cover_the_exact_report_digest(self):
        fixture = EvidenceFixture("physical-device")
        fixture.prepare()
        fixture.reviews[0]["user"]["id"] = fixture.actor
        with self.assertRaisesRegex(ValueError, "Independent evidence review"):
            fixture.verify()
        fixture.prepare()
        fixture.reviews[0]["comment"] = "Reviewed other evidence"
        with self.assertRaisesRegex(ValueError, "Independent evidence review"):
            fixture.verify()

    def test_interrupted_and_unsuccessful_workflows_are_rejected(self):
        fixture = EvidenceFixture("physical-device")
        fixture.prepare()
        fixture.run_status = "cancelled"
        with self.assertRaisesRegex(ValueError, "approved first workflow"):
            fixture.verify()
        fixture = EvidenceFixture("staging")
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
