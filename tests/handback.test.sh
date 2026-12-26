#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/handback.sh: a report without a status, or a verifier's "done" the gate does not
# bear out, goes back to the agent; everything else goes through and is logged.
# Usage: tests/handback.test.sh [bash-binary]
# shellcheck disable=SC2015,SC2016,SC2181  # ok||ko checks, $names in jq programs, exit codes read after $( )
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
T="$repo/plugins/tdd-team/scripts"
shell=${1:-bash}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/handback-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home"
mkdir -p "$HOME"
pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
has() { case "$2" in *"$1"*) ok ;; *) ko "$3: lacks '$1' in: $2" ;; esac; }
is() { [ "$2" = "$1" ] && ok || ko "$3: want '$1', got '$2'"; }

proj="$tmp/proj"; git init -q -b main "$proj"; git -C "$proj" commit -q --allow-empty -m init; git -C "$proj" switch -qc feat/1-a
runs="$proj/.git/tdd-team/runs/s1"; N=0 ID=a0 R=""
new() { N=$((N + 1)) ID="a$N" R=$1; log SubagentStart '{}'; }   # new ROLE : an agent that has just started
send() { jq -cn --arg e "$1" --arg r "$R" --arg i "$ID" --arg d "$proj" --argjson x "$2" '{session_id: "s1", cwd: $d, hook_event_name: $e, agent_type: "tdd-team:\($r)", agent_id: $i} + $x'; }
log() { send "$1" "$2" | "$shell" "$T/run-log.sh"; }
hook() { send "$1" "$2" | "$shell" "$T/handback.sh" 2>&1; }
stops() { hook SubagentStop "$(jq -n --arg m "$1" '{last_assistant_message: $m, stop_hook_active: false}')"; }
delivers() { hook PreToolUse "$(jq -n --arg m "$1" '{tool_name: "SubagentHandback", tool_input: {message: $m}}')"; }
logged() { jq -r --arg i "$ID" 'select(.event == "stop" and .agent_id == $i) | .status' "$runs/events.jsonl" | paste -sd ' ' -; }
report() { printf 'Notes.\nSTATUS: %s\nFILES_TOUCHED: none\nNEXT_INPUT: %s\nBLOCKERS: none' "$1" "${2:-x}"; }

# --- the status line --------------------------------------------------------------------------------------------
new implementer; out=$(stops "$(report 'done')"); is '' "$out" 'a whole report goes through'; is 'done' "$(logged)" 'and is logged'
new implementer; out=$(stops 'All tests pass now.')
is block "$(jq -r .decision <<<"$out")" 'no status: sent back'; has 'STATUS: done, STATUS: blocked or STATUS: failed' "$(jq -r .reason <<<"$out")" 'with what is missing'; is '' "$(logged)" 'not a stop yet'
out=$(stops "$(report 'done')"); is '' "$out" 'then it goes through'; is 'done' "$(logged)" 'one stop, with its status'
new implementer; stops 'x' >/dev/null; out=$(stops 'still nothing'); is '' "$out" 'asked once only'; is unknown "$(logged)" 'and logged as it is'
new architect; out=$(stops 'STATUS: done | blocked | failed'); is block "$(jq -r .decision <<<"$out")" 'the template line is no status'
new implementer; mkdir -p "$runs"; : >"$runs/$ID.stopped"; out=$(stops 'Stopped after a repeated refusal (implementer).'); is '' "$out" 'stopped by the guard: not asked'; is blocked "$(logged)" 'that is blocked'
R=other ID=z; out=$(send SubagentStop '{"last_assistant_message": "hello"}' | sed 's/tdd-team:other/Explore/' | "$shell" "$T/handback.sh"); is '' "$out" 'other agents are not ours'

