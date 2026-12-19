#!/usr/bin/env bash
set -euo pipefail

log=$(mktemp)
init_script=
trap 'rm -f -- "$log" ${init_script:+"$init_script"}' EXIT

for attempt in 1 2 3 4; do
  if flutter build apk "$@" 2>&1 | tee "$log"; then
    exit 0
  else
    status=("${PIPESTATUS[@]}")
  fi
  if (( status[1] != 0 )); then
    exit "${status[1]}"
  fi
  if (( attempt == 4 )) || ! grep -Fq 'Received status code 429' "$log"; then
    exit "${status[0]}"
  fi

  if [[ -z "$init_script" ]] && grep -Fq 'https://repo.maven.apache.org/maven2/' "$log"; then
    init_dir="${GRADLE_USER_HOME:-$HOME/.gradle}/init.d"
    mkdir -p "$init_dir"
    init_script=$(mktemp "$init_dir/momentum-central-XXXXXXXX.init.gradle")
    cp -- "$(dirname -- "${BASH_SOURCE[0]}")/build_android_apk.init.gradle" "$init_script"
    echo 'Switching Maven Central dependency resolution to its alternate HTTPS endpoint for this build.'
  fi

  delay=$((30 << (attempt - 1)))
  echo "Gradle dependency download was rate limited (HTTP 429). Retrying in ${delay}s."
  sleep "$delay"
done
