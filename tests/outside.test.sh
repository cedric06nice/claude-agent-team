#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/outside.sh: the simulator scripts the guard starts outside the sandbox for a call
# it allowed. "Inside" is a PATH whose xcrun and xcodebuild fail, as they do in the sandbox.
# Usage: tests/outside.test.sh [bash-binary]
# shellcheck disable=SC2015,SC2016,SC2181  # ok||ko checks, literal $ in stubs, exit codes read after $( )
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
T="$repo/plugins/tdd-team/scripts"
shell=${1:-bash}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/outside-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home"
mkdir -p "$HOME" "$tmp/out" "$tmp/in"
pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
has() { case "$2" in *"$1"*) ok ;; *) ko "$3: lacks '$1' in: $2" ;; esac; }
is() { [ "$2" = "$1" ] && ok || ko "$3: want '$1', got '$2'"; }

cat >"$tmp/out/xcrun" <<'EOS'
#!/bin/sh
echo "$*" >>"$LOG"
case "$2" in
  list) cat "$SIM_JSON" ;;
  create) echo C0FFEE00-0000-0000-0000-000000000001
    jq --arg n "$3" '.devices[] += [{name: $n, udid: "C0FFEE00-0000-0000-0000-000000000001", state: "Shutdown", isAvailable: true}]' "$SIM_JSON" >"$SIM_JSON.t" && mv "$SIM_JSON.t" "$SIM_JSON" ;;
