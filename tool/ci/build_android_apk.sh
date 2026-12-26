#!/usr/bin/env bash
set -euo pipefail

artifact=apk
if [[ ${1:-} == --appbundle ]]; then
  artifact=appbundle
  shift
fi
keep_central_fallback=false
if [[ ${1:-} == --keep-central-fallback ]]; then
  keep_central_fallback=true
  shift
fi

log=$(mktemp)
init_script=
allow_central_fallback=true
trap 'rm -f -- "$log" ${init_script:+"$init_script"}' EXIT

maven_central_reported_missing_pom() {
  awk '
    /Could not find [^[:space:]]+:[^[:space:]]+:[^[:space:]]+[[:space:]]*$/ { state = 1; next }
    state == 1 && /Searched in the following locations:/ { state = 2; next }
    state == 2 && /^[[:space:]]*-[[:space:]]/ {
      if ($0 ~ /^[[:space:]]*-[[:space:]]+https:\/\/repo\.maven\.apache\.org\/maven2\/[^[:space:]]+\.pom[[:space:]]*$/) {
        found = 1
        exit
      }
      next
    }
    { state = 0 }
    END { exit !found }
  ' "$log"
}

fallback_cannot_resolve_flutter_plugin() {
  grep -Eq 'flutter_tools[/\\]gradle[/\\]build\.gradle\.kts' "$log" &&
    grep -Fq "Plugin [id: 'org.gradle.kotlin.kotlin-dsl'," "$log" &&
    grep -Fq "could not resolve plugin artifact 'org.gradle.kotlin.kotlin-dsl:org.gradle.kotlin.kotlin-dsl.gradle.plugin:" "$log" &&
    grep -Fq 'https://repo1.maven.org/maven2' "$log"
}

for attempt in 1 2 3 4; do
  if flutter build "$artifact" "$@" 2>&1 | tee "$log"; then
    # The disposable acceptance runner may build more APKs in its test step.
    if [[ "$keep_central_fallback" == true ]]; then
      init_script=
    fi
    exit 0
  else
    status=("${PIPESTATUS[@]}")
  fi
  if (( status[1] != 0 )); then
    exit "${status[1]}"
  fi
  if (( attempt == 4 )); then
    exit "${status[0]}"
  fi

  if [[ -n "$init_script" ]] && fallback_cannot_resolve_flutter_plugin; then
    rm -f -- "$init_script"
    init_script=
    allow_central_fallback=false
    retry_reason='The alternate Maven Central endpoint could not resolve the Flutter Kotlin DSL plugin. Restoring the default repositories.'
  elif grep -Fq 'Received status code 429' "$log"; then
    retry_reason='Gradle dependency download was rate limited (HTTP 429).'
  elif [[ -z "$init_script" ]] && maven_central_reported_missing_pom; then
    retry_reason='Gradle could not find a dependency POM at Maven Central.'
  else
    exit "${status[0]}"
  fi

  if [[ "$allow_central_fallback" == true && -z "$init_script" ]] &&
    grep -Fq 'https://repo.maven.apache.org/maven2/' "$log"; then
    init_dir="${GRADLE_USER_HOME:-$HOME/.gradle}/init.d"
    mkdir -p "$init_dir"
    init_script=$(mktemp "$init_dir/momentum-central-XXXXXXXX.init.gradle")
    cp -- "$(dirname -- "${BASH_SOURCE[0]}")/build_android_apk.init.gradle" "$init_script"
    echo 'Switching Maven Central dependency resolution to its alternate HTTPS endpoint for this build.'
  fi

  delay=$((30 << (attempt - 1)))
  echo "$retry_reason Retrying in ${delay}s."
  sleep "$delay"
done
