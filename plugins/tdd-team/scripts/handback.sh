#!/usr/bin/env bash
# handback.sh — SubagentStop hook, and PreToolUse for SubagentHandback: an agent's report is checked before anyone reads it.
#
# The orchestrator goes by one line, STATUS: done, blocked or failed. A report without it used to cost a new run or a
# guess. The agent is still there and knows the answer, so it is asked once, which costs one short reply:
#   - no STATUS line it can read: sent back once;
#   - the verifier says "done" and the gate does not: no gate since it started, one still running, one that failed, or
#     another coverage figure than the one measured. Sent back up to twice, then recorded as failed.
# An agent the guard stopped is never asked again. Claude Code hands a report over in one of two ways: as the last
# message, or through its SubagentHandback tool, whose text the stop event does not carry. This hook sees both and keeps
# the second beside the log. On a stop that goes through, run-log.sh records it.
# A check that cannot be made lets the report through. Written for bash 3.2 (macOS /bin/bash).
# shellcheck disable=SC2016  # $names inside single quotes are jq variables
set -u
here=$(cd "${BASH_SOURCE[0]%/*}" && pwd -P)
input=$(cat)
command -v jq >/dev/null 2>&1 || exit 0
field() { jq -r --arg k "$1" '.[$k] // empty | tostring' <<<"$input" 2>/dev/null; }
event=$(field hook_event_name) agent=$(field agent_type)
[[ $agent == tdd-team:?* ]] || exit 0
role=${agent#tdd-team:}
case "$event" in SubagentStop|PreToolUse) ;; *) exit 0 ;; esac
pass() { [ "$event" = SubagentStop ] || exit 0; "$BASH" "$here/run-log.sh" "$@" <<<"$input"; exit 0; }

# shellcheck source=plugins/tdd-team/scripts/root-lib.sh
. "$here/root-lib.sh"
# shellcheck source=plugins/tdd-team/scripts/status-lib.sh
. "$here/status-lib.sh"
root=$(work_root "${CLAUDE_PROJECT_DIR:-}" "$(field cwd)")
gitdir=$(git -C "$root" rev-parse --absolute-git-dir 2>/dev/null) || exit 0
safe() { printf '%s' "$1" | tr -c 'A-Za-z0-9_-' '_'; }
session=$(safe "$(field session_id)") id=$(safe "$(field agent_id)")
[ -n "$id" ] || pass
dir="$gitdir/tdd-team/runs/${session:-unknown}"; mkdir -p "$dir" 2>/dev/null || pass
[ ! -e "$dir/$id.stopped" ] || pass   # the guard ended it: its last words are the guard's

if [ "$event" = PreToolUse ]; then text=$(jq -r '.tool_input.message // empty | tostring' <<<"$input")
elif [ -s "$dir/$id.delivered" ]; then pass   # checked when it was delivered
else text=$(last_words "$(field last_assistant_message)" "$(field agent_transcript_path)"); fi
[ -n "$text" ] || [ "$event" = PreToolUse ] || pass   # nothing to read is not the same as nothing said

asked=$(cat "$dir/$id.asked" 2>/dev/null); [[ $asked =~ ^[0-9]+$ ]] || asked=0
back() {   # back REASON : the agent goes on, with what to correct
  echo $((asked + 1)) 2>/dev/null >"$dir/$id.asked" || pass   # unable to count, it could be sent back for ever
  if [ "$event" = SubagentStop ]; then jq -nc --arg r "$1" '{decision: "block", reason: $r}'
  else jq -nc --arg r "$1" '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}'; fi
  exit 0
}
status=$(status_of "$text")
if [ "$status" = unknown ]; then
  [ "$asked" -gt 0 ] || back "Your report has no STATUS line, so nobody can tell how the step ended. Send the whole report again with the hand-back block at its end, one of the three words on its first line: STATUS: done, STATUS: blocked or STATUS: failed. Do no more work."
fi

# the verifier's "done" is held against what the gate measured
if [ "$role:$status" = verifier:done ]; then
  branch=$(git -C "$root" symbolic-ref -q --short HEAD) || branch=detached
  gate="$(git_common "$root")/tdd-team/gates/$(printf '%s' "$branch" | tr -c 'A-Za-z0-9._-' '-')/result.json"
  # an agent that is asked to go on starts again: what its gate measured before that still holds for the same files
  read -r first since < <(jq -Rnr --arg id "$id" '[inputs | fromjson? | select(.event == "start" and .agent_id == $id) | .t] | "\(first // 0) \(last // 0)"' "$dir/events.jsonl" 2>/dev/null)
  tree=$(jq -r '.tree // empty' "$gate" 2>/dev/null)
  if [ -n "$tree" ] && [ "${first:-0}" != "${since:-0}" ] && [ "$(work_tree "$root")" = "$tree" ]; then since=$first; fi
  wrong=$(jq -rn --slurpfile g <(cat "$gate" 2>/dev/null) --argjson since "${since:-0}" --arg text "$text" '($g[0] // {}) as $g
    | ([$text | splits("\n") | capture("(^|[^A-Z_])COVERAGE:[*`\\s]*(?<n>[0-9]+([.][0-9]+)?) ?%").n | tonumber] | last) as $said
    | (($g.coverage // "") | rtrimstr("%") | tonumber? // null) as $is
    | if ($g.started // 0) < $since then "no gate has run since you started"
      elif $g.state == "running" then "the gate is still running: wait for it with gate wait"
      elif $g.state != "passed" then "the gate ended with \($g.state): \($g.why)"
      elif $is != null and $said != $is then "the gate measured COVERAGE: \($g.coverage), your report says \(if $said == null then "nothing" else "\($said)%" end)"
      else empty end' 2>/dev/null)
  if [ -n "$wrong" ]; then
    [ "$asked" -ge 2 ] || back "Your report says STATUS: done, but $wrong. Go by the gate: \"$here/gate\" wait prints its last summary again. Copy its lines into NEXT_INPUT and set STATUS from its RESULT line."
    [ "$event" = SubagentStop ] || printf '%s\n' failed 2>/dev/null >"$dir/$id.verdict"
    [ "$event" != SubagentStop ] || pass hook failed
  fi
fi
if [ "$event" = PreToolUse ]; then printf '%s\n' "$text" 2>/dev/null >"$dir/$id.delivered"; exit 0; fi
pass
