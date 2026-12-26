"""Offline exercises of the Play ledger protocol, including lost acknowledgements."""

import base64
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import play_ledger as play


class FakeGitHub:
    def __init__(self):
        self.sha = None
        self.data = None
        self.tip = "a" * 40
        self.writes = 0
        self.history = []
        self.fail = ""

    def require_current_default_tip(self, branch, commit):
        if branch != "main" or self.tip != commit:
            raise ValueError("Stale main")

    def request(self, method, path, *, payload=None, missing=False):
        location = "/contents/play/org.planner.tasks.json"
        if method == "GET" and path == location + "?ref=android-release-ledger" and missing:
            if self.data is None:
                return None
            return {"type": "file", "sha": self.sha, "encoding": "base64", "content": self.data}
        if method == "GET" and path == "/git/ref/heads/android-release-ledger":
            return {"ref": "refs/heads/android-release-ledger"}
        if method == "GET" and path == "/commits?sha=android-release-ledger&path=play%2Forg.planner.tasks.json&per_page=1":
            return self.history
        if method == "PUT" and path == location and payload["branch"] == "android-release-ledger":
            if self.fail == "conflict" or payload.get("sha") != self.sha:
                raise ValueError("Conflict")
            self.data = payload["content"]
            self.writes += 1
            self.sha = f"{self.writes:040x}"
            if self.fail == "timeout":
                raise TimeoutError("Response lost")
            return {"content": {"sha": "f" * 40 if self.fail == "changed" else self.sha}}
        raise AssertionError((method, path))

    def ledger(self):
        return json.loads(base64.b64decode(self.data))


