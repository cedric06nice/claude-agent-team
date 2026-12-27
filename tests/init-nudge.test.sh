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
export CLAUDE_CODE_FORK_SUBAGENT=0   # sessions that can wait for their agents; its own cases are below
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

# sessions that cannot wait for their agents: say so, unless a settings file or the session has the switch
export -n CLAUDE_CODE_FORK_SUBAGENT
run "$tmp/ready"; code=$?
if [ "$code" -eq 0 ] && jq -e '(.systemMessage | contains("wait for their agents") and contains("/tdd-team:init")) and (.hookSpecificOutput.additionalContext | contains("CLAUDE_CODE_FORK_SUBAGENT"))' "$tmp/out" >/dev/null 2>&1; then ok; else ko "cannot wait: nudges ($(cat "$tmp/out"))"; fi
echo '{"sandbox": {"enabled": true}, "env": {"CLAUDE_CODE_FORK_SUBAGENT": "1"}}' >"$tmp/ready/.claude/settings.local.json"
run "$tmp/ready"; expect_silent 'fork mode chosen here: silent' $?
echo '{"sandbox": {"enabled": true}}' >"$tmp/ready/.claude/settings.local.json"
mkdir -p "$HOME/.claude"; echo '{"env": {"CLAUDE_CODE_FORK_SUBAGENT": "0"}}' >"$HOME/.claude/settings.json"
run "$tmp/ready"; expect_silent 'switched off for the user: silent' $?
rm -f "$HOME/.claude/settings.json"
export CLAUDE_CODE_FORK_SUBAGENT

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

# sandbox on, but written by an older plugin: the installed init lists what it would add; nothing is written
expect_stale() {   # expect_stale NAME CODE TEXT
  if [ "$2" -eq 0 ] && jq -e --arg t "$3" '(.systemMessage | contains($t)) and (.systemMessage | contains("/tdd-team:init"))
      and (.hookSpecificOutput.additionalContext | contains($t))' "$tmp/out" >/dev/null 2>&1; then ok
  else ko "$1: exit $2, out '$(cat "$tmp/out")'"; fi
}
# shellcheck disable=SC2088  # the literal ~ spelling, as init writes it
tr_cache='~/Library/Caches/com.apple.dt.Xcode/TestReport'
git init -q "$tmp/old"; mkdir -p "$tmp/old/.claude"; echo '{"stack": "swift"}' >"$tmp/old/.claude/paths.json"
echo '{"sandbox": {"enabled": true, "network": {"allowedDomains": ["github.com", "api.github.com"]}, "excludedCommands": ["xcodebuild test *", "xcodebuild build *", "muter run *", "xcrun simctl list *", "xcrun simctl ui *", "xcrun simctl boot *", "swiftlint *"]}}' >"$tmp/old/.claude/settings.local.json"
before=$(snapshot "$tmp/old"); hb=$(snapshot "$HOME")
run "$tmp/old"; expect_stale 'stale swift sandbox: names the missing TestReport folder' $? "$tr_cache"
if [ "$before" = "$(snapshot "$tmp/old")" ] && [ "$hb" = "$(snapshot "$HOME")" ]; then ok; else ko 'stale check: wrote something (repo or home)'; fi
if grep -qF 'xcodebuild' "$tmp/out"; then ko 'stale check: lists entries already there'; else ok; fi
# on macOS init also wants the per-user temp and cache dirs, as getconf names them (none on Linux)
# and the folder device-run's turns are kept in, everywhere
turns='~'/Library/Caches/tdd-team; [ "$(uname)" = Darwin ] || turns="${XDG_CACHE_HOME:-~/.cache}/tdd-team"   # written as is in the settings
darwin_dirs=$(jq -nc --arg d "$turns" '[$d]')
for v in DARWIN_USER_TEMP_DIR DARWIN_USER_CACHE_DIR; do
  d=$(getconf "$v" 2>/dev/null) || continue
  d=$(cd "$d" 2>/dev/null && pwd -P) || continue
  darwin_dirs=$(jq -c --arg d "$d" '. + [$d]' <<<"$darwin_dirs")
done
jq --arg w "$tr_cache" --argjson d "$darwin_dirs" '.sandbox.filesystem.allowWrite = [$w] + $d' "$tmp/old/.claude/settings.local.json" >"$tmp/s.json" && mv "$tmp/s.json" "$tmp/old/.claude/settings.local.json"
run "$tmp/old"; expect_silent 'swift sandbox complete: silent' $?
jq --argjson d "$darwin_dirs" '.sandbox.filesystem.allowWrite = $d' "$tmp/old/.claude/settings.local.json" >"$tmp/s.json" && mv "$tmp/s.json" "$tmp/old/.claude/settings.local.json"
mkdir -p "$HOME/.claude"; jq -n --arg w "$tr_cache" '{sandbox: {filesystem: {allowWrite: [$w]}}}' >"$HOME/.claude/settings.json"
run "$tmp/old"; expect_silent 'entry in the user settings counts (lists combine): silent' $?
rm -f "$HOME/.claude/settings.json"
git init -q "$tmp/oldts"; mkdir -p "$tmp/oldts/.claude"; echo '{"stack": "typescript"}' >"$tmp/oldts/.claude/paths.json"
echo '{"sandbox": {"enabled": true}}' >"$tmp/oldts/.claude/settings.local.json"
run "$tmp/oldts"; expect_stale 'stale typescript sandbox: names the missing host' $? 'registry.npmjs.org'

# a name in CLAUDE.md that is not true here
git init -q "$tmp/name"; mkdir -p "$tmp/name/.claude" "$tmp/name/Tally.xcodeproj"; touch "$tmp/name/Tally.xcodeproj/project.pbxproj"
echo '{"stack": "swift"}' >"$tmp/name/.claude/paths.json"; cp "$tmp/old/.claude/settings.local.json" "$tmp/name/.claude/"
jq --arg w "$tr_cache" '.sandbox.filesystem.allowWrite += [$w]' "$tmp/name/.claude/settings.local.json" >"$tmp/s.json" && mv "$tmp/s.json" "$tmp/name/.claude/settings.local.json"
printf '## Versioning\n- **Swift / Xcode**: `MyApp.xcodeproj/project.pbxproj` → `MARKETING_VERSION`\n' >"$tmp/name/CLAUDE.md"
before=$(cat "$tmp/name/CLAUDE.md"; snapshot "$tmp/name")
run "$tmp/name"; code=$?
if [ "$code" -eq 0 ] && jq -e '(.systemMessage | contains("write Tally")) and (.hookSpecificOutput.additionalContext | contains("write Tally"))' "$tmp/out" >/dev/null 2>&1; then ok; else ko "placeholder in CLAUDE.md: exit $code, out '$(cat "$tmp/out")'"; fi
if [ "$before" = "$(cat "$tmp/name/CLAUDE.md"; snapshot "$tmp/name")" ]; then ok; else ko 'name check: wrote something'; fi
rm "$tmp/name/.claude/settings.local.json"; run "$tmp/name"; expect_sandbox_nudge 'with the sandbox off too: both are said' $?
if grep -qF 'write Tally' "$tmp/out" && jq -e . "$tmp/out" >/dev/null; then ok; else ko "both: '$(cat "$tmp/out")'"; fi

echo "init-nudge tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
