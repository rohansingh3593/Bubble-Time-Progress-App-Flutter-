"""Choose expensive checks from the tested merge tree, or run all on demand."""

import json
import os
import subprocess
from pathlib import Path


def scope(event_name, event, release_requested):
    full = event_name in {"schedule", "workflow_dispatch", "merge_group"}
    paths = ()
    if event_name == "pull_request":
        base = event["pull_request"]["base"]["sha"]
        changes = subprocess.check_output(["git", "diff", "--name-only", "-z", "--no-renames",
                                           base, "HEAD", "--"], text=True)
        paths = tuple(changes.split("\0"))

    def changed(*prefixes):
        return any(path.startswith(prefixes) for path in paths)

    common = (".github/", "tool/ci/", "pubspec.")
    return {
        "android": full or changed(*common, "lib/", "integration_test/", "android/", "native/",
                                   "assets/", "tool/prepare_voice_model.py"),
        "desktop_web": full or changed(*common, "lib/", "windows/", "web/", "assets/"),
        "native": full or changed(*common, "native/", "windows/", "lib/services/magic_",
                                  "integration_test/magic_todo_native_test.dart"),
        "microphone": full or changed("tool/ci/android_acceptance.sh", "integration_test/voice_assistant/",
                                      "lib/services/offline_voice_service.dart"),
        "performance": full or changed(".github/workflows/checks.yml", "tool/performance/",
                                       "tool/ci/report_performance.py"),
        "release": event_name == "workflow_dispatch" and release_requested.lower() == "true",
    }


if __name__ == "__main__":
    event_name = os.environ["GITHUB_EVENT_NAME"]
    event = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text(encoding="utf-8"))
    jobs = scope(event_name, event, os.environ.get("RELEASE_PREFLIGHT", ""))
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        for name, enabled in jobs.items():
            print(f"{name}={str(enabled).lower()}", file=output)
