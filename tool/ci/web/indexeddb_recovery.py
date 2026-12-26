"""Compile and run the IndexedDB recovery fixture in disposable Chrome."""

import argparse
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
import time


ROOT = Path(__file__).resolve().parents[3]
CHECKS = [
    "verified_snapshot_reused",
    "complete_restore_reopened",
    "corrupt_snapshot_rejected_source_preserved",
    "missing_active_database_not_recreated",
]


class FixtureHandler(SimpleHTTPRequestHandler):
    def __init__(self, *args, directory, finished, results, **kwargs):
        self.finished = finished
        self.results = results
        super().__init__(*args, directory=directory, **kwargs)

    def log_message(self, *args):
        pass

    def do_POST(self):
        if self.path != "/result":
            self.send_error(404)
            return
        try:
            size = int(self.headers.get("Content-Length", "0"))
            if not 0 < size <= 64 * 1024:
                raise ValueError("Invalid result body length")
            self.connection.settimeout(5)
            self.results.append(json.loads(self.rfile.read(size)))
        except (ValueError, OSError):
            self.send_error(400)
            return
        self.send_response(204)
        self.end_headers()
        self.finished.set()


def chrome_path():
    chrome = shutil.which("google-chrome") or shutil.which("chromium")
    if chrome:
        return chrome
    if sys.platform == "win32":
        return Path(os.environ.get("ProgramFiles", r"C:\Program Files")) / (
            "Google/Chrome/Application/chrome.exe"
        )
    if sys.platform == "darwin":
        return Path("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
    return "google-chrome"


def dart_path(configured):
    dart = configured or "dart"
    if sys.platform != "win32":
        return dart
    discovery = Path(shutil.which(dart) or dart)
    if discovery.suffix.lower() == ".exe":
        return discovery
    flutter_dart = discovery.parent / "cache/dart-sdk/bin/dart.exe"
    if flutter_dart.is_file():
        return flutter_dart
    native_dart = shutil.which("dart.exe")
    if native_dart:
        return native_dart
    raise RuntimeError("Use --dart to point to the installed dart.exe.")


def run_browser(chrome, directory):
    finished = threading.Event()
    results = []
    handler = partial(
        FixtureHandler, directory=directory, finished=finished, results=results
    )
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        origin = f"http://127.0.0.1:{server.server_port}"
        try:
            with subprocess.Popen(
                [
                    chrome,
                    "--headless",
                    "--disable-gpu",
                    "--disable-background-networking",
                    "--disable-component-update",
                    "--no-first-run",
                    "--no-default-browser-check",
                    f"--user-data-dir={directory.parent / 'chrome-profile'}",
                    f"{origin}/index.html",
                ],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            ) as browser:
                try:
                    if not finished.wait(60):
                        raise RuntimeError(
                            "Chrome did not report IndexedDB results within 60 seconds."
                        )
                finally:
                    if browser.poll() is None:
                        browser.terminate()
                        try:
                            browser.wait(timeout=10)
                        except subprocess.TimeoutExpired:
                            browser.kill()
        finally:
            server.shutdown()
    return results[0]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dart", default=os.environ.get("DART_EXECUTABLE"))
    parser.add_argument(
        "--chrome", default=os.environ.get("CHROME_EXECUTABLE") or chrome_path()
    )
    options = parser.parse_args()

    started = time.monotonic()
    with tempfile.TemporaryDirectory(
        prefix="momentum-indexeddb-", ignore_cleanup_errors=True
    ) as temporary:
        directory = Path(temporary) / "site"
        directory.mkdir()
        fixture = Path(__file__).with_suffix(".dart")
        subprocess.run(
            [
                dart_path(options.dart),
                "compile",
                "js",
                "-O2",
                str(fixture),
                "-o",
                str(directory / "check.js"),
            ],
            cwd=ROOT,
            check=True,
            timeout=120,
            stdout=sys.stderr,
        )
        (directory / "index.html").write_text(
            '<!doctype html><title>IndexedDB recovery</title><script defer src="check.js"></script>',
            encoding="utf-8",
        )
        result = run_browser(options.chrome, directory)

    if not isinstance(result, dict):
        raise RuntimeError("Invalid IndexedDB result.")
    result["duration_seconds"] = round(time.monotonic() - started, 3)
    print(json.dumps(result, indent=2))
    return int("error" in result or result.get("checks") != CHECKS)


if __name__ == "__main__":
    sys.exit(main())
