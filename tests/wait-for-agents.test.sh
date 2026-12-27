#!/usr/bin/env bash
# Tests for scripts/wait-for-agents.sh of both plugins: the leading session waits for its agents, where it can.
# Usage: tests/wait-for-agents.test.sh [bash-binary]
# shellcheck disable=SC2015,SC2016  # ok||ko checks, text that is not ours to expand
set -u

repo=$(cd "$(dirname "$0")/.." && pwd -P)
shell=${1:-bash}
export CLAUDE_CODE_FORK_SUBAGENT=0 none="{}"
pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
is() { [ "$2" = "$1" ] && ok || ko "$3: want '$1', got '$2'"; }
call() { jq -cn --arg a "$1" --argjson x "${2:-$none}" --arg t "${3:-Agent}" '{hook_event_name: "PreToolUse", tool_name: $t, tool_input: ({subagent_type: $a, prompt: "p \"q\"", description: "d"} + $x)}'; }
hook() { "$shell" "$script" 2>&1; }

for plugin in tdd-team reviewer-team; do
  script="$repo/plugins/$plugin/scripts/wait-for-agents.sh"
  for a in tdd-team:verifier reviewer-team:validator; do
    out=$(call "$a" | hook); is "$?" 0 "$plugin, $a: never fails"
    is "$(call "$a" '{"run_in_background": false}' | jq -Sc .tool_input)" "$(jq -Sc .hookSpecificOutput.updatedInput <<<"$out")" "$plugin, $a: waited for, the rest of the call as it was"
    is 'PreToolUse allow' "$(jq -r '.hookSpecificOutput | "\(.hookEventName) \(.permissionDecision)"' <<<"$out")" "$plugin, $a: applied"
  done
  is '' "$(call tdd-team:simulator-runner | hook)" "$plugin: a long simulator run stays in the background"
  is '' "$(call tdd-team:verifier '{"run_in_background": true}' | hook)" "$plugin: asked for the background: kept"
  is '' "$(call general-purpose | hook)" "$plugin: other agents are not ours"
  is '' "$(call other:tdd-team:verifier | hook)" "$plugin: nor a name that only holds ours"
  is '' "$(call tdd-team:verifier '{}' Bash | hook)" "$plugin: another tool"
  is '' "$(echo 'not json' | hook)" "$plugin: garbage"
  is '' "$(echo '{"hook_event_name": "PreToolUse", "tool_name": "Agent", "tool_input": "x"}' | hook)" "$plugin: an input that is no object"
  is '' "$(call tdd-team:verifier | CLAUDE_CODE_FORK_SUBAGENT='' hook)" "$plugin: fork mode never set: nothing"
  is '' "$(call tdd-team:verifier | CLAUDE_CODE_FORK_SUBAGENT=1 hook)" "$plugin: fork mode on: nothing"
  is '"${CLAUDE_PLUGIN_ROOT}/scripts/wait-for-agents.sh"' "$(jq -r '.hooks.PreToolUse[] | select(.matcher | test("Agent")) | .hooks[].command | select(test("wait-for"))' "$repo/plugins/$plugin/hooks/hooks.json")" "$plugin: hooked on Agent"
done
cmp -s "$repo/plugins/tdd-team/scripts/wait-for-agents.sh" "$repo/plugins/reviewer-team/scripts/wait-for-agents.sh" && ok || ko 'both plugins carry the same script'

echo "wait-for-agents tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
