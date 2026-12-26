#!/usr/bin/env bash
# No signing secrets belong on the build runner.
set -euo pipefail
out=${1:?output directory}
[[ -z ${PLAY_UPLOAD_KEYSTORE_PASSWORD:-} && -z ${ANDROID_RELEASE_KEYSTORE_BASE64:-} ]]
[[ $(git rev-parse HEAD) == "$MOMENTUM_RELEASE_COMMIT" ]]
git diff --quiet HEAD -- lib android pubspec.yaml pubspec.lock assets
defines=()
case "$MOMENTUM_PLAY_MODE" in
  disposable) [[ "$MOMENTUM_PLAY_APPLICATION_ID" == org.momentumqa.playfixture ]] ;;
  confirmed)
    [[ "$MOMENTUM_PRIVACY_URL" =~ ^https://[a-zA-Z0-9.-]+/[^[:space:]]+$ ]]
    [[ "$MOMENTUM_SUPPORT_EMAIL" =~ ^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$ && -n $MOMENTUM_PUBLISHER ]]
    for name in MOMENTUM_PRIVACY_URL MOMENTUM_SUPPORT_EMAIL MOMENTUM_PUBLISHER; do
      defines+=("--dart-define=$name=${!name}")
    done ;;
  *) exit 1 ;;
esac
bash tool/ci/install_android_ndk.sh
python3 tool/prepare_voice_model.py
bash tool/ci/build_android_apk.sh --appbundle --flavor play --release --target lib/main.dart \
  --build-name "$MOMENTUM_RELEASE_VERSION_NAME" --build-number "$MOMENTUM_RELEASE_VERSION_CODE" \
  --target-platform android-arm,android-arm64,android-x64 "${defines[@]}"
git diff --exit-code HEAD -- pubspec.lock pubspec.yaml lib android assets
shopt -s nullglob
bundles=(build/app/outputs/bundle/playRelease/*.aab)
[[ ${#bundles[@]} == 1 ]]
mkdir -p "$out"
cp -- "${bundles[0]}" "$out/unsigned.aab"
sha256sum "$out/unsigned.aab"
