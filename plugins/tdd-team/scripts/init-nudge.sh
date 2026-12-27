#!/usr/bin/env bash
# tdd-team SessionStart hook: in a git repository without .claude/paths.json, suggest /tdd-team:init;
# in one set up for the team but with the Bash sandbox off, say so; with it on but missing entries the
# installed init would add (settings from an older plugin), say which. The same when sessions here cannot wait for
# their agents. Names in CLAUDE.md or paths.json that are
# not true here are said too.
# Only ever prints: it writes nothing and always exits 0, so it can never block a session.
# Written for bash 3.2 (macOS /bin/bash).
set -u
trap 'exit 0' EXIT

input=$(cat 2>/dev/null)
cwd=""
command -v jq >/dev/null 2>&1 && cwd=$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null)
if [ -z "$cwd" ] || [ ! -d "$cwd" ]; then cwd=$PWD; fi

root=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null) || exit 0
init="${BASH_SOURCE[0]%/*}/tdd-init"
if [ -f "$root/.claude/paths.json" ]; then
  command -v jq >/dev/null 2>&1 || exit 0
  user="" claude=""
  add() { user="$user${user:+ }$1" claude="$claude${claude:+ }$2"; }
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
    missing=$(cd "$root" && "$BASH" "$init" --check-sandbox 2>/dev/null </dev/null); code=$?
    if [ "$code" -eq 4 ] && [ -n "$missing" ]; then
      missing=$(printf '%s' "$missing" | head -n 1 | cut -c1-300)
      add "tdd-team: this repository's sandbox settings are older than the installed plugin and lack: $missing. Run /tdd-team:init to add them, then restart the session." \
        "This repository's Bash sandbox settings were written by an older tdd-team and lack entries the installed plugin needs ($missing), so some agent commands will be refused by the sandbox. Suggest the user run /tdd-team:init (it merges the missing entries into .claude/settings.local.json) and then restart the session."
    fi
  else
    add 'tdd-team: the Bash sandbox is off in this repository, so the team runs project commands unconfined. Run /tdd-team:init to turn it on.' \
      'The Bash sandbox is off in this repository, so the tdd-team agents would run test, lint and format commands unconfined. Suggest the user run /tdd-team:init, which turns it on in .claude/settings.local.json.'
  fi
  # settings files, and the environment this session started with (their "env" ends up there too)
  if [ -z "${CLAUDE_CODE_FORK_SUBAGENT:-}" ] && ! cat "$root/.claude/settings.local.json" "$root/.claude/settings.json" "${HOME:-/nonexistent}/.claude/settings.json" 2>/dev/null \
      | jq -e -n '[inputs | objects | .env | objects | has("CLAUDE_CODE_FORK_SUBAGENT")] | any' >/dev/null 2>&1; then
    add 'tdd-team: sessions here cannot wait for their agents, which makes every run cost more. Run /tdd-team:init to change that, then restart the session.' \
      'Sessions in this repository cannot wait for their agents (fork mode is on), so each agent that ends costs an extra request of the whole context. Suggest the user run /tdd-team:init, which sets CLAUDE_CODE_FORK_SUBAGENT to 0 in .claude/settings.local.json, and then restart the session.'
  fi
  # names in CLAUDE.md and paths.json that are not true here (a placeholder of the template, a file that is not there)
  wrong=$(cd "$root" && "$BASH" "$init" --check-facts 2>/dev/null </dev/null); code=$?
  if [ "$code" -eq 4 ] && [ -n "$wrong" ]; then
    wrong=$(printf '%s\n' "$wrong" | head -n 3 | sed "s/$(printf '\t')/: /" | paste -sd ';' - | sed 's/;/; /g' | cut -c1-600)
    add "tdd-team: the project's facts need correcting. $wrong." \
      "Facts the tdd-team agents rely on are wrong in this repository ($wrong). Offer the user to correct them, and change these files only on their yes."
  fi
  [ -n "$user" ] || exit 0
  jq -nc --arg u "$user" --arg c "$claude" '{systemMessage: $u, hookSpecificOutput: {hookEventName: "SessionStart", additionalContext: $c}}'
  exit 0
fi

user='tdd-team: this repository has no .claude/paths.json. Run /tdd-team:init to set it up.'
claude='This repository has no .claude/paths.json, so the tdd-team agents cannot work here yet. If the user wants the tdd-team in this repository, suggest they run /tdd-team:init.'
printf '{"systemMessage":"%s","hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"%s"}}\n' "$user" "$claude"
