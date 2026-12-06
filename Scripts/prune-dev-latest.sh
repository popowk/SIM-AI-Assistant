#!/usr/bin/env bash
# Publish one explicitly selected rolling channel. Never remove assets in the other channel.
set -euo pipefail
repo="${GITHUB_REPOSITORY:?}"
sha="${GITHUB_SHA:?}"
channel="${SIMAI_RELEASE_TAG:-dev-latest}"
case "$channel" in
  dev-latest) prerelease=true; latest=false; label="测试版" ;;
  stable-latest) prerelease=false; latest=true; label="正式版" ;;
  *) echo "Invalid release channel"; exit 1 ;;
esac
: "${GH_TOKEN:?}" "${MAC_VERSION:?}" "${ANDROID_VERSION:?}" "${MAC_PACKAGE:?}" "${ANDROID_PACKAGE:?}"
[[ "$MAC_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$ANDROID_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
[[ "$MAC_PACKAGE" == "SIM-AI-Assistant-v$MAC_VERSION-macos-arm64.zip" ]]
[[ "$ANDROID_PACKAGE" == "SIMAI-Companion-v$ANDROID_VERSION-debug.apk" ]]
current_main() { [[ "$(gh api "repos/$repo/git/ref/heads/main" --jq '.object.sha')" == "$sha" ]]; }
current_main || { echo "Skip stale build"; exit 0; }
files=("$MAC_PACKAGE" "$MAC_PACKAGE.sha256" "$ANDROID_PACKAGE" "$ANDROID_PACKAGE.sha256" "SIMAI-Audio-Probe.jar" "SIMAI-Android-Signing.txt")
for name in "${files[@]}"; do
  test -s "dist/$name"
done
manifest=SIMAI-update-manifest.json
# Fail closed before touching the previous working release.
inventory="$(python3 Scripts/release-inventory.py dist "$MAC_VERSION")"
test -n "$inventory"
while IFS= read -r name; do
  [[ "$name" =~ ^SIMAI-file-[0-9a-f]{64}\.bin$ ]]
  files+=("$name")
done <<< "$inventory"
build="$(python3 -c 'import json; print(json.load(open("dist/SIMAI-update-manifest.json"))["build"])')"
[[ "$build" =~ ^[1-9][0-9]{0,6}$ ]]
# Do not replace an already published stable build with a different build
# artifact under the same version. An explicit greater build is required.
if [[ "$channel" == stable-latest ]]; then
  releases="$(gh api --paginate "repos/$repo/releases?per_page=100" --jq '.[] | select(.tag_name == "stable-latest" and .draft == false) | .assets[].name')"
  previous=0
  while IFS= read -r name; do
    if [[ "$name" =~ ^SIMAI-update-build-([1-9][0-9]{0,6})\.json$ ]]; then
      n="${BASH_REMATCH[1]}"
      if (( n > previous )); then previous="$n"; fi
    fi
  done <<< "$releases"
  if (( previous > build )); then
    echo "::error::Stable promotion would downgrade the published channel"
    exit 1
  fi
  if (( previous == build )); then
    echo "Stable build $build already published; leaving it unchanged"
    exit 0
  fi
fi
notes="$label · Mac v$MAC_VERSION · Android v${ANDROID_VERSION}。支持 USB ADB 与 Shizuku Wi-Fi。Apple Silicon，未经 Apple Developer ID 签名与公证。"
# Draft releases must be resolved by numeric ID, not public tag URLs.
release_id="$(gh api --paginate "repos/$repo/releases?per_page=100" --jq ".[] | select(.tag_name == \"$channel\") | .id")"
if [[ -z "$release_id" ]]; then
  current_main || exit 0
  release_id="$(gh api --method POST "repos/$repo/releases" \
    -f tag_name="$channel" -f target_commitish="$sha" \
    -f name="SIM AI Assistant v$MAC_VERSION · $label" -f body="$notes" \
    -F draft=true -F prerelease="$prerelease" -f make_latest=false --jq '.id')"
fi
[[ "$release_id" =~ ^[0-9]+$ ]]
[[ "$(gh api "repos/$repo/releases/$release_id" --jq '.tag_name')" == "$channel" ]]
read_assets() {
  gh api --paginate "repos/$repo/releases/$release_id/assets?per_page=100" --jq '.[] | [.id,.name,.size,.state,(.digest // "-")] | @tsv'
}
# Never use size alone to decide reuse: the remote digest must exactly
# match the local bytes. This also preserves URLs for unchanged assets.
asset_matches() {
  local name="$1" size="$2" hash="$3"
  printf '%s\n' "$assets" | awk -F '\t' -v n="$name" -v s="$size" -v h="$hash" '$2==n && $3==s && $4=="uploaded" && $5==h { found=1 } END { exit !found }'
}
publish_files() {
  local name size hash i pending_count=0
  local pending=() names=("$@") sizes=() hashes=()
  assets="$(read_assets)"
  for name in "$@"; do
    size="$(wc -c < "dist/$name" | tr -d '[:space:]')"
    hash="sha256:$(shasum -a 256 "dist/$name" | awk '{print $1}')"
    if [[ "$name" =~ ^SIMAI-file-([0-9a-f]{64})\.bin$ ]]; then
      if [[ "$hash" != "sha256:${BASH_REMATCH[1]}" ]]; then
        echo "::error::Content-addressed asset digest mismatch: $name"
        return 1
      fi
    fi
    sizes+=("$size")
    hashes+=("$hash")
    if asset_matches "$name" "$size" "$hash"; then
      echo "Reusing verified asset: $name"
    else
      pending+=("dist/$name")
      pending_count=$((pending_count + 1))
    fi
  done
  if (( pending_count > 0 )); then
    current_main || { echo "Skip stale upload"; exit 0; }
    local file obsolete
    for file in "${pending[@]}"; do
      current_main || { echo "Skip stale upload"; exit 0; }
      name="$(basename "$file")"
      [[ "$name" =~ ^[A-Za-z0-9_.-]+$ ]]
      assets="$(read_assets)"
      obsolete="$(printf '%s\n' "$assets" | awk -F '\t' -v n="$name" '$2==n {print $1}')"
      if [[ -n "$obsolete" ]]; then
        [[ "$obsolete" =~ ^[0-9]+$ ]]
        gh api --method DELETE "repos/$repo/releases/assets/$obsolete"
      fi
      echo "Uploading to release ID $release_id: $name"
      printf 'header = "Authorization: Bearer %s"\n' "$GH_TOKEN" |
        curl --config - --fail --silent --show-error --output /dev/null \
          --request POST --header 'Content-Type: application/octet-stream' \
          --data-binary "@$file" \
          "https://uploads.github.com/repos/$repo/releases/$release_id/assets?name=$name"
    done
  fi
  local attempt valid
  for attempt in 1 2 3; do
    assets="$(read_assets)"
    valid=true
    for (( i=0; i<${#names[@]}; i++ )); do
      name="${names[i]}"
      if ! asset_matches "$name" "${sizes[i]}" "${hashes[i]}"; then valid=false; break; fi
    done
    if [[ "$valid" == true ]]; then return 0; fi
    if [[ "$attempt" != 3 ]]; then sleep 2; fi
  done
  echo "::error::Latest upload missing or digest mismatch: $name"
  return 1
}
publish_files "${files[@]}"
# Publish the manifest only after every referenced payload is uploaded.
{
  current_main || { echo "Skip stale manifest"; exit 0; }
  # The immutable per-build URL avoids stale cached redirects for the
  # rolling manifest. Keep the original name for older installed clients.
  versioned="SIMAI-update-build-$build.json"
  cp "dist/$manifest" "dist/$versioned"
  publish_files "$versioned"
  publish_files "$manifest"
  files+=("$manifest" "$versioned")
}
current_main || { echo "Skip stale cleanup"; exit 0; }
old_tag="$(git ls-remote --refs origin "refs/tags/$channel" | awk '{print $1}')"
if [[ "$old_tag" != "$sha" ]]; then
  git push --force-with-lease="refs/tags/$channel:$old_tag" origin "$sha:refs/tags/$channel"
fi
assets="$(read_assets)"
while IFS=$'\t' read -r id name size state digest; do
  [[ -n "$id" && -n "$name" ]] || continue
  keep=false
  for expected in "${files[@]}"; do
    if [[ "$name" == "$expected" ]]; then keep=true; break; fi
  done
  if [[ "$keep" == false ]]; then
    current_main || { echo "Skip stale cleanup"; exit 0; }
    echo "Removing obsolete asset: $name"
    gh api --method DELETE "repos/$repo/releases/assets/$id"
  fi
done <<< "$assets"
actual="$(gh api --paginate "repos/$repo/releases/$release_id/assets?per_page=100" --jq '.[].name' | sort)"
expected="$(printf '%s\n' "${files[@]}" | sort)"
[[ "$actual" == "$expected" ]] || { echo "::error::Unexpected remaining release assets"; exit 1; }
current_main || { echo "Skip stale publication"; exit 0; }
gh api --method PATCH "repos/$repo/releases/$release_id" \
  -f tag_name="$channel" -f target_commitish="$sha" \
  -f name="SIM AI Assistant v$MAC_VERSION · $label" -f body="$notes" \
  -F draft=false -F prerelease="$prerelease" -f make_latest="$latest" \
  --jq '.html_url'
[[ "$(gh api "repos/$repo/releases/tags/$channel" --jq '.id')" == "$release_id" ]]
echo "$channel release verified: Mac $MAC_VERSION / Android $ANDROID_VERSION"
