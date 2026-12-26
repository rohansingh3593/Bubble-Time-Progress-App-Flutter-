"""Collect process-cold and activity-warm launches on disposable Android."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time
from zipfile import BadZipFile, ZipFile

from android_target import PROFILE_PACKAGE, disposable_target


COMPONENT = f"{PROFILE_PACKAGE}/com.example.momentum.MainActivity"


def verify_profile_apk(apk, aapt):
    badging = subprocess.check_output(
        [aapt, "dump", "badging", str(apk)], text=True, stderr=subprocess.PIPE,
        timeout=25,
    )
    identities = re.findall(
        r"^package: name='([^']+)' versionCode='\d+' versionName='([^']+)'",
        badging, re.M,
    )
    if len(identities) != 1 or identities[0][0] != PROFILE_PACKAGE:
        raise ValueError(f"Startup benchmarking requires the isolated APK {PROFILE_PACKAGE}.")
    if not identities[0][1].endswith("-profile"):
        raise ValueError("The benchmark APK must be built in profile mode.")
    with ZipFile(apk) as bundle:
        if not any(re.fullmatch(r"lib/[^/]+/libapp\.so", name)
                   for name in bundle.namelist()):
            raise ValueError("The benchmark APK does not contain a compiled Flutter application.")
    with apk.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def launch(target, expected, *flags):
    output = target.shell("am", "start", "-W", *flags, "-n", COMPONENT)
    status = re.search(r"^Status: (.+)$", output, re.M)
    state = re.search(r"^LaunchState: (.+)$", output, re.M)
    duration = re.search(r"^TotalTime: (\d+)$", output, re.M)
    if not status or status[1] != "ok" or not state or state[1] != expected or not duration:
        raise ValueError(f"Android did not report a successful {expected.lower()} launch.")
    return int(duration[1]) * 1000


def run(args):
    if not args.disposable:
        raise ValueError("Explicit disposable device authorization is required.")
    if args.trials < 1 or args.warmups < 0:
        raise ValueError("Provide at least one measured trial and a nonnegative warmup count.")
    if not re.fullmatch(r"[0-9a-f]{40}", args.commit):
        raise ValueError("Provide the full source commit SHA used for the APK build.")

    with tempfile.TemporaryDirectory(prefix="momentum_profile_") as directory:
        # Verify and install the same private copy of the selected artifact.
        apk = Path(directory) / "benchmark.apk"
        shutil.copyfile(args.apk, apk)
        digest = verify_profile_apk(apk, args.aapt)
        flutter = shutil.which("flutter.bat" if os.name == "nt" else "flutter")
        if flutter is None:
            raise ValueError("Flutter is unavailable on PATH.")
        sdk = json.loads(subprocess.check_output(
            [flutter, "--version", "--machine"], text=True, stderr=subprocess.PIPE,
            timeout=60,
        ))
        target = disposable_target(args.serial, args.disposable, require_fresh_profile=True)
        metadata = {
            "kind": target.kind,
            "device_model": target.shell("getprop", "ro.product.model"),
            "android_version": target.shell("getprop", "ro.build.version.release"),
            "android_api": target.shell("getprop", "ro.build.version.sdk"),
            "hardware": target.shell("getprop", "ro.hardware"),
            "cpu_abis": target.shell("getprop", "ro.product.cpu.abilist"),
            "system_memory": target.shell("head", "-n", "1", "/proc/meminfo"),
            "flutter_version": sdk["frameworkVersion"],
            "dart_version": sdk["dartSdkVersion"],
            "build_mode": "profile",
            "apk_sha256": digest,
            "commit": args.commit,
            "source_state": args.source_state,
            "package": PROFILE_PACKAGE,
            "network": args.network,
            "task_count": 0,
            "warmups": args.warmups,
            "trials": args.trials,
            "timer": "Android ActivityManager TotalTime",
        }
        result = target.run("install", str(apk), timeout=120).splitlines()
        if result[-1:] != ["Success"]:
            raise ValueError("Could not install the verified benchmark APK.")

    print(f"MAGIC_PERF_ENV {json.dumps(metadata)}", flush=True)
    for trial in range(-args.warmups, args.trials):
        cold = launch(target, "COLD", "-S")
        pid = target.shell("pidof", PROFILE_PACKAGE)
        time.sleep(0.7)
        warm = launch(target, "WARM", "-f", "0x10008000")
        if not pid or target.shell("pidof", PROFILE_PACKAGE) != pid:
            raise ValueError("Process changed during the warm start.")
        if trial >= 0:
            for metric, value in [("android_cold", cold), ("android_warm", warm)]:
                row = {"count": 0, "metric": metric, "values": [value]}
                print(f"MAGIC_PERF {json.dumps(row)}", flush=True)
        time.sleep(0.7)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("serial")
    parser.add_argument("--disposable", action="store_true",
                        help="Confirm this device and its contents are disposable and synthetic")
    parser.add_argument("--apk", type=Path, required=True, help="APK built with --profile --flavor safe")
    parser.add_argument("--aapt", required=True, help="Path to the Android Build Tools aapt executable")
    parser.add_argument("--commit", required=True, help="Git SHA used to build the APK")
    parser.add_argument("--source-state", choices=("checkout", "working-tree"), default="checkout")
    parser.add_argument("--network", choices=("offline", "isolated"), required=True,
                        help="Network condition arranged on the disposable device")
    parser.add_argument("--trials", type=int, default=25)
    parser.add_argument("--warmups", type=int, default=3)
    args = parser.parse_args()
    try:
        run(args)
    except (ValueError, BadZipFile) as error:
        parser.exit(1, f"{error}\n")
    except (OSError, subprocess.SubprocessError, KeyError):
        parser.exit(1, "Could not complete Android benchmark preflight or launch. "
                       "Check the SDK, APK, and selected disposable device.\n")


if __name__ == "__main__":
    main()
