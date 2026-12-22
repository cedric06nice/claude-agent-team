#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/worktree: one git worktree per campaign unit, next to the repository,
# with the untracked files paths.json campaign.copy_untracked names copied in; removed only when clean and
# pushed or merged.
# Usage: tests/worktree.test.sh [bash-binary]
# shellcheck disable=SC2015,SC2016,SC2181  # ok||ko checks, literal $ in -c, exit codes read after $( )
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
wt="$repo/plugins/tdd-team/scripts/worktree"
shell=${1:-bash}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/worktree-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT

pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
has() { case "$2" in *"$1"*) ok ;; *) ko "$3: lacks '$1' in: $2" ;; esac; }

git init -q --bare -b main "$tmp/origin.git"
proj="$tmp/app"
git clone -q "$tmp/origin.git" "$proj" 2>/dev/null
git -C "$proj" config user.email t@example.com; git -C "$proj" config user.name t
mkdir -p "$proj/.claude" "$proj/src"
cat >"$proj/.claude/paths.json" <<'EOF'
{"stack": "typescript", "src": ["src/*"], "test": ["test/*"],
 "campaign": {"copy_untracked": [".env.local", ".claude/settings.local.json", "config/*.secret", "../escape"]}}
EOF
echo a >"$proj/src/a.ts"
printf '.env.local\n*.secret\n.claude/settings.local.json\n' >"$proj/.gitignore"
git -C "$proj" add -A && git -C "$proj" commit -qm init && git -C "$proj" push -q origin main 2>/dev/null
echo 'TOKEN=x' >"$proj/.env.local"
echo '{"sandbox": {}}' >"$proj/.claude/settings.local.json"
mkdir -p "$proj/config"; echo s >"$proj/config/db.secret"; echo n >"$proj/config/other.txt"
echo e >"$tmp/escape"
run() { (cd "${CWD:-$proj}" && "$shell" "$wt" "$@" 2>&1); }
home="$tmp/app.worktrees"

# --- add ---------------------------------------------------------------------------------------------------
out=$(run add u1 feat/12-cart); code=$?
[ "$code" -eq 0 ] && ok || ko "add: exit $code ($out)"
[ -d "$home/u1" ] && ok || ko "worktree made next to the repository: $out"
[ "$(git -C "$home/u1" symbolic-ref --short HEAD 2>/dev/null)" = feat/12-cart ] && ok || ko 'on the new branch'
[ "$(git -C "$home/u1" rev-parse HEAD)" = "$(git -C "$proj" rev-parse origin/main)" ] && ok || ko 'from origin/main'
[ -f "$home/u1/.env.local" ] && ok || ko '.env.local copied'
[ -f "$home/u1/.claude/settings.local.json" ] && ok || ko 'settings.local.json copied'
[ -f "$home/u1/config/db.secret" ] && ok || ko 'glob copied'
[ ! -e "$home/u1/config/other.txt" ] && ok || ko 'only the listed files'
[ ! -e "$home/escape" ] && [ ! -e "$home/u1/../escape" ] && ok || ko 'a path outside the repository is never copied'
has 'skip ../escape' "$out" 'the escape is reported'
has "$home/u1" "$out" 'prints the path'
out=$(run path u1); [ "$out" = "$home/u1" ] && ok || ko "path: $out"
out=$(run add u1 feat/12-cart); [ $? -eq 1 ] && ok || ko "add twice is refused: $out"
out=$(run add u2 feat/12-cart); [ $? -eq 1 ] && ok || ko "a branch already checked out elsewhere: $out"
out=$(run add u3 main); [ $? -eq 1 ] && ok || ko "the default branch is refused: $out"
# from inside a worktree the location is the same
out=$(CWD="$home/u1" run add u4 fix/13-total); [ -d "$home/u4" ] && ok || ko "add from a worktree: $out"
out=$(run list); has 'u1' "$out" 'list u1'; has 'feat/12-cart' "$out" 'list shows the branch'; has 'u4' "$out" 'list u4'

# --- remove: only clean and pushed (or merged) ----------------------------------------------------------------
echo b >"$home/u1/src/b.ts"
out=$(run remove u1); [ $? -eq 1 ] && ok || ko "dirty worktree kept: $out"
has 'uncommitted' "$out" 'says why'
git -C "$home/u1" add -A && git -C "$home/u1" commit -qm b
out=$(run remove u1); [ $? -eq 1 ] && ok || ko "unpushed commits kept: $out"
has 'not pushed' "$out" 'says why'
git -C "$home/u1" push -q origin feat/12-cart 2>/dev/null
out=$(run remove u1); [ $? -eq 0 ] && ok || ko "pushed and clean: removed ($out)"
[ ! -d "$home/u1" ] && ok || ko 'folder gone'
git -C "$proj" rev-parse -q --verify refs/heads/feat/12-cart >/dev/null && ok || ko 'the branch stays'
out=$(run remove u4); [ $? -eq 0 ] && ok || ko "no commits beyond origin: removed ($out)"
out=$(run remove nope); [ $? -eq 1 ] && ok || ko "unknown unit: $out"

# --- a squash merge: the commits are on main under another sha, and GitHub says which head it merged ----------
mkdir -p "$tmp/bin"
printf '#!/usr/bin/env bash\n[ "$1 $2" = "pr view" ] || exit 9\ncat "$GH_PR" 2>/dev/null || exit 1\n' >"$tmp/bin/gh"; chmod +x "$tmp/bin/gh"
export GH_PR="$tmp/pr.json"
sq() { PATH="$tmp/bin:$PATH" run remove u7; }
run add u7 feat/7-sq >/dev/null; echo q >"$home/u7/src/q.ts"; git -C "$home/u7" add -A; git -C "$home/u7" commit -qm q
head=$(git -C "$home/u7" rev-parse HEAD)
out=$(sq); [ $? -eq 1 ] && ok || ko "no pull request: kept ($out)"
echo "{\"state\": \"OPEN\", \"headRefOid\": \"$head\"}" >"$GH_PR"; out=$(sq); [ $? -eq 1 ] && ok || ko "open: kept ($out)"
echo '{"state": "MERGED", "headRefOid": "0000000000000000000000000000000000000000"}' >"$GH_PR"; out=$(sq); [ $? -eq 1 ] && ok || ko "merged before the last commit: kept ($out)"
echo "{\"state\": \"MERGED\", \"headRefOid\": \"$head\"}" >"$GH_PR"
echo dirty >"$home/u7/src/d.ts"; out=$(sq); [ $? -eq 1 ] && ok || ko "merged but dirty: kept ($out)"; rm "$home/u7/src/d.ts"
out=$(sq); [ $? -eq 0 ] && ok || ko "merged at this commit: removed ($out)"
[ ! -d "$home/u7" ] && ok || ko 'u7 folder gone'

# --- usage ---------------------------------------------------------------------------------------------------
for a in '' 'add' 'add U1 feat/x' 'add ../x feat/x' 'add u5 "-b x"' 'add u5 "a b"' 'path' 'remove' 'list x' 'nope'; do
  eval "set -- $a"
  out=$(run "$@"); [ $? -eq 2 ] && ok || ko "usage: '$a' ($out)"
done

echo "worktree tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
