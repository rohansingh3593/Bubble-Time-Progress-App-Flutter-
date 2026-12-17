"""Fail if the Dart formatter finds an unformatted file outside the baseline."""

import re
import subprocess
from pathlib import Path


files = subprocess.check_output(["git", "ls-files", "-z", "--", "*.dart"], text=True)
result = subprocess.check_output(
    ["dart", "format", "--output=none", *files.rstrip("\0").split("\0")], text=True,
)
changed = {path.replace("\\", "/") for path in re.findall(r"^Changed (.+)$", result, re.M)}
baseline = Path("tool/ci/dart-format-baseline.txt").read_text(encoding="utf-8").splitlines()
unexpected = changed.difference(baseline)
print(result, end="")
if unexpected:
    print("Format required for: " + ", ".join(sorted(unexpected)))
raise SystemExit(bool(unexpected))
