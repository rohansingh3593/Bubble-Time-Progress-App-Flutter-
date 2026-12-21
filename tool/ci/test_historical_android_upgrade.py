import hashlib
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from historical_android_upgrade import (
    COMMON_CHECKS, HISTORICAL_CATEGORIES, SCENARIO_CHECKS, assemble, assess_scenario, canonical_json,
    capture, digest, fixture_evidence, read_json, scenario_sources,
)


class HistoricalAndroidUpgradeTests(unittest.TestCase):
    def setUp(self):
        identity = {"application_id": "com.example.momentum", "signer_sha256": "f" * 64}
        self.candidate = {**identity, "apk_sha256": "c" * 64, "version_code": 12,
                          "version_name": "1.0.2", "commit": "a" * 40, "tag": "android-v1.0.2"}
        self.inventory = [
            {**identity, "apk_sha256": letter * 64, "version_code": code, "version_name": version,
             "schema_version": 4, "provenance": f"Authorized QA archive record {version}"}
            for letter, code, version in (("a", 10, "1.0.0"), ("b", 11, "1.0.1"))
        ]
        self.paths = scenario_sources(self.inventory)
        self.manifest = {"schema": 4, "records": {category: {} for category in HISTORICAL_CATEGORIES}}
        self.manifest["records"]["tasks"]["fixture-1"] = {"priority": "important", "note": "synthetic note"}
        self.evidence = fixture_evidence(self.manifest)

    def checkpoints(self, name):
        order = list(self.paths[name])
        if name in {"low-storage", "incompatible-signing", "incompatible-package"}:
            order.append(order[-1])
        order.extend([self.candidate["apk_sha256"]] * 3)
        versions = {row["apk_sha256"]: row["version_code"] for row in [*self.inventory, self.candidate]}
        counts = dict.fromkeys(HISTORICAL_CATEGORIES, 3)
        counts["tasks"] = 1500
        return [{"evidence_kind": "historical-qa-checkpoint", "avd": "MomentumHistoryApi35", "android_api": 35,
                 "installation": digest(name), "pid": index, "version_code": versions[sha], "apk_sha256": sha,
                 "schema_version": 5 if sha == self.candidate["apk_sha256"] else 4,
                 "data_sha256": self.evidence["data_sha256"], "counts": counts.copy()}
                for index, sha in enumerate(order, 201)]

    def checks(self, name):
        return dict.fromkeys(COMMON_CHECKS | SCENARIO_CHECKS.get(name, set()), True)

    def assess(self, name, rows):
        return assess_scenario(name, self.paths[name], self.candidate, self.inventory,
                               rows, self.checks(name), {"notes.txt": "d" * 64})

    def test_schema_can_change_while_contents_and_stable_ids_are_preserved(self):
        records = self.manifest["records"]
        reversed_records = dict(reversed(list(records.items())))
        self.assertEqual(self.evidence["data_sha256"], fixture_evidence({"schema": 5, "records": reversed_records})["data_sha256"])
        task = records["tasks"].pop("fixture-1")
        records["tasks"]["replacement-1"] = task
        self.assertNotEqual(self.evidence["data_sha256"], fixture_evidence(self.manifest)["data_sha256"])
        self.assertNotIn("synthetic note", str(self.evidence))

    def test_attachment_digest_required(self):
        self.manifest["records"]["attachments"]["image"] = {"sha256": "missing"}
        with self.assertRaisesRegex(ValueError, "each attachment"):
            fixture_evidence(self.manifest)

    def test_candidate_requires_exact_bytes_and_matching_semantics_at_each_cold_launch(self):
        name = "previous-to-candidate"
        for key, value in (("data_sha256", "0" * 64), ("installation", "0" * 64),
                           ("apk_sha256", "0" * 64), ("pid", 201), ("schema_version", 1)):
            with self.subTest(key=key):
                rows = self.checkpoints(name)
                rows[1][key] = value
                with self.assertRaises(ValueError):
                    self.assess(name, rows)
        rows = self.checkpoints(name)
        with self.assertRaisesRegex(ValueError, "or restarts differ"):
            self.assess(name, rows[:-1])

    def test_negative_scenario_requires_readback_of_previous_installation(self):
        name = "incompatible-signing"
        rows = self.checkpoints(name)
        with self.assertRaisesRegex(ValueError, "APK sequence"):
            self.assess(name, rows[:1] + rows[2:])
        report, receipt = self.assess(name, rows)
        self.assertEqual(receipt["source_apk_sha256"], self.paths[name])
        self.assertEqual(receipt["report_sha256"], digest(report))

    def test_staging_and_pending_paths_require_preserved_deletion_markers(self):
        for name in ("staging-sync", "pending-sync"):
            rows = self.checkpoints(name)
            for row in rows:
                row["counts"]["deletion_markers"] = 0
            with self.assertRaisesRegex(ValueError, "deletion marker"):
                self.assess(name, rows)

    def test_physical_device_and_existing_emulator_rejected_before_adb(self):
        with patch("subprocess.check_output") as adb:
            for serial, avd in (("physical-serial", "MomentumHistoryApi35"), ("emulator-5554", "ExistingAVD")):
                with self.assertRaisesRegex(ValueError, "disposable"):
                    capture("adb", serial, avd, self.manifest)
            adb.assert_not_called()

    def test_capture_hashes_installed_apk_with_read_only_commands(self):
        outputs = ["MomentumHistoryApi35\nOK", "1", "  appId=10230\n  versionCode=11 minSdk=24\n"
                   "  User 0: installed=true firstInstallTime=2026-12-03 18:19:35\n", "201",
                   "package:/data/app/~~token/com.example.momentum-token/base.apk", "201", "35"]

        def pull(command, **options):
            self.assertEqual(command[1:4], ["-s", "emulator-5554", "pull"])
            Path(command[-1]).write_bytes(b"installed artifact")

        with patch("subprocess.check_output", side_effect=outputs) as adb, patch("subprocess.run", side_effect=pull):
            proof = capture("adb", "emulator-5554", "MomentumHistoryApi35", self.manifest)
        self.assertTrue(all(call.args[0][1:3] == ["-s", "emulator-5554"] for call in adb.call_args_list))
        self.assertEqual(proof["apk_sha256"], hashlib.sha256(b"installed artifact").hexdigest())
        self.assertEqual(proof["android_api"], 35)
        self.assertEqual(proof["version_code"], 11)
        self.assertNotIn("synthetic note", str(proof))

    def test_assemble_binds_each_report_to_receipt_and_requires_all_scenarios(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            plan = {}
            (root / "review.txt").write_text("Synthetic QA review", encoding="utf-8")
            for name in self.paths:
                files = []
                for index, row in enumerate(self.checkpoints(name)):
                    path = root / f"{name}-{index}.json"
                    path.write_bytes(canonical_json(row))
                    files.append(path.name)
                plan[name] = {"checkpoints": files, "checks": self.checks(name), "observations": ["review.txt"]}
            config = root / "plan.json"
            config.write_bytes(canonical_json(plan))
            output = root / "evidence"
            assemble(self.candidate, self.inventory, config, output)
            receipt = read_json(output / "historical-upgrade.json")
            self.assertEqual(receipt["candidate"], self.candidate)
            self.assertEqual(receipt["scenarios"].keys(), self.paths.keys())
            for name, row in receipt["scenarios"].items():
                archived_bytes = (output / f"{name}.json").read_bytes()
                self.assertEqual(row["report_sha256"], hashlib.sha256(archived_bytes).hexdigest())
                self.assertNotIn(b"Synthetic QA review", archived_bytes)
            del plan["offline"]
            config.write_bytes(canonical_json(plan))
            with self.assertRaisesRegex(ValueError, "matrix is incomplete"):
                assemble(self.candidate, self.inventory, config, root / "incomplete")
            self.assertFalse((root / "incomplete").exists())


if __name__ == "__main__":
    unittest.main()
