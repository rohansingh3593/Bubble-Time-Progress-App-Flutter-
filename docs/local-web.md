# Local Web

Momentum for Android serves a weekly task planner directly to one browser tab. The APK contains the page, styles and scripts. The feature needs no internet connection, cloud account or separate database. No listener starts when the app launches.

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

## Pair a laptop with a physical phone

1. Connect both devices to a trusted private Wi-Fi network, or join your phone's password-protected hotspot from the laptop.
2. Open **More → Local Web → Start Local Web**. Grant local network access if Android asks. If two interfaces appear, choose the address for the laptop's network.
3. Type the **complete** `http://` address shown on the phone into the laptop's address bar. The port can change each time. Do not use localhost on your laptop.
4. Enter the eight-digit code within five minutes. One browser can pair. Five wrong guesses end sharing.
5. Keep Momentum in the foreground. You can navigate between tabs on your phone. The **Stop** button stays visible. A session ends when you tap Stop, disconnect from the laptop, put Momentum in the background, lock your phone or reach the one-hour limit. The app checks the selected interface every five seconds and stops when it disappears or changes address.

Reloading the page loses the in-memory token. Stop sharing on the phone and start again for a new address and code. If the page will not open, try your own hotspot. Guest networks often prevent devices from reaching each other. The first version supports private IPv4 addresses on recognized Wi-Fi and hotspot interfaces. Some manufacturers use different interface names.

## Data and privacy

- **HTTP is unencrypted.** Pairing controls access but cannot protect against traffic interception or modification. Anyone able to intercept traffic could see task data or obtain a session token. Use a trusted laptop and network. Avoid shared Wi-Fi, router port forwarding, public tunnels and browser extensions that send page data elsewhere.
- Sharing requires a build with cloud sync disabled (the default) and a local store with no cloud account link or queued cloud writes. Disconnecting a previously linked account can leave pending edits. The feature preserves those records and refuses to start. Do not clear your database to enable sharing.
- The browser can browse weeks and see task titles, categories, priorities, schedule times, routine flags and completion status. Journal entries, task descriptions, attachments, account data and instruction contents stay off the page. Task titles themselves can contain sensitive information.
- Add a Work or Personal task, optionally scheduled on the hour. Mark a task or routine occurrence complete or reopen it. Future dates and tasks with linked instructions are locked in the browser. Use the phone for instruction reviews, detailed edits and deletion.
- The browser reads the selected week every four seconds. The dashboard shows the share of scheduled items completed that day. It does not change the app's points formula. Edits use the same Hive task operations as the phone. The page does not persist a task cache or queue offline writes.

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
flutter test test/local_web_server_test.dart test/local_web_tasks_test.dart test/local_web_view_test.dart
```

For a device check, use synthetic tasks in the debug app and turn off mobile data and router internet access while leaving the LAN on.

1. Check that the page displays the pairing form and no tasks before pairing. Try an incorrect code once, then the displayed code. Verify the phone shows the laptop's address. A second tab cannot reuse the code.
2. Add a Work task for today from the laptop. Verify it appears only once on the phone. Complete it on the phone and check the browser after one refresh interval. Reopen it from the laptop and check the phone again.
3. Create a task for tomorrow. Confirm that it cannot be completed early. Confirm that journal text and task descriptions do not appear.
4. Stop sharing on the phone. Check that the laptop clears the planner on its next connection attempt and cannot save edits. Repeat with a phone lock and a network switch. Reopen the app and verify saved tasks remain.
