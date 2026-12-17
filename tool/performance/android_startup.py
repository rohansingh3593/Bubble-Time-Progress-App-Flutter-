"""Collect process-cold and activity-warm launches with adb on a test device."""

import argparse
import json
import re
import subprocess
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("serial")
    parser.add_argument("--trials", type=int, default=25)
    args = parser.parse_args()
    package = "com.example.momentum"
    component = f"{package}/com.example.momentum.MainActivity"

    def shell(*command):
        return subprocess.check_output(
            ["adb", "-s", args.serial, "shell", *command],
            text=True,
            timeout=25,
        )

    def launch(expected, *flags):
        output = shell("am", "start", "-W", *flags, "-n", component)
        state = re.search(r"^LaunchState: (.+)$", output, re.M)
        duration = re.search(r"^TotalTime: (\d+)$", output, re.M)
        if state is None or duration is None or state[1] != expected:
            raise RuntimeError(f"Expected {expected} launch. adb returned {output}")
        return int(duration[1]) * 1000

    for trial in range(-3, args.trials):
        cold = launch("COLD", "-S")
        pid = shell("pidof", package).strip()
        time.sleep(0.7)
        warm = launch("WARM", "-f", "0x10008000")
        if not pid or shell("pidof", package).strip() != pid:
            raise RuntimeError("Process changed during the warm start.")
        if trial >= 0:
            for metric, value in [("android_cold", cold), ("android_warm", warm)]:
                row = {"count": 0, "metric": metric, "values": [value]}
                print(f"MAGIC_PERF {json.dumps(row)}", flush=True)
        time.sleep(0.7)


if __name__ == "__main__":
    main()