esac
EOS
cat >"$tmp/out/xcodebuild" <<'EOS'
#!/bin/sh
echo "xcodebuild $*" >>"$LOG"; echo "first line"; sleep "${SLOW:-0}"; echo "last line"; exit "${CODE:-0}"
EOS
for x in xcrun xcodebuild; do printf '#!/bin/sh\necho "sandboxed %s" >&2; exit 1\n' $x >"$tmp/in/$x"; done
chmod +x "$tmp"/*/xc*
export LOG="$tmp/log" SIM_JSON="$tmp/sims.json" TDD_OUTSIDE=1 TDD_DEVICE_SLOTS="$tmp/slots" TDD_DEVICE_POLL=1; : >"$LOG"
echo '{"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-26-0": [{"name": "iPhone 17", "udid": "A", "state": "Shutdown", "isAvailable": true, "deviceTypeIdentifier": "t"}]}}' >"$SIM_JSON"

main="$tmp/app"; git init -q -b main "$main"; mkdir -p "$main/.claude" "$main/App"
echo '{"stack": "swift", "src": ["App/*"], "test": ["AppTests/*"], "devices": ["iPhone 17"], "campaign": {"max_simulators": 4},
  "commands": {"test": "xcodebuild test {destinations}", "lint": "swiftlint --strict"}}' >"$main/.claude/paths.json"
git -C "$main" add -A; git -C "$main" commit -qm init
wt="$main/.claude/worktrees/x"; git -C "$main" worktree add -q -b feat/1-a "$wt"
guard() {   # guard ROLE COMMAND : outside, as hooks run
  jq -cn --arg a "$1" --arg c "$2" --arg d "$wt" --arg s "s$RANDOM$RANDOM" '{agent_type: $a, session_id: $s, tool_use_id: "t", tool_name: "Bash", tool_input: {command: $c}, cwd: $d}' \
    | (cd "$wt" && PATH="$tmp/out:$PATH" CLAUDE_PROJECT_DIR="$main" "$shell" "$T/guard.sh" 2>&1)
}
inside() { (cd "$wt" && PATH="$tmp/in:$PATH" "$shell" "$T/device-run" "$@" 2>&1); }
jobs_left() { find "$main/.git/tdd-team/outside" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l | tr -d ' '; }

out=$(inside test); [ $? -ne 0 ] && ok || ko 'without the guard nothing leaves the sandbox'; has 'out of reach' "$out" 'and it says why'
out=$(guard verifier "\"$T/device-run\" test"); is 0 $? "allowed: $out"; is '' "$out" 'and quiet'
out=$(inside test); is 0 $? "it runs outside: $out"
has 'first line' "$out" 'its output comes back'; has 'last line' "$out" 'all of it'
has "xcodebuild test -destination platform=iOS Simulator,id=C0FFEE00-0000-0000-0000-000000000001" "$(cat "$LOG")" "on the unit's own simulator"
is 0 "$(jobs_left)" 'nothing left'
export CODE=65; guard verifier "\"$T/device-run\" test" >/dev/null; unset CODE; inside test >/dev/null; is 65 $? 'its exit code comes back'
n=$(grep -c '^xcodebuild' "$LOG"); out=$(inside test); [ $? -ne 0 ] && ok || ko 'one allowed call is one run'; is "$n" "$(grep -c '^xcodebuild' "$LOG")" 'not two'

: >"$LOG"; guard code-reviewer "\"$T/device-run\" test" >/dev/null; is 2 $? 'refused by the guard'
sleep 1; is '' "$(grep '^xcodebuild' "$LOG")" 'starts nothing'; is 0 "$(jobs_left)" 'and leaves nothing'
guard verifier "\"$T/device-run\" test" >/dev/null; sleep 2; is '' "$(grep '^xcodebuild' "$LOG")" 'nothing runs before the allowed command itself does'
out=$(inside suite:nope); [ $? -ne 0 ] && ok || ko 'another call does not get it'; inside test >/dev/null; is 0 $? 'the one that was allowed does'

# two calls at the same moment, where mkdir can succeed for both: one follows the run, the other does not get it
printf '#!/bin/sh\n/bin/mkdir "$@" 2>/dev/null\nexit 0\n' >"$tmp/in/mkdir"; chmod +x "$tmp/in/mkdir"
export SLOW=2; guard verifier "\"$T/device-run\" test" >/dev/null; unset SLOW
inside test >"$tmp/o1" & inside test >"$tmp/o2" & wait
rm "$tmp/in/mkdir"; is 1 "$(cat "$tmp/o1" "$tmp/o2" | grep -c 'last line')" 'one call follows one run'

# the call is stopped: so is the run
export SLOW=30; guard verifier "\"$T/device-run\" test" >/dev/null; unset SLOW
(cd "$wt" && PATH="$tmp/in:$PATH" exec "$shell" "$T/device-run" test >"$tmp/o" 2>&1) & p=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do grep -q 'first line' "$tmp/o" 2>/dev/null && break; sleep 1; done
kill -9 $p; wait $p 2>/dev/null
for _ in 1 2 3 4 5 6 7 8; do [ "$(jobs_left)" = 0 ] && break; sleep 1; done
is 0 "$(jobs_left)" 'a stopped call ends its run'; is 0 "$(find "$tmp/slots" -name 'slot-*' | wc -l | tr -d ' ')" 'and gives its turn back'
(cd "$wt" && PATH="$tmp/out:$PATH" "$shell" "$T/outside.sh" run "$tmp/x" 1 "$wt" guard.sh 2>/dev/null); [ $? -ne 0 ] && ok || ko 'only the simulator scripts'

# the campaign cleans a merged unit's worktree itself: no sandboxed session can write in another one's
printf '#!/bin/sh\necho MERGED\n' >"$tmp/out/gh"; chmod +x "$tmp/out/gh"
TIP=$(git -C "$wt" rev-parse HEAD); rec="$main/.git/tdd-team/campaigns/c1"; mkdir -p "$rec" "$wt/.tdd-team"; printf '.tdd-team/\n.claude/worktrees/\n' >>"$main/.git/info/exclude"
jq -n --arg t "$wt" --arg h "$TIP" '[{unit: "u1", issues: [1], branch: "feat/1-a", files: ["App/a"], after: [], state: "merged", worktree: $t, merged_head: $h, pr: 3}]' >"$rec/units.json"
unit_wt=$wt; wt=$main
lead() { jq -cn --arg c "$1" --arg d "$main" '{session_id: "boss", tool_use_id: "t", tool_name: "Bash", tool_input: {command: $c}, cwd: $d}' | (cd "$main" && PATH="$tmp/out:$PATH" CLAUDE_PROJECT_DIR="$main" "$shell" "$T/guard.sh" 2>&1); }
lead "\"$T/campaign\" lead c1" >/dev/null
out=$(cd "$main" && "$shell" "$T/campaign" clean c1 u1 2>&1); [ $? -ne 0 ] && ok || ko "not without the guard: $out"
out=$(lead "\"$T/campaign\" clean c1 u1"); is 0 $? "allowed: $out"
out=$(cd "$main" && "$shell" "$T/campaign" clean c1 u1 2>&1); is 0 $? "in one go: $out"; has 'u1: cleaned' "$out" 'and its word comes back'
[ ! -e "$unit_wt/.tdd-team" ] && ok || ko 'its files are gone'; is '' "$(git -C "$unit_wt" branch --show-current)" 'its branch is free'
is cleaned "$(jq -r '.[0].state' "$rec/units.json")" 'and it is on record'; is 0 "$(jobs_left)" 'nothing left running'

echo "outside tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
