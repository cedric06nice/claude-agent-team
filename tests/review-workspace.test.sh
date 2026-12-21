#!/usr/bin/env bash
# Tests for plugins/reviewer-team/scripts/review-workspace, against a local origin and a stub gh.
# Usage: tests/review-workspace.test.sh [bash-binary]   (default: bash on PATH; CI also runs macOS /bin/bash 3.2)
# shellcheck disable=SC2016  # literal text in single quotes
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
bin="$repo/plugins/reviewer-team/scripts/review-workspace"
shell=${1:-bash}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/review-workspace-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'chmod -R u+w "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home"
mkdir -p "$HOME"

pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
expect_eq() { if [ "$2" = "$3" ]; then ok; else ko "$1: got '$3', want '$2'"; fi; }

# --- stub gh ---------------------------------------------------------------------------------
export STUB="$tmp/stub"
mkdir -p "$STUB" "$tmp/bin"
cat >"$tmp/bin/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB/calls"
case "$1 $2" in
  "repo view") echo '{"owner":{"login":"own"},"name":"rep"}' ;;
  "pr view") cat "$STUB/pr-$3.json" 2>/dev/null || { echo "no pull request found" >&2; exit 1; } ;;
  "api graphql") echo '{"data":{"repository":{"pullRequest":{"reviewThreads":{"nodes":[{"id":"PRRT_1"}]}}}}}' ;;
  *) echo "stub gh: unexpected: $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH"

# --- fixture: origin with main and a PR head under refs/pull/3/head ------------------------------
git init -q --bare -b main "$tmp/origin.git" 2>/dev/null || { git init -q --bare "$tmp/origin.git"; git -C "$tmp/origin.git" symbolic-ref HEAD refs/heads/main; }
git clone -q "$tmp/origin.git" "$tmp/seed" 2>/dev/null
git -C "$tmp/seed" checkout -q -b main 2>/dev/null
mkdir -p "$tmp/seed/src"
echo 'export const a = 1' >"$tmp/seed/src/a.ts"
git -C "$tmp/seed" add -A && git -C "$tmp/seed" commit -qm '🎉 chore: init (coverage: 0.00%)'
git -C "$tmp/seed" tag v1.0.0
git -C "$tmp/seed" push -q origin main --tags 2>/dev/null
git -C "$tmp/seed" switch -q -c feat/3-filter
echo 'export const a = 2' >"$tmp/seed/src/a.ts"
git -C "$tmp/seed" commit -qam '✅ test(menu): filter (coverage: 50.00%)'
echo 'export const b = 1' >"$tmp/seed/src/b.ts"
git -C "$tmp/seed" add -A && git -C "$tmp/seed" commit -qm '✨ feat(menu): filter (coverage: 90.00%)'
sha=$(git -C "$tmp/seed" rev-parse HEAD)
git -C "$tmp/seed" push -q origin "HEAD:refs/pull/3/head" 2>/dev/null
pr() {   # pr N SHA [CROSS] [STATE] : the stub's gh pr view answer
  jq -n --argjson n "$1" --arg s "$2" --argjson x "${3:-false}" --arg st "${4:-OPEN}" \
    '{number:$n,title:"✨ feat(menu): filter",headRefOid:$s,headRefName:"feat/3-filter",baseRefName:"main",isCrossRepository:$x,state:$st}' >"$STUB/pr-$1.json"
}
pr 3 "$sha"

proj="$tmp/proj"
git clone -q "$tmp/origin.git" "$proj" 2>/dev/null
git -C "$proj" switch -q -c feat/9-mine
echo 'local work' >"$proj/notes.txt"
gitdir=$(git -C "$proj" rev-parse --absolute-git-dir)
ws="$gitdir/reviewer-team/pr-3"
# as under the Bash sandbox: nothing may be created in .git/worktrees
mkdir -p "$gitdir/worktrees" && chmod a-w "$gitdir/worktrees"

rw() { (cd "$proj" && "$shell" "$bin" "$@" >"$tmp/out" 2>"$tmp/err"); }
out() { cat "$tmp/out"; }
err() { cat "$tmp/err"; }

# --- usage -----------------------------------------------------------------------------------------
for a in '' 'bogus' 'prepare' 'prepare 3' "prepare x $sha" 'prepare 3 abc' "prepare 3 $sha x" 'remove' 'remove x' 'list x'; do
  # shellcheck disable=SC2086  # each case is a word list
  rw $a; code=$?
  if [ "$code" -eq 2 ] && [ ! -e "$gitdir/reviewer-team" ]; then ok; else ko "bad usage '$a': exit $code"; fi
