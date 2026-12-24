# Bubble-Time-Progress-App-Flutter-
# 📱 Bubble Time Progress App (Flutter)

A modern **Flutter-based mobile application** that visualizes **time progress** (Year, Month, Week, Day) using a **bubble (circle) grid UI**, combined with **task management capabilities**.

---

## 🚀 Features

### Local Web for Android

Open **More → Local Web → Start Local Web** on your phone. On a laptop connected to the same trusted Wi-Fi or phone hotspot, open the displayed HTTP address and enter the eight-digit code. The phone serves the dashboard and saves your changes locally. Edit tasks and routines, plan to the minute, and check progress from your laptop. Open **More → Reflect → Daily trackers** on Android for the same water, mood, energy, daily note and focus timer. Your private Journal stays on the phone. No laptop server or cloud account is needed.

Keep Momentum in the foreground. Use only a private network you trust because the connection is unencrypted. On Windows, double-click **Start-Momentum.cmd** to run the emulator build. Each tap on **Start Local Web** opens the pairing page in your default browser. If you launch the app through Android Studio, double-click **Local-Web.cmd** once per emulator session. See [setup, data limits and device checks](docs/local-web.md).

### 📅 Year View

* Displays all **365/366 days** as bubbles
* Fully responsive grid (no scrolling)
* Completed days highlighted
* Inspired by **GitHub heatmap**

---

### 📆 Month View

* Calendar-style layout (7 columns)
* Dynamically adapts to month length
* Shows progress of current month

---

### 📊 Week View

* 7 bubbles (Monday → Sunday)
* Current day highlighted
* Day labels included

---

### ⏰ Day View

* 24 bubbles representing hours
* Highlights current hour

---

## 📝 Task Management (NEW 🔥)

### 👉 Tap on Any Day Bubble

* Opens a **task screen / bottom sheet**
* Displays:

  * ✅ Completed tasks
  * 📌 Pending tasks

---

### ➕ Add Tasks

* Add new tasks for a specific day
* Tasks are linked to that date

---

### ✏️ Manage Tasks

* Mark task as complete/incomplete
* Delete tasks
* Edit tasks (optional)

---

### 📊 Visual Integration

* Bubble color can reflect:

  * 🟢 All tasks completed
  * 🟠 Some tasks pending
  * ⚪ No tasks

---

## 🎨 Responsive UI

* Adapts to all screen sizes
* Uses **square grid → perfect circles**
* Clean and minimal design

---

## 📱 Wallpaper Capability (Future Scope)

* Convert UI → Image
* Set as wallpaper (Android)

---

## 🧠 Concept

The app divides the screen into **equal square units**, and each unit renders a **circular bubble**:

* 🟢 Completed → Green
* ⚪ Remaining → Gray
* 🟠 Current → Highlighted
* 🔵 Has tasks → Optional indicator

---

## 🛠️ Tech Stack

* Flutter 💙
* Dart
* GridView / CustomPainter
* Hive (Local Storage)
* MediaQuery (responsive layout)

---

## 💾 Data Storage

The app uses **Hive (NoSQL local database)** to store tasks.

### Example Data Model:

```dart
{
  "2026-03-29": [
    { "task": "Workout", "done": true },
    { "task": "Study Flutter", "done": false }
  ]
}
```

---

## 📂 Project Structure

```bash
lib/
│── main.dart
│── screens/
│   ├── year_view.dart
│   ├── month_view.dart
│   ├── week_view.dart
│   ├── day_view.dart
│   └── task_screen.dart
│── widgets/
│   └── bubble_widget.dart
│── models/
│   └── task_model.dart
│── services/
│   └── hive_service.dart
```

---

## 📚 Documentation

- [Complete Task Management Guide](docs/COMPLETE_TASK_MANAGEMENT_GUIDE.md)
- [Production Architecture Roadmap](docs/PRODUCTION_ARCHITECTURE.md)
- [Dashboard theme palettes and color codes](docs/THEME_PALETTES.md)

---

