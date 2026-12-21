import hashlib
import unittest

from production_release import json_bytes, receipt
from release_evidence import CHECKS, artifact_name


class ReleaseEvidenceTests(unittest.TestCase):
    def setUp(self):
        self.candidate = receipt(
            {"commit": "a" * 40, "version": "1.2.3", "code": 24, "tag": "android-v1.2.3"},
            {"signer_sha256": "c" * 64},
            "b" * 64,
        )
        self.evidence = {
            "schema": 1,
            "candidate": self.candidate,
            "gate": "staging",
            "report": {"checks": dict.fromkeys(CHECKS["staging"], True), "source_reports_sha256": ["d" * 64]},
        }

    def name(self):
        return artifact_name(self.evidence, "a" * 40)

    def test_candidate_bound_evidence_produces_artifact_name(self):
        self.assertEqual(self.name(), f"release-qualification-staging-{'b' * 64}")

    def test_candidate_tag_must_match_reserved_version(self):
        self.candidate["tag"] = "android-v1.2.4"
        with self.assertRaises(ValueError):
            self.name()

    def test_other_checkout_and_failed_or_missing_checks_are_rejected(self):
        with self.assertRaises(ValueError):
            artifact_name(self.evidence, "e" * 40)
        checks = self.evidence["report"]["checks"]
        for result in (False, "pass", None):
            checks["existing-client"] = result
            with self.subTest(result=result), self.assertRaises(ValueError):
                self.name()
        checks.pop("existing-client")
        with self.assertRaises(ValueError):
            self.name()

    def test_historical_receipt_must_have_same_candidate_and_real_evidence_kind(self):
        self.evidence.update(gate="historical-upgrades", report={
            "kind": "historical-production", "candidate": dict(self.candidate),
            "historical_apks": ["fixture"], "scenarios": {"fixture": {}},
        })
        digest = hashlib.sha256(json_bytes(self.evidence["report"])).hexdigest()
        self.assertEqual(self.name(), f"release-qualification-historical-upgrades-{'b' * 64}-{digest}")
        self.evidence["report"]["candidate"]["apk_sha256"] = "d" * 64
        with self.assertRaises(ValueError):
            self.name()


if __name__ == "__main__":
    unittest.main()
