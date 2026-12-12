#!/usr/bin/env bash
# tdd-team SessionStart hook: in a git repository without .claude/paths.json, suggest /tdd-team:init.
# Only ever prints: it writes nothing and always exits 0, so it can never block a session.
# Written for bash 3.2 (macOS /bin/bash).
set -u
trap 'exit 0' EXIT

input=$(cat 2>/dev/null)
cwd=""
command -v jq >/dev/null 2>&1 && cwd=$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null)
if [ -z "$cwd" ] || [ ! -d "$cwd" ]; then cwd=$PWD; fi

root=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null) || exit 0
[ -f "$root/.claude/paths.json" ] && exit 0

user='tdd-team: this repository has no .claude/paths.json. Run /tdd-team:init to set it up.'
claude='This repository has no .claude/paths.json, so the tdd-team agents cannot work here yet. If the user wants the tdd-team in this repository, suggest they run /tdd-team:init.'
printf '{"systemMessage":"%s","hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"%s"}}\n' "$user" "$claude"
