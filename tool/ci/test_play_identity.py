import unittest
from unittest.mock import patch

from verify_apk import PLAY_FIXTURE, PRODUCTION_PACKAGE, validate_play_id, verify_play_base


class IdentityTests(unittest.TestCase):
    def test_disjoint_variants(self):
        for name in (None, "", "Single", "two..levels", "bad.a-1", "x.2", "com.example.testapp",
                     PRODUCTION_PACKAGE, *(PRODUCTION_PACKAGE + "." + suffix
                     for suffix in ("dev", "upgrade", "profile", "recovery", "recovery.dev")),
                     "org.planner.dev", PLAY_FIXTURE, "org.momentumqa.other"):
            with self.subTest(name=name), self.assertRaises(ValueError):
                validate_play_id(name)
        self.assertEqual(validate_play_id(PLAY_FIXTURE, disposable=True), PLAY_FIXTURE)
        with self.assertRaises(ValueError):
            validate_play_id("org.planner.tasks", disposable=True)

    def test_wrong_delivered_package_or_signer_cannot_pass(self):
        package = "org.planner.tasks"
        sha = "a" * 40
        args = ("base.apk", "aapt", package, "1.0.1", 2, sha, "apksigner", "b" * 64)
        with patch("subprocess.check_output", return_value="package: name='other' versionCode='2' versionName='1.0.1'"):
            with self.assertRaisesRegex(ValueError, "package"):
                verify_play_base(*args)
        with patch("verify_apk.verify_source_commit", return_value=sha), patch(
                "subprocess.check_output", side_effect=[
                    f"package: name='{package}' versionCode='2' versionName='1.0.1'",
                    "Signer #1 certificate SHA-256 digest: " + "a" * 64]):
            with self.assertRaisesRegex(ValueError, "signer"):
                verify_play_base(*args)
