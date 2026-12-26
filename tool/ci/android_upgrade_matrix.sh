#!/usr/bin/env bash
set -euo pipefail

device=${1:?Pass the disposable emulator serial}
avd=${2:?Pass the disposable AVD name}
sequence=${3:?Pass consecutive or direct-offline}
artifacts=${4:?Pass the directory containing QA APKs}
cert=${5:?Pass the disposable signer SHA-256 fingerprint}
report=${6:?Pass a path for the synthetic QA receipt}
commit=${7:?Pass the build source commit SHA}
package=com.example.momentum.upgrade

if [[ "${MOMENTUM_DISPOSABLE_UPGRADE_QA:-}" != 1 ]]; then
  echo 'Explicit disposable emulator authorization is required.' >&2
  exit 1
fi
[[ "$device" =~ ^emulator-[0-9]+$ && "$avd" =~ ^MomentumUpgrade[A-Za-z0-9_-]*$ ]]
[[ "$commit" =~ ^[0-9a-f]{40}$ ]]
[[ "$(git rev-parse HEAD)" == "$commit" ]]
source_state=checkout
if [[ -n "$(git status --porcelain --untracked-files=all -- android lib pubspec.yaml pubspec.lock tool/ci)" ]]; then
  source_state=working-tree
fi
[[ "$(adb -s "$device" emu avd name | head -n 1 | tr -d '\r')" == "$avd" ]]
[[ "$(adb -s "$device" shell getprop sys.boot_completed | tr -d '\r')" == 1 ]]
api_level=$(adb -s "$device" shell getprop ro.build.version.sdk | tr -d '\r')
[[ "$api_level" =~ ^[0-9]+$ ]]
packages=$(adb -s "$device" shell pm list packages com.example.momentum | tr -d '\r')
if grep -Fxq -e "package:$package" -e 'package:com.example.momentum' <<< "$packages"; then
  echo 'The upgrade matrix requires a fresh disposable AVD.' >&2
  exit 1
fi

case "$sequence" in
  consecutive) stages=(A B C) ;;
  direct-offline) stages=(A C) ;;
  *) echo 'Invalid upgrade sequence.' >&2; exit 1 ;;
esac

build_tools_version=${ANDROID_BUILD_TOOLS:-36.0.0}
sdk_tools="$ANDROID_HOME/build-tools/$build_tools_version"
aapt="$sdk_tools/aapt"
apksigner="$sdk_tools/apksigner"
python_command=python3
if [[ -f "$aapt.exe" ]]; then
  aapt+=.exe
  apksigner+=.bat
  python_command=python
fi
if [[ ! -f "$aapt" || ! -f "$apksigner" ]]; then
  echo "Install Android SDK Build Tools $build_tools_version for upgrade QA." >&2
  exit 1
fi

mkdir -p "$(dirname "$report")"
[[ ! -e "$report" ]] || { echo 'Use a new path for the upgrade receipt.' >&2; exit 1; }
checks=$(mktemp)
finish_run() {
  local status=$?
  if [[ "$status" != 0 && ! -e "$report" ]]; then
    "$python_command" tool/ci/android_upgrade_receipt.py failure "$checks" \
      "$sequence" "$commit" "$source_state" "$report" || true
  fi
  rm -f -- "$checks"
  exit "$status"
}
trap finish_run EXIT
declare -A codes=( [A]=101 [B]=102 [C]=103 )
apk_mode=(--upgrade)
if [[ "${MOMENTUM_QA_EMULATOR_ONLY:-}" == 1 ]]; then
  apk_mode+=(--upgrade-emulator-only)
fi
wrong_signer=
if [[ "$sequence" == consecutive ]]; then
  wrong_signer=${MOMENTUM_QA_WRONG_SIGNER_SHA256:-}
fi
# Verify every input before an installation or emulator setting changes.
for stage in "${stages[@]}"; do
  "$python_command" tool/ci/verify_apk.py "$artifacts/$stage.apk" "$aapt" "${apk_mode[@]}" \
    --build-name "0.0.${codes[$stage]}" --build-number "${codes[$stage]}" \
    --apksigner "$apksigner" --signer-sha256 "$cert"
done
if [[ -n "$wrong_signer" ]]; then
  [[ "${wrong_signer,,}" != "${cert,,}" ]]
  "$python_command" tool/ci/verify_apk.py "$artifacts/C-incompatible.apk" "$aapt" "${apk_mode[@]}" \
    --build-name "0.0.103" --build-number 103 \
    --apksigner "$apksigner" --signer-sha256 "$wrong_signer"
