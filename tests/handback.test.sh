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

# --- the places a report names ----------------------------------------------------------------------------------------------
mkdir -p "$proj/src/core" "$proj/src/My Kit"; printf 'struct Money {\n  func add() {}\n}\n' >"$proj/src/core/Money.swift"; echo 'let gone = 1' >"$proj/src/core/Old.swift"; echo 'enum Kit {}' >"$proj/src/My Kit/Kit.swift"
git -C "$proj" add -A; git -C "$proj" commit -qm code; git -C "$proj" branch -f main; git -C "$proj" update-ref refs/remotes/origin/main main; rm "$proj/src/core/Old.swift"
plan() { printf 'STATUS: done\nFILES_TOUCHED: none\nREFERENCES:\n%s\nNEXT_INPUT: %s\nBLOCKERS: none' "$1" "${2:-x}"; }
ask() { jq -r '.hookSpecificOutput.permissionDecisionReason // .reason // "none"' <<<"${1:-null}"; }
starts() { jq -cn --arg d "$proj" --arg a "tdd-team:$1" '{session_id: "s1", cwd: $d, hook_event_name: "PreToolUse", tool_name: "Agent", tool_input: {subagent_type: $a, prompt: "x"}}' | "$shell" "$T/handback.sh" 2>&1; }
good="- src/core/Money.swift:1 Money
- \`$proj/src/core/Money.swift:2\` \`Money.add()\`
- src/core/Money.swift:1-3 struct Money
- src/My Kit/Kit.swift:1 Kit
- NEW src/cart/Cart.swift Cart.total
- NEW src/core/Money.swift Money.tax
- UNKNOWN: which currency"
new architect; out=$(delivers "$(plan "$good" 'see Money.swift:2 and src/cart/Cart.swift:4')"); is '' "$out" 'a plan that holds goes through'; is '' "$(starts test-writer)" 'and the tests start'; stops 'Bye.' >/dev/null; is 'done' "$(logged)" 'done'
new architect; out=$(delivers "$(plan '[src/core/Money.swift:1 Money, NEW src/a.swift A]')"); is '' "$out" 'on one line too'
bad() { new architect; out=$(ask "$(delivers "$(plan "$1" "${3:-x}")")"); has "$2" "$out" "a plan with: $1"; }
bad '- src/core/Money.swift:2 Money.convert(to:)' "'convert' is nowhere in that file"
bad '- src/core/Monei.swift:2 Money' 'no such file'
echo 'extension Money {}' >"$proj/src/core/Money+Tax.swift"
new architect; out=$(delivers "$(plan "$good" 'T is src/core. Money+Tax.swift:1, src/core/Money+Tax.swift:1, +Tax.swift:1 and T/Money.swift:2')"); is '' "$out" "an extension's file, and a folder the report has a letter for"
bad '- src/core/Money.swift:1 Money' '+Cost.swift:1: no such file' 'Money+Cost.swift:1'; bad '- src/core/Money.swift:1 Money' 'T/Tax.swift:3: no such file' 'T/Tax.swift:3'; rm "$proj/src/core/Money+Tax.swift"
bad '- src/core/Money.swift:40 Money' 'has no line 40'
bad '- NEW src/core/Money.swift' 'is there already'
bad '- src/core/Money.swift:1 Money' 'src/core/Tax.swift:3: no such file' 'as src/core/Tax.swift:3 does'
bad '- Money, from core' 'write it as path:line symbol'
bad '' 'there is no such block'
new architect; has 'there is no such block' "$(ask "$(delivers "$(report 'done')")")" 'no REFERENCES'
new architect; is '' "$(delivers "$(report blocked)")" 'a plan that is not done is not checked'

# a made-up symbol is stopped before any test is written: one correction, then blocked
made='- src/core/Money.swift:2 Money.convert(to:)'
new architect; out=$(delivers "$(plan "$made")"); is deny "$(jq -r .hookSpecificOutput.permissionDecision <<<"$out")" 'sent back'; has 'the only correction' "$(ask "$out")" 'and told it is the only time'
has 'test-writer cannot start' "$(ask "$(starts test-writer)")" 'no test is written on it'; has "'convert' is nowhere" "$(ask "$(starts implementer)")" 'and no code'; is '' "$(starts code-reviewer)" 'others may start'
out=$(delivers "$(plan "$made")"); is 'allow x blocked' "$(jq -r '.hookSpecificOutput | "\(.permissionDecision) \(.updatedInput.message | capture("NEXT_INPUT: (?<n>.*)").n) \(.updatedInput.message | split("\n") | last | ltrimstr("STATUS: "))"' <<<"$out")" 'the second time it is handed over as blocked'
has "'convert' is nowhere" "$(jq -r .hookSpecificOutput.updatedInput.message <<<"$out")" 'with what is wrong'
stops 'Bye.' >/dev/null; is blocked "$(logged)" 'logged as blocked'; has 'cannot start' "$(ask "$(starts test-writer)")" 'still no test'
log SubagentStart '{}'; has 'the only correction' "$(ask "$(delivers "$(plan "$made")")")" 'asked to go on, it may correct once again'; is '' "$(delivers "$(plan "$good")")" 'now it holds'; is '' "$(starts test-writer)" 'and the tests start'; stops 'Bye.' >/dev/null; is 'blocked done' "$(logged)" 'done'
new architect; stops "$(plan "$made")" >/dev/null; out=$(stops "$(plan "$made")"); has 'STATUS: blocked and these lines' "$(ask "$out")" 'as a last message: it says so itself'; is '' "$(stops "$(plan "$made")")" 'not for ever'; is blocked "$(logged)" 'blocked anyway'; has 'cannot start' "$(ask "$(starts test-writer)")" 'and no test'
new architect; is '' "$(stops "$(plan "$good")")" 'a good last message'; is '' "$(starts test-writer)" 'lifts it'

find='[must] src/core/Money.swift:2 — a
[must] src/core/Old.swift:1 — it was needed
[should] core/Money.swift:1-2 and .../core/Money.swift:3, see http://host.test:443 at 12:30 — b'
new code-reviewer; is '' "$(delivers "$find
$(report 'done')")" 'findings that hold, in a deleted file too'
new code-reviewer; out=$(delivers "$find
[must] $proj/src/core/Money.swift:77 — c
$(report 'done')"); is "- src/core/Money.swift:77: the file has no line 77" "$(ask "$out" | grep '^- ')" 'only the one that does not'
out=$(delivers "[must] src/core/Money.swift:77 — c
$(report 'done')"); has 'NOT FOUND, after one correction: drop' "$(jq -r .hookSpecificOutput.updatedInput.message <<<"$out")" 'still there: marked'; stops 'Bye.' >/dev/null; is 'done' "$(logged)" 'the review is done'
new security-reviewer; stops "nope.swift:1
$(report 'done')" >/dev/null; has 'without the findings' "$(ask "$(stops "nope.swift:1
$(report 'done')")")" 'as a last message: told to leave it out'; is '' "$(stops "$(report 'done')")" 'then it goes through'
new implementer; is '' "$(stops "nope.swift:1
$(report 'done')")" 'who writes is not asked'

# --- a plan too large for one unit ------------------------------------------------------------------------------------
mkdir -p "$proj/.claude"; echo '{"src": ["src/*"], "test": ["test/*", "src/*Tests/*"], "unit_max_files": 3}' >"$proj/.claude/paths.json"
wide() { printf 'STATUS: done\nFILES_TOUCHED: none\nREFERENCES:\n- src/core/Money.swift:1 Money\nCHANGES:\n%s\n%sNEXT_INPUT: x\nBLOCKERS: none' "$1" "${2:-}"; }
four='- src/a.swift
- NEW `src/b.swift`
- '"$proj"'/src/c+d.swift (the view)
- src/e.swift — new'
new architect; out=$(ask "$(delivers "$(wide "$four")")"); has 'changes 4 production files, and one unit may change 3' "$out" 'sent back for a split'; has 'SPLIT:' "$out" 'with its form'
is '' "$(delivers "$(wide "$four")")" 'once only'; is '' "$(starts test-writer)" 'it stops nothing by itself'; stops 'Bye.' >/dev/null; is 'done' "$(logged)" 'done'
new architect; is '' "$(delivers "$(wide "$four" 'SPLIT:
- 1: a (src/a.swift)
- 2: b
')")" 'a plan that has one'
new architect; is '' "$(delivers "$(wide "$four" 'SPLIT: none, one type
')")" 'or says why not'
new architect; has 'SPLIT:' "$(ask "$(delivers "$(wide "$four" 'SPLIT: none
')")")" 'a bare none is no answer'
new architect; is '' "$(delivers "$(wide '[src/a.swift, src/b.swift, src/c.swift, test/x.swift, src/ATests/y.swift, docs/z.md, src/a.swift]')")" 'tests, docs and repeats do not count'
new architect; is '' "$(delivers "$(plan "$good")")" 'no such block: nothing to count'
new architect; out=$(ask "$(delivers "$(plan "$made
CHANGES: src/1.swift, src/2.swift, src/3.swift, src/4.swift
")")"); has 'do not hold' "$out" 'both at once'; has 'changes 4 production' "$out" 'in one go'
echo '{"src": ["src/*"], "unit_max_files": 0}' >"$proj/.claude/paths.json"; new architect; is '' "$(delivers "$(wide "$four")")" 'no limit'

out=$(echo 'not json' | "$shell" "$T/handback.sh" 2>&1); is '0 ' "$? $out" 'garbage: quiet'
echo "handback tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
