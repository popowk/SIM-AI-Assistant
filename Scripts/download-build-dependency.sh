#!/usr/bin/env bash
# Source this helper in build scripts. Do not reuse expired release redirects.
download_build_dependency() {
  local url="$1" output="$2" request attempt rc=1
  for attempt in 1 2 3 4; do
    request="$url"
    case "$url" in
      https://github.com/*/releases/download/*)
        # A fresh request obtains a new signed asset redirect on every attempt.
        request="$url?simai_build_retry=$(date +%s)-$$-$attempt"
        ;;
    esac
    rm -f "$output.part"
    if curl --fail --location --silent --show-error --proto '=https' --proto-redir '=https' \
        --header 'Cache-Control: no-cache' --connect-timeout 20 --max-time 120 \
        "$request" --output "$output.part" && test -s "$output.part"; then
      mv -f "$output.part" "$output"
      return 0
    else
      rc=$?
    fi
    rm -f "$output.part"
    echo "Dependency download failed (attempt $attempt/4, status $rc): $(basename "$output")" >&2
    if [[ "$attempt" != 4 ]]; then sleep "$((attempt * 2))"; fi
  done
  return "$rc"
}
