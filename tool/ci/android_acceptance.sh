#!/usr/bin/env bash
set -euo pipefail

device=emulator-5554
package=com.example.momentum.dev
out=ci-results/android
apk=build/app/outputs/flutter-apk/app-safe-debug.apk
mkdir -p "$out"
aapt=$(find "$ANDROID_HOME/build-tools" -name aapt -type f | sort -V | tail -1)

check_apk() {
  local built_package
  built_package=$("$aapt" dump badging "$apk" | awk -F "'" '/^package: name=/ {print $2}') || return 1
  if [[ $built_package != "$package" ]]; then
    printf '::error::Android acceptance requires the isolated APK %s.\n' "$package" >&2
    return 1
  fi
}

redact_vm_service() {
  sed -u -E 's#((https?|wss?)://(127\.0\.0\.1|0\.0\.0\.0|localhost):[0-9]+/)[a-zA-Z0-9_=+%-]+/#\1[redacted]/#g'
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
clear_safe_install() {
  if adb -s "$device" shell pm path "$package" | grep -q '^package:'; then
    adb -s "$device" uninstall "$package"
  fi
}

[[ $(adb devices -l | awk -v serial="$device" '$1 == serial {print $2}') == device ]]
[[ $(adb -s "$device" shell getprop sys.boot_completed | tr -d '\r') == 1 ]]
[[ $(adb -s "$device" shell getprop ro.kernel.qemu | tr -d '\r') == 1 ]]
packages=$(adb -s "$device" shell pm list packages -u | tr -d '\r')
[[ -n "$packages" ]]
if grep -Fxq 'package:com.example.momentum' <<< "$packages"; then
  printf '::error::Android acceptance requires a disposable emulator without the production package.\n' >&2
  exit 1
fi
check_apk
trap finish EXIT
adb -s "$device" logcat -c
adb -s "$device" install -r "$apk" | tee "$out/install.log"
activity="$package/com.example.momentum.MainActivity"
adb -s "$device" shell am start -W -n "$activity" | tee "$out/launch.log"
if grep -q '^Status: timeout[[:space:]]*$' "$out/launch.log"; then
  # Activity Manager can stop waiting before a loaded emulator draws the app.
  printf 'Waiting for the Android activity to display its first frame.\n'
  deadline=$((SECONDS + 60))
  until adb -s "$device" logcat -d -s ActivityTaskManager:I ActivityManager:I \
    | grep -F "Displayed $activity"; do
    if (( SECONDS >= deadline )); then
      printf '::error::The Android activity did not display a first frame in time.\n' >&2
      exit 1
    fi
    sleep 2
  done
else
  grep -q '^Status: ok[[:space:]]*$' "$out/launch.log"
fi
adb -s "$device" shell pidof "$package"
adb -s "$device" shell dumpsys meminfo "$package" | awk '/TOTAL PSS/' | tee "$out/startup-memory.txt"

result=0

run_suite() {
  local suite=$1 target=$2 attempt report log host_port drive_status
  local -a install_options=()
  shift 2
  if [[ $suite == microphone ]]; then
    install_options=(-g)
  fi

  bash tool/ci/build_android_apk.sh --keep-central-fallback --no-pub --debug --flavor safe \
    --target-platform android-x64 --target "$target" "$@" | tee "$out/$suite-build.log" || return 1
  check_apk || return 1

  for attempt in 1 2; do
    report=$suite
    if (( attempt == 2 )); then
      report="$suite-retry"
    fi
    log="$out/$report.log"
    printf 'Running Android suite %s\n' "$report"
    clear_safe_install || return 1
    adb -s "$device" install -r "${install_options[@]}" "$apk" || return 1
    host_port=$(python3 - <<'PY'
import socket

with socket.socket() as listener:
    listener.bind(('127.0.0.1', 0))
    print(listener.getsockname()[1])
PY
    ) || return 1
    # Flutter drive does not require the DDS golden-comparator stream.
    if FLUTTER_TEST_OUTPUTS_DIR="$out/$suite" timeout --kill-after=10s 3m \
      flutter drive --no-pub --debug -d "$device" --flavor safe \
      --driver integration_test/voice_assistant/driver.dart --target "$target" \
      --use-application-binary "$apk" --screenshot "$out" \
      --no-dds --host-vmservice-port="$host_port" 2>&1 | redact_vm_service | tee "$log"; then
      return 0
    else
      drive_status=${PIPESTATUS[0]}
    fi
    adb -s "$device" logcat -d -t 3000 | redact_vm_service > "$out/$report-logcat.txt" || true
    adb -s "$device" exec-out screencap -p > "$out/$report-failure.png" || true
    # Retry the VM service attach only. A driver or test failure remains a failure.
    if (( attempt == 2 || drive_status != 124 )) ||
      ! grep -Fq 'Exception attempting to connect to the VM Service: SocketException: Connection refused' "$log" ||
      grep -Fq 'VMServiceFlutterDriver: Connected to Flutter application.' "$log"; then
      return 1
    fi
    printf '::warning::Flutter could not attach to the Dart VM service for %s. Retrying on a fresh install.\n' "$suite"
  done
}

run_and_record() {
  if ! run_suite "$@"; then
    printf '::error::Android suite %s failed. See %s/%s*.log.\n' "$1" "$out" "$1"
    result=1
  fi
}

if [[ ${RUN_MIC_LIFECYCLE:-false} == true ]]; then
  run_and_record microphone integration_test/voice_assistant/voice_assistant_lifecycle_test.dart
fi

run_and_record magic-todo integration_test/magic_todo_journey_test.dart
run_and_record journey-persistence integration_test/journey_persistence_test.dart
run_and_record android-secure-credentials integration_test/android_secure_credential_test.dart \
  --dart-define=MOMENTUM_TEST_ANDROID_CREDENTIALS=true
run_and_record voice integration_test/voice_assistant/voice_assistant_integration_test.dart
exit "$result"
