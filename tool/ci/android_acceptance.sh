#!/usr/bin/env bash
set -euo pipefail

device=emulator-5554
package=com.example.momentum.dev
# Only this ephemeral hosted job may reset the development package.
if [[ ${GITHUB_ACTIONS:-} != true || ${RUNNER_ENVIRONMENT:-} != github-hosted ||
      ${GITHUB_JOB:-} != android-acceptance ]]; then
  printf '::error::Android acceptance requires the disposable GitHub-hosted emulator job.\n' >&2
  exit 1
fi
play=${MOMENTUM_PLAY_APPLICATION_ID:-}
if [[ -n $play && ( ! $play =~ ^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$ || $play == "$package" ) ]]; then
  printf '::error::Invalid or colliding Play application ID.\n' >&2
  exit 1
fi

device_transport() {
  adb devices -l | tr -d '\r' | awk -v serial="$device" '
    NR == 1 && /^List of devices attached/ {next}
    NF {
      if ($1 != serial || $2 != "device" || $NF !~ /^transport_id:[1-9][0-9]*$/) exit 1
      count++
      sub(/^transport_id:/, "", $NF)
      print $NF
    }
    END {if (count != 1) exit 1}'
}
transport=$(device_transport)
qa_adb() { adb -t "$transport" "$@"; }

guard_device() {
  local current users packages
  current=$(device_transport) || return 1
  [[ $current == "$transport" ]] || return 1
  [[ $(qa_adb shell getprop sys.boot_completed | tr -d '\r') == 1 ]] || return 1
  [[ $(qa_adb shell getprop ro.kernel.qemu | tr -d '\r') == 1 ]] || return 1
  users=$(qa_adb shell pm list users | tr -d '\r') || return 1
  awk '
    /^[[:space:]]*(Users:)?[[:space:]]*$/ {next}
    /^[[:space:]]*UserInfo[{]0:/ {n++; next}
    {exit 1}
    END {if (n != 1) exit 1}' <<< "$users" || return 1
  packages=$(qa_adb shell pm list packages -u --user 0 | tr -d '\r') || return 1
  awk -v dev="$package" -v play="$play" '
    /^package:[A-Za-z0-9_.]+$/ {
      id = substr($0, 9)
      if (++seen[id] > 1) exit 1
      if (id != dev && (id == "com.example.momentum" || index(id, "com.example.momentum.") == 1 ||
          (play != "" && (id == play || index(id, play ".") == 1)))) exit 1
      next
    }
    {exit 1}' <<< "$packages" || return 1
}
guard_device || { printf '::error::Disposable emulator preflight failed.\n' >&2; exit 1; }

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
  sed -u -E -e 's/emulator-[0-9]+/[emulator]/g' -e 's/transport_id:[0-9]+/[transport]/g' \
    -e 's#((https?|wss?)://(127\.0\.0\.1|0\.0\.0\.0|localhost):[0-9]+/)[a-zA-Z0-9_=+%-]+/#\1[redacted]/#g'
}

finish() {
  status=$?
  trap - EXIT
  guard_device || exit 1
  if (( status != 0 )); then
    qa_adb logcat -d -t 3000 -s flutter:I AndroidRuntime:E | redact_vm_service > "$out/logcat.txt" || true
    qa_adb exec-out screencap -p > "$out/failure.png" || true
  fi
  qa_adb shell am force-stop "$package" || true
  exit "$status"
}
clear_safe_install() {
  local installed
  guard_device || return 1
  installed=$(qa_adb shell pm list packages --user 0 "$package" | tr -d '\r') || return 1
  if [[ -n "$installed" ]]; then
    [[ "$installed" == "package:$package" ]] || return 1
    qa_adb uninstall "$package"
  fi
}

check_apk
trap finish EXIT
qa_adb logcat -c
qa_adb install -r "$apk" | redact_vm_service | tee "$out/install.log"
activity="$package/com.example.momentum.MainActivity"
qa_adb shell am start -W -n "$activity" | redact_vm_service | tee "$out/launch.log"
if grep -q '^Status: timeout[[:space:]]*$' "$out/launch.log"; then
  # Activity Manager can stop waiting before a loaded emulator draws the app.
  printf 'Waiting for the Android activity to display its first frame.\n'
  deadline=$((SECONDS + 60))
  until qa_adb logcat -d -s ActivityTaskManager:I ActivityManager:I \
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
qa_adb shell pidof "$package"
qa_adb shell dumpsys meminfo "$package" | awk '/TOTAL PSS/' | tee "$out/startup-memory.txt"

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
    guard_device || return 1
    qa_adb install -r "${install_options[@]}" "$apk" || return 1
    host_port=$(python3 - <<'PY'
import socket

with socket.socket() as listener:
    listener.bind(('127.0.0.1', 0))
    print(listener.getsockname()[1])
PY
    ) || return 1
    # Flutter drive does not require the DDS golden-comparator stream.
    guard_device || return 1
    if FLUTTER_TEST_OUTPUTS_DIR="$out/$suite" timeout --kill-after=10s 3m \
      flutter drive --keep-app-running --no-pub --debug -d "$device" --flavor safe \
      --driver integration_test/voice_assistant/driver.dart --target "$target" \
      --use-application-binary "$apk" --screenshot "$out" \
      --no-dds --host-vmservice-port="$host_port" 2>&1 | redact_vm_service | tee "$log"; then
      guard_device || return 1
      return 0
    else
      drive_status=${PIPESTATUS[0]}
    fi
    guard_device || return 1
    qa_adb logcat -d -t 3000 -s flutter:I AndroidRuntime:E | redact_vm_service > "$out/$report-logcat.txt" || true
    qa_adb exec-out screencap -p > "$out/$report-failure.png" || true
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
run_and_record voice integration_test/voice_assistant/voice_assistant_integration_test.dart
exit "$result"
