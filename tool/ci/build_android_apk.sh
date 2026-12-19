#!/usr/bin/env bash
set -euo pipefail

log=$(mktemp)
trap 'rm -f -- "$log"' EXIT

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

  delay=$((30 << (attempt - 1)))
  echo "Gradle dependency download was rate limited (HTTP 429). Retrying in ${delay}s."
  sleep "$delay"
done
