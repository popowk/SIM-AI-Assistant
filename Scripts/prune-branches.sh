#!/usr/bin/env bash
# Prune exact merged or explicitly audited superseded PR heads.
# Never delete main, protected branches, branches in open PRs, or changed heads.
set -euo pipefail
repo="${GITHUB_REPOSITORY:?}"
sha="${GITHUB_SHA:?}"
: "${GH_TOKEN:?}"
current_main() { [[ "$(gh api "repos/$repo/git/ref/heads/main" --jq '.object.sha')" == "$sha" ]]; }
current_main || exit 0
merged="$(gh api --paginate "repos/$repo/pulls?state=closed&per_page=100" --jq ".[] | select(.merged_at != null and .base.ref == \"main\" and .head.repo.full_name == \"$repo\") | [.head.ref,.head.sha] | @tsv")"
# A closed PR can be superseded by a larger merged PR. Verify the exact
# old head is an ancestor of the merged PR head before allowing deletion.
superseded="$(gh api --paginate "repos/$repo/pulls?state=closed&per_page=100" --jq ".[] | select(.merged_at == null and .base.ref == \"main\" and .head.repo.full_name == \"$repo\") | select((.body // \"\") | test(\"^Superseded by merged #[0-9]+\")) | [.head.ref,.head.sha,((.body // \"\") | capture(\"^Superseded by merged #(?<number>[0-9]+)\").number)] | @tsv")"
while IFS=$'\t' read -r branch head number; do
  [[ -n "$branch" && "$head" =~ ^[0-9a-f]{40}$ && "$number" =~ ^[0-9]+$ ]] || continue
  target="$(gh api "repos/$repo/pulls/$number" --jq "select(.merged_at != null and .base.ref == \"main\" and .head.repo.full_name == \"$repo\") | .head.sha")" || continue
  [[ "$target" =~ ^[0-9a-f]{40}$ ]] || continue
  relation="$(gh api "repos/$repo/compare/$head...$target" --jq '.status')" || continue
  if [[ "$relation" == ahead || "$relation" == identical ]]; then
    merged+=$'\n'"$branch"$'\t'"$head"
  fi
done <<< "$superseded"
# Audited legacy branches were replaced by these merged PRs, sometimes by
# reapplying changes on newer main rather than merging their original heads.
# Exact historical SHA only; a changed head or open PR is never pruned.
while IFS=
while IFS=$'\t' read -r branch head; do
  [[ -n "$branch" && -n "$head" && "$branch" != main ]] || continue
  printf '%s\n' "$merged" | grep -Fxq "$branch"$'\t'"$head" || continue
  current_main || exit 0
  open="$(gh api --paginate "repos/$repo/pulls?state=open&per_page=100" --jq ".[] | select(.head.repo.full_name == \"$repo\" or .base.repo.full_name == \"$repo\") | .head.ref, .base.ref")"
  if printf '%s\n' "$open" | grep -Fxq "$branch"; then continue; fi
  echo "Pruning merged branch: $branch"
  git push --force-with-lease="refs/heads/$branch:$head" origin ":refs/heads/$branch"
done <<< "$branches"
\t' read -r branch head number; do
  [[ -n "$branch" && "$head" =~ ^[0-9a-f]{40}$ && "$number" =~ ^[0-9]+$ ]] || continue
  replacement="$(gh api "repos/$repo/pulls/$number" --jq "select(.merged_at != null and .base.ref == \"main\" and .head.repo.full_name == \"$repo\") | .merge_commit_sha")" || continue
  [[ "$replacement" =~ ^[0-9a-f]{40}$ ]] || continue
  relation="$(gh api "repos/$repo/compare/$replacement...$sha" --jq '.status')" || continue
  [[ "$relation" == ahead || "$relation" == identical ]] || continue
  merged+=
while IFS=$'\t' read -r branch head; do
  [[ -n "$branch" && -n "$head" && "$branch" != main ]] || continue
  printf '%s\n' "$merged" | grep -Fxq "$branch"$'\t'"$head" || continue
  current_main || exit 0
  open="$(gh api --paginate "repos/$repo/pulls?state=open&per_page=100" --jq ".[] | select(.head.repo.full_name == \"$repo\" or .base.repo.full_name == \"$repo\") | .head.ref, .base.ref")"
  if printf '%s\n' "$open" | grep -Fxq "$branch"; then continue; fi
  echo "Pruning merged branch: $branch"
  git push --force-with-lease="refs/heads/$branch:$head" origin ":refs/heads/$branch"
done <<< "$branches"
\n'"$branch"
while IFS=$'\t' read -r branch head; do
  [[ -n "$branch" && -n "$head" && "$branch" != main ]] || continue
  printf '%s\n' "$merged" | grep -Fxq "$branch"$'\t'"$head" || continue
  current_main || exit 0
  open="$(gh api --paginate "repos/$repo/pulls?state=open&per_page=100" --jq ".[] | select(.head.repo.full_name == \"$repo\" or .base.repo.full_name == \"$repo\") | .head.ref, .base.ref")"
  if printf '%s\n' "$open" | grep -Fxq "$branch"; then continue; fi
  echo "Pruning merged branch: $branch"
  git push --force-with-lease="refs/heads/$branch:$head" origin ":refs/heads/$branch"
done <<< "$branches"
\t'"$head"
done <<'AUDITED_LEGACY'
fix/shizuku-apk-restart-verification	c6b012c736967922a563a900b3caad99f573a973	71
fix/voice-playback-probe-lifecycle	1cbf4d8e5988490b2df8b03f627a1010bf1ee52e	55
fix/webhook-wire-test-determinism	ba23ac2d0fc626d1ad6d6d1541aa5b784abcf530	63
perf/log-rotation-budget	7ba3a219c76e997efdcda41ba848e2ec439dbf2c	56
refactor/extract-android-companion	a975dd843b0d3c5fd3e616dd2f18bb9f7030bc51	60
refactor/unify-webhook-internal-names	a81b7af3791313b6c73a68c86bde2755445cda4e	57
AUDITED_LEGACY
branches="$(gh api --paginate "repos/$repo/branches?per_page=100" --jq '.[] | select(.protected == false) | [.name,.commit.sha] | @tsv')"
while IFS=$'\t' read -r branch head; do
  [[ -n "$branch" && -n "$head" && "$branch" != main ]] || continue
  printf '%s\n' "$merged" | grep -Fxq "$branch"$'\t'"$head" || continue
  current_main || exit 0
  open="$(gh api --paginate "repos/$repo/pulls?state=open&per_page=100" --jq ".[] | select(.head.repo.full_name == \"$repo\" or .base.repo.full_name == \"$repo\") | .head.ref, .base.ref")"
  if printf '%s\n' "$open" | grep -Fxq "$branch"; then continue; fi
  echo "Pruning merged branch: $branch"
  git push --force-with-lease="refs/heads/$branch:$head" origin ":refs/heads/$branch"
done <<< "$branches"
