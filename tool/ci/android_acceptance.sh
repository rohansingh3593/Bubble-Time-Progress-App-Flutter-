#!/usr/bin/env bash
set -euo pipefail

device=emulator-5554
package=com.example.momentum.dev
out=ci-results/android
apk=build/app/outputs/flutter-apk/app-safe-debug.apk
mkdir -p "$out"

redact_vm_service() {
  sed -E 's#((https?|wss?)://(127\.0\.0\.1|0\.0\.0\.0|localhost):[0-9]+/)[a-zA-Z0-9_=+%-]+/#\1[redacted]/#g'
}

finish() {
  status=$?
  trap - EXIT
  if (( status != 0 )); then
    adb -s "$device" logcat -d -t 3000 | redact_vm_service > "$out/logcat.txt" || true
    adb -s "$device" exec-out screencap -p > "$out/failure.png" || true
  fi
  adb -s "$device" shell am force-stop "$package" || true
  exit "$status"
}
trap finish EXIT

clear_safe_install() {
  if adb -s "$device" shell pm path "$package" | grep -q '^package:'; then
    adb -s "$device" uninstall "$package"
  fi
}

[[ $(adb -s "$device" shell getprop sys.boot_completed | tr -d '\r') == 1 ]]
[[ $(adb -s "$device" shell getprop ro.kernel.qemu | tr -d '\r') == 1 ]]
adb -s "$device" logcat -c
adb -s "$device" install -r "$apk" | tee "$out/install.log"
adb -s "$device" shell am start -W -n "$package/com.example.momentum.MainActivity" | tee "$out/launch.log"
grep -q 'Status: ok' "$out/launch.log"
adb -s "$device" shell pidof "$package"
adb -s "$device" shell dumpsys meminfo "$package" | awk '/TOTAL PSS/' | tee "$out/startup-memory.txt"

result=0
run_test() {
  local report=$1
  shift
  if ! flutter test --no-pub -d "$device" --flavor safe --machine "$@" | redact_vm_service | tee "$out/$report.log"; then
    printf '::error::Android suite %s failed. See %s/%s.log.\n' "$report" "$out" "$report"
    adb -s "$device" logcat -d -t 3000 | redact_vm_service > "$out/$report-logcat.txt" || true
    adb -s "$device" exec-out screencap -p > "$out/$report-failure.png" || true
    result=1
  fi
  jq -cR 'fromjson? | objects' "$out/$report.log" > "$out/$report.jsonl"
  test -s "$out/$report.jsonl"
}

if [[ ${RUN_MIC_LIFECYCLE:-false} == true ]]; then
  lifecycle=integration_test/voice_assistant/voice_assistant_lifecycle_test.dart
  flutter build apk --no-pub --debug --flavor safe --target-platform android-x64 \
    --target "$lifecycle" | tee "$out/microphone-build.log"
  aapt=$(find "$ANDROID_HOME/build-tools" -name aapt -type f | sort -V | tail -1)
  lifecycle_package=$("$aapt" dump badging "$apk" | awk -F "'" '/^package:/ {print $2}')
  [[ $lifecycle_package == "$package" ]]
  clear_safe_install
  adb -s "$device" install -r -g "$apk"
  if ! flutter drive --no-pub --debug -d "$device" --flavor safe \
    --driver integration_test/voice_assistant/driver.dart --target "$lifecycle" \
    --use-application-binary "$apk" --screenshot "$out" 2>&1 | redact_vm_service | tee "$out/microphone.log"; then
    adb -s "$device" logcat -d -t 3000 | redact_vm_service > "$out/microphone-logcat.txt" || true
    result=1
  fi
fi
clear_safe_install
run_test magic-todo integration_test/magic_todo_journey_test.dart
clear_safe_install
run_test journey-persistence integration_test/journey_persistence_test.dart
clear_safe_install
run_test android-secure-credentials --dart-define=MOMENTUM_TEST_ANDROID_CREDENTIALS=true integration_test/android_secure_credential_test.dart
clear_safe_install
run_test voice integration_test/voice_assistant/voice_assistant_integration_test.dart
exit "$result"
