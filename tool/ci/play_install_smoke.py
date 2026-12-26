"""Run only on the fresh, hosted AVD in play-qa.yml, on synthetic release splits."""

import json
import os
from pathlib import Path
import re
import subprocess
import time

from defusedxml.ElementTree import fromstring

from verify_apk import PLAY_FIXTURE, apk_sha256, verify_play_base, verify_signer

REPORT = Path("ci-results/play")
TASK = "OfflineFixture374"
ACTIVITY = PLAY_FIXTURE + "/com.example.momentum.MainActivity"


def require(ok, problem):
    if not ok:
        raise RuntimeError(problem)


def run(*args, timeout=60):
    return subprocess.check_output(args, text=True, timeout=timeout).strip()


def transport():
    rows = run("adb", "devices", "-l").splitlines()
    require(len(rows) == 2 and rows[0].startswith("List of devices attached"),
            "Expected exactly one disposable emulator")
    match = re.fullmatch(r"emulator-5554\s+device\s+.*transport_id:([1-9]\d*)", rows[1])
    require(match, "Unknown emulator transport")
    return match[1]


def check_profile(users, packages, installed):
    profiles = [line.strip() for line in users.splitlines() if line.strip() not in ("", "Users:")]
    require(len(profiles) == 1 and profiles[0].startswith("UserInfo{0:"), "Ambiguous emulator profile")
    rows = packages.splitlines()
    require(rows and all(re.fullmatch(r"package:[a-zA-Z0-9_.]+", x) for x in rows),
            "Unknown package inventory")
    require("package:android" in rows and len(rows) == len(set(rows)), "Invalid package inventory")
    protected = {x[8:] for x in rows if x.startswith(("package:com.example.momentum",
                                                       "package:org.momentumqa."))}
    require(protected == ({PLAY_FIXTURE} if installed else set()), "Unexpected existing installation")


def verified_apks():
    report = json.loads((REPORT / "play-splits.json").read_text())
    require(report["mode"] == "disposable" and report["package"] == PLAY_FIXTURE
            and report["commit"] == os.environ["GITHUB_SHA"] == run("git", "rev-parse", "HEAD")
            and report["version"] == "0.0.1" and report["version_code"] == 101,
            "This job accepts only the exact disposable build")
    device, = (d for d in report["devices"] if d["abi"] == "x86_64")
    apk_dir = Path(os.environ["RUNNER_TEMP"]) / "momentum-play-smoke"
    tools = Path(os.environ["ANDROID_HOME"]) / "build-tools/36.0.0"
    apks = [apk_dir / f"{i}.apk" for i in range(device["apk_count"])]
    require(len(apks) >= 2 and set(apk_dir.iterdir()) == set(apks)
            and all(p.is_file() and not p.is_symlink() for p in apks)
            and [apk_sha256(p) for p in apks] == device["apk_sha256"], "Split contents changed")
    base, = (p for p in apks if apk_sha256(p) == device["base_sha256"])
    apks.remove(base)
    signer = report["temporary_qa_signer_sha256"]
    verify_play_base(base, tools / "aapt", PLAY_FIXTURE, "0.0.1", 101, report["commit"],
                     tools / "apksigner", signer, disposable=True)
    for apk in apks:
        verify_signer(apk, tools / "apksigner", signer)
    return [base, *apks]


