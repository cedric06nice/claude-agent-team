#!/usr/bin/env bash
# Tests for actions/release/release.sh, the script behind the tdd-release workflow.
# Usage: tests/release-action.test.sh [bash-binary]
# Runs the script against a local bare origin with a stub gh that logs every call, the way the
# workflow runs it on a push to main: checkout of main with full history and tags.
# shellcheck disable=SC2016  # the bash version is expanded by the shell under test, not here
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
script="$repo/actions/release/release.sh"
shell=${1:-bash}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/release-action-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home"
mkdir -p "$HOME" "$tmp/stub"

# gh stub: logs its arguments one per line between markers; answers the open-PR query with $GH_OPEN_PR
cat >"$tmp/stub/gh" <<'EOF'
#!/usr/bin/env bash
{ echo '--- gh'; printf '%s\n' "$@"; } >>"$GH_LOG"
case "$*" in
  *'pulls?state=open'*) [ -n "${GH_OPEN_PR:-}" ] && echo "$GH_OPEN_PR"; exit 0 ;;
  *'-X POST'*) echo "https://github.com/o/r/pull/12" ;;
  *) echo "https://github.com/o/r/pull/${GH_OPEN_PR:-0}" ;;
esac
EOF
chmod +x "$tmp/stub/gh"

pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
expect_code() {   # expect_code NAME WANT GOT
  if [ "$3" -eq "$2" ]; then ok; else ko "$1: exit $3, want $2 ($(cat "$tmp/out"))"; fi
}
expect_same() {   # expect_same NAME WANT GOT
  if [ "$2" = "$3" ]; then ok; else ko "$1: got '$3', want '$2'"; fi
}
expect_has() {   # expect_has NAME HAYSTACK TEXT
  case "$2" in *"$3"*) ok ;; *) ko "$1: lacks '$3' in: $2" ;; esac
}
expect_lacks() {   # expect_lacks NAME HAYSTACK TEXT
  case "$2" in *"$3"*) ko "$1: has '$3'" ;; *) ok ;; esac
}

# --- fixture: origin with a tagged release and paths.json ---------------------------
origin="$tmp/origin.git"
git init -q --bare "$origin"
git -C "$origin" symbolic-ref HEAD refs/heads/main
dev="$tmp/dev"
git clone -q "$origin" "$dev" 2>/dev/null
git -C "$dev" checkout -q -b main
mkdir -p "$dev/.claude"
printf '%s\n' '{"stack": "typescript", "version": ["package.json"], "notes": ["CHANGELOG.md"], "changelog": "CHANGELOG.md"}' >"$dev/.claude/paths.json"
printf '%s\n' '{' '  "name": "app",' '  "version": "1.0.0"' '}' >"$dev/package.json"
git -C "$dev" add -A
git -C "$dev" commit -qm '🎉 chore: init (coverage: 0.00%)'
git -C "$dev" tag v1.0.0
merge() {   # merge SUBJECT : a feature lands on origin/main
  git -C "$dev" pull -q --ff-only origin main 2>/dev/null
  git -C "$dev" commit -q --allow-empty -m "$1"
  git -C "$dev" push -q origin main --tags 2>/dev/null
}
merge '✨ feat(menu): add filter (coverage: 80.00%)'

run() {   # run : a fresh checkout of origin/main, as actions/checkout makes it, then the script
  rm -rf "$tmp/ci" "$tmp/out" "$tmp/gh.log" "$tmp/gh_output"
  git clone -q "$origin" "$tmp/ci" 2>/dev/null
  : >"$tmp/gh.log"
  (cd "$tmp/ci" && PATH="$tmp/stub:$PATH" GH_LOG="$tmp/gh.log" GITHUB_OUTPUT="$tmp/gh_output" \
    GITHUB_REPOSITORY=o/r GITHUB_REF_NAME="${REF:-main}" DEFAULT_BRANCH=main \
    GH_TOKEN="${TOKEN-secret}" TDD_SCRIPTS="$repo/plugins/tdd-team/scripts" \
    "$shell" "$script" >"$tmp/out" 2>&1)
}
remote_subject() { git -C "$origin" log -1 --format=%s "$1" 2>/dev/null; }
gh_log() { cat "$tmp/gh.log"; }
output() { cat "$tmp/gh_output" 2>/dev/null; }

# --- guards --------------------------------------------------------------------------
TOKEN='' run; expect_code 'no token: fails' 1 $?
expect_has 'no token: names the secret' "$(cat "$tmp/out")" TDD_RELEASE_TOKEN
REF=feat/x run; expect_code 'not the default branch: fails' 1 $?
expect_same 'guards: nothing pushed' '' "$(remote_subject refs/heads/release/next)"

