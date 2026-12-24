#requires -Version 5.1
<#
.SYNOPSIS
    Test Momentum's 35 PowerShell scripts one at a time in fresh working copies.
.EXAMPLE
    .\check_script.ps1                  # list the plan only
    .\check_script.ps1 -Run -Quick      # small host checks
    .\check_script.ps1 -Run -All        # includes AVD, LAN and Windows Sandbox
    .\check_script.ps1 -Run -Only 'local_testing/scripts/restore_test_data.ps1'
    .\check_script.ps1 -Run -Android -Only 'script/android_activate.ps1'
    .\check_script.ps1 -Run -Android -Only 'local_testing/scripts/run_android*.ps1'
.NOTES
    Run from the repository root. Requires Windows, Git and Python 3.12+ on PATH.
    -All enables the three optional groups. -Run (alias -Apply) starts execution.
    -Only matches a path or filename. Both run_all_tests.ps1 files are separate.
    Each case gets a snapshot of your local files in its own temporary Git repo.
    Ignored files, signing data, old QA state and local .env files are excluded.
    Local testing APKs produced by activate and android_activate are saved under artifacts/apk.
    Local changes are included. Only run scripts you trust. A temp copy is not a VM.
    The host SDKs and their caches are shared. Build scripts may download dependencies.
    The Android activation script can change Flutter's configured JDK.
    The LAN test uses a temporary health-only HTTP listener. It serves no files.
    Close Momentum inside Windows Sandbox for each of the two Windows cases.
    The production workflow is always mocked. There is no live release mode.
    Results are in FreshRuns next to this script. Exit 0 = completed selected
    checks, 1 = failure/missing/timeout, 2 = blocked prerequisites. SKIP = opt-in off.
    Script output appears live and is saved in the per-script log.
    The console and summary.csv show the failed script, phase, reason and log.
