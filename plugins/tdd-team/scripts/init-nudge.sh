#!/usr/bin/env bash
# tdd-team SessionStart hook: in a git repository without .claude/paths.json, suggest /tdd-team:init;
# in one set up for the team but with the Bash sandbox off, say so.
# Only ever prints: it writes nothing and always exits 0, so it can never block a session.
# Written for bash 3.2 (macOS /bin/bash).
set -u
trap 'exit 0' EXIT

input=$(cat 2>/dev/null)
cwd=""
command -v jq >/dev/null 2>&1 && cwd=$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null)
if [ -z "$cwd" ] || [ ! -d "$cwd" ]; then cwd=$PWD; fi

root=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null) || exit 0
if [ -f "$root/.claude/paths.json" ]; then
  command -v jq >/dev/null 2>&1 || exit 0
  # sandbox.enabled from the first file that sets it, in settings precedence: local, project, user
  on=""
  for f in "$root/.claude/settings.local.json" "$root/.claude/settings.json" "${HOME:-/nonexistent}/.claude/settings.json"; do
    [ -f "$f" ] || continue
    on=$(jq -r '.sandbox.enabled | if . == null then empty else tostring end' "$f" 2>/dev/null)
    [ -n "$on" ] && break
  done
  [ "$on" = true ] && exit 0
  user='tdd-team: the Bash sandbox is off in this repository, so the team runs project commands unconfined. Run /tdd-team:init to turn it on.'
  claude='The Bash sandbox is off in this repository, so the tdd-team agents would run test, lint and format commands unconfined. Suggest the user run /tdd-team:init, which turns it on in .claude/settings.local.json.'
  printf '{"systemMessage":"%s","hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"%s"}}\n' "$user" "$claude"
  exit 0
fi

user='tdd-team: this repository has no .claude/paths.json. Run /tdd-team:init to set it up.'
claude='This repository has no .claude/paths.json, so the tdd-team agents cannot work here yet. If the user wants the tdd-team in this repository, suggest they run /tdd-team:init.'
printf '{"systemMessage":"%s","hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"%s"}}\n' "$user" "$claude"
