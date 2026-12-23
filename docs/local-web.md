# Local Web

Momentum for Android serves the dashboard directly to one paired browser tab. The APK contains the page, artwork, fonts and scripts. The dashboard reads the same on-device Hive store as the app. The feature needs no internet connection, cloud account or separate database. No listener starts when the app launches.

## Update an existing installation

Rebuild the **same** app you already use, with its existing package and signing identity. Updating the Git branch alone cannot change the page embedded in an installed APK. Keep the existing app installed and do not clear storage. The emulator launcher runs the safe debug flavor, which has a database separate from the release app. Pairing with the emulator shows the emulator's data. To work on a physical phone's records, start Local Web on that phone.

## Using the dashboard

- Select a date in the week strip or choose **Plan → All activities** to filter by completion. **Today** returns to the phone's current date. Use the category cards or **Progress** for a breakdown. A scheduled habit appears in both Schedule and Habits and counts once.
- Use **Quick add** for a task, a scheduled activity or a daily habit. Click a title to change the title, category, priority or start time. An open, non-repeating task can move to another date. Editing a routine changes its series. Checking it off or reopening it affects only that date. Use the phone for deleting, changing recurrence rules, and reviewing linked instructions. Future activities cannot be completed early.
- On Android, **More → Reflect → Daily trackers** works even when Local Web is off. The dashboard shares the same daily water count, mood, energy and daily note. Select a water drop to set the count, or tap the last filled drop to remove one. Tap the selected mood or energy level again to clear it. Choose **Save note** to send a note to the phone. Notes here are separate from the private Journal.
- The focus timer runs from a deadline on your phone. Start, pause, resume or reset it from either screen. It is separate from Magic ToDo's step timer. XP, streak and focus hours in the banner come from Momentum's overall Progress totals. Running a countdown does not award extra XP.
- Search, the selected date, browser light/dark mode and generated ambient sounds are local to that tab. The sparkle button shows open activities without contacting a remote assistant.

## Android Studio emulator on Windows

