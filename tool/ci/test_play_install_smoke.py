"""Simulate emulator inventory. No Android client is called by these tests."""

import os
import unittest
from unittest.mock import patch

import play_install_smoke as smoke


class InstallSmokeTests(unittest.TestCase):
    users = "Users:\n    UserInfo{0:Owner:13} running"
    packages = "package:android\npackage:com.android.settings"
    target = "emulator-5554 device product:sdk model:test device:emu transport_id:7"

    def test_cannot_run_outside_the_hosted_job(self):
        with patch.dict(os.environ, {}, clear=True), patch.object(smoke, "run") as execute:
            with self.assertRaises(RuntimeError):
                smoke.main()
            execute.assert_not_called()

    def test_must_have_exactly_one_authenticated_emulator_transport(self):
        with patch.object(smoke, "run") as execute:
            for row in ("", "physical device transport_id:2", self.target + "\n" + self.target,
                        self.target.replace(" device ", " offline "), "emulator-5554 device"):
                with self.subTest(row=row), self.assertRaises(RuntimeError):
                    execute.return_value = "List of devices attached\n" + row
                    smoke.transport()
            execute.return_value = "List of devices attached\n" + self.target
            self.assertEqual(smoke.transport(), "7")

    def test_no_existing_target_or_protected_app_in_either_state(self):
        fixture = self.packages + "\npackage:" + smoke.PLAY_FIXTURE
        smoke.check_profile(self.users, self.packages, False)
        smoke.check_profile(self.users, fixture, True)
        for installed, rows in ((False, self.packages), (True, fixture)):
            for extra in ("com.example.momentum", "com.example.momentum.dev", smoke.PLAY_FIXTURE,
                          "org.momentumqa.unknown", "android"):
                with self.subTest(extra=extra, installed=installed), self.assertRaises(RuntimeError):
                    smoke.check_profile(self.users, rows + "\npackage:" + extra, installed)
            with self.assertRaises(RuntimeError):
                smoke.check_profile(self.users + "\nUserInfo{10:Work:30}", rows, installed)
            with self.assertRaises(RuntimeError):
                smoke.check_profile(self.users, rows, not installed)

    def test_save_requires_return_to_planner(self):
        title = {"text": "Add Task", "clickable": "false"}
        submit = {"content-desc": "Add Task", "clickable": "true"}
        add = {"content-desc": "Add task", "clickable": "true"}
        editor = {"text": smoke.TASK, "class": "android.widget.EditText"}
        self.assertIs(smoke.button([title, submit], "Add Task"), submit)
        self.assertFalse(smoke.saved([add, editor]))
        self.assertFalse(smoke.saved([add]))
        self.assertTrue(smoke.saved([add, {"content-desc": smoke.TASK + "\nDaily"}]))
