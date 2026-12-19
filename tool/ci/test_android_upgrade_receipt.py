import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from android_upgrade_receipt import CATEGORIES, finish, record


class AndroidUpgradeReceiptTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        root = Path(directory.name)
        self.records = root / "records.jsonl"
        self.report = root / "receipt.json"
        self.apk = root / "fixture.apk"
        self.apk.write_bytes(b"fixture APK bytes")
        self.commit = "a" * 40
        self.signer = "b" * 64

    def add_launch(self, stage, boot, *, content="c" * 64, extra=None):
        payload = {
            "schema": 4 if stage == "A" else 5,
            "before_schema": 4,
            "content_sha256": content,
            "counts": {
                **dict.fromkeys(CATEGORIES, 1),
                "tasks": 1501,
                "attachments": 3,
                "pending_sync": 2,
            },
            "secure_credential_verified": True,
            **(extra or {}),
        }
        with patch("sys.stdin", io.StringIO(json.dumps(payload))):
            record(self.records, stage, boot, self.apk)

    def finish_direct(self):
        finish(self.records, "direct-offline", self.commit, self.signer, self.report, 35)

    def test_exact_preservation_across_all_cold_launches(self):
        self.add_launch("A", 1)
        for boot in (1, 2, 3):
            self.add_launch("C", boot)
        self.finish_direct()
        result = json.loads(self.report.read_text(encoding="utf-8"))
        self.assertEqual(result["evidence_kind"], "synthetic")
        self.assertEqual(result["package_id"], "com.example.momentum.upgrade")
        self.assertEqual(result["android_api"], 35)
        self.assertEqual(len(result["checks"]), 4)
        self.assertTrue(result["offline"])

    def test_equal_counts_cannot_hide_changed_content(self):
        self.add_launch("A", 1)
        self.add_launch("C", 1, content="d" * 64)
        self.add_launch("C", 2)
        self.add_launch("C", 3)
        with self.assertRaisesRegex(ValueError, "content differs"):
            self.finish_direct()
        self.assertFalse(self.report.exists())

    def test_missing_cold_launch_blocks_receipt(self):
        self.add_launch("A", 1)
        self.add_launch("C", 1)
        self.add_launch("C", 2)
        with self.assertRaisesRegex(ValueError, "cold launches"):
            self.finish_direct()
        self.assertFalse(self.report.exists())

    def test_payload_must_not_include_raw_credentials(self):
        with self.assertRaisesRegex(ValueError, "Unexpected fixture payload"):
            self.add_launch("A", 1, extra={"credential": "synthetic-secret"})
        self.assertFalse(self.records.exists())

    def test_incompatible_signer_case_requires_readback_after_rejection(self):
        self.add_launch("A", 1)
        for stage in ("B", "C"):
            for boot in (1, 2, 3):
                self.add_launch(stage, boot)
        with self.assertRaisesRegex(ValueError, "cold launches"):
            finish(self.records, "consecutive", self.commit, self.signer,
                   self.report, 35, wrong_signer="d" * 64)
        self.assertFalse(self.report.exists())


if __name__ == "__main__":
    unittest.main()