1. Double-click **Start-Momentum.cmd** in the project root. This runs the safe debug build with Flutter and starts the Windows Local Web helper in a minimized window for the selected emulator. If you already use `script/activate.ps1 -AndroidEmulator` or `script/android_activate.ps1`, those launchers start the same helper.
2. On the emulator, open **More → Local Web → Start Local Web**. Keep Momentum visible. Your default Windows browser opens the [local pairing page](http://127.0.0.1:8765/) automatically.
3. Enter the eight-digit code from the emulator within five minutes. The helper never receives the code. Five incorrect attempts end the session.
4. Tap **Stop** to stop the web server. Tap **Start Local Web** again for a new tab and code. Reloading a paired tab loses its in-memory token.

**Using Android Studio or a direct Flutter command?** Rebuild the updated app first. Double-click **Local-Web.cmd** once with one emulator running, then leave the helper window open or minimized. It works even if you tapped Start before launching the helper. If multiple emulators are running, use `.\script\local_web_emulator.ps1 -Watch -Serial emulator-5554` with the serial from `adb devices`.

### How automatic opening works

The Android emulator uses a virtual network. The helper maps port 8765 on the PC to the same loopback port inside the selected emulator through ADB. It checks the local server once a second for a new session identifier. The identifier gives no access to your data. The helper only opens the fixed local address above. It does not follow redirects, open URLs supplied by the emulator or install a Windows startup task.

The helper stays available between sessions. It exits when the emulator disconnects or its ADB mapping disappears. To stop it earlier, press Ctrl+C in the helper window. To remove an existing mapping, use `.\script\local_web_emulator.ps1 -Serial emulator-5554 -Remove`. Set `MOMENTUM_LOCAL_WEB_AUTO_OPEN=0` before using the project launchers to opt out of automatic opening.

### If the browser does not open

- If the emulator still shows a Wi-Fi address such as `10.0.2.16`, stop the old Flutter run and rebuild with `flutter run -d emulator-5554 --debug --flavor safe --dart-define=MOMENTUM_EMULATOR=true`. Then double-click **Local-Web.cmd**.
- Check that the emulator is online and the address shown in the app is `http://127.0.0.1:8765`. Use **Local-Web.cmd** to see any helper errors. An existing ADB mapping belonging to another emulator is never overwritten.
- For a single manual launch use `.\script\local_web_emulator.ps1 -Serial emulator-5554`. If PowerShell scripts are unavailable, run `adb -s emulator-5554 forward --no-rebind tcp:8765 tcp:8765` and open the local page yourself. The hostname and port must match exactly.

### Use the seeded QA data

Run this from the repository root to seed the dedicated QA emulator and watch it for a Local Web session.

```powershell
.\local_testing\scripts\run_android.ps1 -LocalWeb
```

In that emulator, tap **More → Local Web → Start Local Web**, then enter the displayed code in the browser. Use the week around the `anchor` date in `artifacts/test_data/manifest.json` to find the seeded planner entries.

If the QA emulator is already running, watch its serial directly with `.\script\local_web_emulator.ps1 -Watch -Serial emulator-5580`. Its port is set in `artifacts/config/local_test_config.json`. Port 8765 on the PC serves one emulator at a time.

## Pair a laptop with a physical phone

1. Connect both devices to a trusted private Wi-Fi network, or join your phone's password-protected hotspot from the laptop.
2. Open **More → Local Web → Start Local Web**. Grant local network access if Android asks. If two interfaces appear, choose the address for the laptop's network.
3. Type the **complete** `http://` address shown on the phone into the laptop's address bar. The port can change each time. Do not use localhost on your laptop.
4. Enter the eight-digit code within five minutes. One browser can pair. Five wrong guesses end sharing.
5. Keep Momentum in the foreground. Momentum keeps the phone screen awake while sharing. You can navigate between tabs on your phone. A session ends when you tap Stop, disconnect from the laptop, put Momentum in the background, lock your phone or reach the one-hour limit. The app checks the selected interface every five seconds and stops when it disappears or changes address.

Enter the code once per session. If sharing ends or you reload the browser tab, start Local Web again for a new address and code. If the page will not open, try your own hotspot. Guest networks often prevent devices from reaching each other. The first version supports private IPv4 addresses on recognized Wi-Fi and hotspot interfaces. Some manufacturers use different interface names.

## Data and privacy

- **HTTP is unencrypted.** Pairing controls access but cannot protect against traffic interception or modification. Anyone able to intercept traffic could see task data or obtain a session token. Use a trusted laptop and network. Avoid shared Wi-Fi, router port forwarding, public tunnels and browser extensions that send page data elsewhere.
- Sharing requires a build with cloud sync disabled (the default) and a local store with no cloud account link or queued cloud writes. Disconnecting a previously linked account can leave pending edits. The feature preserves those records and refuses to start. Do not clear your database to enable sharing.
- The paired tab can browse dates and see task titles, categories, priorities, schedule times, routine frequency and streaks, completion and edit restrictions. The shared fields also include daily trackers and daily notes, the focus timer, aggregate progress and a short first name when available. Task titles and daily notes may include sensitive information. Journal entries, task descriptions, attachments, full account records and instruction contents stay off the page.
- Browser writes go directly to the app. Its Hive listeners refresh open phone views. While the tab is active it checks the phone about every two seconds. Idle checks transfer only the timer. The phone sends the selected week again when storage changes, on navigation or at a minute boundary. The browser also checks on returning to the tab.
- Editors compare with the original version before writing. A phone change to the same field can cause the laptop to reject a stale save. Review the newer value before trying again. No browser task cache or offline write queue is kept. After an interrupted save check the phone before retrying.

## Run an isolated Android build

Use the repository's Flutter and Android toolchain in a fresh checkout. The offline voice assets must be prepared once before building. These development downloads are separate from using the installed app.

```powershell
flutter pub get
python tool/prepare_voice_model.py
flutter run --debug --flavor safe --dart-define=MOMENTUM_CLOUD_SYNC_ENABLED=false
```

The safe debug package is `com.example.momentum.dev`. It uses its own data and leaves the release app installed. A fresh debug app starts with no production tasks.

## Verification

```powershell
flutter analyze
.\test\local_web_emulator_test.ps1
flutter test test/local_web_server_test.dart test/local_web_tasks_test.dart test/local_web_view_test.dart test/local_web_wellness_test.dart test/local_web_focus_test.dart
```

For a device check, use synthetic tasks in the debug app and turn off mobile data and router internet access while leaving the LAN on.

1. Check that the page displays the pairing form and no tasks before pairing. Try an incorrect code once, then the displayed code. Verify the phone shows the laptop's address. A second tab cannot reuse the code.
2. Add a Work task for today from the laptop. Verify it appears only once on the phone. Complete it on the phone and check the browser after one refresh interval. Reopen it from the laptop and check the phone again.
3. Create a task for tomorrow. Confirm that it cannot be completed early. Confirm that journal text and task descriptions do not appear.
4. Edit a start time to 10:13, move an open task to another date, and verify one record remains. Create a daily habit and confirm checking it off does not change the following day.
5. Edit a tracker and the focus timer from each device. Start editing the same daily note on both. Save on the phone first and verify the browser refuses to overwrite the new note.
6. Stop sharing on the phone. Check that the laptop clears the planner on its next connection attempt and cannot save edits. Repeat with a phone lock and a network switch. Reopen the app and verify saved tasks remain.
