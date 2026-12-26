#!/usr/bin/env bash
# Run only inside the approved signing job against the reserved build digest.
set +x
set -euo pipefail
umask 077
reject() { printf '%s\n' 'Play upload signing or verification failed.' >&2; exit 1; }
[[ $# == 3 ]] || reject
[[ -f $1 && ! -L $1 && ! -e $2 && ! -L $2 && $3 =~ ^[a-fA-F0-9]{64}$ ]] || reject
[[ -n ${PLAY_UPLOAD_KEYSTORE_PATH:-} && -f $PLAY_UPLOAD_KEYSTORE_PATH &&
   -n ${PLAY_UPLOAD_KEYSTORE_PASSWORD:-} && -n ${PLAY_UPLOAD_KEY_PASSWORD:-} &&
   -n ${PLAY_UPLOAD_KEY_ALIAS:-} && $PLAY_UPLOAD_KEY_ALIAS != -* &&
   ${PLAY_UPLOAD_SHA256:-} =~ ^[A-Fa-f0-9]{64}$ &&
   ${PLAY_APP_SIGNING_SHA256:-} =~ ^[A-Fa-f0-9]{64}$ &&
   ${PLAY_UPLOAD_SHA256,,} != "${PLAY_APP_SIGNING_SHA256,,}" ]] || reject

work=$(mktemp -d -- "$(dirname -- "$2")/.play-sign.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
cp -- "$1" "$work/input.aab"
digest=$(sha256sum < "$work/input.aab")
[[ ${digest%% *} == "${3,,}" ]] || reject
verifier=$(dirname -- "${BASH_SOURCE[0]}")/VerifyPlayJar.java
java "$verifier" "$work/input.aab" >/dev/null 2>&1 || reject
signer=(jarsigner)
if ! command -v jarsigner >/dev/null; then
  signer=(java -m jdk.jartool/sun.security.tools.jarsigner.Main)
fi
"${signer[@]}" -keystore "$PLAY_UPLOAD_KEYSTORE_PATH" \
  -storepass:env PLAY_UPLOAD_KEYSTORE_PASSWORD -keypass:env PLAY_UPLOAD_KEY_PASSWORD \
  -sigfile UPLOAD -digestalg SHA-256 -signedjar "$work/output.aab" \
  "$work/input.aab" "$PLAY_UPLOAD_KEY_ALIAS" >/dev/null 2>&1 || reject
unset PLAY_UPLOAD_KEYSTORE_PASSWORD PLAY_UPLOAD_KEY_PASSWORD PLAY_UPLOAD_KEY_ALIAS PLAY_UPLOAD_KEYSTORE_PATH
java "$verifier" "$work/input.aab" "$work/output.aab" >/dev/null 2>&1 || reject
# Publish only a verified, complete file. An existing destination is never replaced.
ln -T -- "$work/output.aab" "$2" || reject
