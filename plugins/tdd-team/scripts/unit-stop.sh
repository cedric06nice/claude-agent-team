#!/usr/bin/env bash
# unit-stop.sh — Stop and SessionEnd hook: a campaign unit's session never stops without saying how the unit stands.
#
# A session that ends its turn with nothing committed looks, from outside, like one that finished. When the unit is
# still "running" and none of its agents is at work, the first stop is sent back once, with what to report; the
# second one goes through and the unit is blocked, "its session stopped without a result".
# Only for the session that took the unit (guard.sh keeps the marker). Written for bash 3.2 (macOS /bin/bash).
set -u
command -v jq >/dev/null 2>&1 || exit 0
input=$(cat)
here=$(cd "${BASH_SOURCE[0]%/*}" && pwd -P)
cwd=$(jq -r '.cwd // empty' <<<"$input"); cd "${cwd:-.}" 2>/dev/null || exit 0
gd=$(git rev-parse --absolute-git-dir 2>/dev/null) || exit 0
[ -f "$gd/tdd-team/unit-session" ] && [ "$(cat "$gd/tdd-team/unit-session")" = "$(jq -r '.session_id // empty' <<<"$input")" ] || exit 0
[ "$(jq -r '.background_tasks // [] | length' <<<"$input")" = 0 ] || [ "$(jq -r .hook_event_name <<<"$input")" = SessionEnd ] || exit 0
unit=$("$BASH" "$here/unit" running-here 2>/dev/null); [ -n "$unit" ] || exit 0
if [ "$(jq -r '.hook_event_name == "SessionEnd" or .stop_hook_active == true' <<<"$input")" = true ]; then
  "$BASH" "$here/unit" ended-here >/dev/null 2>&1
  exit 0
fi
jq -nc --arg u "${unit#*/}" --arg c "${unit%%/*}" --arg s "$here" '{decision: "block", reason:
  "Unit \($u) is still \"running\", so stopping now would look like it finished. Go on with its next step, or say where it stands: \"\($s)/unit\" ask \($c) \($u) … for a question, \"\($s)/unit\" set \($c) \($u) blocked --reason … when it cannot go on, set … waiting --reason … when another unit has to merge first, or \"\($s)/campaign\" ready \($c) \($u) … when it is finished."}'