class Emulator:
    def __init__(self):
        self.target = transport()
        self.guard(False)

    def adb(self, *args, timeout=60):
        return run("adb", "-t", self.target, *args, timeout=timeout)

    def shell(self, *args):
        return self.adb("shell", *args)

    def guard(self, installed=True):
        require(transport() == self.target and
                run("adb", "-s", "emulator-5554", "emu", "avd", "name").splitlines()[0] == "MomentumPlaySmoke",
                "Disposable AVD changed")
        for key, value in (("ro.kernel.qemu", "1"), ("sys.boot_completed", "1"),
                           ("ro.build.version.sdk", "35"), ("ro.product.cpu.abi", "x86_64")):
            require(self.shell("getprop", key) == value, "Unexpected emulator configuration")
        check_profile(self.shell("pm", "list", "users"),
                      self.shell("pm", "list", "packages", "-u", "--user", "0"), installed)

    def wait_for(self, stage, predicate):
        print(stage, flush=True)
        deadline = time.monotonic() + 70
        summary = "no accessibility snapshot"
        while time.monotonic() < deadline:
            # A fresh destination for every dump avoids stale XML after an
            # interrupted accessibility read. It stays on this disposable AVD.
            path = f"/data/local/tmp/play-ui-{time.monotonic_ns()}.xml"
            status = self.shell("uiautomator", "dump", path)
            if "dumped to" not in status:
                time.sleep(1)
                continue
            xml = self.adb("exec-out", "cat", path)
            start, end = xml.find("<hierarchy"), xml.rfind("</hierarchy>")
            if 0 <= start < end:
                tree = fromstring(xml[start:end + len("</hierarchy>")], forbid_dtd=True)
                nodes = [n.attrib for n in tree.iter("node") if n.get("package") == PLAY_FIXTURE]
                # Restrict diagnostics to counters and known test controls.
                summary = {"nodes": len(nodes), "inputs": sum(n.get("class") == "android.widget.EditText"
                           for n in nodes), "focused": sum(n.get("focused") == "true" for n in nodes),
                           "actions": [word for word in ("Add task", "Add Task", TASK)
                                       if any(word in label(n) for n in nodes)]}
                match = predicate(nodes)
                if match:
                    return match
            time.sleep(1)
        raise TimeoutError(f"Could not verify {stage}. Last check {summary}")

    def check_foreground(self):
        activities = self.shell("dumpsys", "activity", "activities")
        require(any("resumedactivity" in line.lower() and ACTIVITY in line
                    for line in activities.splitlines()), "Fixture lost focus")

    def tap(self, node):
        bounds = re.fullmatch(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", node["bounds"])
        require(bounds and node.get("enabled") == "true", "Inaccessible control")
        left, top, right, bottom = map(int, bounds.groups())
        require(right > left and bottom > top, "Empty control")
        self.guard()
        self.check_foreground()
        self.shell("input", "tap", str((left + right) // 2), str((top + bottom) // 2))


def label(node):
    return (node.get("content-desc", "") + "\n" + node.get("text", "")).strip()


def button(nodes, text):
    matches = [n for n in nodes if text in label(n).splitlines() and n.get("clickable") == "true"]
    return matches[0] if len(matches) == 1 else None


def saved(nodes):
    return (button(nodes, "Add task") and any(TASK in label(n) for n in nodes)
            and not any(n.get("class") == "android.widget.EditText" for n in nodes))


def main():
    require(os.getenv("GITHUB_ACTIONS") == "true" and os.getenv("RUNNER_ENVIRONMENT") == "github-hosted"
            and os.getenv("GITHUB_JOB") == "play-rehearsal" and os.getenv("MOMENTUM_PLAY_MODE") == "disposable"
            and os.getenv("MOMENTUM_PLAY_APPLICATION_ID") == PLAY_FIXTURE, "Hosted disposable QA only")
    apks = verified_apks()
    device = Emulator()
    device.shell("cmd", "connectivity", "airplane-mode", "enable")
    device.shell("svc", "wifi", "disable")
    device.guard(False)
    require("Success" in device.adb("install-multiple", *apks, timeout=180), "Clean split install failed")
    device.guard()
    for boot in range(3):
        if boot:
            device.shell("am", "force-stop", PLAY_FIXTURE)
            device.guard()
        require(device.shell("settings", "get", "global", "airplane_mode_on") == "1", "Expected offline mode")
        device.shell("am", "start", "-W", "-n", ACTIVITY)
        if not boot:
            add = device.wait_for("Empty planner", lambda ns: button(ns, "Add task")
                                  if not any(TASK in label(n) for n in ns) else None)
            device.tap(add)
            device.wait_for("Task input", lambda ns: any(n.get("class") == "android.widget.EditText"
                            and n.get("focused") == "true" for n in ns))
            device.guard()
            device.check_foreground()
            device.shell("input", "text", TASK)
            submit = device.wait_for("Typed task", lambda ns: button(ns, "Add Task")
                                     if any(TASK in label(n) for n in ns) else None)
            device.tap(submit)
        device.wait_for(f"Saved task on launch {boot + 1}", saved)
        device.guard()
    (REPORT / "clean-install.json").write_text(json.dumps({
        "commit": os.environ["GITHUB_SHA"], "abi": "x86_64", "api": 35, "device": "hosted emulator",
        "package": PLAY_FIXTURE, "version": "0.0.1+101", "offline_task": "PASS", "cold_restarts": 2,
        "page_size": int(device.shell("getconf", "PAGE_SIZE")), "split_count": len(apks),
    }, indent=2) + "\n")


if __name__ == "__main__":
    main()
