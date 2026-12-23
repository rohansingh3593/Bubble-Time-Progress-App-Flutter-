import argparse
import json
import re
import subprocess
import time
import xml.etree.ElementTree as ET
from datetime import datetime
from pathlib import Path

ARTIFACTS = Path(__file__).resolve().parents[2] / "artifacts"
REPORTS = ARTIFACTS / "reports"
SCREENSHOTS = ARTIFACTS / "screenshots"
PACKAGE = "com.example.momentum.dev"
ACTIVITY = f"{PACKAGE}/com.example.momentum.MainActivity"


class Device:
    def __init__(self, adb, serial):
        if not re.fullmatch(r"emulator-\d+", serial):
            raise ValueError("An ADB emulator serial is required")
        self.command = [adb, "-s", serial]
        self.stamp = datetime.now().strftime("%Y%m%d-%H%M%S-%f")
        self.ui = None

    def invoke(self, *args):
        return subprocess.run(self.command + list(args), capture_output=True, check=True, timeout=45).stdout

    def shell(self, *args):
        return self.invoke("shell", *args).decode("utf-8", "replace")

    def capture(self, name=None):
        remote = f"/data/local/tmp/momentum-qa-{self.stamp}.xml"
        try:
            self.shell("uiautomator", "dump", remote)
            data = self.invoke("exec-out", "cat", remote)
        finally:
            self.shell("rm", "-f", remote)
        self.ui = ET.fromstring(data)
        if not any(node.get("package") == PACKAGE for node in self.ui.iter("node")):
            raise AssertionError("Momentum is not the foreground app")
        if name:
            evidence = f"android-functional-{self.stamp}-{name}"
            (REPORTS / f"{evidence}.xml").write_bytes(data)
            screenshot = self.invoke("exec-out", "screencap", "-p")
            if screenshot.startswith(b"\x89PNG\r\n\x1a\n"):
                (SCREENSHOTS / f"{evidence}.png").write_bytes(screenshot)
        return self.ui

    @staticmethod
    def labels(node):
        fields = [node.get(field, "") for field in ("text", "content-desc", "hint")]
        return [part for value in fields for part in [value, *value.splitlines()] if part]

    def match(self, label, *, partial=False, clickable=False):
        result = []
        for node in self.ui.iter("node"):
            fields = self.labels(node)
            if clickable and node.get("clickable") != "true":
                continue
            if any((label in field if partial else label == field) for field in fields):
                result.append(node)
        return result

    def require(self, label, *, partial=False):
        if not self.match(label, partial=partial):
            raise AssertionError(f"Expected visible label {label!r}")

    def tap(self, label, *, partial=False):
        hits = self.match(label, partial=partial, clickable=True)
        if not hits:
            hits = self.match(label, partial=partial)
        if not hits:
            raise AssertionError(f"No tappable accessibility node for {label!r}")
        for hit in hits:
            left, top, right, bottom = map(int, re.findall(r"\d+", hit.get("bounds")))
            if right > left and bottom > top:
                self.shell("input", "tap", str((left + right)//2), str((top + bottom)//2))
                return
        raise AssertionError(f"No visible bounds for {label!r}")

    def scroll_to(self, label):
        for _ in range(5):
            if self.match(label, partial=True, clickable=True):
                return
            scrollers = [node for node in self.ui.iter("node") if node.get("scrollable") == "true"]
            if not scrollers:
                break
            left, top, right, bottom = map(int, re.findall(r"\d+", scrollers[0].get("bounds")))
            x = (left + right)//2
            y_start = top + (bottom-top)*4//5
            y_end = top + (bottom-top)*2//5
            self.shell("input", "swipe", str(x), str(y_start), str(x), str(y_end), "500")
            self.capture()
        raise AssertionError(f"Could not scroll to {label!r}")

    def restart(self):
        self.shell("am", "force-stop", PACKAGE)
        self.shell("am", "start", "-W", "-n", ACTIVITY)
        self.wait_for('More', 'cold-start')

    def wait_for(self, label, evidence=None, *, partial=False):
        last_error = None
        for _ in range(5):
            try:
                self.capture(evidence)
                if self.match(label, partial=partial):
                    return
            except (AssertionError, ET.ParseError, subprocess.CalledProcessError) as error:
                last_error = error
            time.sleep(1)
        raise AssertionError(f"Timed out waiting for {label!r}: {last_error}")

    def open_task(self, title):
        self.tap("More")
        self.wait_for("Tasks")
        self.tap("Tasks")
        self.wait_for("Search tasks", "task-screen", partial=True)
        self.tap("Search tasks", partial=True)
        self.shell("input", "text", title.replace(" ", "%s"))
        self.wait_for(title, "task-search", partial=True)
        self.require(title, partial=True)
        self.require("0 of 4 subtasks", partial=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("adb")
    parser.add_argument("serial")
    parser.add_argument("--exercise-completion", action="store_true")
    args = parser.parse_args()
    device = Device(args.adb, args.serial)
    if device.shell("getprop", "ro.boot.qemu").strip() != "1":
        raise SystemExit("Android target must be a virtual device")
    if "Active default network: none" not in device.shell("dumpsys", "connectivity"):
        raise SystemExit("Android target must remain offline")
    title = "Ship the Python API pagination endpoint"
    results = []
    try:
        device.restart()
        device.open_task(title)
        results.append({"id": "ANDROID-TASK-SEARCH", "status": "PASS",
                        "actual": "The seeded task was displayed by search."})
        # Hide the on-screen keyboard, if the IME is showing, before opening the row.
        ime = device.shell("dumpsys", "input_method")
        if "mInputShown=true" in ime:
            device.shell("input", "keyevent", "4")
            device.capture()
        device.tap("0 of 4 subtasks", partial=True)
        device.wait_for("Confirm cursor semantics", "magic-checklist", partial=True)
        device.require("Confirm cursor semantics", partial=True)
        results.append({"id": "ANDROID-MAGIC-READ", "status": "PASS",
                        "actual": "The real Android Magic Todo checklist displayed seeded step text."})
        if args.exercise_completion:
            device.scroll_to("Write pagination tests")
            device.tap("Write pagination tests", partial=True)
            device.capture("step-toggle")
            device.capture("magic-changed")
            device.require("1 of 4 subtasks complete", partial=True)
            device.restart()
            device.tap("More")
            device.capture()
            device.tap("Tasks")
            device.capture()
            device.tap("Search tasks", partial=True)
            device.shell("input", "text", title.replace(" ", "%s"))
            device.capture("magic-restart")
            device.require("1 of 4 subtasks", partial=True)
            results.append({"id": "ANDROID-MAGIC-RESTART", "status": "PASS",
                            "actual": "One completed leaf persisted through a cold process restart."})
    except (AssertionError, OSError, subprocess.SubprocessError, ET.ParseError) as error:
        results.append({"id": "ANDROID-FUNCTIONAL", "status": "FAIL", "actual": str(error)})
        print(str(error))
        return 1
    finally:
        path = REPORTS / f"android-functional-{device.stamp}.json"
        path.write_text(json.dumps(results, indent=2) + "\n", encoding="utf-8")
        print(path)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
