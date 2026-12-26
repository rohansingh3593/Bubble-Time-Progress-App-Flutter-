#!/usr/bin/env bash
set -euo pipefail

sdk=${ANDROID_HOME:?ANDROID_HOME must point to the Android SDK}
version=$(sed -n 's/^momentum\.ndkVersion=//p' android/gradle.properties)
if [[ ! $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo 'Expected one valid momentum.ndkVersion in android/gradle.properties' >&2
  exit 1
fi

ndk="$sdk/ndk/$version"
ndk_is_ready() {
  [[ -x "$ndk/toolchains/llvm/prebuilt/linux-x86_64/bin/clang" ]] &&
    grep -Fxq "Pkg.Revision = $version" "$ndk/source.properties"
}

if ndk_is_ready; then
  echo "Android NDK $version is already installed."
  exit 0
fi

sdkmanager="$sdk/cmdline-tools/latest/bin/sdkmanager"
for attempt in 1 2 3; do
  echo "Installing Android NDK $version (attempt $attempt of 3)."
  if "$sdkmanager" --sdk_root="$sdk" --install "ndk;$version" </dev/null && ndk_is_ready; then
    exit 0
  fi
  if (( attempt < 3 )); then
    sleep "$((attempt * 5))"
  fi
done

echo "Android NDK $version could not be installed and verified after 3 attempts." >&2
exit 1