#>
[CmdletBinding()]
param(
    [Alias('Apply')][switch]$Run,
    [switch]$All,
    [switch]$Quick,
    [switch]$Android,
    [switch]$Sandbox,
    [switch]$Lan,
    [string[]]$Only = @(),
    [ValidateRange(1, 1440)][int]$TimeoutMinutes = 60,
    [switch]$KeepFailed
)
$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT') { throw 'Use Windows PowerShell 5.1 or PowerShell 7 on Windows.' }
if ($Quick -and ($All -or $Only.Count)) { throw 'Use -Quick by itself or with -Run.' }
$pythonExe = (Get-Command python -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
$shellName = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh.exe' } else { 'powershell.exe' }
$windowsLocalAppData = [Environment]::GetFolderPath('LocalApplicationData')
$options = @((Join-Path $PSHOME $shellName), $PSCommandPath, "$TimeoutMinutes",
    "--windows-local-app-data=$windowsLocalAppData")
if ($Run)              { $options += '--run' }
if ($Quick)            { $options += '--quick' }
if ($All -or $Android) { $options += '--android' }
if ($All -or $Sandbox) { $options += '--sandbox' }
if ($All -or $Lan)     { $options += '--lan' }
if ($KeepFailed)       { $options += '--keep-failed' }
foreach ($pattern in $Only) { $options += "--only=$pattern" }

# The repo already uses Python. Its standard library handles literal paths, timeouts,
# separate processes and CSV output without installing a module into your project.
$runner = @'
import argparse, codecs, csv, ctypes, datetime, fnmatch, hashlib, http.client, http.server
import json, os, re, shutil, socket, stat, subprocess as sp, sys, tempfile, threading, time
from pathlib import Path

if sys.version_info < (3, 12):
    sys.exit("Python 3.12+ is required. Check python --version.")
parser = argparse.ArgumentParser()
parser.add_argument("shell")
parser.add_argument("runner")
parser.add_argument("minutes", type=int)
parser.add_argument("--windows-local-app-data", default="")
for flag in ("run", "quick", "android", "sandbox", "lan", "keep-failed"):
    parser.add_argument("--" + flag, action="store_true")
parser.add_argument("--only", action="append", default=[])
opt = parser.parse_args()
root = Path.cwd().resolve()
report_root = root/"FreshRuns"
qa = "local_testing/scripts/"
dev = "script/"
check = "test/"
ci = "tool/ci/"
plan = {}
def group(prefix, names, gate=""):
    for name in names.split():
        plan[prefix + name + ".ps1"] = gate

group(qa, "common verify_isolation")
group(check, "android_qa_guard_test launch_reliability_test script_cleanup_test")
group(ci, "test_powershell")
group(dev, "clean_up pro")
quick = set(plan)
group(qa, "setup seed_test_data backup_test_data reset_test_data restore_test_data")
group(qa, "run_all_tests run_native_voice_test run_chrome")
group(dev, "run api_test server_run web_run mobile_api_run")
group(dev, "mobile_lan_check", "lan")
group(dev, "capture_screenshots activate run_voice_assistant_tests run_all_tests")
group(check, "run_phase3_regressions")
group(ci, "release_preflight")
group(qa, "android_common run_android run_android_functional stop_android", "android")
group(dev, "android_activate", "android")
group(qa, "run_windows windows_guest", "sandbox")
notes = {
    qa+"common.ps1": "Load functions and validate the checkout",
    qa+"verify_isolation.ps1": "Capture and compare Git state",
    qa+"restore_test_data.ps1": "Seed, back up, change QA copy, restore and compare bytes",
    qa+"reset_test_data.ps1": "Seed, change QA copy, reset and compare bytes",
    qa+"run_chrome.ps1": "Chrome -Check",
    qa+"windows_guest.ps1": "Only through run_windows.ps1 inside Sandbox",
    dev+"mobile_lan_check.ps1": "Local health fixture on a LAN address",
    dev+"mobile_api_run.ps1": "Flutter web-server with an isolated local API",
    dev+"pro.ps1": "MOCK only - no GitHub workflow",
    dev+"activate.ps1": "Safe debug/profile APK builds",
    dev+"android_activate.ps1": "New disposable AVD, may set Flutter JDK",
    dev+"clean_up.ps1": "Half cleanup on disposable test files",
    dev+"server_run.ps1": "Loopback health check, then stop",
    dev+"web_run.ps1": "Static web build and HTTP check, then stop",
    dev+"run_all_tests.ps1": "Noninteractive, no device installation approval",
    dev+"run_voice_assistant_tests.ps1": "Noninteractive, no device installation approval",
    ci+"release_preflight.ps1": "Temporary QA signing only",
}
def matches(path, pattern):
    pattern = pattern.lower().replace("\\", "/").removeprefix("./")
    return fnmatch.fnmatchcase(path, pattern) or fnmatch.fnmatchcase(Path(path).name, pattern)

for pattern in opt.only:
    if not any(matches(p, pattern) for p in plan):
        sys.exit("No script matches " + repr(pattern))
selected = [p for p in plan if (not opt.quick or p in quick)
            and (not opt.only or any(matches(p, pat) for pat in opt.only))]
if not (root/"pubspec.yaml").is_file() or not (root/"local_testing/scripts").is_dir():
    sys.exit("Run this file from the Momentum repository root.")
git_exe = shutil.which("git")
if not git_exe:
    sys.exit("Git was not found on PATH.")
base = {k: v for k,v in os.environ.items() if not k.upper().startswith(
    ("GIT_", "GH_", "GITHUB_", "MOMENTUM_", "MONGO_", "ANDROID_KEY", "ANDROID_SIGNING",
     "ORG_GRADLE_PROJECT_", "PYTHONPATH", "PYTHONHOME", "VIRTUAL_ENV", "FLUTTER_ENTRYPOINT"))}
# Do not inherit an active project venv merely through PATH.
if os.environ.get("VIRTUAL_ENV"):
    old_scripts = (Path(os.environ["VIRTUAL_ENV"])/"Scripts").resolve()
    paths = [v for v in base["PATH"].split(os.pathsep)
             if v and Path(v.strip('"')).resolve() != old_scripts]
    base["PATH"] = os.pathsep.join([str(Path(sys._base_executable).parent)] + paths)
base.update(GIT_TERMINAL_PROMPT="0", GIT_OPTIONAL_LOCKS="0",
            PIP_NO_INPUT="1", FLUTTER_SUPPRESS_ANALYTICS="true", DART_SUPPRESS_ANALYTICS="true")
def git(where, *args):
    cmd = [git_exe, "-c", "core.longpaths=true", "-c", "core.fsmonitor=false", *args]
    return sp.check_output(cmd, cwd=where, env=base, stdin=sp.DEVNULL).decode("utf-8").rstrip("\r\n")
if Path(git(root, "rev-parse", "--show-toplevel")).resolve() != root:
    sys.exit("Change to the repository root before running.")
source_head = git(root, "rev-parse", "HEAD")
print("Source:", root, "|", git(root, "branch", "--show-current") or "detached", source_head[:12])
def gate_for(path):
    gate = plan[path]
    return "-" + gate.capitalize() if gate and not getattr(opt, gate) else ""
if not opt.run:
    for path in selected:
        mode = "MISSING" if not (root/path).is_file() else gate_for(path) or "READY"
        print(f"{mode:9} {path:52} {notes.get(path,'')}")
    print(f"\nPreview of {len(selected)} scripts. Use -Run to execute. -All enables optional groups.")
    sys.exit(0)

# Freeze local edits once. The original repository never receives git clean, reset or stash.
# Use a private baseline so children cannot follow an origin remote to the working repo.
def snapshot(seed):
    seed.mkdir()
    listed = git(root, "ls-files", "-z", "--cached", "--others", "--exclude-standard")
    excluded = {".git", ".venv", ".venv_backend", "signing", ".android", ".dart_tool", "test1",
                ".archify", ".claude", ".codex", ".copilot", ".cursor", "graphify-out", "__pycache__"}
    discard = ("artifacts/backups/", "artifacts/storage/", "artifacts/baseline/", "artifacts/workspace/",
               "artifacts/reports/", "artifacts/logs/", "artifacts/screenshots/", "artifacts/apk/", "local_testing/workspace/",
               "local_testing/reports/", "local_testing/logs/", "local_testing/storage/", "build/", "ci-results/",
               report_root.name.lower() + "/")
    private = re.compile(r"^\.env(?:\.|$)|^(?:key|local|signing)\.properties$|^keystore\.base64$|"
                         r"\.(?:keystore|jks|p12|pfx|hive|sqlite3?|db)(?:\.|$)", re.I)
    runner = Path(opt.runner).resolve()
    for name in sorted(set(listed.split("\0")) - {""}):
        rel = Path(name)
        if rel.anchor or ".." in rel.parts or ":" in name or "\\" in name:
            raise ValueError("Unsafe repository path: " + name)
        if any(v.lower() in excluded for v in rel.parts) or name.lower().startswith(discard):
            continue
        if private.search(rel.name) and not rel.name.endswith((".example", ".sample", ".template")):
            continue
        src = root/rel
        if src == runner or not src.exists():
            continue
        if not src.is_file() or src.resolve() != src or src.is_symlink():
            raise ValueError("Linked file or submodule needs manual review: " + name)
        dest = seed/rel
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(src, dest)
    git(seed, "init", "-q", "--template=")
    git(seed, "config", "core.autocrlf", "false")
    git(seed, "config", "core.hooksPath", ".git/no-hooks")
    git(seed, "add", "-f", "-A")
    git(seed, "-c", "user.name=Local QA", "-c", "user.email=qa@example.invalid",
        "commit", "--no-gpg-sign", "-qm", "Temporary QA baseline for " + source_head)

class Blocked(Exception): pass
class Failed(Exception): pass

def need(value, message):
    if not value:
        raise Blocked(message)
    return value

def verify(value, message):
    if not value:
        raise Failed(message)

def port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]

