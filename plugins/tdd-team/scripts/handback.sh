#!/usr/bin/env bash
# handback.sh — SubagentStop hook, and PreToolUse for SubagentHandback: an agent's report is checked before anyone reads it.
# PreToolUse for Agent too: nobody writes a test or code on a plan that names what does not exist.
#
# The orchestrator goes by one line, STATUS: done, blocked or failed. A report without it used to cost a new run or a
# guess. The agent is still there and knows the answer, so it is asked once, which costs one short reply:
#   - no STATUS line it can read: sent back once;
#   - the verifier says "done" and the gate does not: no gate since it started, one still running, one that failed, or
#     another coverage figure than the one measured. Sent back up to twice, then recorded as failed;
#   - the architect's plan names a file or symbol that is not there (refs-lib.sh). Sent back once; still wrong, the plan
#     is blocked, and test-writer and implementer do not start before a plan that holds;
#   - that plan changes more production files than unit_max_files (15) and proposes no split. Sent back once;
#   - a finding cites a file or line that is not there. Sent back once; then those findings are marked, to be dropped.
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
tool=$(field tool_name) start=""
case "$event:$tool" in PreToolUse:Agent|PreToolUse:Task) start=$(jq -r '.tool_input.subagent_type // empty | tostring' <<<"$input")
  case "$start" in tdd-team:test-writer|tdd-team:implementer) ;; *) exit 0 ;; esac ;; esac
[ -n "$start" ] || [[ $agent == tdd-team:?* ]] || exit 0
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
dir="$gitdir/tdd-team/runs/${session:-unknown}"
deny() { jq -nc --arg r "$1" '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}'; }
if [ -n "$start" ]; then
  [ ! -s "$dir/plan.wrong" ] || deny "${start#tdd-team:} cannot start: the architect's plan names what is not in the project.
$(cat "$dir/plan.wrong")
Ask the user what is meant, then start the architect again with the answer. This is lifted by a plan whose references all hold."
  exit 0
fi
[ -n "$id" ] || pass
mkdir -p "$dir" 2>/dev/null || pass
[ ! -e "$dir/$id.stopped" ] || pass   # the guard ended it: its last words are the guard's

if [ "$event" = PreToolUse ]; then
  text=$(jq -r '.tool_input.message // empty | tostring' <<<"$input")
  rm -f "$dir/$id.verdict"   # what was said of an earlier report of the same agent
elif [ -s "$dir/$id.delivered" ]; then pass   # checked when it was delivered
else text=$(last_words "$(field last_assistant_message)" "$(field agent_transcript_path)"); fi
[ -n "$text" ] || [ "$event" = PreToolUse ] || pass   # nothing to read is not the same as nothing said

