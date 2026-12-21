#!/usr/bin/env bash
# Behind the tdd-release workflow, on every push to the default branch:
#   1. tag a merged release: the newest 🔖 commit since the latest tag gets its vX.Y.Z tag;
#   2. open or rebuild the release PR: one 🔖 commit on top of the default branch, on RELEASE_BRANCH,
#      holding the version files and CHANGELOG.md for everything merged since the tag;
#      nothing to release → close a leftover release PR.
# Needs GH_TOKEN (the TDD_RELEASE_TOKEN secret: a PR or tag pushed with GITHUB_TOKEN starts no
# workflow), GITHUB_REPOSITORY, GITHUB_REF_NAME, DEFAULT_BRANCH and TDD_SCRIPTS (the plugin's scripts/).
set -euo pipefail

die() { echo "tdd-release: $*" >&2; exit 1; }
say() { echo "tdd-release: $*"; }

[ -n "${GH_TOKEN:-}" ] || die "the TDD_RELEASE_TOKEN secret is not set: see the /tdd-team:init output"
repo=${GITHUB_REPOSITORY:?}
default=${DEFAULT_BRANCH:?}
[ "${GITHUB_REF_NAME:-}" = "$default" ] || die "runs on $default only, not ${GITHUB_REF_NAME:-?}"
branch=${RELEASE_BRANCH:-release/next}
out=${GITHUB_OUTPUT:-/dev/null}
tdd_release="${TDD_SCRIPTS:?}/tdd-release"   # by path: nothing here relies on PATH

git config user.name "${GIT_USER_NAME:-github-actions[bot]}"
git config user.email "${GIT_USER_EMAIL:-41898282+github-actions[bot]@users.noreply.github.com}"
git fetch -q --tags origin

key() { sed -n "s/^$1=//p" <<<"$2"; }

# --- 1. tag a merged release ---------------------------------------------------------------
pending=$("$tdd_release" --pending-tag)
tag=$(key tag "$pending")
if [ -n "$tag" ]; then
  git tag "$tag" "$(key sha "$pending")"
  git push -q origin "refs/tags/$tag"
  say "tagged $tag"
  echo "tag=$tag" >>"$out"
fi

# --- 2. the release PR ---------------------------------------------------------------------
info=$("$tdd_release" --dry-run)
open=$(gh api "repos/$repo/pulls?state=open&head=${repo%%/*}:$branch&base=$default" --jq '.[0].number // empty')

if [ "$(key release "$info")" != true ]; then
  if [ -n "$open" ]; then
    gh api -X PATCH "repos/$repo/pulls/$open" -f state=closed --jq .html_url >/dev/null
    say "nothing to release: closed the leftover release PR #$open"
  else
    say "nothing to release since $(key base "$info")"
  fi
  exit 0
fi

version=$(key version "$info")
subject=$(key subject "$info")
git switch -q -C "$branch"
"$tdd_release" >/dev/null
git add -A
git commit -q -m "$subject"

# the branch belongs to this workflow and is rebuilt from scratch every time; the lease only stops
# a blind overwrite if it moved since this run looked at it
if git fetch -q origin "refs/heads/$branch" 2>/dev/null; then
  was=$(git rev-parse FETCH_HEAD)
  extra=$(git log --format='  %h %s' "$was" --not "origin/$default" --invert-grep --grep='^🔖 chore(release):')
  [ -z "$extra" ] || say "replacing commits pushed to $branch by hand:"$'\n'"$extra"
else
  was=""
fi
git push -q --force-with-lease="refs/heads/$branch:$was" origin "HEAD:refs/heads/$branch"

notes=""
cl=$(jq -r '.changelog // empty' .claude/paths.json)
if [ -n "$cl" ] && [ -f "$cl" ]; then   # the section tdd-changelog wrote for this version
  notes=$(awk -v h="## [$version]" 'index($0, h) == 1 { on = 1; next } on && /^## / { exit } on { print }' "$cl")
fi
if [ -z "$notes" ]; then
  notes=$(git log --no-merges --format='- %s' "$(key base "$info")..origin/$default" --invert-grep --grep='^🔖')
fi
body="Merging this PR releases **$version**: CI then tags \`v$version\` on the release commit.
$notes

This PR is rebuilt by the tdd-release workflow after every merge to \`$default\`: don't push to \`$branch\`."

if [ -n "$open" ]; then
  url=$(gh api -X PATCH "repos/$repo/pulls/$open" -f title="$subject" -f body="$body" --jq .html_url)
  say "updated $url"
else
  url=$(gh api -X POST "repos/$repo/pulls" -f title="$subject" -f body="$body" -f head="$branch" -f base="$default" --jq .html_url)
  say "opened $url"
fi
printf 'version=%s\npr=%s\n' "$version" "$url" >>"$out"