def request(number):
    conn = http.client.HTTPConnection("127.0.0.1", number, timeout=2)
    try:
        conn.request("GET", "/")
        response = conn.getresponse()
        return response.read(131072) if response.status == 200 else b""
    except (OSError, http.client.HTTPException):
        return b""
    finally:
        conn.close()

def failure_diagnostic(path, start, *, blocked=False):
    try:
        with open(path, "rb") as stream:
            end = stream.seek(0, os.SEEK_END)
            stream.seek(max(start, end - 65536))
            text = stream.read().decode("utf-8", errors="replace").replace("\x00", "")
    except OSError:
        return ""
    text = re.sub(r"\x1b\[[0-?]*[ -/]*[@-~]", "", text)
    gradle = re.findall(r"(?m)^\* What went wrong:[ \t]*\r?\n([\s\S]*?)(?=^\* |\Z)", text)
    snapshots = re.findall(r"(?im)^[ \t]*(Unable to find snapshot:[ \t]*\S[^\r\n]*)", text)
    if gradle:
        lines = [line.strip() for line in gradle[-1].splitlines() if line.strip()]
        reason = " ".join(lines[:3])
    elif snapshots:
        reason = snapshots[-1]
    else:
        error = re.compile(
            r"^(?:(?P<blocked>\[blocked\])|\[(?:error|fail(?:ed)?)\]|"
            r"(?:fatal|critical failure|error|[\w.]*(?:Error|Exception))\s*:|.+\.ps(?:1|m1)\s+:)"
            r"\s*(?P<reason>\S.*)$",
            re.I,
        )
        reason = ""
        blocked_reason = ""
        lines = text.splitlines()
        for index in range(len(lines) - 1, -1, -1):
            line = lines[index].strip()
            powershell_context = index and re.fullmatch(r"At .+:\d+ char:\d+", line)
            if powershell_context:
                line = lines[index - 1].strip()
            match = error.match(line)
            if match and match["blocked"] and not blocked:
                blocked_reason = blocked_reason or match["reason"]
            elif match or (powershell_context and line):
                reason = match["reason"] if match else line
                break
        reason = reason or blocked_reason
    reason = re.sub(r"(?i)(\b[\w-]*(?:password|secret|token|api[_-]?key|authorization)\s*[:=]\s*)"
                    r"(?:bearer\s+)?\S+", r"\1[redacted]", reason)
    reason = re.sub(r"(?<=://)[^/\s@]+@", "[redacted]@", reason)
    return reason[:400]