## ⚙️ Installation

```bash
git clone <your-repo-url>
cd your-project
flutter pub get
flutter run -d chrome
```

---

## 🎨 Dashboard color palettes

The theme picker includes 12 color palettes, each with documented primary,
secondary, accent, surface, text, and status colors. Nine palettes also define
explicit dark-mode colors; the other three derive dark surfaces at runtime.
See the [complete palette and hex-color reference](docs/THEME_PALETTES.md).

The selected palette's scenic wallpaper is fixed behind the content across
the app, including detail screens. See the
[palette reference](docs/THEME_PALETTES.md) for the exact wallpaper mapping and
the note about labels and color swatches present in the supplied images.

---

## 🔄 Working Sync Starter

This repository includes a FastAPI and MongoDB backend. Flutter writes tasks
through the REST API and listens for changes over WebSocket.

Generate a separate random token for each sync owner with
`python -c "import secrets; print(secrets.token_urlsafe(32))"`. Deliver each
token privately and configure `MOMENTUM_SYNC_TOKEN_DIGESTS` on the server as a
JSON object mapping owner IDs to lowercase SHA-256 digests of those tokens.
REST accepts `Authorization: Bearer <token>`. The first WebSocket message is
`{"event":"authenticate","token":"<token>"}`. Use HTTPS and WSS outside debug
builds. Enter the token in **Settings → Connect cloud sync**. Android can
restore the linked session from encrypted app-private storage after it checks
the token with the server. A rejected token or explicit disconnect requires
sign-in again. Other platforms use session-only tokens.

See [backend deployment](docs/BACKEND_DEPLOYMENT.md) for the development origin
allowlist, production TLS configuration, token expiry, and staging checks.

For a legacy single-owner collection, set `MOMENTUM_LEGACY_TASK_OWNER` to its
verified owner ID before starting the updated service. Startup backfills tasks
with missing or null ownership. It leaves existing owners intact and stops on
duplicate task IDs within that owner. Reconcile collisions before retrying.
For a collection with several legacy owners, establish ownership from records
or backups before migration.

```bash
cd backend
python -m pip install --require-hashes --only-binary=:all: -r requirements.txt
python -m uvicorn main:app --host 127.0.0.1 --port 8000 --reload
```

On Windows/PowerShell, run the repository checks with:

```powershell
.\script\run.ps1
```

- Backend health check: `http://localhost:8000`
- REST API endpoint: `http://<your-windows-ip>:8000/tasks`
- WebSocket endpoint: `ws://<your-windows-ip>:8000/ws`
- Production API endpoint: `https://api.momentum.com`
- Production WebSocket endpoint: `wss://api.momentum.com/ws`
- Flutter REST client: `lib/services/api_client.dart`
- Flutter sync helper: `lib/services/sync_service.dart`

Working flow:

```text
Flutter → Hive → REST API → FastAPI → MongoDB
FastAPI → WebSocket notification → other Flutter clients refresh via REST
```

---
## 🐛 Troubleshooting

### Windows plugin symlink error

Run `Start-Process 'ms-settings:developers'` and enable **Developer Mode** in Windows Settings. Then rerun `.\script\activate.ps1 -Windows`.

### Flutter cannot find a Visual Studio toolchain

