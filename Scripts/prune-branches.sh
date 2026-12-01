#!/usr/bin/env bash
# Prune only exact merged PR heads.
# Never delete main, protected branches, branches in open PRs, or changed heads.
set -euo pipefail
repo="${GITHUB_REPOSITORY:?}"
sha="${GITHUB_SHA:?}"
: "${GH_TOKEN:?}"
current_main() { [[ "$(gh api "repos/$repo/git/ref/heads/main" --jq '.object.sha')" == "$sha" ]]; }
current_main || exit 0
merged="$(gh api --paginate "repos/$repo/pulls?state=closed&per_page=100" --jq ".[] | select(.merged_at != null and .base.ref == \"main\" and .head.repo.full_name == \"$repo\") | [.head.ref,.head.sha] | @tsv")"
# A closed PR can be superseded by a larger merged PR. Only accept an
# explicit reference AND verify that the exact old head is an ancestor of
# that merged PR's head; a similar title or patch is not sufficient.
superseded="$(gh api --paginate "repos/$repo/pulls?state=closed&per_page=100" --jq ".[] | select(.merged_at == null and .base.ref == \"main\" and .head.repo.full_name == \"$repo\") | select((.body // \"\") | test(\"^Superseded by merged #[0-9]+\")) | [.head.ref,.head.sha,((.body // \"\") | capture(\"^Superseded by merged #(?<number>[0-9]+)\").number)] | @tsv")"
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
  target="$(gh api "repos/$repo/pulls/$number" --jq "select(.merged_at != null and .base.ref == \"main\" and .head.repo.full_name == \"$repo\") | .head.sha")" || continue
  [[ "$target" =~ ^[0-9a-f]{40}$ ]] || continue
  relation="$(gh api "repos/$repo/compare/$head...$target" --jq '.status')" || continue
  if [[ "$relation" == ahead || "$relation" == identical ]]; then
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
  fi
done <<< "$superseded"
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