# --- a report delivered by the tool: the stop event only has a closing line --------------------------------------------
new implementer; out=$(delivers 'All done.'); is deny "$(jq -r .hookSpecificOutput.permissionDecision <<<"$out")" 'no status: not delivered'
out=$(delivers "$(report failed 'left: 2')"); is '' "$out" 'delivered'; out=$(stops 'Handed back.'); is '' "$out" 'the closing line is not judged'
is failed "$(logged)" 'the status of the delivered report'; has 'left: 2' "$(cat "$runs/$ID.handback")" 'and its text is what a resume reads'
new implementer; jq -cn --arg m "$(report 'done')" '{type: "assistant", message: {content: [{type: "tool_use", name: "SubagentHandback", input: {message: $m}}]}}' >"$tmp/t"
out=$(hook SubagentStop "$(jq -n --arg t "$tmp/t" '{last_assistant_message: "Bye.", agent_transcript_path: $t}')"); is '' "$out" 'delivered unseen: read from the transcript'; is 'done' "$(logged)" 'with its status'

# --- the verifier's "done" is held against the gate ----------------------------------------------------------------------
g="$proj/.git/tdd-team/gates/feat-1-a"; mkdir -p "$g"
gate() { jq -n --arg s "$1" --arg c "$2" --argjson t "$(($(date +%s) + ${3:-0}))" '{state: $s, coverage: $c, started: $t, why: "lint"}' >"$g/result.json"; }
rm -f "$g/result.json"; new verifier; out=$(stops "$(report 'done')"); has 'no gate has run since you started' "$(jq -r .reason <<<"$out")" 'no gate at all'
gate passed '' -100; new verifier; out=$(stops "$(report 'done')"); has 'no gate has run' "$out" 'one from before it started'
gate passed ''; out=$(stops "$(report 'done')"); is '' "$out" 'its own gate passed'; is 'done' "$(logged)" 'done'
new verifier; gate failed '91.00%'; out=$(stops "$(report 'done' 'COVERAGE: 91.00%')"); has 'the gate ended with failed: lint' "$out" 'a failed gate'
out=$(stops "$(report 'done')"); is block "$(jq -r .decision <<<"$out")" 'a second time'; out=$(stops "$(report 'done')"); is '' "$out" 'not for ever'; is failed "$(logged)" 'and it counts as failed'
new verifier; gate failed ''; out=$(stops "$(report failed)"); is '' "$out" 'failed is believed'
new verifier; gate running ''; out=$(stops "$(report 'done')"); has 'still running' "$out" 'a running gate'
new verifier; gate passed '91.00%'; out=$(stops "$(report 'done' 'COVERAGE: 98.00%')"); has 'measured COVERAGE: 91.00%, your report says 98' "$out" 'another figure'
out=$(stops "$(report 'done' 'DIFF_COVERAGE: 91.00%')"); has 'says nothing' "$out" 'no figure'
new verifier; gate passed '91.00%'; out=$(stops "$(report 'done' 'COVERAGE: 91.00%')"); is '' "$out" 'the same figure'
new verifier; gate failed ''; for _ in 1 2; do delivers "$(report 'done')" >/dev/null; done; out=$(delivers "$(report 'done')"); is '' "$out" 'delivered the third time'; stops 'Bye.' >/dev/null; is failed "$(logged)" 'counts as failed here too'

# asked to go on, it starts again: the gate it ran before still speaks for the same files
later() { jq -c --arg i "$ID" 'if .agent_id == $i and .event == "start" then .t -= 200 else . end' "$runs/events.jsonl" >"$tmp/e" && mv "$tmp/e" "$runs/events.jsonl"; log SubagentStart '{}'; }
tree() { git -C "$proj" add -A; git -C "$proj" write-tree; }
new verifier; later; gate passed '91.00%' -100; jq --arg t "$(tree)" '.tree = $t' "$g/result.json" >"$tmp/r" && mv "$tmp/r" "$g/result.json"
out=$(stops "$(report 'done' 'COVERAGE: 91.00%')"); is '' "$out" 'the same files: its gate counts'; is 'done' "$(logged)" 'done, not failed'
echo x >"$proj/f"; log SubagentStart '{}'; out=$(stops "$(report 'done' 'COVERAGE: 91.00%')"); has 'no gate has run' "$out" 'changed since: it does not'
new verifier; rm "$proj/f"; out=$(stops "$(report 'done' 'COVERAGE: 91.00%')"); has 'no gate has run' "$out" 'nor does the gate of an agent before it'

out=$(echo 'not json' | "$shell" "$T/handback.sh" 2>&1); is '0 ' "$? $out" 'garbage: quiet'
echo "handback tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
