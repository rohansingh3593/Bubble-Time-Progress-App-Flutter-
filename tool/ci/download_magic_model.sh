#!/usr/bin/env bash
set -euo pipefail

url=$1
checksum=$2
model=$3
partial="$model.part"

verified() {
  [[ -f $1 ]] && printf '%s  %s\n' "$checksum" "$1" | sha256sum --check --status
}

if verified "$model"; then
  exit 0
fi

for attempt in 1 2 3; do
  # Start from the pinned URL on every attempt to get a fresh CDN redirect.
  if http_status=$(curl --fail --silent --show-error --location \
    --proto-redir '=https' --connect-timeout 30 --max-time 360 \
    --continue-at - --output "$partial" --write-out '%{http_code}' "$url"); then
    if verified "$partial"; then
      mv -f -- "$partial" "$model"
      exit 0
    fi
    rm -f -- "$partial"
    echo 'Downloaded Magic Todo fixture failed SHA-256 verification.' >&2
    exit 1
  else
    curl_status=$?
  fi

  case "$curl_status:$http_status" in
    33:*|22:416)
      # The server rejected the range. Restart the partial file on the next attempt.
      rm -f -- "$partial"
      ;;
    5:*|6:*|7:*|18:*|28:*|52:*|55:*|56:*|92:*|22:408|22:429|22:500|22:502|22:503|22:504)
      ;;
    *) exit "$curl_status" ;;
  esac
  if (( attempt == 3 )); then
    exit "$curl_status"
  fi

  echo "Magic Todo fixture download interrupted (curl $curl_status, HTTP $http_status). Retrying." >&2
  sleep "$((attempt * 10))"
done