# Group only the test's own child processes so an interrupted server or emulator
# cannot keep running into the next case. Never kill by executable name or port.
class Children:
    def __init__(self):
        self.items = []
        self.job = None
        if os.name == "nt":
            from ctypes import wintypes as wt
            api = self.api = ctypes.WinDLL("kernel32", use_last_error=True)
            api.CreateJobObjectW.restype = wt.HANDLE
            api.AssignProcessToJobObject.argtypes = [wt.HANDLE, wt.HANDLE]
            api.TerminateJobObject.argtypes = [wt.HANDLE, wt.UINT]
            api.CloseHandle.argtypes = [wt.HANDLE]
            self.job = api.CreateJobObjectW(None, None)
            if not self.job:
                raise ctypes.WinError(ctypes.get_last_error())
    def add(self, proc):
        self.items.append(proc)
        if self.job and not self.api.AssignProcessToJobObject(self.job, int(proc._handle)):
            code = ctypes.get_last_error()
            if proc.poll() is None:
                proc.kill()
                raise ctypes.WinError(code)
        return proc
    def close(self):
        if self.job:
            try:
                if not self.api.TerminateJobObject(self.job, 1):
                    raise ctypes.WinError(ctypes.get_last_error())
            finally:
                self.api.CloseHandle(self.job)
        for proc in self.items:
            if proc.poll() is None:
                if not self.job:
                    proc.kill()
                proc.wait(timeout=15)

