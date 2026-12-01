#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/Scripts/download-build-dependency.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
calls=0
failures=2
sleep() { :; }
curl() {
  local request="" output=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      https://*) request="$1"; shift ;;
      --output) output="$2"; shift 2 ;;
      *) shift ;;
    esac
  done
  calls=$((calls + 1))
  [[ -n "$request" && -n "$output" ]] || return 99
  printf '%s\n' "$request" >> "$WORK/requests"
  if (( calls <= failures )); then
    printf 'partial' > "$output"
    return 56
  fi
  printf 'complete' > "$output"
}
url="https://github.com/example/project/releases/download/v1/test.tar.bz2"
download_build_dependency "$url" "$WORK/success"
[[ "$calls" == 3 && "$(cat "$WORK/success")" == complete && ! -e "$WORK/success.part" ]]
[[ "$(sort -u "$WORK/requests" | wc -l | tr -d '[:space:]')" == 3 ]]
calls=0
failures=99
if download_build_dependency "$url" "$WORK/failure"; then
  echo "Unexpected successful download" >&2
  exit 1
fi
[[ "$calls" == 4 && ! -e "$WORK/failure" && ! -e "$WORK/failure.part" ]]
echo "Build dependency download retries and cleanup verified"