Install Visual Studio with the **Desktop development with C++** workload. Run `flutter doctor -v` to verify that Flutter detects the toolchain. [Flutter Windows setup guide](https://docs.flutter.dev/platform-integration/windows/setup)

Use `.\script\activate.ps1 -Windows` for the native Windows app. For Chrome, run `.\script\activate.ps1 -Chrome -RunInCurrentTerminal` to see the launch result and use hot reload in the same terminal.

### Windows `LNK1168` / `momentum.exe` cannot be opened for writing?
- This means the previous Windows app process is still running and locking `build\windows\x64\runner\Debug\momentum.exe`.
- Close the running Momentum/Bubble Time Progress window, or stop it from Task Manager.
- Rerun `.\script\activate.ps1 -Windows` after the previous process exits.

### Android Kotlin daemon `Could not close incremental caches`?
- This is usually a stale Gradle/Kotlin daemon or corrupted generated cache, often under `build\image_picker_android\kotlin`.
- Run `.\script\activate.ps1 -AndroidEmulator -RunInCurrentTerminal` for hot reload. Use `.\script\android_activate.ps1` for a clean safe debug build, verified install, and launch. Run `flutter doctor -v` and fix the first reported JDK, SDK, or Gradle error before retrying.

Run the tracked launchers in `script\` from the repository root. With no switches, `.\script\activate.ps1` restores packages, runs the Flutter tests, launches Chrome, and then attempts the optional Android launch. The Windows and Android launchers restore missing offline speech assets using Python. Before a direct Windows or Android Flutter build, run `python tool/prepare_voice_model.py` if these assets are missing.

### Clean local project files

Preview either mode before running it:

```powershell
.\script\clean_up.ps1 -Mode Half -WhatIf
.\script\clean_up.ps1 -Mode Full -WhatIf
```

**Half**, the default, removes ignored build outputs, selected caches, and loose logs. It keeps `.env` and `.env.*`, virtual environments, Android SDK and signing settings, local databases, test reports and dependencies, screenshots, voice assets, and editor settings.

**Full** removes Git-ignored content within this checkout, including items kept by Half. This can include credentials, virtual environments, downloaded models, local data, and reports. It leaves tracked files and nested Git checkouts in place. Remove `-WhatIf` to apply the selected mode.

Git-visible untracked files stay in both modes unless named explicitly with `-AdditionalPath`. For example, preview removal of one scratch file with `.\script\clean_up.ps1 -AdditionalPath 'scratch.txt' -WhatIf`.

### Test mobile/laptop API sync locally

Start the API:

```powershell
powershell -ExecutionPolicy Bypass -File .\script\server_run.ps1
```

Start a local MongoDB instance on port 27017, or supply a development connection via
`-MongoUrl` or `MONGO_URL`. The launcher also reads `MONGO_URL` and `MONGO_DATABASE`
from the backend's `.env`, with explicit command-line values taking precedence.

Run the Flutter app with cloud sync pointed at your laptop LAN IP:

```powershell
powershell -ExecutionPolicy Bypass -File .\script\mobile_api_run.ps1 -DeviceId 'YOUR_ADB_SERIAL' -Flavor safe
```

When enabled, task add/edit/complete/delete changes save to Hive first, then sync to FastAPI/MongoDB. Other clients pull `/tasks` and refresh when FastAPI broadcasts task WebSocket events.

Current clients request `/tasks?snapshot=true` to reconcile deletions. They remove a previously synchronized task only after receiving a complete snapshot for the authenticated owner with every record validated. Pending local edits stay on the device and appear as unresolved if their server task was deleted. Older servers can still supply updates through the original list response.

Sparse legacy records preserve fields omitted from the response. An explicit empty string clears notes, an empty list clears steps, and null clears nullable fields. A legacy time-only record can reuse a date from an existing task with the same verified identity. Unresolved records stay on the server and appear in the sync status, while valid records still download. For scheduled records, `due_date` carries the calendar date, time and any supplied UTC offset. The app displays that instant in its local time zone. Offset-free legacy timestamps keep their local wall-clock time.

### Build an Android update

Use the protected GitHub Actions workflow in the [Android release runbook](docs/ANDROID_RELEASE.md).
Once the production environment is configured, an authorized operator can stage
a candidate from any computer with `.\script\pro.ps1 -Commit <full-sha> -Bump patch -StageOnly`
or use the GitHub Actions web interface. After historical upgrade verification
and production approval, promote the tested candidate and download the APK and
checksum from GitHub Releases.

See [storage upgrade and rollback](docs/STORAGE_UPGRADE_AND_ROLLBACK.md) for
database snapshots, schema compatibility, and legacy cloud identity conflicts.

---

## 📱 Build APK

Run `.\script\activate.ps1 -AndroidApks` to build Safe debug and profile APKs from the current checkout for local testing. The script prints the APK paths in `artifacts/apk/`, which Git ignores.

Run `.\script\android_activate.ps1` to build the Safe debug APK, save it as `artifacts/apk/app-safe-debug.apk`, and install it on the selected Android emulator.

When `check_script.ps1` runs either build in a temporary checkout, it saves the resulting APKs under `artifacts/apk/<run>/<case>/` and lists the directory in the report.

To build directly with Flutter, run these commands.

```bash
python tool/prepare_voice_model.py
flutter pub get
flutter build apk --debug --flavor safe
```

The safe debug and profile packages are `com.example.momentum.dev` and
`com.example.momentum.profile`. The production release uses `com.example.momentum`.
Recovery and release-shaped QA use `com.example.momentum.recovery` and
`com.example.momentum.upgrade`. Verify the package before device QA.
Magic Todo uses the built-in offline breakdown without the optional language runtime. Rewrite, Tone,
Explain, and Decide require a build with the native bridge and a supported GGUF model imported on the device.
For Android, build [the bridge](native/magic_todo/CMakeLists.txt) with the Android NDK for each distributed ABI
and set `MOMENTUM_MAGIC_ANDROID_LIBS` to the directory containing the ABI subdirectories and their
`libmomentum_magic_llm.so` files. On Windows, set `MOMENTUM_LLAMA_SOURCE` to the reviewed llama.cpp source
directory before configuring the build. Use the audited llama.cpp revision pinned in the repository checks
workflow and verify the packaged bridge, model import, and generation on each target ABI before distribution.
[Repository checks](docs/CI.md) · [llama.cpp security advisories](https://github.com/ggml-org/llama.cpp/security/advisories)

In Magic Todo, choose up to three Rewrite tones, then compare the alternatives
against the original. Select an alternative to edit, copy, or apply. You can reject
individual alternatives and regenerate with the selected tones.

Open a task's **Saved checklist** and select **Export checklist** to preview or
save a Markdown, Todoist CSV, or Notion CSV file. Markdown retains nested
checkboxes. Todoist CSV represents the original status in descriptions and
imports tasks as open. Notion CSV records parent IDs, positions, and depth as
properties so the hierarchy can be reconstructed after import. Download or save
the file locally, then import it in the destination app if desired.
[Todoist CSV format](https://www.todoist.com/help/account-and-billing/security/import-or-export-a-project-as-a-csv-file-in-todoist-YC8YvN) · [Notion CSV import](https://www.notion.com/help/import-data-into-notion#csv)

---

## 🎯 Core Logic

### Detect Click on Bubble

```dart
onTap: () {
  Navigator.push(
    context,
    MaterialPageRoute(
      builder: (_) => TaskScreen(date: selectedDate),
    ),
  );
}
```

---

## 🎨 UI Strategy

* Use `GridView.builder`
* Calculate square size:

```dart
double size = min(screenWidth / cols, screenHeight / rows);
```

* Bubble UI:

```dart
Container(
  decoration: BoxDecoration(
    shape: BoxShape.circle,
    color: bubbleColor,
  ),
)
```

---

## 🔥 Future Improvements

* 🎨 Gradient heatmap (GitHub style)
* 🌙 Dark/Light themes
* 🔄 Auto-refresh UI
* 📱 Live wallpaper integration
* ✨ Animations
* ☁️ Cloud sync (Firebase)

---


## Project documentation

Project analysis and plans live in [docs/](docs/). Consult them when investigating
or extending the app, and check the implementation-status notes against current code.

- [Repository analysis and verified changes](docs/details.md)
- [Product requirements](docs/PRD.md)
- [Architecture](docs/architecture.md)
- [Technical design](docs/design.md)
- [Delivery phases](docs/phases.md)
- [Quick start](docs/QUICK_START.md)

Older implementation reports are retained in docs/ as historical references.

Offline voice tasks: see [setup, commands and verification](docs/OFFLINE_VOICE.md).
