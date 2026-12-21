#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/launch-unit: starts one campaign unit's orchestrator session in the unit's
# worktree, headless (claude -p, logged), in a new terminal window, or by printing the command (manual).
# claude, osascript and uname are stubs.
# Usage: tests/launch-unit.test.sh [bash-binary]
# shellcheck disable=SC2015,SC2016,SC2181  # ok||ko checks, literal $ in -c, exit codes read after $( )
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
scripts="$repo/plugins/tdd-team/scripts"
lu="$scripts/launch-unit"
shell=${1:-bash}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/launch-unit-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT

pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
has() { case "$2" in *"$1"*) ok ;; *) ko "$3: lacks '$1' in: $2" ;; esac; }

mkdir -p "$tmp/bin"
printf '#!/usr/bin/env bash\necho "claude $* (in $PWD)" >>"$LOG"\n' >"$tmp/bin/claude"
printf '#!/usr/bin/env bash\necho "osascript $*" >>"$LOG"\n' >"$tmp/bin/osascript"
printf '#!/usr/bin/env bash\necho "${FAKE_UNAME:-Linux}"\n' >"$tmp/bin/uname"
printf '#!/usr/bin/env bash\nexit 0\n' >"$tmp/bin/gh"
chmod +x "$tmp/bin/"*
export PATH="$tmp/bin:$PATH" LOG="$tmp/log"
: >"$LOG"

git init -q --bare -b main "$tmp/origin.git"
proj="$tmp/app"
git clone -q "$tmp/origin.git" "$proj" 2>/dev/null
git -C "$proj" config user.email t@example.com; git -C "$proj" config user.name t
mkdir -p "$proj/.claude"; echo '{"stack": "typescript", "src": ["src/*"], "test": ["test/*"]}' >"$proj/.claude/paths.json"
git -C "$proj" add -A && git -C "$proj" commit -qm init && git -C "$proj" push -q origin main 2>/dev/null
(cd "$proj" && "$shell" "$scripts/campaign" new c1 && "$shell" "$scripts/campaign" unit c1 u1 --issue 12 --branch feat/12-cart \
  && "$shell" "$scripts/campaign" set c1 u1 worktree && "$shell" "$scripts/worktree" add u1 feat/12-cart) >/dev/null 2>&1
run() { (cd "$proj" && "$shell" "$lu" "$@" 2>&1); }
wt="$tmp/app.worktrees/u1"

# manual (default): prints the command, starts nothing
out=$(run c1 u1); code=$?
[ "$code" -eq 0 ] && ok || ko "manual: exit $code ($out)"
has "cd '$wt' && claude --agent orchestrator 'Campaign unit c1/u1'" "$out" 'manual prints the command'
[ ! -s "$LOG" ] && ok || ko "manual starts nothing: $(cat "$LOG")"

# headless: claude -p in the worktree, output to the campaign log, unit marked running
out=$(run c1 u1 --backend headless); code=$?
[ "$code" -eq 0 ] && ok || ko "headless: exit $code ($out)"
sleep 1
grep -q "claude --agent orchestrator -p Campaign unit c1/u1 (in $wt)" "$LOG" && ok || ko "headless runs claude -p in the worktree: $(cat "$LOG")"
has 'log:' "$out" 'headless names its log'
[ "$(jq -r '.[0].state' "$proj/.git/tdd-team/campaigns/c1/units.json")" = running ] && ok || ko 'unit marked running'

# terminal on macOS: a Terminal window through osascript; elsewhere without TDD_TERMINAL: refused
: >"$LOG"
(cd "$proj" && "$shell" "$scripts/campaign" set c1 u1 stopped) >/dev/null 2>&1
out=$(FAKE_UNAME=Darwin run c1 u1 --backend terminal); [ $? -eq 0 ] && ok || ko "terminal on macOS: $out"
grep -q 'osascript.*Terminal.*Campaign unit c1/u1' "$LOG" && ok || ko "osascript opens Terminal: $(cat "$LOG")"
(cd "$proj" && "$shell" "$scripts/campaign" set c1 u1 stopped) >/dev/null 2>&1
out=$(run c1 u1 --backend terminal); [ $? -eq 1 ] && ok || ko "terminal elsewhere without TDD_TERMINAL: $out"
has 'TDD_TERMINAL' "$out" 'says how to set a terminal'
: >"$LOG"
out=$(TDD_TERMINAL='xterm -e {cmd}' run c1 u1 --backend terminal); [ $? -eq 0 ] && ok || ko "TDD_TERMINAL: $out"

# refusals
out=$(run c1 nope); [ $? -eq 1 ] && ok || ko "unknown unit: $out"
(cd "$proj" && "$shell" "$scripts/campaign" unit c1 u2 --issue 13 --branch feat/13-x) >/dev/null 2>&1
out=$(run c1 u2 --backend headless); [ $? -eq 1 ] && ok || ko "no worktree yet: $out"
for a in '' 'c1' 'c1 u1 --backend x' 'c1 u1 --backend' 'C1 u1' 'c1 ../u1'; do
  eval "set -- $a"
  out=$(run "$@"); [ $? -eq 2 ] && ok || ko "usage: '$a' ($out)"
done

echo "launch-unit tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
