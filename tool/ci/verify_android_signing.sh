#!/usr/bin/env bash

# Source from the signing step so the keystore stays available until that step exits.
prepare_android_signing() {
  if [[ -z ${MOMENTUM_KEYSTORE_BASE64:-} || -z ${MOMENTUM_KEYSTORE_PASSWORD:-} ||
        -z ${MOMENTUM_KEY_ALIAS:-} || -z ${MOMENTUM_KEY_PASSWORD:-} ||
        -z ${MOMENTUM_KEYSTORE_TYPE:-} || -z ${RUNNER_TEMP:-} ]]; then
    echo 'Required Android signing configuration is missing.' >&2
    return 1
  fi
  case "$MOMENTUM_KEYSTORE_TYPE" in
    PKCS12|JKS) ;;
    *) echo 'Configure a PKCS12 or JKS Android keystore.' >&2; return 1 ;;
  esac
  if [[ ! ${MOMENTUM_RELEASE_CERT_SHA256:-} =~ ^[a-fA-F0-9]{64}$ ]]; then
    echo 'Configure the approved SHA-256 signing certificate fingerprint.' >&2
    return 1
  fi

  local encoded_keystore=$MOMENTUM_KEYSTORE_BASE64
  unset MOMENTUM_KEYSTORE_BASE64
  local keystore_path
  if ! keystore_path=$(umask 077 && mktemp "$RUNNER_TEMP/android-signing.XXXXXX"); then
    echo 'Could not prepare temporary Android signing storage.' >&2
    return 1
  fi
  # The trap runs after this function returns, so capture the escaped path now.
  # shellcheck disable=SC2064
  trap "$(printf 'rm -f -- %q' "$keystore_path")" EXIT

  if ! printf '%s' "$encoded_keystore" | base64 --decode > "$keystore_path" 2>/dev/null; then
    echo 'Could not decode the Android signing keystore.' >&2
    return 1
  fi
  unset encoded_keystore

  local verifier_dir status=0
  verifier_dir=$(dirname -- "${BASH_SOURCE[0]}")
  MOMENTUM_KEYSTORE_PATH="$keystore_path" java "$verifier_dir/VerifyAndroidSigning.java" \
    >/dev/null 2>&1 || status=$?
  case "$status" in
    0) export MOMENTUM_KEYSTORE_PATH=$keystore_path ;;
    2) echo 'Android signing certificate does not match the approved fingerprint.' >&2; return 1 ;;
    3) echo 'Android debug certificates are prohibited for production signing.' >&2; return 1 ;;
    *) echo 'Android signing credentials could not open the configured private key.' >&2; return 1 ;;
  esac
}

sign_aligned_android_apk() {
  local apksigner=$1 aligned=$2 signed=$3
  prepare_android_signing || return 1
  if ! "$apksigner" sign --ks "$MOMENTUM_KEYSTORE_PATH" --ks-type "$MOMENTUM_KEYSTORE_TYPE" \
      --ks-key-alias "$MOMENTUM_KEY_ALIAS" --ks-pass env:MOMENTUM_KEYSTORE_PASSWORD \
      --key-pass env:MOMENTUM_KEY_PASSWORD --v4-signing-enabled false \
      --out "$signed" "$aligned" >/dev/null 2>&1; then
    echo 'Android APK signing failed.' >&2
    return 1
  fi
}