asked=$(cat "$dir/$id.asked" 2>/dev/null); [[ $asked =~ ^[0-9]+$ ]] || asked=0
back() {   # back REASON : the agent goes on, with what to correct
  echo $((asked + 1)) 2>/dev/null >"$dir/$id.asked" || pass   # unable to count, it could be sent back for ever
  if [ "$event" = SubagentStop ]; then jq -nc --arg r "$1" '{decision: "block", reason: $r}'
  else deny "$1"; fi
  exit 0
}
has_split() {   # the plan proposes parts, or says why there are none: a bare "none" is no answer
  awk '/^[*_ \t]*SPLIT[*_]*:/ { sub(/^[^:]*:[*_ \t]*/, ""); at = 1 } at && /[^ \t]/ { hit = !($0 ~ /^[A-Z_]+:/ || tolower($0) ~ /^[[(]?none[])]?[. \t]*$/); exit } END { exit !hit }' <<<"$text"
}
too_many() {   # too_many : "COUNT LIMIT" when the plan's CHANGES are more production files than one unit may change
  local most
  most=$(jq -r '.unit_max_files // 15 | numbers' "$root/.claude/paths.json" 2>/dev/null) || return 0
  [[ $most =~ ^[1-9][0-9]*$ ]] || return 0
  jq -rn --arg t "$text" --arg root "${root%/}/" --argjson most "$most" --slurpfile p "$root/.claude/paths.json" '
    def globs($g): [$g[]? | strings | gsub("(?<c>[.+^$(){}|\\\\\\[\\]])"; "\\\(.c)") | gsub("[*]+"; ".*") | gsub("[?]"; ".") | "^" + . + "$"];
    def fits($l): . as $f | any($l[]; . as $re | $f | test($re));
    globs($p[0].src) as $src | globs($p[0].test) as $test
    | [label $done | ($t | split("\n")) as $l | ([range($l | length) | select($l[.] | test("^[*_\\s]*CHANGES[*_]*:"))] | last // empty) as $at
        | ($l[$at] | sub("^[*_\\s]*CHANGES[*_]*:"; "")), ($l[$at + 1:][] | if test("^[*_\\s]*[A-Z][A-Z_]{3,}[*_]*:") then break $done else . end)]
    | map(gsub("[`\\[\\]]"; "") | splits(",\\s+|^\\s*[-*•]\\s+") | sub("^\\s*(NEW|DELETE)\\s+"; "") | sub("^\\s+"; "") | ltrimstr($root) | ltrimstr("./") | sub("(:[0-9].*|\\s+[(—–-].*|\\s+)$"; ""))
    | unique | map(select(. != "" and fits($src) and (fits($test) | not))) | length | select(. > $most) | "\(.) \($most)"' 2>/dev/null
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

# what a report says is there is looked up. "!" is not there, "?" is only not written as asked
new="" wrong="" listed="" missing=""
turn=$(cat "$dir/$id.refs" 2>/dev/null); [[ $turn =~ ^[0-9]+$ ]] || turn=0
case "$role:$status" in
  architect:done|requirements-analyst:done|test-reviewer:done|code-reviewer:done|architecture-guard:done|security-reviewer:done|comment-cleaner:done)
    # shellcheck source=plugins/tdd-team/scripts/refs-lib.sh
    . "$here/refs-lib.sh"
    wrong=$([ "$role" != architect ] || plan_refs "$root" "$text"; cited_refs "$root" "$text")
    listed=$(awk -F'\t' 'NF { print "- " $2 ": " $3 }' <<<"$wrong" | sort -u)
    missing=$(awk -F'\t' '$1 == "!" { print "- " $2 ": " $3 }' <<<"$wrong" | sort -u)
    [ "$role" != architect ] || printf '%s' "$missing" 2>/dev/null >"$dir/plan.wrong" ;;
esac
# a change that is too large for one session is split before anything is built on the plan
large=""
if [ "$role:$status:$turn" = architect:done:0 ] && ! has_split; then
  read -r count most < <(too_many)
  [ -z "${most:-}" ] || large="The plan changes $count production files, and one unit may change $most (unit_max_files). A session that holds more mixes things up. Add this under CHANGES and send the whole report again:
SPLIT:
- 1: <what works for the user or the code once this part alone is merged> (<its production files>)
- 2: …
Each part is built, tested and merged by itself, in that order. If no part can stand alone, write 'SPLIT: none, <why>'."
fi
send() { echo $((turn + 1)) 2>/dev/null >"$dir/$id.refs" || pass; back "$1"; }
[ -z "$large" ] || [ -n "$listed" ] || send "$large"
if [ -n "$listed" ] && [ "$turn" = 0 ]; then
  if [ "$role" = architect ]; then send "These references of your plan do not hold:
$listed
Look each one up and send the whole report again. Existing code is 'path:line symbol', what this change makes is 'NEW path symbol'. What you cannot find is 'UNKNOWN: what', never a guess. This is the only correction: a plan that still names what is not there stops the run.${large:+

$large}"
  else send "These places do not exist:
$listed
Open each file, correct its path and line, or take the finding out. Then send the whole report again."; fi
elif [ -n "$missing" ] && [ "$event" = PreToolUse ]; then
  # the reader gets the report with the check's word on it: it goes by the last STATUS line
  if [ "$role" = architect ]; then
    new="$text

REFERENCES NOT FOUND, after one correction:
$missing
STATUS: blocked"
    printf '%s\n' blocked 2>/dev/null >"$dir/$id.verdict"
  else new="$text

NOT FOUND, after one correction: drop whatever rests on one of these.
$missing"; fi
elif [ -n "$missing" ]; then
  # a last message cannot be changed from here, so the agent says it itself
  if [ "$role" = architect ]; then
    [ "$turn" -ge 2 ] || send "Still not in the project:
$missing
Stop here. Send the report again with STATUS: blocked and these lines under BLOCKERS."
    rm -f "$dir/$id.refs"
    pass hook blocked
  fi
  [ "$turn" -ge 2 ] || send "Still not there:
$missing
Send the report again without the findings that cite them."
fi
rm -f "$dir/$id.refs"
[ "$event" != SubagentStop ] || pass
[ -z "$new" ] || { text=$new; jq -c --arg m "$new" '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "allow", updatedInput: (.tool_input + {message: $m})}}' <<<"$input"; }
printf '%s\n' "$text" 2>/dev/null >"$dir/$id.delivered"
