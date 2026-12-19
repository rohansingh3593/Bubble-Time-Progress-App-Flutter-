#!/usr/bin/env bash
set -euo pipefail

device=${1:?Pass the disposable emulator serial}
avd=${2:?Pass the disposable AVD name}
sequence=${3:?Pass consecutive or direct}
artifacts=${4:?Pass the directory containing QA APKs}
cert=${5:?Pass the disposable signer SHA-256 fingerprint}
package=com.example.momentum.upgrade

[[ "$device" =~ ^emulator-[0-9]+$ && "$avd" =~ ^MomentumUpgrade[A-Za-z0-9_-]*$ ]]
[[ "$(adb -s "$device" emu avd name | head -n 1 | tr -d '\r')" == "$avd" ]]
[[ "$(adb -s "$device" shell getprop sys.boot_completed | tr -d '\r')" == 1 ]]
if adb -s "$device" shell pm list packages "$package" | grep -Fq "package:$package"; then
  echo 'The upgrade matrix requires a fresh disposable AVD.' >&2
  exit 1
fi

case "$sequence" in
  consecutive) stages=(A B C) ;;
  direct) stages=(A C) ;;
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
if [[ ! -x "$aapt" || ! -x "$apksigner" ]]; then
  echo "Install Android SDK Build Tools $build_tools_version for upgrade QA." >&2
  exit 1
fi

for stage in "${stages[@]}"; do
  case "$stage" in A) code=101 ;; B) code=102 ;; C) code=103 ;; esac
  apk="$artifacts/$stage.apk"
  "$python_command" tool/ci/verify_apk.py "$apk" "$aapt" --upgrade \
    --build-name "0.0.$code" --build-number "$code" \
    --apksigner "$apksigner" --signer-sha256 "$cert"

  if [[ "$stage" == A ]]; then
    adb -s "$device" install "$apk"
  else
    adb -s "$device" install -r "$apk"
  fi
  adb -s "$device" shell am force-stop "$package"
  launch=$(adb -s "$device" shell am start -W -n "$package/com.example.momentum.MainActivity")
  echo "$launch"
  # Android can time out waiting for a frame on a loaded emulator. The fixture
  # still has to report its completed checks from the new process below.
  grep -Eq '^Status: (ok|timeout)[[:space:]]*$' <<< "$launch"
  package_details=$(adb -s "$device" shell dumpsys package "$package")
  grep -Fq "versionCode=$code " <<< "$package_details"
  first_install=$(sed -n 's/.*firstInstallTime=//p' <<< "$package_details" | head -n 1)
  [[ -n "$first_install" ]]
  if [[ "$stage" == A ]]; then
    install_baseline=$first_install
  else
    [[ "$first_install" == "$install_baseline" ]]
  fi

  receipt="MOMENTUM_UPGRADE_FIXTURE $stage PASS"
  for _ in {1..45}; do
    pid=$(adb -s "$device" shell pidof "$package" | tr -d '\r' || true)
    if [[ "$pid" =~ ^[0-9]+$ ]] &&
      adb -s "$device" logcat -d --pid="$pid" -s flutter:I | grep -F "$receipt"; then
      break
    fi
    sleep 2
  done
  [[ "$pid" =~ ^[0-9]+$ ]]
  adb -s "$device" logcat -d --pid="$pid" -s flutter:I | grep -F "$receipt"
done
