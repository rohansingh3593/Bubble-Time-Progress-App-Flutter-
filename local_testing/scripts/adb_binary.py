import argparse
import subprocess
import uuid
from pathlib import Path


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("adb")
    parser.add_argument("serial")
    parser.add_argument("operation", choices=["read", "write", "screenshot"])
    parser.add_argument("package", choices=["com.example.momentum.dev"])
    parser.add_argument("path", type=Path)
    args = parser.parse_args()
    if not args.serial.startswith("emulator-") or not args.serial[9:].isdigit():
        parser.error("An emulator serial is required")
    adb = [args.adb, "-s", args.serial]
    root = Path(__file__).resolve().parents[1]
    artifacts = root.parent / "artifacts"
    artifact_paths = {
        "read": (artifacts / "storage" / "android",),
        "write": (artifacts / "baseline", artifacts / "backups"),
        "screenshot": (artifacts / "screenshots",),
    }
    path = args.path.resolve()
    allowed_paths = (root, *artifact_paths[args.operation])
    if args.path.is_symlink() or not any(path.is_relative_to(folder) for folder in allowed_paths):
        parser.error("Binary transfer path must be inside the QA workspace or its data folders")
    if args.operation == "write":
        remote = f"/data/local/tmp/momentum-qa-{uuid.uuid4().hex}.hive"
        try:
            subprocess.run(adb + ["push", str(args.path), remote], check=True)
            subprocess.run(adb + ["shell", "chmod", "644", remote], check=True)
            subprocess.run(adb + ["shell", "run-as", args.package, "cp", remote,
                                  "app_flutter/tasksbox.qa-pending"], check=True)
        finally:
            subprocess.run(adb + ["shell", "rm", "-f", remote], check=True)
        return
    command = (["exec-out", "run-as", args.package, "cat", "app_flutter/tasksbox.hive"]
               if args.operation == "read" else ["exec-out", "screencap", "-p"])
    with args.path.open("xb") as destination:
        subprocess.run(adb + command, stdout=destination, check=True)
    with args.path.open("rb") as saved:
        header = saved.read(8)
    if (args.operation == "screenshot" and header != b"\x89PNG\r\n\x1a\n") or not header:
        raise SystemExit(f"Invalid data saved to {args.path}")


if __name__ == "__main__":
    main()
