"""Time the fixed Qwen rewrite fixture on Android or Windows."""

import argparse
import json
from pathlib import Path
import re
import subprocess
import time


def emit(metric, microseconds):
    print("MAGIC_PERF", json.dumps({"count": 0, "metric": metric,
                                   "values": [microseconds]}), flush=True)


def check_rewrite(output):
    payload = re.search(r'\{\s*"rewrite"', output)
    if payload:
        value, _ = json.JSONDecoder().raw_decode(output, payload.start())
        rewrite = value["rewrite"]
        if "$42" in rewrite and "Friday" in rewrite:
            return
    raise ValueError(f"Rewrite did not preserve amount and due date: {output}")


def android(serial, trials):
    directory = "/data/local/tmp/magic_perf"
    shell = ["adb", "-s", serial, "shell"]
    for trial in range(-1, trials):
        for mode in ("init", "generate"):
            files = " rewrite.txt acceptance-rewrite.gbnf" if mode == "generate" else ""
            command = (f"cd {directory} && LD_LIBRARY_PATH={directory} "
                       f"./magic_perf_model {mode} magic-perf-qwen.gguf{files}")
            result = subprocess.check_output(shell + [command], text=True, timeout=120)
            if mode == "generate":
                check_rewrite(result)
            if trial >= 0:
                print(result.strip(), flush=True)


def windows(executable, model, trials):
    fixture = Path(__file__).resolve().parent
    command = [executable, "-m", model, "-f", str(fixture / "model_prompt.txt"),
               "--grammar-file", str(fixture / "model_rewrite.gbnf"),
               "-c", "3072", "-b", "256", "-ub", "256", "-t", "4", "-tb", "4",
               "-ngl", "0", "--temp", "0", "--repeat-penalty", "1", "-n", "768",
               "--no-warmup", "--no-conversation", "--no-display-prompt", "--simple-io",
               "--log-prefix", "--log-timestamps"]
    for trial in range(-1, trials):
        start = time.perf_counter_ns()
        result = subprocess.run(command, capture_output=True, encoding="utf-8",
                                errors="replace", timeout=90)
        wall_us = (time.perf_counter_ns() - start) // 1_000
        if result.returncode:
            raise RuntimeError(result.stderr)
        check_rewrite(result.stdout)
        ready = re.search(r"(?m)^(\d+)\.(\d+)\.(\d+)\.(\d+) I main: llama threadpool init", result.stderr)
        if ready is None:
            raise RuntimeError("The runtime did not report its context-ready timestamp.")
        minutes, seconds, ms, us = map(int, ready.groups())
        if trial >= 0:
            emit("windows_cli_context_ready", (60 * minutes + seconds) * 1_000_000 + ms * 1_000 + us)
            emit("windows_cli_generate_wall", wall_us)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--trials", type=int, default=8)
    targets = parser.add_subparsers(dest="target", required=True)
    android_args = targets.add_parser("android")
    android_args.add_argument("serial")
    windows_args = targets.add_parser("windows")
    windows_args.add_argument("executable")
    windows_args.add_argument("model")
    args = parser.parse_args()
    if args.target == "android":
        android(args.serial, args.trials)
    else:
        windows(args.executable, args.model, args.trials)
