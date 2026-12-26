#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/run-log.sh (SubagentStart / SubagentStop hook, and the guard's refusal logger).
# Usage: tests/run-log.test.sh [bash-binary]   (default: bash on PATH; CI also runs macOS /bin/bash 3.2)
# The hook must never change what Claude Code does: it always exits 0 and prints nothing,
# whatever it is given. Each case checks the event line it appends to the run log.
# shellcheck disable=SC2016  # $names inside single quotes are jq variables
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
hook="$repo/plugins/tdd-team/scripts/run-log.sh"
shell=${1:-bash}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/run-log-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'chmod -R u+w "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home"
mkdir -p "$HOME"

pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }

# --- fixture: a repo on a feature branch, with origin/HEAD → main ------------------
git init -q --bare -b main "$tmp/origin.git" 2>/dev/null || { git init -q --bare "$tmp/origin.git"; git -C "$tmp/origin.git" symbolic-ref HEAD refs/heads/main; }
git clone -q "$tmp/origin.git" "$tmp/seed" 2>/dev/null
git -C "$tmp/seed" checkout -q -b main 2>/dev/null
git -C "$tmp/seed" commit -q --allow-empty -m '🎉 chore: init (coverage: 0.00%)'
git -C "$tmp/seed" push -q origin main 2>/dev/null
proj="$tmp/proj"
git clone -q "$tmp/origin.git" "$proj" 2>/dev/null
git -C "$proj" remote set-head origin main >/dev/null 2>&1
git -C "$proj" switch -q -c feat/7-thing
head=$(git -C "$proj" rev-parse HEAD)
runs="$proj/.git/tdd-team/runs"
SID=sess-1

# --- harness ---------------------------------------------------------------------
hookrun() {   # hookrun CWD PAYLOAD [ARGS...] → exit code; stdout/stderr in $tmp/out, $tmp/err
  local cwd=$1 payload=$2; shift 2
  (cd "$cwd" && env -u CLAUDE_PROJECT_DIR "$shell" "$hook" "$@" <<<"$payload" >"$tmp/out" 2>"$tmp/err")
}
start() {   # start AGENT_TYPE AGENT_ID [SESSION] [CWD]
  hookrun "${4:-$proj}" "$(jq -cn --arg t "$1" --arg i "$2" --arg s "${3:-$SID}" --arg d "${4:-$proj}" \
    '{session_id:$s,transcript_path:"/sessions/main.jsonl",cwd:$d,hook_event_name:"SubagentStart",agent_id:$i,agent_type:$t}')"
}
stop() {   # stop AGENT_TYPE AGENT_ID LAST_MESSAGE TRANSCRIPT [SESSION]
  hookrun "$proj" "$(jq -cn --arg t "$1" --arg i "$2" --arg m "$3" --arg p "$4" --arg s "${5:-$SID}" --arg d "$proj" \
    '{session_id:$s,cwd:$d,hook_event_name:"SubagentStop",stop_hook_active:false,agent_id:$i,agent_type:$t,agent_transcript_path:$p}
     + (if $m == "" then {} else {last_assistant_message:$m} end)')"
}
log() { cat "$runs/${1:-$SID}/events.jsonl" 2>/dev/null; }
last() { log "${2:-$SID}" | tail -1 | jq -r "$1"; }
lines() { log "${1:-$SID}" | grep -c . ; }

expect_quiet() {   # expect_quiet NAME CODE : exit 0, nothing on stdout or stderr
  if [ "$2" -eq 0 ] && [ ! -s "$tmp/out" ] && [ ! -s "$tmp/err" ]; then ok; else ko "$1: exit $2, out '$(cat "$tmp/out")', err '$(cat "$tmp/err")'"; fi
}
expect_eq() {   # expect_eq NAME WANT GOT
  if [ "$2" = "$3" ]; then ok; else ko "$1: got '$3', want '$2'"; fi
}

handback() {   # handback STATUS : a hand-back block as the agents write it
  printf 'Done.\n\n```\nSTATUS: %s\nFILES_TOUCHED: none\nNEXT_INPUT: COVERAGE: 91.00%%\nBLOCKERS: none\n```' "$1"
}
transcript() {   # transcript FILE KIND STATUS : a subagent transcript ending with a hand-back
  case "$2" in
    tool) jq -cn --arg m "$(handback "$3")" '{type:"assistant",message:{id:"m1",model:"claude-haiku-5-5",content:[{type:"tool_use",name:"SubagentHandback",input:{message:$m}}],usage:{input_tokens:1,output_tokens:2}}}' >"$1" ;;
    text) { jq -cn '{type:"assistant",message:{id:"m0",content:[{type:"text",text:"STATUS: failed"}]}}'
            jq -cn --arg m "$(handback "$3")" '{type:"assistant",message:{id:"m1",content:[{type:"text",text:$m}]}}'
            echo 'not json'; } >"$1" ;;
  esac
}

