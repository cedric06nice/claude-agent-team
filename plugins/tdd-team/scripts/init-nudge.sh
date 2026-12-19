#!/usr/bin/env bash
# tdd-team SessionStart hook: in a git repository without .claude/paths.json, suggest /tdd-team:init;
# in one set up for the team but with the Bash sandbox off, say so; with it on but missing entries the
# installed init would add (settings from an older plugin), say which.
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
  if [ "$on" = true ]; then
    # settings written by an older plugin miss entries this one needs (a new cache folder, host or
    # socket): the installed init says which, and writes nothing while it checks
    init="${BASH_SOURCE[0]%/*}/../bin/tdd-init"
    [ -f "$init" ] || exit 0
    missing=$(cd "$root" && "$BASH" "$init" --check-sandbox 2>/dev/null </dev/null); code=$?
    [ "$code" -eq 4 ] && [ -n "$missing" ] || exit 0
    missing=$(printf '%s' "$missing" | head -n 1 | cut -c1-300)
    user="tdd-team: this repository's sandbox settings are older than the installed plugin and lack: $missing. Run /tdd-team:init to add them, then restart the session."
    claude="This repository's Bash sandbox settings were written by an older tdd-team and lack entries the installed plugin needs ($missing), so some agent commands will be refused by the sandbox. Suggest the user run /tdd-team:init (it merges the missing entries into .claude/settings.local.json) and then restart the session."
    jq -nc --arg u "$user" --arg c "$claude" '{systemMessage: $u, hookSpecificOutput: {hookEventName: "SessionStart", additionalContext: $c}}'
    exit 0
  fi
  user='tdd-team: the Bash sandbox is off in this repository, so the team runs project commands unconfined. Run /tdd-team:init to turn it on.'
  claude='The Bash sandbox is off in this repository, so the tdd-team agents would run test, lint and format commands unconfined. Suggest the user run /tdd-team:init, which turns it on in .claude/settings.local.json.'
  printf '{"systemMessage":"%s","hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"%s"}}\n' "$user" "$claude"
  exit 0
fi

user='tdd-team: this repository has no .claude/paths.json. Run /tdd-team:init to set it up.'
claude='This repository has no .claude/paths.json, so the tdd-team agents cannot work here yet. If the user wants the tdd-team in this repository, suggest they run /tdd-team:init.'
printf '{"systemMessage":"%s","hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"%s"}}\n' "$user" "$claude"
