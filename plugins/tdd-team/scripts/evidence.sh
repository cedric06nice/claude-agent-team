#!/usr/bin/env bash
# evidence.sh — PostToolUse and PostToolUseFailure hook for Bash: records which gates passed on which commit.
#
# An agent's report that the tests pass is a claim. The guard notes each complete gate command the verifier starts
# (gate_start), with the commit and whether everything was committed; this hook notes how it ended. No agent can
# write either file. <git common dir>/tdd-team/evidence/<commit>.json: {schema, commit, checks: {<gate>: {result,
# command, at}}}; result is passed, failed or empty (it looked at no file). A result counts only when the commit was the same, and clean, before and after.
# A run that moved to the background has not ended: it counts once wait-result has seen its output file complete,
# by the exit code on the file's last line. Mutation testing also names its files: checks.mutation is {result: ran or
# failed, files: [every file a run on this commit covered], reason: why the last one failed}, and holds no score.
# Never blocks and prints nothing. Written for bash 3.2 (macOS /bin/bash).
set -u
export LC_ALL=C
exec >/dev/null 2>&1
command -v jq || exit 0
input=$(cat)
[ "$(jq -r '.agent_type // empty' <<<"$input")" = tdd-team:verifier ] || exit 0
here=${BASH_SOURCE[0]%/*}
# shellcheck source=plugins/tdd-team/scripts/root-lib.sh
. "$here/root-lib.sh"
# shellcheck source=plugins/tdd-team/scripts/lock-lib.sh
. "$here/lock-lib.sh"
root=$(work_root "${CLAUDE_PROJECT_DIR:-}" "$(jq -r '.cwd // empty' <<<"$input")")
gitdir=$(git -C "$root" rev-parse --absolute-git-dir) || exit 0
common=$(git_common "$root"); [ -n "$common" ] || exit 0
gates="$gitdir/tdd-team/gates"
id=$(jq -r '.tool_use_id // empty' <<<"$input" | tr -c 'A-Za-z0-9_\n-' '_')
event=$(jq -r '.hook_event_name // empty' <<<"$input")

started="$gates/$id.json" result=failed
[ "$event" = PostToolUse ] && result=passed
said=$(jq -r '.tool_response | if type == "object" then [.stdout, .stderr] else [.] end | map(strings) | join("\n")' <<<"$input")
[ "$result" = passed ] || said=$(jq -r '.error // empty | strings' <<<"$input")
cmd=$(jq -r '.tool_input.command // empty' <<<"$input")
# only the file the session itself keeps for a background task: one inside the project could be anyone's
wait_re='/wait-result"? +"?([^" ]*/claude(-[0-9]+)?/[^/" ]+/'$(jq -r '.session_id // empty' <<<"$input" | tr -cd 'A-Za-z0-9_-')'/tasks/([A-Za-z0-9_-]+)[.]output)"? '
if [ "$result" = passed ] && [[ $cmd =~ $wait_re ]]; then
  started="$gates/bg-${BASH_REMATCH[3]}.json" said=$(tail -n 200 "${BASH_REMATCH[1]}")
  case "$(tail -n 1 "${BASH_REMATCH[1]}")" in "[exited with code 0]") ;; "[exited with code "*"]") result=failed ;; *) exit 0 ;; esac
fi
[ -n "$id" ] && [ -f "$started" ] || exit 0
bg=$(jq -r '.tool_response | objects | .backgroundTaskId // empty' <<<"$input" | tr -c 'A-Za-z0-9_\n-' '_')
if [ -n "$bg" ]; then mv "$started" "$gates/bg-$bg.json"; exit 0; fi
s=$(cat "$started"); rm -f "$started"
[ "$result" = passed ] && checked_nothing "$said" && result=empty   # it looked at no file: not a pass
mut=$(jq -r 'if .gates == ["mutation"] then 1 else 0 end' <<<"$s") untracked=normal
if [ "$mut" = 1 ]; then
  untracked=no   # the report a mutation tool leaves changes nothing in what it tested
  [ "$result" != failed ] || ! mutation_ran <<<"$said" || result=passed
fi
head=$(jq -r .commit <<<"$s")
[ "$(jq -r .clean <<<"$s")" = true ] && [ "$(git -C "$root" rev-parse HEAD)" = "$head" ] && [ -z "$(git -C "$root" status --porcelain --untracked-files=$untracked)" ] || exit 0

dir="$common/tdd-team/evidence"; mkdir -p "$dir" || exit 0
lock_take "$dir/.lock" 10 || exit 0
f="$dir/$head.json"; [ -s "$f" ] || jq -n --arg c "$head" '{schema: 1, commit: $c, checks: {}}' >"$f"
if [ "$mut" = 1 ]; then
  why=""
  if [ "$result" = failed ]; then   # the tool's own words: its first line about an error, else its last one
    said=$(sed -e $'s/\033\\[[0-9;]*[A-Za-z]//g' <<<"$said" | tr -d '\000-\010\013-\037' | grep -vE '^(Exit code [0-9]+|\[exited with code [0-9]+\]|[[:space:]]*|.*Muter has encountered an error.*)$')
    why=$(grep -iE -m 1 "error|not found|cannot|could not|couldn't|unable|n't able|failed|no such|call again" <<<"$said") || why=$(tail -n 1 <<<"$said")
  fi
  jq --argjson s "$s" --arg r "$result" --arg w "${why:0:200}" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '(.checks.mutation.files // []) as $had
    | .checks.mutation = {result: (if $r == "failed" then $r else "ran" end), command: $s.command, at: $t,
        files: (if $r == "failed" then $had else ($had + $s.files | unique) end)} + (if $w == "" then {} else {reason: $w} end)' "$f" >"$f.tmp" && mv "$f.tmp" "$f"
else jq --argjson s "$s" --arg r "$result" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  'reduce $s.gates[] as $g (.; .checks[$g] = {result: $r, command: $s.command, at: $t})' "$f" >"$f.tmp" && mv "$f.tmp" "$f"; fi
lock_drop "$dir/.lock"
exit 0
