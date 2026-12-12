#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/init-nudge.sh (SessionStart hook).
# Usage: tests/init-nudge.test.sh [bash-binary]   (default: bash on PATH; CI also runs macOS /bin/bash 3.2)
# The hook only ever prints: it must exit 0 and write nothing, whatever it is given.
# shellcheck disable=SC2016  # the bash version is expanded by the shell under test, not here
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
hook="$repo/plugins/tdd-team/scripts/init-nudge.sh"
shell=${1:-bash}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/nudge-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
export GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home"
mkdir -p "$HOME"

pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }

run() {   # run CWD [PAYLOAD] → stdout in $tmp/out, exit code returned
  local payload=${2:-"{\"hook_event_name\":\"SessionStart\",\"source\":\"startup\",\"cwd\":\"$1\"}"}
  (cd "$1" && env -u CLAUDE_PROJECT_DIR "$shell" "$hook" <<<"$payload" >"$tmp/out" 2>"$tmp/err")
}
expect_silent() {   # expect_silent NAME CODE
  if [ "$2" -eq 0 ] && [ ! -s "$tmp/out" ] && [ ! -s "$tmp/err" ]; then ok; else ko "$1: exit $2, out '$(cat "$tmp/out")', err '$(cat "$tmp/err")'"; fi
}
snapshot() { (cd "$1" && find . -path ./.git -prune -o -print | sort); }

mkdir -p "$tmp/plain"
run "$tmp/plain"; expect_silent 'outside a git repo: silent' $?

git init -q "$tmp/ready"; mkdir -p "$tmp/ready/.claude" "$tmp/ready/sub"; echo '{}' >"$tmp/ready/.claude/paths.json"
echo '{"sandbox": {"enabled": true}}' >"$tmp/ready/.claude/settings.local.json"
run "$tmp/ready"; expect_silent 'paths.json present, sandbox on: silent' $?
run "$tmp/ready/sub"; expect_silent 'paths.json present, started in a subfolder: silent' $?

# a repository set up for the team, with the Bash sandbox off: say so
expect_sandbox_nudge() {   # expect_sandbox_nudge NAME CODE
  if [ "$2" -eq 0 ] && grep -qF 'sandbox' "$tmp/out" && grep -qF '/tdd-team:init' "$tmp/out"; then ok; else ko "$1: exit $2, out '$(cat "$tmp/out")'"; fi
}
git init -q "$tmp/off"; mkdir -p "$tmp/off/.claude"; echo '{}' >"$tmp/off/.claude/paths.json"
before=$(snapshot "$tmp/off")
run "$tmp/off"; expect_sandbox_nudge 'sandbox never set: nudges' $?
if [ "$before" = "$(snapshot "$tmp/off")" ]; then ok; else ko 'sandbox nudge: wrote something'; fi
echo '{"sandbox": {"enabled": false}}' >"$tmp/off/.claude/settings.local.json"
run "$tmp/off"; expect_sandbox_nudge 'sandbox off locally: nudges' $?
mkdir -p "$HOME/.claude"; echo '{"sandbox": {"enabled": true}}' >"$HOME/.claude/settings.json"
run "$tmp/off"; expect_sandbox_nudge 'local off beats user on: nudges' $?
rm "$tmp/off/.claude/settings.local.json"
run "$tmp/off"; expect_silent 'sandbox on for the user: silent' $?
echo '{"sandbox": {"enabled": false}}' >"$tmp/off/.claude/settings.json"
run "$tmp/off"; expect_sandbox_nudge 'project off beats user on: nudges' $?
echo 'not json' >"$tmp/off/.claude/settings.local.json"
run "$tmp/off"; code=$?
if [ "$code" -eq 0 ]; then ok; else ko "broken settings.local.json: exit $code"; fi
rm -f "$HOME/.claude/settings.json"

git init -q "$tmp/bare"; mkdir -p "$tmp/bare/sub"
before=$(snapshot "$tmp/bare")
run "$tmp/bare/sub"; code=$?
if [ "$code" -eq 0 ]; then ok; else ko "no paths.json: exit $code"; fi
if command -v jq >/dev/null 2>&1; then
  if jq -e '.systemMessage | test("/tdd-team:init")' "$tmp/out" >/dev/null 2>&1; then ok; else ko "no paths.json: systemMessage names /tdd-team:init ($(cat "$tmp/out"))"; fi
  if jq -e '.hookSpecificOutput.hookEventName == "SessionStart" and (.hookSpecificOutput.additionalContext | test("/tdd-team:init"))' "$tmp/out" >/dev/null 2>&1; then ok; else ko "no paths.json: additionalContext for Claude ($(cat "$tmp/out"))"; fi
else
  if grep -qF '/tdd-team:init' "$tmp/out"; then ok; else ko 'no paths.json: names /tdd-team:init'; fi
fi
if [ "$before" = "$(snapshot "$tmp/bare")" ]; then ok; else ko 'no paths.json: wrote something'; fi

run "$tmp/bare" 'not json at all'; code=$?
if [ "$code" -eq 0 ]; then ok; else ko "garbage input: exit $code"; fi

run "$tmp/plain" "{\"cwd\":\"$tmp/bare\"}"; code=$?
if [ "$code" -eq 0 ] && grep -qF '/tdd-team:init' "$tmp/out"; then ok; else ko "cwd from the payload wins over the process folder ($(cat "$tmp/out"))"; fi

echo "init-nudge tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
