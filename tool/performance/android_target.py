"""Validate disposable Android benchmark targets before using ADB."""

import re
import subprocess
from dataclasses import dataclass


PRODUCTION_PACKAGE = "com.example.momentum"
PROFILE_PACKAGE = "com.example.momentum.profile"


def adb(*command, timeout=25):
    return subprocess.check_output(
        ["adb", *command], text=True, stderr=subprocess.PIPE, timeout=timeout,
    ).strip()


@dataclass(frozen=True)
class AndroidTarget:
    transport: str
    kind: str

    def run(self, *command, timeout=25):
        return adb("-t", self.transport, *command, timeout=timeout)

    def shell(self, *command, timeout=25):
        return self.run("shell", *command, timeout=timeout)


def disposable_target(serial, authorized, *, require_fresh_profile=False):
    if not authorized:
        raise ValueError("Explicit disposable device authorization is required.")
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*", serial):
        raise ValueError("Select an explicit local Android device serial.")

    rows = [line.split() for line in adb("devices", "-l").splitlines()]
    selected = [row for row in rows if row and row[0] == serial]
    if len(selected) != 1 or len(selected[0]) < 3 or selected[0][1] != "device":
        raise ValueError("The selected Android device is absent, ambiguous, or not ready.")
    transports = [field.removeprefix("transport_id:") for field in selected[0][2:]
                  if field.startswith("transport_id:")]
    if len(transports) != 1 or not re.fullmatch(r"[1-9]\d*", transports[0]):
        raise ValueError("Could not verify the selected Android transport.")

    is_emulator = re.fullmatch(r"emulator-\d+", serial) is not None
    target = AndroidTarget(transports[0], "emulator" if is_emulator else "physical")
    qemu = target.shell("getprop", "ro.boot.qemu")
    if (qemu == "1") != is_emulator:
        raise ValueError("The Android transport and emulator identity disagree.")
    if target.shell("getprop", "sys.boot_completed") != "1":
        raise ValueError("The selected Android device has not finished booting.")

    # Include retained/uninstalled packages. A normal disposable image still
    # has system packages, so empty or unparseable output fails preflight.
    packages = target.shell("pm", "list", "packages", "-u").splitlines()
    if not packages or any(not re.fullmatch(r"package:[A-Za-z0-9_.]+", row)
                           for row in packages):
        raise ValueError("Could not verify the Android package inventory.")
    if f"package:{PRODUCTION_PACKAGE}" in packages:
        raise ValueError("The selected device has the protected production package.")
    if require_fresh_profile and f"package:{PROFILE_PACKAGE}" in packages:
        raise ValueError("Startup benchmarking requires a fresh isolated profile install.")
    return target