done

# --- prepare ------------------------------------------------------------------------------------------
rw prepare 3 "$sha"; expect_eq 'prepare: exit' 0 $?
expect_eq 'prepare: worktree at the head sha' "$sha" "$(git -C "$ws/wt" rev-parse HEAD 2>/dev/null)"
expect_eq 'prepare: worktree detached' '' "$(git -C "$ws/wt" branch --show-current 2>/dev/null)"
expect_eq 'prepare: PR content checked out' 'export const b = 1' "$(cat "$ws/wt/src/b.ts" 2>/dev/null)"
expect_eq 'prepare: pr.json kept' "$sha" "$(jq -r .headRefOid "$ws/pr.json" 2>/dev/null)"
expect_eq 'prepare: changed files' "$(printf 'M\tsrc/a.ts\nA\tsrc/b.ts')" "$(cat "$ws/files.txt" 2>/dev/null)"
expect_eq 'prepare: commits oldest first' '✅ test(menu): filter (coverage: 50.00%)|✨ feat(menu): filter (coverage: 90.00%)' \
  "$(cut -d' ' -f2- "$ws/commits.txt" 2>/dev/null | paste -sd'|' -)"
if grep -q '^+export const b = 1' "$ws/diff.patch" 2>/dev/null; then ok; else ko 'prepare: diff against the base'; fi
expect_eq 'prepare: threads saved' PRRT_1 "$(jq -r '.[0].id' "$ws/threads.json" 2>/dev/null)"
case "$(out)" in *"worktree: $ws/wt"*) ok ;; *) ko "prepare: says where the worktree is: $(out)" ;; esac
case "$(out)" in *"commits: 2"*"files: 2"*) ok ;; *) ko "prepare: counts: $(out)" ;; esac
expect_eq 'prepare: your branch untouched' feat/9-mine "$(git -C "$proj" branch --show-current)"
expect_eq 'prepare: your files untouched' '?? notes.txt' "$(git -C "$proj" status --porcelain)"
expect_eq 'prepare: tags fetched for release checks' v1.0.0 "$(git -C "$ws/wt" describe --tags --abbrev=0 2>/dev/null)"
expect_eq 'prepare: nothing written to .git/worktrees' '' "$(ls -A "$gitdir/worktrees")"
# the sandbox refuses any .git/hooks and .git/config, nested ones too: the checkout's repository
# lives in pr-N/repo, and wt/.git is only a pointer file
if [ -f "$ws/wt/.git" ] && [ -d "$ws/repo" ]; then ok; else ko 'prepare: repository in pr-N/repo, wt/.git a pointer file'; fi
expect_eq 'prepare: no hooks copied' '' "$(find "$ws" -name hooks 2>/dev/null)"
expect_eq 'prepare: no .git/config written' '' "$(find "$ws" -path '*/.git/config' 2>/dev/null)"
expect_eq "prepare: the checkout sees origin's base" "$(git -C "$proj" rev-parse origin/main)" "$(git -C "$ws/wt" rev-parse --verify --quiet origin/main 2>/dev/null)"
expect_eq 'prepare: the base...head range works in the checkout' 2 "$(git -C "$ws/wt" rev-list --count origin/main.."$sha" 2>/dev/null)"
expect_eq 'prepare: the checkout is clean' '' "$(git -C "$ws/wt" status --porcelain 2>/dev/null)"

rw prepare 3 "$sha"; expect_eq 'prepare again: replaces the worktree' 0 $?
expect_eq 'prepare again: still at the head sha' "$sha" "$(git -C "$ws/wt" rev-parse HEAD 2>/dev/null)"
expect_eq 'prepare: no git worktree registered' 1 "$(git -C "$proj" worktree list | grep -c .)"

