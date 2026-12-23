#!/usr/bin/env bash
# tdd-team run log — SubagentStart / SubagentStop hook, also called by guard.sh for each refusal.
# Appends one JSON line per event to <git dir>/tdd-team/runs/<session>/events.jsonl, keeps each
# agent's hand-back block beside it (the checkpoint a resumed run reads), and rewrites
# <git dir>/tdd-team/report.md and resume.md after every stop.
#   run-log.sh                      hook mode: event read from the hook payload on stdin
#   run-log.sh refusal ROLE REASON RULE PROGRAM [slip]  guard mode: stdin is the PreToolUse payload the guard refused
# A logger must never change what happens: on SubagentStop, exit 2 or JSON on stdout would keep
# the agent running. So this always exits 0, prints nothing, and gives up silently on any error
# (stderr is silenced per command rather than for the whole script, so xtrace coverage still works).
# Written for bash 3.2 (macOS /bin/bash).
# shellcheck disable=SC2016  # $names inside single quotes are jq variables
set -u
exec >/dev/null
trap 'exit 0' EXIT

input=$(cat)
command -v jq || exit 0
jq -e 'type == "object"' <<<"$input" 2>/dev/null || exit 0
field() { jq -r --arg k "$1" '.[$k] // empty | tostring' <<<"$input" 2>/dev/null; }

mode=${1:-hook}
event=$(field hook_event_name)
agent=$(field agent_type)
case "$mode:$event" in
  refusal:*) kind=refusal role=${2:-unknown} ;;
  hook:SubagentStart) kind=start role=${agent#tdd-team:} ;;
  hook:SubagentStop) kind=stop role=${agent#tdd-team:} ;;
  *) exit 0 ;;
esac
# only the team's own agents: the guard already filters, the hooks see every subagent
[ "$kind" = refusal ] || [[ $agent == tdd-team:?* ]] || exit 0

# shellcheck source=plugins/tdd-team/scripts/root-lib.sh
. "${BASH_SOURCE[0]%/*}/root-lib.sh"
root=$(work_root "${CLAUDE_PROJECT_DIR:-}" "$(field cwd)")
{ [ -n "$root" ] && [ -d "$root" ]; } || exit 0
gitdir=$(git -C "$root" rev-parse --absolute-git-dir 2>/dev/null) || exit 0
branch=$(git -C "$root" symbolic-ref --quiet --short HEAD 2>/dev/null) || branch=""
head=$(git -C "$root" rev-parse --quiet --verify HEAD 2>/dev/null) || head=""
default=$(git -C "$root" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null) || default=""
default=${default#origin/}
# the base branch (or a detached HEAD) is where a run starts, before branch-preparer switches
base=false
case "$branch" in ""|main|master|"$default") base=true ;; esac

safe() { printf '%s' "$1" | tr -c 'A-Za-z0-9_-' '_'; }   # a path segment, never ../
session=$(safe "$(field session_id)")
[ -n "$session" ] || session=unknown
agent_id=$(safe "$(field agent_id)")
dir="$gitdir/tdd-team/runs/$session"
mkdir -p "$dir" 2>/dev/null || exit 0

line=$(jq -cn --arg session "$session" --arg event "$kind" --arg role "$role" --arg id "$agent_id" \
  --arg branch "$branch" --argjson base "$base" --arg head "$head" --argjson t "$(date +%s)" \
  --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  '{v: 1, ts: $ts, t: $t, session: $session, event: $event, role: $role, agent_id: $id,
    branch: $branch, base: $base, head: $head}')

case "$kind" in
  refusal)
    # one short line, so parallel appends stay whole
    # with the refused command or path, so a reason that does not quote it can still be traced
    what=$(jq -r '.tool_input | .command // .file_path // .notebook_path // empty | tostring' <<<"$input" 2>/dev/null)
    line=$(jq -c --arg tool "$(field tool_name)" --arg reason "${3:-}" --arg what "$what" \
      --arg rule "${4:-}" --arg program "${5:-}" --arg slip "${6:-}" \
      '. + {tool: $tool, rule: $rule, program: $program, input: ($what | .[0:300]), reason: ($reason | .[0:300])}
       + (if $slip == "" then {} else {slip: true} end)' <<<"$line") ;;
  stop)
    transcript=$(field agent_transcript_path)
    handback=$(field last_assistant_message)
    # the payload may omit the reply: fall back to the transcript's hand-back tool call or last text
    if [ -z "$handback" ] && [ -f "$transcript" ]; then
      handback=$(jq -Rr 'fromjson? | select(.type == "assistant") | .message.content[]?
        | if .type == "tool_use" and .name == "SubagentHandback" then .input.message
          elif .type == "text" then .text else empty end | tostring | @json' "$transcript" 2>/dev/null | tail -1 | jq -r .)
    fi
    # STATUS: done|blocked|failed ends its line, maybe in bold or after a sentence ("… STATUS: done.");
    # the last one wins, and the template line "done | blocked | failed" never counts
    status=$(jq -rn --arg m "$handback" \
      '[$m | splits("\n") | capture("(^|[^A-Za-z0-9_])[*_`]*STATUS[*_`]*:[*_`\\s]*(?<s>done|blocked|failed)[*_`]*[.!]?\\s*$"; "i").s]
       | last // "unknown" | ascii_downcase')
    line=$(jq -c --arg status "$status" --arg transcript "$transcript" \
      '. + {status: $status, transcript: $transcript}' <<<"$line")
    [ -n "$handback" ] && [ -n "$agent_id" ] && printf '%s\n' "$handback" 2>/dev/null >"$dir/$agent_id.handback" ;;
esac
printf '%s\n' "$line" 2>/dev/null >>"$dir/events.jsonl" || exit 0

# after each stop: the run report (shown at approval) and the resume summary (read by a resumed run)
if [ "$kind" = stop ] && [ -n "$branch" ]; then
  report="$(cd "$(dirname "$0")" && pwd -P)/tdd-report"
  for name in report resume; do
    out="$gitdir/tdd-team/$name.md"
    flag=""; [ "$name" = resume ] && flag=--resume
    # shellcheck disable=SC2086  # flag is one word or none
    "$BASH" "$report" --branch "$branch" $flag --out "$out.$$" 2>/dev/null \
      && mv -f "$out.$$" "$out" 2>/dev/null
    rm -f "$out.$$" 2>/dev/null
  done
fi
exit 0