class PlayLedgerTests(unittest.TestCase):
    def setUp(self):
        self.api = FakeGitHub()
        self.env = dict(GITHUB_RUN_ID="22", GITHUB_EVENT_NAME="workflow_dispatch",
                        GITHUB_REF="refs/heads/main", GITHUB_REF_PROTECTED="true", GITHUB_SHA=self.api.tip,
                        MOMENTUM_RELEASE_COMMIT=self.api.tip, MOMENTUM_RELEASE_VERSION_NAME="1.0.0",
                        MOMENTUM_PLAY_APPLICATION_ID="org.planner.tasks", PLAY_HISTORY="new",
                        PLAY_BASELINE_CODE="0", PLAY_UPLOAD_SHA256="1" * 64, PLAY_APP_SIGNING_SHA256="2" * 64,
                        MOMENTUM_RELEASE_VERSION_CODE="1", PLAY_UNSIGNED_SHA256="3" * 64,
                        PLAY_SIGNED_SHA256="4" * 64)

    def call(self, action="reserve", **changes):
        return play.update(action, dict(self.env, **changes), self.api)

    def advance(self):
        self.api.tip = "b" * 40
        self.env.update(GITHUB_SHA=self.api.tip, MOMENTUM_RELEASE_COMMIT=self.api.tip,
                        MOMENTUM_RELEASE_VERSION_NAME="1.0.1", GITHUB_RUN_ID="23")

    def test_cli_outputs_only_verified_code(self):
        with tempfile.TemporaryDirectory() as root:
            output = Path(root) / "outputs"
            with patch.dict(os.environ, dict(self.env, GITHUB_OUTPUT=str(output)), clear=True), \
                    patch("sys.argv", ["play_ledger.py", "reserve"]), patch.object(play, "GitHub", return_value=self.api):
                play.main()
            self.assertEqual(output.read_text(), "code=1\n")

    def test_recheck_prevents_duplicate_or_unreserved_signing(self):
        with self.assertRaises(ValueError):
            self.call(PLAY_UPLOAD_SHA256=self.env["PLAY_APP_SIGNING_SHA256"])
        with self.assertRaises(ValueError):
            self.call("check")
        self.call()
        self.assertEqual(self.call("check"), 1)
        with self.assertRaises(ValueError):
            self.call("check", GITHUB_RUN_ID="91")
        self.call("record")
        with self.assertRaises(ValueError):
            self.call("check")
        self.assertEqual(self.api.writes, 2)

    def test_repeat_and_receipt_integrity(self):
        for step in ("reserve", "reserve", "record", "record"):
            self.assertEqual(self.call(step), 1)
        with self.assertRaises(ValueError):
            self.call("reserve")
        self.assertEqual(self.api.writes, 2)
        for change in ({"PLAY_SIGNED_SHA256": "5" * 64}, {"PLAY_UNSIGNED_SHA256": "6" * 64},
                       {"MOMENTUM_RELEASE_VERSION_CODE": "2"}):
            with self.assertRaises(ValueError):
                self.call("record", **change)
        self.assertEqual(self.api.writes, 2)

    def test_external_high_water_and_certificate_pins(self):
        self.env.update(PLAY_HISTORY="existing", PLAY_BASELINE_CODE="71", MOMENTUM_RELEASE_VERSION_CODE="72")
        self.assertEqual(self.call(), 72)
        self.call("record")
        self.advance()
        for changes in ({"PLAY_BASELINE_CODE": "70"}, {"PLAY_UPLOAD_SHA256": "9" * 64},
                        {"PLAY_APP_SIGNING_SHA256": "9" * 64}, {"MOMENTUM_RELEASE_VERSION_NAME": "1.0.0"}):
            with self.assertRaises(ValueError):
                self.call(**changes)
        self.assertEqual(self.call(PLAY_BASELINE_CODE="95"), 96)

    def test_pending_requires_exact_supersession_and_same_run(self):
        self.call()
        self.call(GITHUB_RUN_ID="25")
        with self.assertRaises(ValueError):
            self.call("record")
        self.advance()
        for value in ("", "c" * 40):
            with self.assertRaises(ValueError):
                self.call(PLAY_SUPERSEDE_COMMIT=value)
        for _ in range(2):
            self.assertEqual(self.call(PLAY_SUPERSEDE_COMMIT="a" * 40), 2)
        self.assertEqual(self.api.ledger()["releases"][0]["state"], "superseded")

    def test_invalid_inputs_and_missing_history(self):
        for key, value in (("GITHUB_REF_PROTECTED", "false"), ("GITHUB_REF", "refs/heads/dev"),
                           ("GITHUB_SHA", "b" * 40), ("PLAY_HISTORY", "existing"), ("PLAY_BASELINE_CODE", "1"),
                           ("MOMENTUM_PLAY_APPLICATION_ID", "org.momentumqa.playfixture"),
                           ("MOMENTUM_RELEASE_VERSION_NAME", "01.2.3"), ("PLAY_UPLOAD_SHA256", "")):
            with self.subTest(key=key), self.assertRaises(ValueError):
                self.call(**{key: value})
        with self.assertRaises(ValueError):
            self.call("record")
        with self.assertRaises(ValueError):
            self.call(PLAY_HISTORY="existing", PLAY_BASELINE_CODE="2100000000")
        self.api.tip = "c" * 40
        with self.assertRaises(ValueError):
            self.call()
        self.api.tip = self.env["GITHUB_SHA"]
        self.api.history.append({"sha": self.api.tip})
        with self.assertRaises(ValueError):
            self.call()
        self.assertEqual(self.api.writes, 0)

    def test_compare_and_set_and_uncertain_responses(self):
        self.api.fail = "conflict"
        with self.assertRaises(ValueError):
            self.call()
        self.api.fail = "timeout"
        with self.assertRaises(TimeoutError):
            self.call()
        self.assertEqual(self.call(), 1)
        self.api.fail = "changed"
        with self.assertRaises(ValueError):
            self.call("record")
        self.assertEqual(self.call("record"), 1)
        self.assertEqual(self.api.writes, 2)

    def test_tampered_or_incomplete_history(self):
        self.call()
        original = self.api.data
        for change in ({"code": 0}, {"code": 2}, {"code": True}, {"state": "recorded"},
                       {"commit": "bad"}, {"signed_sha256": "a" * 64}):
            ledger = self.api.ledger()
            ledger["releases"][0].update(change)
            self.api.data = base64.b64encode(play.json_bytes(ledger)).decode()
            with self.assertRaises(ValueError):
                self.call()
            self.api.data = original
        self.assertEqual(self.api.writes, 1)


if __name__ == "__main__":
    unittest.main()
