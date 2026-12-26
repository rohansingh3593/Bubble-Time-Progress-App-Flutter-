#!/usr/bin/env bash
# Verify both the archive and its compiled manifest, from the same file.
set -euo pipefail
bundle=${1:?bundle}
out=${2:?report directory}
jar=${RUNNER_TEMP:?}/bundletool-all-1.18.3.jar
if [[ ! -f $jar ]]; then
  curl --proto '=https' --tlsv1.2 --fail --location --retry 3 -o "$jar" \
    https://github.com/google/bundletool/releases/download/1.18.3/bundletool-all-1.18.3.jar
fi
echo "a099cfa1543f55593bc2ed16a70a7c67fe54b1747bb7301f37fdfd6d91028e29  $jar" | sha256sum --check
mkdir -p "$out"
java -jar "$jar" version
java -jar "$jar" validate --bundle="$bundle"
java -jar "$jar" dump manifest --bundle="$bundle" --module=base > "$out/manifest.xml"
extra=()
case "$MOMENTUM_PLAY_MODE" in
  disposable) extra+=(--disposable) ;;
  confirmed) ;;
  *) exit 1 ;;
esac
python3 tool/ci/verify_play_bundle.py --aab "$bundle" --manifest "$out/manifest.xml" \
  --package "$MOMENTUM_PLAY_APPLICATION_ID" --version "$MOMENTUM_RELEASE_VERSION_NAME" \
  --code "$MOMENTUM_RELEASE_VERSION_CODE" --commit "$MOMENTUM_RELEASE_COMMIT" "${extra[@]}" \
  | tee "$out/bundle.json"
if [[ ${3:-} == splits ]]; then
  bash tool/ci/play_splits.sh "$bundle" "$jar" "$out"
fi
