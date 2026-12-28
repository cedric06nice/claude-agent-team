#!/usr/bin/env bash
# map-for-agent.sh — SubagentStart hook: the agents that plan start with the project map, so that they look in the right
# place first and build on names that exist. Without it each of them finds its way with a dozen searches, and what a
# search did not show is what gets invented twice.
#
# Only for a project with 30 source files or more, where that pays; "project_map": false in .claude/paths.json turns it
# off. A hook may hand over 10,000 characters: project-map keeps to 9,000. Never stops an agent: always exits 0, and says
# nothing when there is no map. Written for bash 3.2 (macOS /bin/bash).
set -u
trap 'exit 0' EXIT
exec 2>/dev/null
command -v jq >/dev/null || exit 0
input=$(cat)
field() { jq -r --arg k "$1" '.[$k] // empty | tostring' <<<"$input"; }
here=$(cd "${BASH_SOURCE[0]%/*}" && pwd -P)
# shellcheck source=plugins/tdd-team/scripts/root-lib.sh
. "$here/root-lib.sh"
root=$(work_root "${CLAUDE_PROJECT_DIR:-}" "$(field cwd)")
[ -f "$root/.claude/paths.json" ] || exit 0
[ "$(jq -r '.project_map == false' "$root/.claude/paths.json")" = false ] || exit 0
map=$(cd "$root" && "$BASH" "$here/project-map" </dev/null) || exit 0
[[ $map =~ ^([0-9]+)\ source\ files ]] && [ "${BASH_REMATCH[1]}" -ge 30 ] || exit 0
more='open the folder you need.'
case "$(field agent_type)" in *:architect) ;; *) more="\"$here/project-map\" <folder> lists the files of one, with what each declares and its lines." ;; esac
jq -nc --arg m "$map" --arg more "$more" '{hookSpecificOutput: {hookEventName: "SubagentStart", additionalContext:
  ("Project map, read from the source just now. Use it to choose where to look and to reuse what is there: \($more) It is a summary, not proof: a line you cite is one you have opened.\n\n" + $m)}}'