# --- start and stop ----------------------------------------------------------------
start tdd-team:verifier a1; expect_quiet 'start: quiet' $?
expect_eq 'start: one line' 1 "$(lines)"
expect_eq 'start: event' start "$(last .event)"
expect_eq 'start: role without the plugin prefix' verifier "$(last .role)"
expect_eq 'start: agent id' a1 "$(last .agent_id)"
expect_eq 'start: session' "$SID" "$(last .session)"
expect_eq 'start: branch' feat/7-thing "$(last .branch)"
expect_eq 'start: feature branch is not base' false "$(last .base)"
expect_eq 'start: head sha' "$head" "$(last .head)"
expect_eq 'start: the transcript of the session that leads' /sessions/main.jsonl "$(last .main)"
expect_eq 'start: schema version' 1 "$(last .v)"
expect_eq 'start: epoch seconds' number "$(last '.t | type')"
expect_eq 'start: ISO time' true "$(last '.ts | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$")')"

stop tdd-team:verifier a1 "$(handback failed)" "$tmp/none.jsonl"; expect_quiet 'stop: quiet' $?
expect_eq 'stop: two lines' 2 "$(lines)"
expect_eq 'stop: event' stop "$(last .event)"
expect_eq 'stop: status from the hand-back' failed "$(last .status)"
expect_eq 'stop: transcript path kept' "$tmp/none.jsonl" "$(last .transcript)"
expect_eq 'stop: hand-back saved whole for resume' "$(handback failed)" "$(cat "$runs/$SID/a1.handback")"
expect_eq 'stop: hand-back not copied into the log' null "$(last .last_assistant_message)"
if [ -s "$proj/.git/tdd-team/report.md" ]; then ok; else ko 'stop: report.md regenerated'; fi
if grep -qF 'feat/7-thing' "$proj/.git/tdd-team/report.md" 2>/dev/null; then ok; else ko 'stop: report is for the current branch'; fi
if grep -qF '# Resume: feat/7-thing' "$proj/.git/tdd-team/resume.md" 2>/dev/null; then ok; else ko 'stop: resume.md written for the current branch'; fi

# hand-back taken from the transcript when the hook payload has none
transcript "$tmp/t-tool.jsonl" tool 'done'
stop tdd-team:implementer a2 '' "$tmp/t-tool.jsonl"; expect_quiet 'stop via tool hand-back: quiet' $?
expect_eq 'stop: status from the SubagentHandback tool call' 'done' "$(last .status)"
expect_eq 'stop: tool hand-back saved' "$(handback 'done')" "$(cat "$runs/$SID/a2.handback")"
transcript "$tmp/t-text.jsonl" text blocked
stop tdd-team:merge-guard a3 '' "$tmp/t-text.jsonl"; expect_quiet 'stop via text: quiet' $?
expect_eq 'stop: status from the last text reply' blocked "$(last .status)"
stop tdd-team:committer a4 '' "$tmp/missing.jsonl"; expect_quiet 'stop, nothing to read: quiet' $?
expect_eq 'stop: no hand-back → unknown' unknown "$(last .status)"
stop tdd-team:committer a5 'no block here' "$tmp/missing.jsonl"
expect_eq 'stop: message without STATUS → unknown' unknown "$(last .status)"
stop tdd-team:committer a6 "$(printf 'x\nSTATUS: Done\n')" "$tmp/missing.jsonl"
expect_eq 'stop: status is lower-cased' 'done' "$(last .status)"
stop tdd-team:verifier a7 "$(printf 'All gates pass. STATUS: done.\n\nNEXT_INPUT: x\n')" "$tmp/missing.jsonl"
expect_eq 'stop: STATUS inside a sentence still counts' 'done' "$(last .status)"
stop tdd-team:verifier a8 "$(printf 'STATUS: failed\nretried\n**STATUS:** done\n')" "$tmp/missing.jsonl"
expect_eq 'stop: the last STATUS wins, markdown bold too' 'done' "$(last .status)"
stop tdd-team:verifier a9 "$(printf 'STATUS: done | blocked | failed is the format\n')" "$tmp/missing.jsonl"
expect_eq 'stop: STATUS with an unknown word does not count' 'unknown' "$(last .status)"
stop tdd-team:verifier a10 "$(printf 'the WORKSTATUS: done flag\n')" "$tmp/missing.jsonl"
expect_eq 'stop: STATUS inside a word does not count' 'unknown' "$(last .status)"