class Case:
    def __init__(self, path, folder, log):
        self.path, self.folder, self.log = path, folder, log
        self.work = folder/"src"
        self.limit = time.monotonic() + opt.minutes*60
        self.step = "prepare"
        self.code = None
        self.output_start = 0
        self.env = base.copy()
        temp = folder/"tmp"
        temp.mkdir()
        self.env.update(TEMP=str(temp), TMP=str(temp), TMPDIR=str(temp), RUNNER_TEMP=str(temp))
        sdk = base.get("ANDROID_HOME") or base.get("ANDROID_SDK_ROOT") or str(Path.home()/"AppData/Local/Android/Sdk")
        self.env.update(ANDROID_HOME=sdk, ANDROID_SDK_ROOT=sdk)
        self.db = "momentum_test_" + os.urandom(5).hex()
        self.children = Children()

    def left(self):
        seconds = self.limit - time.monotonic()
        if seconds <= 0:
            raise TimeoutError(self.step)
        return seconds

    def launch(self, cmd, env=None):
        self.left()
        self.log.write(("\n[" + self.step + "] " + sp.list2cmdline([str(x) for x in cmd]) + "\n").encode())
        self.log.flush()
        self.output_start = self.log.tell()
        child = sp.Popen(cmd, cwd=self.work, env=env or self.env, stdin=sp.DEVNULL,
                         stdout=self.log, stderr=sp.STDOUT)
        return self.children.add(child)

    def explain_exit(self, message, *, blocked=False):
        reason = failure_diagnostic(self.log.name, self.output_start, blocked=blocked)
        return f"{message} {reason}" if reason else message

    def ps(self, path, *args, background=False, env=None, command=False):
        target = path == self.path or command or (
            self.path == qa+"windows_guest.ps1" and path == qa+"run_windows.ps1")
        self.step = "test" if target else "setup: " + path
        if path == qa+"verify_isolation.ps1" and "-CaptureBaseline" in args:
            self.step = "setup: Git baseline"
        self.code = None
        self.log.flush()
        if not command:
            need((self.work/path).is_file(), "Required file is missing: " + path)
        cmd = [opt.shell, "-NoLogo", "-NoProfile", "-NonInteractive"]
        cmd += ["-Command", path] if command else ["-File", str(self.work/path), *map(str, args)]
        child = self.launch(cmd, env)
        if background:
            return child
        self.code = child.wait(timeout=self.left())
        if self.code == 2 and path in (dev+"run_all_tests.ps1", dev+"run_voice_assistant_tests.ps1",
                                       dev+"capture_screenshots.ps1"):
            raise Blocked(self.explain_exit("The suite reported blocked checks (exit 2).", blocked=True))
        if self.code:
            error = Failed if self.step == "test" else Blocked
            raise error(self.explain_exit(f"Process exited with code {self.code}."))

    def run_tool(self, *args, label=None):
        self.step = "prepare: " + (label or Path(args[0]).name)
        self.code = self.launch(list(args)).wait(timeout=self.left())
        if self.code:
            raise Blocked(self.explain_exit(f"Process exited with code {self.code}."))

    def wait_ready(self, proc, probe, reason):
        while self.left() > 0:
            if proc.poll() is not None:
                self.code = proc.returncode
                error = Failed if self.step == "test" else Blocked
                raise error(self.explain_exit(f"{reason} stopped before readiness (exit {self.code})."))
            if probe() and proc.poll() is None:
                return
            time.sleep(1)

    def mongo(self):
        # Never reuse a development database, even when a local service is already running.
        candidates = sorted((Path(base.get("PROGRAMFILES", "C:/Program Files"))/
                             "MongoDB/Server").glob("*/bin/mongod.exe"), reverse=True)
        exe = shutil.which("mongod") or next(iter(candidates), None)
        need(exe, "Install MongoDB Server (mongod.exe) to use an isolated test database.")
        number = port()
        data = self.folder/"mongo"
        data.mkdir()
        self.step = "prepare MongoDB"
        child = self.launch([exe, "--dbpath", data, "--bind_ip", "127.0.0.1", "--port", str(number),
                             "--logpath", self.folder/"mongo.log"])
        def up():
            try:
                with socket.create_connection(("127.0.0.1", number), timeout=1):
                    return True
            except OSError:
                return False
        self.wait_ready(child, up, "MongoDB")
        url = "mongodb://127.0.0.1:" + str(number)
        self.env.update(MONGO_URL=url, MONGO_DATABASE=self.db)
        return ["-MongoUrl", url, "-MongoDatabase", self.db]

    def backend(self):
        database = self.mongo()
        number = port()
        proc = self.ps(dev+"server_run.ps1", "-HostAddress", "127.0.0.1", "-Port", number,
                       *database, background=True)
        def healthy():
            try:
                return json.loads(request(number)).get("status") == "Backend running"
            except (ValueError, AttributeError):
                return False
        self.wait_ready(proc, healthy, "FastAPI")
        return number

    def mobile(self):
        api = self.backend()
        start = self.log.tell()
        proc = self.ps(self.path, "-DeviceId", "web-server", "-ApiHost", "127.0.0.1",
                       "-Port", api, background=True)
        def ready():
            with open(self.log.name, "rb") as stream:
                stream.seek(start)
                lines = stream.read().replace(b"\x00", b"")
            for val in re.findall(rb"http://(?:localhost|127\.0\.0\.1):(\d+)", lines):
                if int(val) != api and b"<html" in request(int(val)).lower():
                    return True
            return False
        self.wait_ready(proc, ready, "Flutter web-server")

    def lan(self):
        # Test discovery with a health-only HTTP fixture on this PC. No files or API data.
        class Health(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                if self.client_address[0] != self.server.server_address[0] or self.path != "/":
                    self.send_error(403)
                    return
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(b'{"status":"ok"}')
                self.server.seen = True
            def log_message(self, *unused):
                pass
        ips = [ip for ip in socket.gethostbyname_ex(socket.gethostname())[2]
               if not ip.startswith(("127.", "169.254."))]
        need(ips, "No LAN IPv4 address is available.")
        listener = None
        for ip in ips:
            try:
                listener = http.server.ThreadingHTTPServer((ip, 0), Health)
                break
            except OSError:
                continue
        need(listener, "No usable LAN IPv4 address. Check your network adapter.")
        with listener as server:
            server.seen = False
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                self.ps(self.path, "-Port", server.server_port)
                verify(server.seen, "No request reached the health fixture.")
            finally:
                server.shutdown()
                thread.join(3)

    def production_mock(self):
        # Only the reviewed file may run. Even -StageOnly would dispatch a real workflow.
        src = (self.work/self.path).read_text(encoding="utf-8-sig").strip()
        digest = "f253bbe98f699cfa063c4b073c05963e81569cd564a718c482a526eb8959a158"
        need(hashlib.sha256(src.encode()).hexdigest() == digest,
             "Production launcher changed. Blocked pending review, no workflow requested.")
        mock = self.folder/"fake-gh"
        mock.mkdir()
        record = mock/"calls.txt"
        (mock/"gh.cmd").write_text(
            '@echo off\n>>"%~dp0calls.txt" echo %*\n'
            'if "%~1"=="repo" (echo main& exit /b 0)\n'
            'if "%~1"=="workflow" exit /b 0\nexit /b 1\n', encoding="ascii")
        env = dict(self.env, PATH=str(mock), PATHEXT=".CMD", GH_CONFIG_DIR=str(mock))
        self.log.write(b"MOCK GitHub CLI only. No release will be submitted.\n")
        self.ps(self.path, "-Commit", source_head, "-StageOnly", env=env)
        verify(record.exists(), "Mock CLI was not called.")
        lines = record.read_text().splitlines()
        verify(len(lines) == 2 and lines[0].startswith("repo view ") and
               lines[1].startswith("workflow run production-release.yml ") and
               ("commit=" + source_head) in lines[1] and "stage_only=true" in lines[1]
               and "--ref main" in lines[1] and "bump=patch" in lines[1],
               "Unexpected workflow request in mock CLI.")
        self.log.write(record.read_bytes())

    def data_test(self):
        self.ps(qa+"seed_test_data.ps1")
        folder = self.work/"artifacts"
        db = folder/"storage/windows/tasksbox.hive"
        need(db.is_file(), "Seeding did not create the Windows QA database.")
        expected = db.read_bytes()
        need(expected, "Seeded database was empty.")
        backup = qa+"backup_test_data.ps1"
        reset = self.path == qa+"reset_test_data.ps1"
        if not reset:
            self.ps(backup, "-Platform", "windows")
            copies = list((folder/"backups").glob("windows-*"))
            verify(len(copies) == 1 and (copies[0]/"backup.json").is_file() and
                   (copies[0]/db.name).read_bytes() == expected, "Backup does not match seeded bytes.")
            if self.path == backup:
                return
        # Change only the synthetic, closed database in this disposable copy.
        db.write_bytes(b"fresh-runner-previous-state")
        args = [] if reset else ["-Backup", copies[0].name]
        self.ps(self.path, "-Platform", "windows", *args)
        verify(db.read_bytes() == expected, "Restored bytes differ from the known-good seed.")
        verify(any((p/db.name).read_bytes() == b"fresh-runner-previous-state"
                   for p in (folder/"backups").glob("windows-*") if (p/db.name).is_file()),
               "The prior state was not saved before replacing the database.")

    def android(self):
        if self.path == dev+"android_activate.ps1":
            state = self.folder/"android"
            (state/"avd").mkdir(parents=True)
            self.env.update(ANDROID_USER_HOME=str(state), ANDROID_EMULATOR_HOME=str(state),
                            ANDROID_AVD_HOME=str(state/"avd"))
            self.ps(self.path, "-EmulatorId", "FreshMomentum_" + os.urandom(5).hex())
            return
        start, stop = qa+"run_android.ps1", qa+"stop_android.ps1"
        launch = self.path if self.path == qa+"android_common.ps1" else start
        self.ps(launch, "-Headless")
        if self.path == stop:
            self.ps(stop)
            return
        try:
            if self.path != launch:
                self.ps(self.path)
        finally:
            step, code = self.step, self.code
            self.step = "cleanup"
            try:
                self.ps(stop)
            except Exception as exc:
                raise Failed("QA emulator shutdown failed: " + str(exc)) from exc
            finally:
                self.step, self.code = step, code

    def execute(self):
        p = self.path
        if p not in quick and p not in (dev+"api_test.ps1", dev+"server_run.ps1",
                                        dev+"mobile_lan_check.ps1", dev+"run_all_tests.ps1"):
            need(shutil.which("flutter"), "Flutter must be available on PATH.")
        if p == qa+"common.ps1":
            self.ps("$ErrorActionPreference='Stop'; . ./local_testing/scripts/common.ps1; "
                    "Assert-AppCheckout; Write-Output 'Checkout verified'", command=True)
        elif p == qa+"verify_isolation.ps1":
            self.ps(p, "-CaptureBaseline")
            self.ps(p)
        elif p in [qa+n+"_test_data.ps1" for n in ("backup", "restore", "reset")]:
            self.data_test()
        elif p == qa+"run_chrome.ps1":
            need(shutil.which("node"), "Chrome QA needs Node.js 22.15 or newer.")
            self.ps(p, "-Check")
        elif plan[p] == "android":
            self.android()
        elif plan[p] == "sandbox":
            need((Path(base["SYSTEMROOT"])/"System32/WindowsSandbox.exe").is_file(),
                 "Windows Sandbox is unavailable.")
            print("    Close Momentum inside Windows Sandbox to finish this case.")
            self.ps(qa+"run_windows.ps1")
            self.step = "test"
            reports = list((self.work/"artifacts/reports").glob("windows-*.exit.json"))
            verify(len(reports) == 1 and json.loads(reports[0].read_text(encoding="utf-8-sig"))["exitCode"] == 0,
                   "A successful Sandbox guest exit report is required.")
        elif p == dev+"pro.ps1":
            self.production_mock()
        elif p == dev+"clean_up.ps1":
            trash = self.work/"build/output/fresh-test.txt"
            trash.parent.mkdir(parents=True, exist_ok=True)
            trash.write_text("disposable fixture")
            keep = self.work/".env"
            keep.write_text("FRESH_TEST_ONLY=1")
            self.ps(p, "-Mode", "Half")
            verify(not trash.exists() and keep.read_text() == "FRESH_TEST_ONLY=1",
                   "Cleanup did not remove generated output and preserve the synthetic .env file.")
        elif p == dev+"activate.ps1":
            self.ps(p, "-AndroidApks")
        elif p == dev+"api_test.ps1":
            database = self.mongo()
            self.ps(p, "-HostAddress", "127.0.0.1", "-Port", port(), "-NoKeepAlive", *database)
        elif p == dev+"server_run.ps1":
            self.backend()
        elif p == dev+"mobile_api_run.ps1":
            self.mobile()
        elif p == dev+"mobile_lan_check.ps1":
            self.lan()
        elif p == dev+"web_run.ps1":
            number = port()
            child = self.ps(p, "-HostAddress", "127.0.0.1", "-Port", number, "-StaticBuild",
                            "-SkipConfig", "-StrictPort", background=True)
            self.wait_ready(child, lambda: b"<html" in request(number).lower(), "Web server")
        elif p == dev+"run_all_tests.ps1":
            database = self.mongo()
            self.ps(p, "-NonInteractive", "-ApiPort", port(), *database)
        elif p == dev+"run_voice_assistant_tests.ps1":
            self.ps(p, "-NonInteractive")
        elif p == check+"run_phase3_regressions.ps1":
            need((self.work/"backend/requirements-ci.txt").is_file(), "Missing backend test dependency lock.")
            self.ps(dev+"run.ps1", "-SkipFlutterTest", "-BackendTestDependencies")
            # Use the same Windows launcher resolution as the regression script.
            self.run_tool(opt.shell, "-NoLogo", "-NoProfile", "-NonInteractive", "-Command",
                          "$flutter = Get-Command flutter -CommandType Application -ErrorAction Stop "
                          "| Select-Object -First 1; "
                          "& $flutter.Source pub get --enforce-lockfile; exit $LASTEXITCODE", label="flutter")
            python = self.work/".venv_backend/Scripts/python.exe"
            need(python.is_file(), "Backend environment was not created.")
            self.ps(p, "-Python", python)
        elif p == ci+"release_preflight.ps1":
            need(shutil.which("keytool"), "A JDK with keytool on PATH is required.")
            need((Path(self.env["ANDROID_HOME"])/"build-tools/36.0.0/aapt.exe").is_file(),
                 "Install Android SDK Build Tools 36.0.0.")
            self.run_tool(sys.executable, "tool/prepare_voice_model.py")
            self.ps(p)
        else:
            self.ps(p)

def save_evidence(work, dest):
    for sub in ("artifacts/reports", "artifacts/logs", "artifacts/screenshots",
                "ci-results", "build/test-runs", "examine/voice_assistant/runs", "screenshots/phone"):
        directory = work/sub
        if not directory.is_dir() or directory.resolve() != directory:
            continue
        for f in directory.rglob("*"):
            if (f.suffix.lower() in {".json", ".log", ".txt", ".csv", ".md", ".html", ".png", ".xml"}
                    and f.is_file() and f.resolve() == f):
                out = dest/f.relative_to(work)
                out.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(f, out)

def save_local_apks(case, slug, passed):
    names = {
        dev+"activate.ps1": ("app-safe-debug.apk", "app-safe-profile.apk"),
        dev+"android_activate.ps1": ("app-safe-debug.apk",),
    }.get(case.path, ())
    source = case.work/"artifacts/apk"
    files = []
    for name in names:
        apk = source/name
        if apk.resolve() == apk and apk.is_file() and apk.stat().st_size:
            files.append(apk)
        elif passed:
            raise Failed(f"The local APK was not published: {name}")
    if not files:
        return None
    destination = root/"artifacts/apk"/results.name/slug
    verify(destination.resolve() == destination, "The local APK output directory is redirected.")
    destination.mkdir(parents=True)
    for apk in files:
        partial = destination/(apk.name + ".part")
        try:
            shutil.copyfile(apk, partial)
            partial.replace(destination/apk.name)
        finally:
            partial.unlink(missing_ok=True)
    return destination

def retry_unlink(func, name, error):
    # Windows marks loose Git objects read-only. Never chmod through a link.
    file = Path(name)
    if (not isinstance(error, PermissionError) or func not in (os.unlink, os.remove)
            or file.is_symlink() or file.is_junction() or not file.is_file()
            or file.stat().st_nlink != 1 or not file.resolve().is_relative_to(scratch)):
        raise error
    file.chmod(stat.S_IREAD | stat.S_IWRITE)
    func(name)

def remove(path):
    # Only remove runner-created paths. Python 3.12 rmtree unlinks Windows junctions.
    if path.parent != scratch or not re.fullmatch(r"seed|case-\d+", path.name):
        raise RuntimeError("Unexpected cleanup path: " + str(path))
    if path.is_symlink() or path.is_junction():
        raise RuntimeError("Refusing redirected cleanup: " + str(path))
    for delay in (0, 1, 3):
        time.sleep(delay)
        try:
            if path.exists():
                shutil.rmtree(path, onexc=retry_unlink)
            return
        except OSError:
            if delay == 3:
                raise

def mirror_log(path, finished):
    decoder = codecs.getincrementaldecoder("utf-8")(errors="replace")
    try:
        with path.open("rb", buffering=0) as source:
            end = None
            while True:
                if end is None and finished.is_set():
                    end = os.fstat(source.fileno()).st_size
                size = 16384 if end is None else min(16384, max(0, end - source.tell()))
                chunk = source.read(size)
                if not chunk and end is None:
                    finished.wait(0.1)
                    continue
                sys.stdout.write(decoder.decode(chunk, final=not chunk))
                sys.stdout.flush()
                if not chunk:
                    return
    except BrokenPipeError:
        return

def run_one(index, path):
    t = time.monotonic()
    slug = f"{index:02d}-" + path.replace("/", "-")[:-4]
    log_path = results/(slug + ".log")
    case_dir = scratch/f"case-{index}"
    status, detail, code, step = "PASS", notes.get(path, ""), None, "prepare"
    case = None
    print(f"[{index:02d}/{len(selected)}] {path}")
    with log_path.open("wb", buffering=0) as log:
        finished = threading.Event()
        viewer = threading.Thread(target=mirror_log, args=(log_path, finished), daemon=True)
        viewer.start()
        try:
            if not (seed/path).is_file():
                status, detail = "MISSING", "Missing from the local snapshot."
            elif gate_for(path):
                status, detail = "SKIP", "Enable " + gate_for(path) + " or -All."
            else:
                case_dir.mkdir()
                shutil.copytree(seed, case_dir/"src")
                case = Case(path, case_dir, log)
                case.execute()
                if path == dev+"pro.ps1":
                    status = "MOCK_PASS"
                elif path in (dev+"web_run.ps1", dev+"server_run.ps1", dev+"mobile_api_run.ps1"):
                    status = "HTTP_PASS"
        except Blocked as exc:
            status, detail = "BLOCKED", str(exc)
        except (sp.TimeoutExpired, TimeoutError):
            status, detail = "TIMEOUT", f"Exceeded {opt.minutes} minute limit."
        except Exception as exc:
            status, detail = "FAIL", str(exc)
        finally:
            try:
                if case:
                    step, code = case.step, case.code
                    try:
                        case.children.close()
                        apk_directory = save_local_apks(case, slug, status == "PASS")
                        if apk_directory:
                            detail = " | ".join(filter(None, (detail, f"Local APKs: {apk_directory}")))
                        save_evidence(case.work, results/slug)
                    except Exception as exc:
                        status, detail = "ERROR", detail + " | Teardown or evidence: " + str(exc)
            finally:
                finished.set()
                viewer.join()
            if case_dir.exists():
                active = case_dir/"src/artifacts/storage/windows/sandbox.active"
                if active.exists() or status == "ERROR" or (opt.keep_failed and status in bad | {"BLOCKED"}):
                    detail += " | Retained: " + str(case_dir)
                else:
                    try:
                        remove(case_dir)
                    except Exception as exc:
                        status, detail = "ERROR", detail + " | Temp cleanup: " + str(exc)
            log.write(f"\n{status}  {step}  {detail}\n".encode())
    print("    " + status + " " + detail)
    return [path, status, step, code, round(time.monotonic()-t, 2), detail, log_path.name]

bad = {"MISSING", "FAIL", "TIMEOUT", "ERROR"}
windows_home = Path(opt.windows_local_app_data or Path.home()/"AppData/Local").resolve()
home = Path(base.get("LOCALAPPDATA") or windows_home).resolve()
if home.is_relative_to(root):
    home = windows_home
if home.is_relative_to(root):
    sys.exit("Set LOCALAPPDATA to a location outside your repository for the QA tools.")
stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S") + "-" + os.urandom(3).hex()
if report_root.resolve() != report_root:
    sys.exit("The FreshRuns report folder must be a real directory under the repository root.")
results = report_root/stamp
temp_locations = [base.get(name) for name in ("TMPDIR", "TEMP", "TMP")]
temp_locations.extend([home/"Temp", windows_home/"Temp"])
for location in filter(None, temp_locations):
    parent = Path(location).resolve()
    if parent.is_relative_to(root) or not parent.is_dir():
        continue
    try:
        scratch = Path(tempfile.mkdtemp(prefix="mf-", dir=parent)).resolve()
    except OSError:
        continue
    break
else:
    sys.exit("No writable temporary folder outside your repository. Set TEMP to one and retry.")
base.update(LOCALAPPDATA=str(home), TEMP=str(scratch), TMP=str(scratch), TMPDIR=str(scratch))
if base.get("GRADLE_USER_HOME") and Path(base["GRADLE_USER_HOME"]).resolve().is_relative_to(root):
    del base["GRADLE_USER_HOME"]
seed = scratch/"seed"
counts = {}
attention = []
sys.stdout.reconfigure(newline="")
try:
    results.mkdir(parents=True)
    print("Report folder:", results)
    print("Temporary copies:", scratch)
    snapshot(seed)
    (results/"source.txt").write_text(f"Source: {root}\nHEAD: {source_head}\n"
        "Includes local changes and non-ignored untracked files, excluding private and runtime paths.\n"
        f"Temporary Git baseline: {git(seed, 'rev-parse', 'HEAD')}\n", encoding="utf-8")
    with (results/"summary.csv").open("w", newline="", encoding="utf-8-sig") as f:
        writer = csv.writer(f)
        writer.writerow(["Script", "Status", "Phase", "ExitCode", "Seconds", "Details", "Log"])
        f.flush()
        for i, path in enumerate(selected, 1):
            row = run_one(i, path)
            counts[row[1]] = counts.get(row[1], 0) + 1
            writer.writerow(row)
            f.flush()
            if row[1] in bad | {"BLOCKED"} or (opt.only and row[1] == "SKIP"):
                attention.append(row)
finally:
    remove(seed)
    if not any(scratch.iterdir()):
        scratch.rmdir()
    else:
        print("Retained temporary files:", scratch)
print("  ".join(f"{k}={v}" for k,v in counts.items()))
if attention:
    print("\nResults requiring attention")
    for path, status, step, code, _, detail, log_name in attention:
        exit_note = f", exit {code}" if code is not None else ""
        print(f"  [{status}] {path} ({step}{exit_note})")
        print(f"    {detail}")
        print(f"    Log: {results/log_name}")
print("Report:", results/"summary.csv")
sys.exit(1 if bad.intersection(counts) else 2 if "BLOCKED" in counts or set(counts) == {"SKIP"} else 0)
'@
$runner | & $pythonExe -I -X utf8 -u - @options
exit $LASTEXITCODE