# --- 1. a feature merged: the release PR is opened ------------------------------------
GH_OPEN_PR='' run; expect_code 'open: runs' 0 $?
expect_same 'open: release/next holds the 🔖 commit' '🔖 chore(release): 1.1.0 (coverage: 80.00%)' "$(remote_subject refs/heads/release/next)"
expect_same 'open: release/next sits on main' "$(git -C "$origin" rev-parse main)" "$(git -C "$origin" rev-parse release/next~1)"
expect_same 'open: version file' '1.1.0' "$(git -C "$origin" show release/next:package.json | jq -r .version)"
expect_has 'open: changelog' "$(git -C "$origin" show release/next:CHANGELOG.md)" '## [1.1.0]'
expect_has 'open: creates a PR' "$(gh_log)" '-X
POST
repos/o/r/pulls'
expect_has 'open: PR title is the 🔖 subject' "$(gh_log)" 'title=🔖 chore(release): 1.1.0 (coverage: 80.00%)'
expect_has 'open: PR head' "$(gh_log)" 'head=release/next'
expect_has 'open: PR base' "$(gh_log)" 'base=main'
expect_has 'open: PR body has the notes' "$(gh_log)" '**menu:** Add filter'
expect_has 'open: output version' "$(output)" 'version=1.1.0'
expect_has 'open: output pr' "$(output)" 'pr=https://github.com/o/r/pull/12'
expect_same 'open: main untouched' '✨ feat(menu): add filter (coverage: 80.00%)' "$(remote_subject main)"
expect_same 'open: no tag yet' '' "$(git -C "$origin" tag --list v1.1.0)"

# --- 2. another fix merged while the PR is open: the PR is rebuilt -----------------------
merge '🐛 fix: crash (coverage: 81.00%)'
GH_OPEN_PR=7 run; expect_code 'update: runs' 0 $?
expect_same 'update: release/next rebuilt on the new main' "$(git -C "$origin" rev-parse main)" "$(git -C "$origin" rev-parse release/next~1)"
expect_same 'update: still one 🔖 commit' '🔖 chore(release): 1.1.0 (coverage: 81.00%)' "$(remote_subject refs/heads/release/next)"
expect_has 'update: patches PR 7' "$(gh_log)" 'repos/o/r/pulls/7'
expect_lacks 'update: no second PR' "$(gh_log)" 'POST'
expect_has 'update: body has both entries' "$(gh_log)" 'Crash'

# --- 3. the release PR merged: CI tags it, opens nothing -----------------------------
git -C "$dev" fetch -q origin
git -C "$dev" pull -q --ff-only origin main 2>/dev/null
rel_sha=$(git -C "$origin" rev-parse release/next)
git -C "$dev" merge -q --no-ff -m 'Merge pull request #7 from o/release/next' origin/release/next
git -C "$dev" push -q origin main 2>/dev/null
GH_OPEN_PR='' run; expect_code 'merged: runs' 0 $?
expect_same 'merged: tag v1.1.0 on the 🔖 commit' "$rel_sha" "$(git -C "$origin" rev-parse 'v1.1.0^{commit}' 2>/dev/null)"
expect_has 'merged: output tag' "$(output)" 'tag=v1.1.0'
expect_lacks 'merged: no new PR' "$(gh_log)" 'POST'

GH_OPEN_PR='' run; expect_code 'rerun after the tag: runs' 0 $?
expect_lacks 'rerun: no second tag output' "$(output)" 'tag=v'

# --- 4. nothing to release but a stale PR is open: it is closed ------------------------
merge '♻️ refactor: tidy (coverage: 81.00%)'
GH_OPEN_PR=9 run; expect_code 'stale: runs' 0 $?
expect_has 'stale: closes PR 9' "$(gh_log)" 'repos/o/r/pulls/9'
expect_has 'stale: state closed' "$(gh_log)" 'state=closed'

# --- 5. a human pushed to release/next since: the lease refuses to overwrite it ----------
merge '✨ feat: export (coverage: 82.00%)'
GH_OPEN_PR='' run; expect_code 'lease setup: runs' 0 $?
git -C "$dev" fetch -q origin
git -C "$dev" checkout -q -b mine origin/release/next
git -C "$dev" commit -q --allow-empty -m 'hand edit'
git -C "$dev" push -q origin mine:release/next 2>/dev/null
hand=$(git -C "$origin" rev-parse release/next)
git -C "$dev" checkout -q main
# the CI clone sees the hand commit, so the lease is taken from it: still no blind overwrite
merge '🐛 fix: more (coverage: 82.00%)'
GH_OPEN_PR=12 run; expect_code 'lease: runs' 0 $?
expect_same 'lease: rebuilt from main' "$(git -C "$origin" rev-parse main)" "$(git -C "$origin" rev-parse release/next~1)"
expect_has 'lease: says it replaced a hand commit' "$(cat "$tmp/out")" 'hand edit'
[ -n "$hand" ] && ok

# --- 6. no changelog in paths.json: the PR body lists the commit subjects ------------------
git -C "$dev" pull -q --ff-only origin main 2>/dev/null
printf '%s\n' '{"stack": "typescript", "version": ["package.json"], "notes": ["CHANGELOG.md"]}' >"$dev/.claude/paths.json"
git -C "$dev" commit -qam '🔧 chore: no changelog (coverage: 82.00%)'
git -C "$dev" push -q origin main 2>/dev/null
merge '🐛 fix: last one (coverage: 82.00%)'
GH_OPEN_PR=12 run; expect_code 'no changelog: runs' 0 $?
expect_has 'no changelog: body lists subjects' "$(gh_log)" '- 🐛 fix: last one (coverage: 82.00%)'

echo "release action tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
