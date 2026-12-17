#!/usr/bin/env bash
set -euo pipefail

case "$1" in
  actionlint)
    repo=rhysd/actionlint
    version=1.7.12
    archive=actionlint_${version}_linux_amd64.tar.gz
    checksum=8aca8db96f1b94770f1b0d72b6dddcb1ebb8123cb3712530b08cc387b349a3d8
    ;;
  gitleaks)
    repo=gitleaks/gitleaks
    version=8.30.1
    archive=gitleaks_${version}_linux_x64.tar.gz
    checksum=551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb
    ;;
  osv-scanner)
    repo=google/osv-scanner
    version=2.8.0
    archive=osv-scanner_linux_amd64
    checksum=8ef2f8645e489d8801cfa658c6e7baca2a51e8972170a09e80bedd4ccb768494
    ;;
  *) echo 'Unknown CI tool' >&2; exit 2 ;;
esac

directory=$(mktemp -d)
trap 'rm -rf "$directory"' EXIT
curl --fail --silent --show-error --location --max-time 120 \
  "https://github.com/$repo/releases/download/v$version/$archive" -o "$directory/$archive"
echo "$checksum  $directory/$archive" | sha256sum --check --status
if [[ $archive == *.tar.gz ]]; then
  tar -xzf "$directory/$archive" -C "$directory" "$1"
  archive=$1
fi
install "$directory/$archive" "${RUNNER_TEMP:?}/$1"
