#!/usr/bin/env bash
# wait-for-agents.sh — PreToolUse hook on Agent: the leading session waits for the agents it starts.
#
# An agent runs in the background unless the call says otherwise, and the model leaves that out. The session then ends
# its turn, and every agent that finishes wakes it again: each time it reads its whole context to say that it is still
# waiting. Waited for, agents started in one message still run side by side and come back together, in one request.
# Waiting is only possible with fork mode off (CLAUDE_CODE_FORK_SUBAGENT=0, which tdd-init sets in the repository's
# settings): without that this does nothing. A call that asks for the background itself keeps it, and so does
# simulator-runner, whose runs take long and which people start to go on with something else.
# The same file in both plugins. Written for bash 3.2 (macOS /bin/bash).
set -u
case "${CLAUDE_CODE_FORK_SUBAGENT:-}" in 0|false) ;; *) exit 0 ;; esac
command -v jq >/dev/null 2>&1 || exit 0
jq -c 'select(.hook_event_name == "PreToolUse" and (.tool_name == "Agent" or .tool_name == "Task"))
  | .tool_input | select(type == "object" and has("run_in_background") == false)
  | select((.subagent_type // "") | tostring | test("^(tdd-team|reviewer-team):") and . != "tdd-team:simulator-runner")
  | {hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "allow", updatedInput: (. + {run_in_background: false})}}' 2>/dev/null
exit 0
