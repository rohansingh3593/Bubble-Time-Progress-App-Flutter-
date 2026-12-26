#!/usr/bin/env bash
# Independent, non-distributable keys. No environment secrets are read.
set -euo pipefail
[[ "$MOMENTUM_PLAY_MODE" == disposable && "$MOMENTUM_PLAY_APPLICATION_ID" == org.momentumqa.playfixture ]]
umask 077
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
export PLAY_UPLOAD_KEYSTORE_PATH="$work/upload.p12" PLAY_UPLOAD_KEY_ALIAS=upload
PLAY_UPLOAD_KEYSTORE_PASSWORD=$(openssl rand -hex 24)
export PLAY_UPLOAD_KEYSTORE_PASSWORD PLAY_UPLOAD_KEY_PASSWORD="$PLAY_UPLOAD_KEYSTORE_PASSWORD"
for key in upload device; do
  keytool -genkeypair -alias "$key" -keystore "$work/$key.p12" -storetype PKCS12 \
    -storepass:env PLAY_UPLOAD_KEYSTORE_PASSWORD -keypass:env PLAY_UPLOAD_KEY_PASSWORD \
    -keyalg RSA -keysize 3072 -validity 7 -dname "CN=Temporary $key fixture" -noprompt
done
fingerprint() {
  keytool -exportcert -alias "$1" -keystore "$work/$1.p12" -storepass:env PLAY_UPLOAD_KEYSTORE_PASSWORD \
    | sha256sum | cut -d' ' -f1
}
PLAY_UPLOAD_SHA256=$(fingerprint upload)
PLAY_APP_SIGNING_SHA256=$(fingerprint device)
export PLAY_UPLOAD_SHA256 PLAY_APP_SIGNING_SHA256
bash tool/ci/sign_play_bundle.sh "$1" "$work/disposable.aab" "$(sha256sum "$1" | cut -d' ' -f1)"
unset PLAY_UPLOAD_KEYSTORE_PATH PLAY_UPLOAD_KEY_ALIAS PLAY_UPLOAD_KEY_PASSWORD PLAY_UPLOAD_KEYSTORE_PASSWORD
bash tool/ci/check_play_bundle.sh "$work/disposable.aab" "$2" splits
