"""Verify that unsafe benchmarks stop before any device mutation."""

import contextlib
import io
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch
from zipfile import ZipFile

import android_startup
from android_target import PRODUCTION_PACKAGE, PROFILE_PACKAGE
import model_runs


class StartupSafetyTests(unittest.TestCase):
    def setUp(self):
        directory = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.args = SimpleNamespace(
            serial="emulator-5554", disposable=True, apk=directory / "profile.apk",
            aapt="aapt", commit="a" * 40, source_state="checkout", network="offline",
            warmups=1, trials=1,
        )
        with ZipFile(self.args.apk, "w") as apk:
            apk.writestr("lib/x86_64/libapp.so", b"APK test fixture")
        self.package = PROFILE_PACKAGE
        self.version = "1.0.0-profile"
        self.devices = "List of devices attached\nemulator-5554 device transport_id:12\n"
        self.qemu = "1"
        self.booted = "1"
        self.packages = "package:android\n"
        self.mutations = []
        self.commands = self.enterContext(patch("subprocess.check_output", side_effect=self.command))
        self.enterContext(patch("android_startup.time.sleep"))
        self.enterContext(patch("android_startup.shutil.which", return_value="flutter"))

    def command(self, cmd, **_kwargs):
        if cmd[:3] == ["aapt", "dump", "badging"]:
            return f"package: name='{self.package}' versionCode='1' versionName='{self.version}'"
        if cmd == ["flutter", "--version", "--machine"]:
            return '{"frameworkVersion":"3.test","dartSdkVersion":"3.test"}'
        if cmd == ["adb", "devices", "-l"]:
            return self.devices
        self.assertEqual(cmd[:3], ["adb", "-t", "12"])
        args = cmd[3:]
        if args == ["shell", "getprop", "ro.boot.qemu"]:
            return self.qemu
        if args == ["shell", "getprop", "sys.boot_completed"]:
            return self.booted
        if args == ["shell", "pm", "list", "packages", "-u"]:
            return self.packages
        if args[:2] in (["shell", "getprop"], ["shell", "head"]):
            return "synthetic property"
        if args == ["shell", "pidof", PROFILE_PACKAGE]:
            return "123"
        self.mutations.append(args)
        if args[0] == "install":
            # Verify install consumes the temporary verified artifact.
            verified = Path(self.commands.call_args_list[0].args[0][-1])
            self.assertEqual(Path(args[1]), verified)
            self.assertNotEqual(Path(args[1]), self.args.apk)
            return "Performing Streamed Install\nSuccess"
        if args[:4] == ["shell", "am", "start", "-W"]:
            self.assertEqual(args[-1], android_startup.COMPONENT)
            state = "COLD" if "-S" in args else "WARM"
            return f"Status: ok\nLaunchState: {state}\nTotalTime: 23\n"
        self.fail(f"Unexpected device command: {cmd}")

    def test_missing_disposable_authorization_rejects_before_reading_apk_or_adb(self):
        self.args.disposable = False
        with self.assertRaisesRegex(ValueError, "authorization"):
            android_startup.run(self.args)
        self.commands.assert_not_called()

    def test_production_or_unapproved_apk_is_rejected_before_adb(self):
        for package, version in (
            (PRODUCTION_PACKAGE, "1.0.0-profile"),
            ("com.example.momentum.dev", "1.0.0-dev"),
            (PROFILE_PACKAGE, "1.0.0-dev"),
        ):
            with self.subTest(package=package, version=version):
                self.package, self.version = package, version
                with self.assertRaisesRegex(ValueError, "isolated APK|profile mode"):
                    android_startup.run(self.args)
        self.assertTrue(all(call.args[0][0] == "aapt" for call in self.commands.call_args_list))
        self.assertEqual(self.mutations, [])

    def test_invalid_unavailable_or_ambiguous_transport_never_mutates_device(self):
        valid = self.devices
        for devices in (
            valid.replace("device transport", "offline transport"),
            valid.replace("device transport", "unauthorized transport"),
            valid.replace("5554", "5556"),
            valid.replace(" transport_id:12", ""),
            valid + valid.splitlines()[1] + "\n",
        ):
            with self.subTest(devices=devices):
                self.devices = devices
                with self.assertRaisesRegex(ValueError, "transport|absent"):
                    android_startup.run(self.args)
        self.assertEqual(self.mutations, [])

    def test_shell_fragments_and_network_serials_are_rejected(self):
        for serial in ("-e", "host:5555", "emulator-5554;anything", "emulator-5554 other"):
            with self.subTest(serial=serial):
                self.args.serial = serial
                with self.assertRaisesRegex(ValueError, "explicit local"):
                    android_startup.run(self.args)
        self.assertTrue(all(call.args[0][0] != "adb" for call in self.commands.call_args_list))

    def test_emulator_identity_and_full_boot_are_required(self):
        self.qemu = "0"
        with self.assertRaisesRegex(ValueError, "identity disagree"):
            android_startup.run(self.args)
        self.qemu = "1"
        self.booted = "0"
        with self.assertRaisesRegex(ValueError, "finished booting"):
            android_startup.run(self.args)
        self.assertEqual(self.mutations, [])

    def test_production_retained_profile_and_unknown_inventory_are_rejected(self):
        for inventory, message in (
            ("package:android\npackage:com.example.momentum\n", "production"),
            ("package:android\npackage:com.example.momentum.profile\n", "fresh"),
            ("", "package inventory"),
            ("Error: device busy", "package inventory"),
        ):
            with self.subTest(inventory=inventory):
                self.packages = inventory
                with self.assertRaisesRegex(ValueError, message):
                    android_startup.run(self.args)
        self.assertEqual(self.mutations, [])

    def test_verified_apk_launches_only_profile_on_bound_transport(self):
        for serial, kind, qemu in (("emulator-5554", "emulator", "1"),
                                   ("Synthetic123", "physical", "0")):
            with self.subTest(serial=serial):
                self.args.serial = serial
                self.devices = f"List of devices attached\n{serial} device transport_id:12\n"
                self.qemu = qemu
                self.commands.reset_mock()
                self.mutations.clear()
                with contextlib.redirect_stdout(io.StringIO()) as output:
                    android_startup.run(self.args)
                self.assertEqual([args[0] for args in self.mutations],
                                 ["install", "shell", "shell", "shell", "shell"])
                self.assertNotIn(serial, output.getvalue())
                self.assertIn(f'"kind": "{kind}"', output.getvalue())
                self.assertEqual(output.getvalue().count("MAGIC_PERF "), 2)

    def test_android_model_requires_disposable_target_without_production(self):
        with self.assertRaisesRegex(ValueError, "authorization"):
            model_runs.android(self.args.serial, 1, False)
        self.commands.assert_not_called()
        self.packages += "package:com.example.momentum\n"
        with self.assertRaisesRegex(ValueError, "production"):
            model_runs.android(self.args.serial, 1, True)
        self.assertEqual(self.mutations, [])

    def test_android_model_emits_timings_without_raw_generation(self):
        def run_fixture(cmd, **kwargs):
            if cmd[:4] != ["adb", "-t", "12", "shell"] or len(cmd) != 5:
                return self.command(cmd, **kwargs)
            if "./magic_perf_model init" in cmd[4]:
                return 'MAGIC_PERF {"count":0,"metric":"android_ai_init","values":[1023]}'
            self.assertIn("./magic_perf_model generate", cmd[4])
            return ('MAGIC_PERF {"count":0,"metric":"android_ai_generate","values":[4567]}\n'
                    '{"rewrite":"Send $42 by Friday"}')

        self.commands.side_effect = run_fixture
        with contextlib.redirect_stdout(io.StringIO()) as output:
            model_runs.android(self.args.serial, 1, True)
        self.assertEqual(output.getvalue().count("MAGIC_PERF "), 2)
        self.assertNotIn("Send $42", output.getvalue())


if __name__ == "__main__":
    unittest.main()
