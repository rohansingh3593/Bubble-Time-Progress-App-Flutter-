"""Choose expensive checks from the tested merge tree, or run all on demand."""

import json
import os
import subprocess
from pathlib import Path


def scope(event_name, event, release_requested, *, qualification=False):
    full = (qualification or event_name in {"schedule", "workflow_dispatch", "merge_group"}
            or event_name == "push" and event.get("ref") in {"refs/heads/develop", "refs/heads/main"})
    first_push = False
    paths = ()
    base = None
    if event_name == "pull_request":
        base = event["pull_request"]["base"]["sha"]
    elif event_name == "push":
        base = event["before"]
        if base == "0" * 40:
            first_push = True
            base = None
    if base and not full:
        changes = subprocess.check_output(["git", "diff", "--name-only", "-z", "--no-renames",
                                           base, "HEAD", "--"], text=True)
        paths = tuple(changes.split("\0"))

    def changed(*prefixes):
        return any(path.startswith(prefixes) for path in paths)

    def pull_request_changed(*prefixes):
        return event_name == "pull_request" and changed(*prefixes)

    common = (".github/", "tool/ci/", "pubspec.")
    journey_tests = ("test/journey_persistence_test.dart", "test/support/journey_persistence_scenario.dart")
    return {
        "android": full or pull_request_changed(*common, *journey_tests, "lib/", "integration_test/", "android/", "native/",
                                                "assets/", "tool/prepare_voice_model.py"),
        "desktop_web": full or pull_request_changed(*common, *journey_tests, "lib/", "windows/", "web/", "assets/",
                                                    "tool/performance/", "test/hive_migration_backup_browser_test.dart",
                                                    "integration_test/journey_persistence_test.dart"),
        "native": full or pull_request_changed(*common, "native/", "windows/", "lib/services/magic_",
                                               "integration_test/magic_todo_native_test.dart"),
        "microphone": full or pull_request_changed("tool/ci/android_acceptance.sh", "integration_test/voice_assistant/",
                                                   "lib/services/offline_voice_service.dart"),
        "performance": full or first_push or changed(*common, "tool/performance/", "lib/", "backend/",
                                                     "native/", "android/", "windows/", "web/", "assets/",
                                                     "integration_test/", "tool/prepare_voice_model.py"),
        "release": event_name == "workflow_dispatch" and release_requested.lower() == "true",
    }


if __name__ == "__main__":
    event_name = os.environ["GITHUB_EVENT_NAME"]
    event = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text(encoding="utf-8"))
    jobs = scope(event_name, event, os.environ.get("RELEASE_PREFLIGHT", ""),
                 qualification=os.environ.get("QUALIFICATION") == "true")
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        for name, enabled in jobs.items():
            print(f"{name}={str(enabled).lower()}", file=output)