# --- refusals logged by the guard ----------------------------------------------------
pre=$(jq -cn --arg s "$SID" --arg d "$proj" '{session_id:$s,cwd:$d,hook_event_name:"PreToolUse",agent_id:"a7",agent_type:"tdd-team:implementer",tool_name:"Write",tool_input:{file_path:"test/x.test.ts"}}')
hookrun "$proj" "$pre" refusal implementer 'tests belong to test-writer: test/x.test.ts'; expect_quiet 'refusal: quiet' $?
expect_eq 'refusal: event' refusal "$(last .event)"
expect_eq 'refusal: role as the guard names it' implementer "$(last .role)"
expect_eq 'refusal: the refused path' test/x.test.ts "$(last .input)"
expect_eq 'refusal: tool' Write "$(last .tool)"
expect_eq 'refusal: reason' 'tests belong to test-writer: test/x.test.ts' "$(last .reason)"
expect_eq 'refusal: agent id' a7 "$(last .agent_id)"
long=$(head -c 2000 </dev/zero | tr '\0' r)
hookrun "$proj" "$pre" refusal implementer "$long"
expect_eq 'refusal: long reason cut to 300 characters' 300 "$(last '.reason | length')"
bash_pre=$(jq -cn --arg s "$SID" --arg d "$proj" '{session_id:$s,cwd:$d,hook_event_name:"PreToolUse",agent_id:"a8",agent_type:"tdd-team:verifier",tool_name:"Bash",tool_input:{command:"git -C x status"}}')
hookrun "$proj" "$bash_pre" refusal verifier 'git global options are not allowed'
expect_eq 'refusal: the refused command' 'git -C x status' "$(last .input)"
long_pre=$(jq -cn --arg s "$SID" --arg d "$proj" --arg c "$(head -c 2000 </dev/zero | tr '\0' c)" '{session_id:$s,cwd:$d,agent_type:"tdd-team:verifier",tool_name:"Bash",tool_input:{command:$c}}')
hookrun "$proj" "$long_pre" refusal verifier 'too long'
expect_eq 'refusal: long command cut to 300 characters' 300 "$(last '.input | length')"
expect_eq 'refusal: every line stays under 4 KB' 0 "$(log | awk 'length($0) >= 4096' | grep -c .)"

# --- never for other agents, never anything on stdout -----------------------------------
n=$(lines)
start general-purpose g1; expect_quiet 'other agent: quiet' $?
start Explore g2
start other-plugin:helper g3
expect_eq 'other agents are not logged' "$n" "$(lines)"
hookrun "$proj" 'not json'; expect_quiet 'garbage input: quiet' $?
hookrun "$proj" "$pre"; expect_quiet 'another hook event without refusal mode: quiet' $?
expect_eq 'another hook event: not logged' "$n" "$(lines)"
hookrun "$proj" ''; expect_quiet 'empty input: quiet' $?
hookrun "$proj" "$(jq -cn --arg d "$proj" '{cwd:$d,hook_event_name:"SubagentStart",agent_type:"tdd-team:verifier"}')"
expect_quiet 'no session id: quiet' $?
expect_eq 'no session id: logged as unknown' start "$(last .event unknown)"
start tdd-team:verifier b1 '../../evil'
if [ -e "$proj/.git/evil" ] || [ -e "$proj/evil" ]; then ko 'session id cannot leave the runs folder'; else ok; fi
expect_eq 'odd session id: sanitised' start "$(last .event ______evil)"

mkdir -p "$tmp/plain"
start tdd-team:verifier p1 "$SID" "$tmp/plain"; expect_quiet 'outside a git repo: quiet' $?
if [ -e "$tmp/plain/.git" ]; then ko 'outside a git repo: writes nothing'; else ok; fi

# --- base branch: the run before branch-preparer switches -------------------------------
git -C "$proj" switch -q main
start tdd-team:requirements-analyst r1 sess-2
expect_eq 'on main: base true' true "$(last .base sess-2)"
expect_eq 'on main: branch main' main "$(last .branch sess-2)"
git -C "$proj" checkout -q --detach
start tdd-team:branch-preparer r2 sess-2
expect_eq 'detached: base true' true "$(last .base sess-2)"
expect_eq 'detached: empty branch' '' "$(last .branch sess-2)"
git -C "$proj" switch -q feat/7-thing

# --- a log it cannot write must not matter -----------------------------------------------
chmod a-w "$runs/$SID" "$runs/$SID/events.jsonl"
n=$(lines)
start tdd-team:verifier w1; expect_quiet 'unwritable log: quiet' $?
stop tdd-team:verifier w1 "$(handback 'done')" "$tmp/none.jsonl"; expect_quiet 'unwritable log, stop: quiet' $?
chmod u+w "$runs/$SID" "$runs/$SID/events.jsonl"
expect_eq 'unwritable log: nothing appended' "$n" "$(lines)"

# --- parallel agents: every line lands whole ---------------------------------------------
for i in 1 2 3 4 5 6 7 8; do start tdd-team:test-writer "par$i" sess-3 & done; wait
expect_eq 'parallel starts: 8 lines' 8 "$(lines sess-3)"
expect_eq 'parallel starts: all valid JSON' 8 "$(log sess-3 | jq -c . 2>/dev/null | grep -c .)"

echo "run-log: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