fi

launch_and_verify() {
  local stage=$1 boot=$2 launch pid previous_pid log marker line
  previous_pid=$(adb -s "$device" shell pidof "$package" | tr -d '\r' || true)
  adb -s "$device" shell am force-stop "$package"
  launch=$(adb -s "$device" shell am start -W -n "$package/com.example.momentum.MainActivity")
  echo "$launch"
  # Android can time out waiting for a frame on a loaded emulator. The fixture
  # still has to report its completed checks from the new process below.
  grep -Eq '^Status: (ok|timeout)[[:space:]]*$' <<< "$launch"

  marker="MOMENTUM_UPGRADE_FIXTURE $stage PASS "
  for _ in {1..45}; do
    pid=$(adb -s "$device" shell pidof "$package" | tr -d '\r' || true)
    if [[ "$pid" =~ ^[0-9]+$ && "$pid" != "$previous_pid" ]]; then
      log=$(adb -s "$device" logcat -d --pid="$pid" -s flutter:I)
      line=$(grep -F "$marker" <<< "$log" | tail -n 1 || true)
      if [[ -n "$line" ]]; then
        printf '%s\n' "${line#*"$marker"}" |
          "$python_command" tool/ci/android_upgrade_receipt.py record "$checks" "$stage" "$boot" "$artifacts/$stage.apk"
        return
      fi
    fi
    sleep 2
  done
  echo "No valid fixture receipt for stage $stage cold launch $boot." >&2
  return 1
}

assert_offline() {
  local connectivity
  connectivity=$(adb -s "$device" shell dumpsys connectivity | tr -d '\r')
  grep -Eq '^[[:space:]]*Active default network: (none|null)[[:space:]]*$' <<< "$connectivity"
}

for stage in "${stages[@]}"; do
  apk="$artifacts/$stage.apk"
  if [[ "$stage" == A ]]; then
    adb -s "$device" install "$apk"
  else
    if [[ "$sequence" == direct-offline ]]; then
      adb -s "$device" shell cmd connectivity airplane-mode enable
      adb -s "$device" shell svc wifi disable
      adb -s "$device" shell svc data disable
      for _ in {1..15}; do
        if assert_offline; then break; fi
        sleep 2
      done
      if ! assert_offline; then
        echo 'The disposable emulator still has a default network.' >&2
        exit 1
      fi
    fi
    adb -s "$device" install -r "$apk"
  fi
  package_details=$(adb -s "$device" shell dumpsys package "$package" | tr -d '\r')
  grep -Eq "versionCode=${codes[$stage]}([[:space:]]|$)" <<< "$package_details"
  first_install=$(sed -n 's/.*firstInstallTime=//p' <<< "$package_details" | head -n 1)
  [[ -n "$first_install" ]]
  if [[ "$stage" == A ]]; then
    install_baseline=$first_install
    launch_and_verify "$stage" 1
  else
    [[ "$first_install" == "$install_baseline" ]]
    for boot in 1 2 3; do
      launch_and_verify "$stage" "$boot"
    done
    if [[ "$stage" == B && -n "$wrong_signer" ]]; then
      if rejected=$(adb -s "$device" install -r "$artifacts/C-incompatible.apk" 2>&1); then
        echo 'Android accepted the isolated APK with a different signing certificate.' >&2
        exit 1
      fi
      grep -Fq 'INSTALL_FAILED_UPDATE_INCOMPATIBLE' <<< "$rejected"
      package_details=$(adb -s "$device" shell dumpsys package "$package" | tr -d '\r')
      grep -Eq 'versionCode=102([[:space:]]|$)' <<< "$package_details"
      [[ "$(sed -n 's/.*firstInstallTime=//p' <<< "$package_details" | head -n 1)" == "$install_baseline" ]]
      launch_and_verify "$stage" 4
    fi
    if [[ "$sequence" == direct-offline ]] && ! assert_offline; then
      echo 'The disposable emulator regained a network during the offline upgrade.' >&2
      exit 1
    fi
  fi
done

"$python_command" tool/ci/android_upgrade_receipt.py finish "$checks" "$sequence" "$commit" "$cert" "$report" \
  --source-state "$source_state" --android-api "$api_level" --wrong-signer "$wrong_signer"
