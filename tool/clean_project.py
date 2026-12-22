"""Plan and clean ignored files inside the current Momentum checkout."""

import argparse
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import stat
import subprocess
import sys


HALF_BUILD_ROOTS = (
    "build", "coverage", ".dart_tool/flutter_build", ".dart_tool/hooks_runner",
    "android/.gradle", "android/.kotlin", "android/build", "android/app/build",
    "android/app/.cxx", "backend/__pycache__", "tool/__pycache__",
    "tools/data_recovery/__pycache__",
)
HALF_KEEP_ROOTS = (
    "build/reports", "build/test-runs", "build/test-dependencies", "FreshRuns", "graphify-out", "screenshots",
    "examine/voice_assistant", "assets/offline_voice", "test1",
)
LOCAL_DIRECTORY = re.compile(r"(?:\.venv.*|venv|\.android|\.idea|\.vscode|\.codex|\.claude|\.copilot|\.cursor)$", re.I)
LOCAL_FILE = re.compile(
    r"^(?:\.env(?:\..*)?|\.envrc|local\.properties|key\.properties|"
    r"signing\.properties|keystore\.base64)$|\.(?:keystore|jks|p12|pfx|"
    r"hive|db|sqlite3?|isar)(?:$|\.)", re.I,
)


def git(root, *args):
    return subprocess.run(
        ["git", "-c", "core.longpaths=true", *args],
        cwd=root, check=True, stdout=subprocess.PIPE,
    ).stdout


def git_paths(root, *args):
    output = git(root, "ls-files", "-z", *args)
    return [os.fsdecode(path).rstrip("/") for path in output.split(b"\0") if path]


def inside(path, directory):
    return path == directory or path.startswith(directory + "/")


def relative_path(name):
    path = PurePosixPath(name)
    if (not path.parts or path.is_absolute() or "\\" in name or ":" in name
            or any(part == ".." or part.casefold() == ".git" for part in path.parts)):
        raise ValueError(f"Unsafe repository path: {name!r}")
    return path


def native_root(root):
    if os.name != "nt":
        return root
    name = str(root)
    if name.startswith("\\\\"):
        return Path("\\\\?\\UNC\\" + name[2:])
    return Path("\\\\?\\" + name)


def is_link(info):
    return stat.S_ISLNK(info.st_mode) or bool(
        getattr(info, "st_file_attributes", 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT
    )


def half_keeps(name):
    path = PurePosixPath(name)
    return (
        any(inside(name, root) for root in HALF_KEEP_ROOTS)
        or any(LOCAL_DIRECTORY.fullmatch(part) for part in path.parts)
        or bool(LOCAL_FILE.search(path.name))
    )


def checked_target(root, name):
    target = root.joinpath(*relative_path(name).parts)
    for parent in target.parents:
        if parent == root:
            return target
        info = parent.lstat()
        if is_link(info) or os.path.lexists(parent / ".git"):
            raise ValueError(f"Path crosses a link or nested Git checkout: {name!r}")
    raise ValueError(f"Path is outside the checkout: {name!r}")


def pick_roots(candidates):
    roots = set()
    for candidate in sorted(set(candidates), key=lambda name: (name.count("/"), name)):
        if not any(parent.as_posix() in roots for parent in PurePosixPath(candidate).parents):
            roots.add(candidate)
    return sorted(roots)


def half_candidates(root, ignored):
    candidates = []
    for build_root in HALF_BUILD_ROOTS:
        for name in ignored:
            if inside(build_root, name):
                candidates.append(build_root)
                break
            if inside(name, build_root):
                candidates.append(name)
    logs = git_paths(root, "--others", "--ignored", "--exclude-standard", "--", "*.log", "*.log.*")
    candidates.extend(name for name in logs if not inside(name, ".dart_tool") and not half_keeps(name))
    return candidates


def plan_tree(path, name, tracked, preserve_local, removals, preserved):
    if os.path.normcase(name) in tracked or (preserve_local and half_keeps(name)):
        preserved.append(name)
        return False
    try:
        info = path.lstat()
    except FileNotFoundError:
        return True
    if is_link(info):
        if preserve_local:
            preserved.append(name)
            return False
    elif stat.S_ISDIR(info.st_mode):
        if os.path.lexists(path / ".git"):
            preserved.append(name)
            return False
        start = len(removals)
        removable = True
        with os.scandir(path) as children:
            for child in children:
                if not plan_tree(Path(child.path), f"{name}/{child.name}", tracked,
                                 preserve_local, removals, preserved):
                    removable = False
        if not removable:
            return False
        del removals[start:]
    removals.append(name)
    return True


def remove_target(root, name):
    target = checked_target(root, name)
    info = target.lstat()
    if is_link(info):
        if stat.S_ISDIR(info.st_mode):
            target.rmdir()
        else:
            target.unlink()
    elif stat.S_ISDIR(info.st_mode):
        shutil.rmtree(target)
    else:
        target.unlink()


def main():
    if sys.version_info < (3, 8):
        raise ValueError("Python 3.8 or newer is required to clean Windows junctions safely.")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--mode", choices=("half", "full"), default="half")
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--extra", action="append", default=[])
    args = parser.parse_args()

    root = Path(__file__).resolve().parents[1]
    git_root = Path(os.fsdecode(git(root, "rev-parse", "--show-toplevel").strip())).resolve()
    if root != git_root or not (root / "pubspec.yaml").is_file():
        raise ValueError("Cleanup must run inside the Momentum Git checkout.")
    ignored = git_paths(root, "--others", "--ignored", "--exclude-standard", "--directory")
    visible = set(git_paths(root, "--others", "--exclude-standard"))
    tracked = {os.path.normcase(name) for name in git_paths(root)}
    explicit = set()
    for raw in args.extra:
        name = relative_path(raw.replace("\\", "/")).as_posix()
        if name not in visible or not (root / name).is_file():
            raise ValueError(f"AdditionalPath must name a Git-visible untracked file: {raw!r}")
        explicit.add(name)

    safe_root = native_root(root)
    half = args.mode == "half"
    candidates = half_candidates(root, ignored) if half else ignored
    removals, preserved = [], []
    for name in pick_roots(candidates):
        target = checked_target(safe_root, name)
        plan_tree(target, name, tracked, half, removals, preserved)
    for name in explicit:
        checked_target(safe_root, name)
    removals = sorted(set(removals) | explicit)

    print(f"{args.mode.title()} cleanup {'preview' if args.dry_run else 'plan'}")
    for name in removals:
        print(f"  Remove {name}")
    for name in sorted(set(preserved)):
        print(f"  Keep   {name}")
    for name in sorted(visible - explicit):
        print(f"  Keep   {name} (Git-visible untracked)")
    if half:
        print("Half keeps local environment, virtual environments, signing files, databases, "
              "test reports and dependencies, voice assets, screenshots, and editor settings.")
    print(f"{len(removals)} files or directories selected.")
    if not args.dry_run:
        failures = 0
        for name in removals:
            try:
                remove_target(safe_root, name)
            except FileNotFoundError:
                continue
            except (OSError, ValueError) as error:
                print(f"Could not remove {name!r}: {error}", file=sys.stderr)
                failures += 1
        if failures:
            sys.exit(f"Cleanup left {failures} selected files or directories in place.")
        print("Cleanup complete.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, subprocess.CalledProcessError, ValueError) as error:
        sys.exit(str(error))