# --- the PR moved, is a fork, or is closed: no workspace ----------------------------------------------
other=$(git -C "$tmp/seed" rev-parse HEAD~1)
rw prepare 3 "$other"; code=$?
if [ "$code" -eq 1 ] && err | grep -q moved; then ok; else ko "prepare: gh head differs from the sha asked for: $code $(err)"; fi
pr 3 "$other"
rw prepare 3 "$other"; code=$?
if [ "$code" -eq 1 ] && err | grep -q moved; then ok; else ko "prepare: origin's pull ref differs from gh: $code $(err)"; fi
expect_eq 'prepare: failed prepare keeps the earlier pr.json' "$sha" "$(jq -r .headRefOid "$ws/pr.json")"
pr 3 "$sha" true
rw prepare 3 "$sha"; code=$?
if [ "$code" -eq 1 ] && err | grep -q fork; then ok; else ko "prepare: fork refused: $code $(err)"; fi
pr 3 "$sha" false MERGED
rw prepare 3 "$sha"; code=$?
if [ "$code" -eq 1 ]; then ok; else ko "prepare: closed PR refused: $code"; fi
pr 3 "$sha"
rw prepare 8 "$sha"; code=$?
if [ "$code" -eq 1 ] && [ ! -e "$gitdir/reviewer-team/pr-8/wt" ]; then ok; else ko "prepare: unknown PR: $code"; fi

git -C "$proj" remote set-url origin "$tmp/nowhere.git"
rw prepare 3 "$sha"; code=$?
if [ "$code" -eq 1 ] && err | grep -q 'cannot fetch' && err | grep -qi 'nowhere.git'; then ok; else ko "prepare: origin unreachable, with git's reason: $code $(err)"; fi
git -C "$proj" remote set-url origin "$tmp/origin.git"

# --- list and remove --------------------------------------------------------------------------------------
rw list; expect_eq 'list: exit' 0 $?
case "$(out)" in *"#3 ${sha:0:7} worktree"*) ok ;; *) ko "list: shows PR 3: $(out)" ;; esac
rw remove 3; expect_eq 'remove: exit' 0 $?
if [ -e "$ws/wt" ] || [ -e "$ws/repo" ]; then ko 'remove: checkout and its repository gone'; else ok; fi
expect_eq 'remove: no worktree registered' 1 "$(git -C "$proj" worktree list | grep -c .)"
if [ -f "$ws/pr.json" ] && [ -f "$ws/diff.patch" ]; then ok; else ko 'remove: keeps the review files'; fi
rw list; case "$(out)" in *"#3 ${sha:0:7} no worktree"*) ok ;; *) ko "list after remove: $(out)" ;; esac
rw remove 3; expect_eq 'remove twice: fine' 0 $?

# the Bash sandbox refuses to delete some files (an IDE folder a dependency ships, such as
# node_modules/tunnel/.idea): remove moves the checkout aside instead of failing, and empties the
# trash on a later run that may delete them; a read-only folder stands in for the sandbox here
rw prepare 3 "$sha"; expect_eq 'protected: prepare again' 0 $?
mkdir -p "$ws/wt/node_modules/tunnel/.idea" && echo x >"$ws/wt/node_modules/tunnel/.idea/vcs.xml"
chmod 555 "$ws/wt/node_modules/tunnel/.idea"
rw remove 3; expect_eq 'protected: remove still succeeds' 0 $?
if [ -e "$ws/wt" ] || [ -e "$ws/repo" ]; then ko 'protected: checkout moved out of the workspace'; else ok; fi
case "$(out)" in *"node_modules/tunnel/.idea/vcs.xml"*trash*) ok ;; *) ko "protected: names the file it could not delete and the trash: $(out)" ;; esac
left=$(find "$gitdir/reviewer-team/trash" -name vcs.xml 2>/dev/null | grep -c .)
expect_eq 'protected: the file waits in the trash' 1 "$left"
find "$gitdir/reviewer-team/trash" -type d -exec chmod 755 {} + 2>/dev/null
rw list; expect_eq 'protected: list empties the trash when it can' 0 "$(find "$gitdir/reviewer-team/trash" -mindepth 1 2>/dev/null | grep -c .)"
# a checkout that cannot even be moved: a clear failure naming the file
rw prepare 3 "$sha"
mkdir -p "$ws/wt/locked" && echo x >"$ws/wt/locked/f" && chmod 555 "$ws/wt/locked" && chmod 555 "$ws"
rw remove 3; expect_eq 'unmovable: fails' 1 $?
case "$(err)" in *"cannot remove"*"wt/locked/f"*) ok ;; *) ko "unmovable: names the file: $(err)" ;; esac
chmod 755 "$ws" "$ws/wt/locked"; rw remove 3

echo "review-workspace tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
