#!/usr/bin/env bash
# tdd-team guard — PreToolUse hook enforcing least privilege per agent.
# Applies only inside tdd-team agents; the main session and other agents pass through, except the session that took
# a campaign unit (unit start), which leaves the work to its agents, and the one that leads a campaign. Of any other
# session, one call is checked: issue-ready answer, which records what the person said about an issue.
# Rules come from the project's .claude/paths.json. Exit 2 blocks the tool call.
#
# Commands are split into words the way the shell would, and refused if the shell would do
# anything beyond plain word splitting (expansion, globbing, chaining, redirection). Each
# allowed git/gh subcommand then has an explicit flag allowlist: unknown flags, including
# abbreviations git would accept, are refused. Written for bash 3.2 (macOS /bin/bash).
set -uo pipefail
export LC_ALL=C

# Fail closed: an internal error must block, never let the call through (exit 1 does not block).
# shellcheck disable=SC2329  # invoked by the EXIT trap
fail_closed() {
  local rc=$?
  [ "$rc" -eq 0 ] || [ "$rc" -eq 2 ] || { echo "tdd-team guard: internal error ($rc), blocking" >&2; exit 2; }
}
trap fail_closed EXIT

input=$(cat)
command -v jq >/dev/null 2>&1 || { echo "tdd-team guard: jq is required (brew install jq)" >&2; exit 2; }

agent=$(jq -r '.agent_type // empty' <<<"$input")
# shellcheck source=plugins/tdd-team/scripts/root-lib.sh
. "${BASH_SOURCE[0]%/*}/root-lib.sh"
# shellcheck source=plugins/tdd-team/scripts/outside.sh
. "${BASH_SOURCE[0]%/*}/outside.sh"
cwd=$(jq -r '.cwd // empty' <<<"$input")
if [ -z "$agent" ]; then
  # a main session has a role only once it took a unit (unit start) or a campaign (campaign new, campaign lead). The
  # marker names the session, so a person who opens the same checkout in another one is left alone.
  gd=$(git -C "${cwd:-.}" rev-parse --absolute-git-dir 2>/dev/null) || exit 0
  common=$(git_common "${cwd:-.}")
  session=$(jq -r '.session_id // empty' <<<"$input")
  [ -n "$session" ] || exit 0
  said=$(jq -r '.tool_input.command // empty' <<<"$input")
  start_re="/scripts/(unit\"? start |daily\"? begin)" lead_re="/scripts/campaign\"? (new|lead) ([a-z0-9][a-z0-9._-]*)[[:space:]]*$"
  swap_re="/scripts/campaign\"? new ([a-z0-9][a-z0-9._-]*) --replaces ([a-z0-9][a-z0-9._-]*)[[:space:]]*$"
  # only a linked worktree can be a unit's
  if [ "$gd" != "$common" ] && [[ $said =~ $start_re ]]; then
    mkdir -p "$gd/tdd-team" && printf '%s\n' "$session" >"$gd/tdd-team/unit-session" || exit 2
  elif [[ $said =~ $lead_re ]] && [ "$(cat "$gd/tdd-team/unit-session" 2>/dev/null)" != "$session" ]; then   # never a unit's
    mkdir -p "$gd/tdd-team" && printf '%s %s\n' "$session" "${BASH_REMATCH[2]}" >"$gd/tdd-team/conductor" || exit 2
    agent=conductor
  fi
  read -r leader leads swapped 2>/dev/null <"$gd/tdd-team/conductor" || leader=""
  if [[ $said =~ $swap_re ]]; then   # a plan recorded again: the marker keeps both names, in case the new record is refused
    agent=conductor
    if [ "$leader" = "$session" ] && [ "$leads" = "${BASH_REMATCH[2]}" ]; then
      swapped=$leads leads=${BASH_REMATCH[1]}
      printf '%s %s %s\n' "$session" "$leads" "$swapped" >"$gd/tdd-team/conductor" || exit 2
    else leads=""; fi
  fi
  if [ -n "${swapped:-}" ] && [ ! -f "$common/tdd-team/campaigns/$leads/units.json" ]; then leads=$swapped; fi
  if [ "$(cat "$gd/tdd-team/unit-session" 2>/dev/null)" = "$session" ]; then agent=unit-session
  elif [ "$leader" = "$session" ] && [ -f "$common/tdd-team/campaigns/$leads/units.json" ]; then agent=conductor; fi
  # any other session is held to one rule, for two calls: what it records as the person's answer about an issue, or as
  # their standing yes to the daily run
  ready_re="/scripts/(issue-ready\"?[[:space:]]+answer|daily\"?[[:space:]]+allow)([[:space:]]|$)"
  if [ -z "$agent" ] && [[ $said =~ $ready_re ]]; then agent=issue-session; fi
  [ -n "$agent" ] || exit 0
fi
role=${agent##*:}

case "$role" in
  orchestrator|requirements-analyst|architect|branch-preparer|test-writer|test-reviewer|implementer|\
  verifier|code-reviewer|architecture-guard|security-reviewer|comment-cleaner|refactorer|doc-writer|\
  committer|merge-guard|version-manager|git-publisher|review-reader|review-replier|issue-filer|\
  simulator-runner|campaign-planner|campaign-decider|unit-checker|issue-checker|issue-session|unit-session|conductor) ;;
  *) exit 0 ;;
esac

tool=$(jq -r '.tool_name // empty' <<<"$input")
root=$(work_root "${CLAUDE_PROJECT_DIR:-}" "$cwd")
cfg="$root/.claude/paths.json"

run_dir=$(cd "${BASH_SOURCE[0]%/*}" && pwd -P)
run_log="$run_dir/run-log.sh"
# every refusal also goes to the run report; the logger can neither fail nor print, so the decision stands
# Calls an agent sends together are one try: it has not read the first refusal when the second comes, so one only
# counts once it is a few seconds old. The same rule refused twice for one agent, or the exact call refused before to another agent of its role, ends
# that agent: a third try would be a way around the rule. Its last words are the call, the rule and the fix.
# NO_STOP=1 before deny: a slip, not a way around a rule, so repeating it blocks nothing. The refused step is another
# agent's and runs anyway, only the spelling is wrong, or the command could only have read what the agent may read
# another way; the refusal says what to do instead. An agent that slips SLIP_LIMIT times is not reading it: that is a
# loop, and ends like a repeated refusal.
NO_STOP="" SLIP_LIMIT=10
deny() {
  local rule="line ${BASH_LINENO[0]}" what program said why="" log
  what=$(jq -r '.tool_input | .command // .file_path // .notebook_path // empty | tostring' <<<"$input")
  program=$tool; [ "$tool" != Bash ] || { program=${what#"${what%%[![:space:]]*}"}; program=${program%%[[:space:]]*}; }
  said="tdd-team guard ($role): $*"
  if [ -n "$NO_STOP" ]; then [ "$(slips_before)" -lt $((SLIP_LIMIT - 1)) ] || why="after $SLIP_LIMIT harmless slips"
  elif refused_before "$rule" "$program" "$what"; then why="after a repeated refusal"; fi
  { "$BASH" "$run_log" refusal "$role" "$*" "$rule" "$program" ${NO_STOP:+slip} <<<"$input"; } >/dev/null 2>&1 || true
  if [ -n "$why" ]; then
    # its hand-back is these words, not a report to correct (handback.sh)
    log=$(refusals) && : 2>/dev/null >"${log%/*}/$(jq -r '.agent_id' <<<"$input" | tr -c 'A-Za-z0-9_\n-' '_').stopped"
    said="Stopped $why ($role).
Refused: $what
Rule: $*
Fix: do what the rule names, or have the person change the plan, .claude/paths.json or the role. Do not retry or work around it: report BLOCKED with these lines."
    # a campaign's conductor reads this: the unit did not finish, it was stopped
    (cd "$root" && "$BASH" "$run_dir/unit" stopped-here --command "${what:0:1000}" --rule "$*" \
      --fix "do what the rule names, or change the plan, .claude/paths.json or the role") >/dev/null 2>&1 || true
    # exit 0 with the JSON answer: only that form also ends the agent. Without the JSON, block as usual.
    jq -cn --arg r "$said" '{continue: false, stopReason: $r,
      hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}' && exit 0
  fi
  echo "$said" >&2; exit 2
}
slip() { NO_STOP=1; deny "$*. This is not a blocker: do that and carry on"; }
refusals() {   # refusals : the log of this session's refusals, or 1 for a main session, which has no agent id
  local session id log
  session=$(jq -r '.session_id // empty' <<<"$input" | tr -c 'A-Za-z0-9_\n-' '_')
  id=$(jq -r '.agent_id // empty' <<<"$input" | tr -c 'A-Za-z0-9_\n-' '_')
  [ -n "$session" ] && [ -n "$id" ] || return 1
  log="$(git -C "$root" rev-parse --absolute-git-dir 2>/dev/null)/tdd-team/runs/$session/events.jsonl"
  [ -f "$log" ] && printf '%s\n' "$log"
}
refused_before() {   # refused_before RULE PROGRAM CALL
  local id log
  log=$(refusals) || return 1
  id=$(jq -r '.agent_id' <<<"$input" | tr -c 'A-Za-z0-9_\n-' '_')
  jq -Rne --argjson now "$(date +%s)" --arg role "$role" --arg id "$id" --arg rule "$1" --arg program "$2" --arg what "$3" '
    any(inputs | fromjson? | select(.event == "refusal" and .slip != true and (.t // 0) < $now - 2 and .role == $role and .rule == $rule and .program == $program);
      .agent_id == $id or .input == $what[0:300])' "$log" >/dev/null 2>&1
}
slips_before() {   # how many times this agent slipped before; calls sent together are one
  local id log n=""
  if log=$(refusals); then
    id=$(jq -r '.agent_id' <<<"$input" | tr -c 'A-Za-z0-9_\n-' '_')
    n=$(jq -Rn --argjson now "$(date +%s)" --arg id "$id" '
      [inputs | fromjson? | select(.event == "refusal" and .slip == true and .agent_id == $id and (.t // 0) < $now - 2) | .t] | sort
      | reduce .[] as $t ({n: 0, last: -9}; if $t - .last > 2 then .n += 1 else . end | .last = $t) | .n' "$log" 2>/dev/null)
  fi
  echo "${n:-0}"
}
RUN_BEGINS=""   # set for a call that starts a test run which may record images (note_images)
allow() { [ -z "$RUN_BEGINS" ] || note_images run; exit 0; }

case "$tool" in
  Write|Edit|MultiEdit|NotebookEdit|Bash) ;;
  *) exit 0 ;;
esac
# Project commands run inside the Bash sandbox; asking to leave it is never an agent's call.
if [ "$tool" = Bash ]; then
  [ "$(jq -r '.tool_input.dangerouslyDisableSandbox // false | tostring' <<<"$input")" = false ] \
    || deny "commands run inside the sandbox: dangerouslyDisableSandbox is not allowed"
fi
if [ ! -f "$cfg" ]; then
  git -C "$root" rev-parse --git-dir >/dev/null 2>&1 \
    || deny "$root is not a git repository: start the session inside the repository, not in a folder above it"
  [ "$root" = "${CLAUDE_PROJECT_DIR%/}" ] || deny "missing $cfg: commit .claude/paths.json on the default branch, so every worktree has it"
  deny "missing $cfg — copy the template for this stack first"
fi
# shellcheck source=plugins/tdd-team/scripts/settings-lib.sh
. "${BASH_SOURCE[0]%/*}/settings-lib.sh"
settings_load "$root" || deny "$cfg_err"

# --- helpers -----------------------------------------------------------------
globs()  { jq -r --arg k "$1" '(.[$k] // [])[]' <<<"$cfg_json"; }
cfgcmd() {   # cfgcmd KEY, or test_suites:NAME for one extra test suite; strings only
  case "$1" in
    test_suites:*) jq -r --arg n "${1#test_suites:}" "$SUITES_JQ"' | .[$n] // empty | if type == "object" then .command else . end | strings' <<<"$cfg_json" ;;
    *) jq -r --arg k "$1" '.commands[$k] // empty' <<<"$cfg_json" ;;
  esac
}
# release "ci": CI writes the version and release notes after the merge, so no agent does
ci_release() { [ "$(jq -r '.release // "branch"' <<<"$cfg_json")" = ci ]; }
in_git() { git -C "$root" "$@" 2>/dev/null; }

# matches REL KEY... : REL matches any glob listed under KEY (* and ** match across /)
matches() {
  local rel=$1 key p; shift
  for key in "$@"; do
    while IFS= read -r p; do
      [ -z "$p" ] && continue
      p=${p//\*\*/*}
      # shellcheck disable=SC2053
      [[ $rel == $p ]] && return 0
    done < <(globs "$key")
  done
  return 1
}

# physical path of an existing directory, or empty
phys() { (cd "$1" 2>/dev/null && pwd -P); }

# The files an agent hands to a script or to gh are in <worktree>/.tdd-team, each writable by its own role only. Not in
# the git dir: a linked worktree's is inside the main checkout, where the Claude app lets no session write.
gitdir=$(in_git rev-parse --absolute-git-dir || true)
own="$root/.tdd-team"
body_file="$own/pr-body.md"
# review-replier's answer to one review item, posted by tdd-review reply, which then removes it
reply_file="$own/reply.md"
# issue-filer's found item, filed by tdd-issue file, which then removes it
issue_file="$own/issue.md"
allow_own() {   # allow_own FILE : its folder made, and kept out of every commit
  [ -n "$gitdir" ] && [ ! -L "$own" ] && [ ! -L "$1" ] || deny "write through a symlink: $1"
  if ! in_git check-ignore -q .tdd-team/x; then
    local ex; ex="$(git_common "$root")/info/exclude"
    { mkdir -p "${ex%/*}" && printf '/.tdd-team/\n' >>"$ex"; } || deny "cannot write $ex"
  fi
  mkdir -p "$own" || deny "cannot make $own"
  allow
}

# The optional clean-up step ("boy_scout" in paths.json): open from tidy start until HEAD moves or tidy drop. Its
# refusals are slips (NO_STOP): an optional step does not end an agent or block a campaign unit.
tidy_open() {
  [ -n "$gitdir" ] && [ -f "$gitdir/tdd-team/tidy.json" ] \
    && [ "$(jq -r '.head // empty' "$gitdir/tdd-team/tidy.json" 2>/dev/null)" = "$(in_git rev-parse HEAD)" ]
}

# A rebase or merge of the work branch that stopped on a conflict stays open while the owners of the files solve it.
# Until merge-guard goes on, only the files in conflict may be written: anything else would slip into someone's commit.
paused_branch() {   # the work branch that is being integrated, or nothing
  local b=""
  [ -n "$gitdir" ] || return 0
  if [ -f "$gitdir/rebase-merge/head-name" ]; then b=$(cat "$gitdir/rebase-merge/head-name")
  elif [ -f "$gitdir/MERGE_HEAD" ]; then b=$(in_git symbolic-ref -q HEAD); fi
  case "$b" in refs/heads/?*) printf '%s\n' "${b#refs/heads/}" ;; esac
}
in_conflict() {   # in_conflict FILE : git still waits for its solution
  local f
  while IFS= read -r -d '' f; do [ "$f" != "$1" ] || return 0; done < <(in_git diff -z --name-only --diff-filter=U)
  return 1
}
unsolved() {   # the files in conflict that still hold a marker
  local f
  while IFS= read -r -d '' f; do
    [ -L "$root/$f" ] || ! grep -qE '^(<<<<<<<|>>>>>>>)( |$)' "$root/$f" 2>/dev/null || printf '%s\n' "$f"
  done < <(in_git diff -z --name-only --diff-filter=U)
}

# --- file writes -------------------------------------------------------------
if [ "$tool" != Bash ]; then
  fp=$(jq -r '.tool_input.file_path // .tool_input.notebook_path // empty' <<<"$input")
  [ -z "$fp" ] && deny "no file path in $tool call"
  case "$fp" in /*) ;; *) fp="$root/$fp" ;; esac
  [[ $fp == *"/../"* || $fp == *"/.." || $fp == *"/./"* || $fp == *"/." ]] && deny "path must not contain . or .. segments: $fp"
  [[ $fp == *$'\n'* ]] && deny "path must not contain newlines"

  if [ "$role" = git-publisher ]; then
    [ "$fp" != "$body_file" ] || allow_own "$fp"
    deny "git-publisher writes only the PR body file: $body_file"
  fi
  if [ "$role" = review-replier ]; then
    [ "$fp" != "$reply_file" ] || allow_own "$fp"
    deny "review-replier writes only the reply file: $reply_file"
  fi
  case "$role" in campaign-planner|campaign-decider|unit-checker) deny "$role writes no files" ;; esac
  if [ "$role" = issue-checker ]; then
    draft=${fp#"$own/ready/"}
    if [ "$draft" != "$fp" ] && [[ $draft =~ ^[1-9][0-9]{0,8}[.]json$ ]] && [ ! -L "$own/ready" ]; then allow_own "$fp"; fi
    deny "issue-checker writes only its draft of an issue: $own/ready/<number>.json"
  fi
  if [ "$role" = issue-filer ]; then
    [ "$fp" != "$issue_file" ] || allow_own "$fp"
    deny "issue-filer writes only the issue file: $issue_file"
  fi

  [ "$role" != unit-session ] || deny "this session runs a campaign unit: its agents write the files (start the agent of that step)"
  if [ "$role" = conductor ]; then   # its own notes outside the repository are not the campaign's
    d=${fp%/*}; while [ ! -d "$d" ] && [ -n "$d" ]; do d=${d%/*}; done
    [ -L "$fp" ] || [ -z "$(git_common "${d:-/}")" ] || [ "$(git_common "${d:-/}")" != "$(git_common "$root")" ] \
      || deny "this session leads a campaign: the units write the code"
    [ ! -L "$fp" ] || deny "write through a symlink: $fp"
    allow
  fi

  [[ $fp == "$root/"* ]] || deny "write outside the project: $fp"
  rel=${fp#"$root/"}
  [[ $rel == .claude/* || $rel == .tdd-team/* || $rel == .git/* || $rel == .git || $rel == .github/* || $rel == CLAUDE.md ]] && deny "protected path: $rel"

  # no symlinks: the target itself, or any existing parent, must resolve inside the project unchanged
  [ -L "$fp" ] && deny "write through a symlink: $rel"
  proot=$(phys "$root")
  d=${fp%/*}
  while [ ! -d "$d" ] && [ "$d" != "$root" ] && [ -n "$d" ]; do
    [ -L "$d" ] && deny "write through a symlink: ${d#"$root/"}"
    d=${d%/*}
  done
  pd=$(phys "$d")
  [ -n "$pd" ] || deny "cannot resolve $d"
  [ "$pd" = "${proot}${d#"$root"}" ] || deny "write through a symlink: $rel"

  # work never lands on the default branch: a step that lost its branch (a switch that did not happen,
  # a session resumed after someone switched back) is stopped before it writes
  case "$role" in
    test-writer|implementer|refactorer|doc-writer|version-manager)
      if [ -n "$gitdir" ]; then
        wdef=$(in_git symbolic-ref --short refs/remotes/origin/HEAD || true)
        wdef=${wdef#origin/}; wdef=${wdef:-main}
        wcur=$(in_git branch --show-current || true)
        paused=$(paused_branch)
        if [ -n "$paused" ]; then
          in_conflict "$rel" || deny "bringing $paused up to date stopped on a conflict: until merge-guard has finished it, only the files in conflict may be changed, not $rel"
          wcur=$paused
        fi
        [ -n "$wcur" ] || deny "HEAD is detached: switch to the work branch before writing $rel"
        [ "$wcur" != "$wdef" ] || deny "on the default branch $wdef: switch to the work branch before writing $rel"
      fi ;;
  esac

  case "$role" in
    test-writer)
      matches "$rel" test || deny "test-writer writes test files only (paths.json → test): $rel" ;;
    implementer|refactorer)
      matches "$rel" test && deny "tests belong to test-writer: $rel"
      matches "$rel" src deps || deny "$role writes source files only (paths.json → src, deps): $rel"
      if [ "$role" = refactorer ] && tidy_open && ! jq -e --arg f "$rel" '.files | index([$f])' "$gitdir/tdd-team/tidy.json" >/dev/null 2>&1; then
        NO_STOP=1
        deny "a clean-up may change only $(jq -r '.files | join(", ")' "$gitdir/tdd-team/tidy.json" 2>/dev/null): leave $rel as a found item (\"$run_dir/tidy\" drop ends the clean-up)"
      fi ;;
    doc-writer)
      ! matches "$rel" notes || slip "release notes are not docs: version-manager writes $rel from the commits, so leave it"
      matches "$rel" docs || deny "doc-writer writes docs only (paths.json → docs): $rel" ;;
    version-manager)
      ci_release && deny "release is \"ci\" in paths.json: CI writes version and release notes after the merge: $rel"
      matches "$rel" version notes || deny "version-manager writes version and release-notes files only: $rel" ;;
    *)
      deny "$role may not write files" ;;
  esac
  # a file that starts here is the agent's own, so drop-file may delete it again
  if [ "$tool" = Write ] && [ ! -e "$fp" ] && [ -n "$gitdir" ]; then
    { mkdir -p "$gitdir/tdd-team" && printf '%s\n' "$rel" >>"$gitdir/tdd-team/created"; } 2>/dev/null || true
  fi
  allow
fi

# --- what an agent may read ----------------------------------------------------
proot=$(phys "$root")
inside() {   # inside PATH : PATH, and every symlink on the way to it, stays in the project
  local p=$1 d t n=0
  [[ /$p/ == */../* ]] && return 1
  [[ $p == /* ]] || p="$root/$p"
  p=${p%/}; [ -n "$p" ] || return 1
  [ "$p" = "$root" ] || [[ $p == "$root/"* ]] || return 1
  while [ -L "$p" ] && [ ! -d "$p" ]; do   # a file symlink: follow it, at most 8 links
    n=$((n + 1)); [ "$n" -le 8 ] || return 1
    t=$(readlink "$p") || return 1
    [[ $t == /* ]] || t="${p%/*}/$t"
    p=$t
  done
  d=$p
  [ -d "$d" ] || d=${d%/*}
  while [ ! -d "$d" ] && [ -n "$d" ]; do d=${d%/*}; done
  t=$(phys "${d:-/}")
  [ -n "$t" ] && { [ "$t" = "$proot" ] || [[ $t == "$proot/"* ]]; }
}
# Two kinds of file outside the project may be read. Xcode keeps a run's results in its own DerivedData when the
# command names no folder: readable when that folder's info.plist says it was built from this checkout. And
# output the app saved for this very session: a background run's log, a long result.
derived() {   # derived PATH : inside a DerivedData folder of this checkout
  local base="${HOME:-/nonexistent}/Library/Developer/Xcode/DerivedData" name ws
  [[ $1 == "$base/"?*/* ]] && [[ /$1/ != */../* ]] || return 1
  name=${1#"$base/"}; name=${name%%/*}
  ws=$(sed -n '/<key>WorkspacePath<\/key>/{n;s/.*<string>\(.*\)<\/string>.*/\1/p;}' "$base/$name/info.plist" 2>/dev/null)
  [[ $ws == "$root/"* || $ws == "$proot/"* ]]
}
own_output() {   # own_output PATH : one output file of this session
  local session transcript
  [[ $1 == /* && /$1/ != */../* ]] || return 1
  session=$(jq -r '.session_id // empty' <<<"$input")
  [[ $session =~ ^[A-Za-z0-9_-]+$ ]] || return 1
  [[ $1 =~ /claude(-[0-9]+)?/[^/]+/$session/tasks/[A-Za-z0-9_-]+\.output$ ]] && return 0
  transcript=$(jq -r '.transcript_path // empty' <<<"$input")
  [[ $transcript == */"$session.jsonl" ]] && [[ $1 == "${transcript%.jsonl}/tool-results/"* ]] && [[ ${1##*/tool-results/} != */* ]]
}
bundle_hint() { case "$1" in */DerivedData*) echo ". A run's result bundle is the .xcresult path in its own output; what this project keeps is under build/" ;; esac; }
readable() { inside "$1" || derived "$1" || own_output "$1"; }
# only_reads : W is one command that can only read, and only what this agent may read anyway. Such a call is refused
# with what to use instead (slip). Whatever writes, runs something, follows links or names a file elsewhere is not one.
only_reads() {
  local i=1 a kind=${W[0]}
  if [ "$kind" = git ]; then
    case "${W[1]:-}" in grep|ls-files|ls-tree|blame|check-ignore) kind=git i=2 ;; *) return 1 ;; esac
  fi
  case "$kind" in
    cat|head|tail|nl|wc|stat|ls|grep|find|git) ;;
    sed) [ "${W[1]:-}" = -n ] && [[ ${W[2]:-} =~ ^[0-9]+(,([0-9]+|[$]))?p$ ]] || return 1; i=3 ;;
    *) return 1 ;;
  esac
  for ((; i < ${#W[@]}; i++)); do
    a=${W[$i]}
    if [[ $a != -?* ]]; then readable "$a" || return 1; continue; fi
    case "$kind:$a" in
      *:--) ;;
      ls:--dereference*|ls:*/*) return 1 ;;
      ls:--*) ;;
      ls:*) [[ $a != *[LH]* ]] || return 1 ;;
      grep:--include=*|grep:--exclude=*|grep:--exclude-dir=*|grep:--max-count=*|grep:--context=*|grep:--color*|grep:--perl-regexp|\
      grep:--only-matching|grep:--line-number|grep:--ignore-case|grep:--files-with-matches|grep:--count|grep:--word-regexp|\
      grep:--fixed-strings|grep:--extended-regexp|grep:--recursive|grep:--invert-match|grep:--text|grep:--quiet) ;;
      grep:--*|git:--*) return 1 ;;
      grep:*|git:*) [[ $a != *[!A-Za-z0-9]*[!A-Za-z0-9]* && $a != *[fRSQzO]* ]] || return 1 ;;
      find:-name|find:-iname|find:-path|find:-ipath|find:-wholename|find:-iwholename|find:-type|find:-maxdepth|find:-mindepth|\
      find:-size|find:-mtime|find:-mmin|find:-regex|find:-iregex|find:-newer|find:-newermt|find:-perm|find:-ls|find:-printf|\
      find:-not|find:-o|find:-or|find:-a|find:-and|find:-print|find:-print0|find:-prune|find:-empty|find:-depth|find:-P) ;;
      find:*|sed:*|*:*/*) return 1 ;;
      *:--*=*) [[ ${a#*=} != *[!0-9]* ]] || return 1 ;;
    esac
  done
}
READ_HINT="read a file, a run's output file too, with the Read tool (offset and limit for a part of it), search it with grep, count its lines with grep -c '' <file>"

# --- shell commands: split into words ----------------------------------------
# shellcheck source=plugins/tdd-team/scripts/words-lib.sh
. "${BASH_SOURCE[0]%/*}/words-lib.sh"
c=$(jq -r '.tool_input.command // empty' <<<"$input")
[[ $c == *$'\n'* || $c == *$'\r'* ]] && deny "one command per call, no newlines"
c=${c#"${c%%[![:space:]]*}"}; c=${c%"${c##*[![:space:]]}"}
[ -z "$c" ] && deny "empty command"
SPLIT_ERR=""
# The plugin's own scripts are called by full path, "${CLAUDE_PLUGIN_ROOT}/scripts/<name>": nothing relies
# on them being on PATH. The path must be this plugin's scripts folder; the rules below then see the name.
plugin_root=$(cd "${BASH_SOURCE[0]%/*}/.." 2>/dev/null && pwd -P)
plugin_script() {   # plugin_script NAME : NAME is one of this plugin's command scripts
  case "$1" in
    tdd-changelog|tdd-init|tdd-issue|tdd-release|tdd-report|tdd-review|test-select|diff-coverage|mutation-files|wait-result|artifact|devices|device-run|campaign|preflight|settings|drop-file|take-reference|tidy|unit|complexity|test-audit|project-map|gate|issue-ready|daily) return 0 ;;
  esac
  return 1
}
# A script path written without its quotes breaks at the space in "Application Support", and one written with
# the variable is not a plain word: print the exact command to run instead of a rule about shell syntax.
requote() {   # requote COMMAND : the same call with the script path quoted, when only its spelling is wrong
  local s=$1 p rest name
  for p in "$plugin_root" "${plugin_root// /\\ }" "\"\${CLAUDE_PLUGIN_ROOT}" "\${CLAUDE_PLUGIN_ROOT}" "\"\$CLAUDE_PLUGIN_ROOT" "\$CLAUDE_PLUGIN_ROOT"; do
    [[ $s == "$p/scripts/"* ]] || continue
    rest=${s#"$p/scripts/"}; name=${rest%%[!a-z-]*}; rest=${rest#"$name"}
    if [[ $p == '"'* ]]; then [[ $rest == '"'* ]] || return 1; rest=${rest#\"}; fi
    plugin_script "$name" && { [ -z "$rest" ] || [[ $rest == ' '* ]]; } && split "\"$plugin_root/scripts/$name\"$rest" || return 1
    printf '"%s/scripts/%s"%s\n' "$plugin_root" "$name" "$rest"
    return 0
  done
  return 1
}
if [[ $c == "${plugin_root// /\\ }/"* ]] && [[ $plugin_root == *' '* ]] && fixed=$(requote "$c"); then c=$fixed; fi   # "\ " for a space: the same word to the shell
if [[ $c != "\"$plugin_root/"* ]] && [[ $c == *CLAUDE_PLUGIN_ROOT* || $plugin_root == *' '* ]] && fixed=$(requote "$c"); then
  NO_STOP=1
  deny "the plugin's path must be one quoted word. Run exactly: $fixed"
fi
if ! split "$c"; then
  split_err=$SPLIT_ERR
  if SPLIT_LAX=1 split "$c" && [ ${#W[@]} -gt 0 ] && only_reads; then   # its spelling is all that is wrong
    case "${W[0]}" in grep|find|ls) ;; *) slip "$split_err: $READ_HINT" ;; esac
    if [[ "${W[*]}" == *\'* || $split_err == *"(found '"* ]]; then
      slip "$split_err. Put the pattern in single quotes (--include='*.ts', -name '*.ts') and name folders, not globs"
    fi
    slip "$split_err. Run instead:$(printf " '%s'" "${W[@]}")"
  fi
  SPLIT_ERR=$split_err
  [[ $c =~ [{][a-z][a-z0-9_]*(:[A-Za-z0-9_.+-]+)?[}] ]] \
    && deny "${BASH_REMATCH[0]} is a setting, not shell text: run the final command that \"${BASH_SOURCE[0]%/*}/settings\" show prints ($c)"
  deny "$SPLIT_ERR: $c"
fi
[ ${#W[@]} -gt 0 ] || deny "empty command"

# git told to work in the folder it is in already is plain git
if [ "${W[0]}" = git ] && [ "${W[1]:-}" = -C ] && [ ${#W[@]} -gt 3 ] && [[ ${W[2]} == /* ]] && [ -n "$(phys "$root")" ] \
   && [ "$(phys "${W[2]}")" = "$(phys "$root")" ] && [ "$(phys "${cwd:-$root}")" = "$(phys "$root")" ]; then W=(git "${W[@]:3}"); fi

# settings of one call that only change how git prints
while [ "${W[0]}" = git ] && [ "${W[1]:-}" = -c ] && [ ${#W[@]} -gt 3 ]; do
  case "${W[2]}" in core.quotepath=false|core.quotePath=false|core.pager=cat|color.ui=false|color.ui=never) W=(git "${W[@]:3}") ;; *) break ;; esac
done
# going on after a conflict keeps the commit's message: no editor can open here
if [[ "${W[*]}" =~ ^git\ -c\ core[.]editor=true\ (rebase|merge)\ --continue$ ]]; then W=(git "${W[@]:3}"); fi

w0=${W[0]}
if plugin_script "${w0##*/}"; then
  case "$w0" in
    */*)
      [ "$(phys "${w0%/*}")" = "$plugin_root/scripts" ] || deny "${w0##*/} runs only from this plugin's scripts folder: \"$plugin_root/scripts/${w0##*/}\" (got $w0)"
      W[0]=${w0##*/} ;;
    *) NO_STOP=1; deny "call plugin scripts by full path: \"$plugin_root/scripts/$w0\"" ;;
  esac
fi

# --- option parsing ------------------------------------------------------------
# parse FROM : reads W[FROM..]. Options must match FLAGS (glob patterns, no value) or VALS
# (take a value: "--opt v" or "--opt=v"). Fills POS (positionals), OPTS (" opt opt ").
# After "--", everything is positional; DASHDASH records where it appeared (-1 if absent).
FLAGS=() VALS=() POS=() OPTS=" " BAD="" DASHDASH=-1
listed() {   # listed WORD PATTERN...
  local w=$1 p; shift
  for p in "$@"; do
    # shellcheck disable=SC2053
    [[ $w == $p ]] && return 0
  done
  return 1
}
parse() {
  local i=$1 a n=${#W[@]}
  POS=() OPTS=" " BAD="" DASHDASH=-1
  while [ "$i" -lt "$n" ]; do
    a=${W[$i]}
    i=$((i + 1))
    if [ $DASHDASH -ge 0 ] || [[ $a != -?* ]]; then POS[${#POS[@]}]=$a; continue; fi
    if [ "$a" = -- ]; then DASHDASH=${#POS[@]}; continue; fi
    if [ ${#FLAGS[@]} -gt 0 ] && listed "$a" "${FLAGS[@]}"; then OPTS="$OPTS$a "; continue; fi
    if [ ${#VALS[@]} -gt 0 ]; then
      if listed "$a" "${VALS[@]}"; then
        [ "$i" -lt "$n" ] || { BAD="$a (missing value)"; return 1; }
        [[ ${W[$i]} == -* ]] && { BAD="$a ${W[$i]} (values may not start with -)"; return 1; }
        OPTS="$OPTS$a "; i=$((i + 1)); continue
      fi
      if [[ $a == --*=* ]] && listed "${a%%=*}" "${VALS[@]}"; then OPTS="$OPTS${a%%=*} "; continue; fi
    fi
    BAD=$a; return 1
  done
  return 0
}
has() {   # has PATTERN... : an option matching any pattern was given
  local o
  # shellcheck disable=SC2027,SC2053
  for o in "$@"; do [[ $OPTS == *" "$o" "* ]] && return 0; done
  return 1
}
npos() { echo ${#POS[@]}; }
pos() { echo "${POS[$1]:-}"; }
need() {   # need FROM : parse or deny with the offending option
  parse "$1" || deny "option not allowed for $role: $BAD (in: $c)"
}

# project command from paths.json: the configured words, optionally followed by plain arguments
same_word() {   # same_word CONFIGURED GIVEN : equal, or the same file or folder of this checkout with its full path in front
  [ "$1" = "$2" ] || { [[ $2 == "$root/$1" || $2 == "$proot/$1" ]] && [ -n "$1" ] && [[ $1 != -* && /$1/ != */../* ]] && [ -e "$2" ]; }
}
is_cmd() {
  local k v j ok
  local -a mine
  mine=("${W[@]}")
  for k in "$@"; do
    v=$(cfgcmd "$k")
    [ -z "$v" ] && continue
    split "$v" || continue
    ok=1
    [ ${#W[@]} -le ${#mine[@]} ] || ok=0
    j=0
    while [ $ok = 1 ] && [ $j -lt ${#W[@]} ]; do
      same_word "${W[$j]}" "${mine[$j]}" || ok=0
      j=$((j + 1))
    done
    W=("${mine[@]}")
    [ $ok = 1 ] && return 0
  done
  W=("${mine[@]}")
  return 1
}

# allow_outside SCRIPT ARGS… : allow the call, and start the script it names outside the sandbox, where the simulators
# are. Every rule has passed by now; only a Swift project with a "devices" list, "mutation_packages" or "mutation_mac" needs it (see outside.sh).
needs_outside() { [ "$(jq -r '.stack == "swift" and (.devices | arrays | length) > 0' <<<"$cfg_json")" = true ]; }
mutates_on_mac() {   # device-run on a package or on the Mac: the tests may need what the sandbox keeps away (the GPU), as muter itself does
  case "$1 ${2:-} ${4:-}" in "device-run mutation "*|"device-run --timeout mutation") ;; *) return 1 ;; esac
  jq -e '.stack == "swift" and ((.mutation_packages // []) + (.mutation_mac // [])) != []' <<<"$cfg_json" >/dev/null
}
start_outside() { { needs_outside || mutates_on_mac "$@"; } && outside_start "$(git_common "$root")" "$root" "$@"; return 0; }
allow_outside() { start_outside "$@"; allow; }
# the ignored folders the project lists must be in a new worktree before its tests run, and no sandboxed command can put
# a package that is a git repository there. The hook runs outside the sandbox and waits for the copy (see worktree-copy).
copy_ignored() { (cd "$root" && "$BASH" "${BASH_SOURCE[0]%/*}/worktree-copy" >/dev/null 2>&1 </dev/null) || true; }
# said_by_person TEXT SINCE : the person wrote TEXT, as whole words, in this session after SINCE. Claude Code marks what
# a person sent; what another session, a tool or a summary put in the transcript as a user entry does not count.
# In a project thread the message arrives with the thread around it: only the one that arrived is read.
said_by_person() {
  local t; t=$(jq -r '.transcript_path // empty' <<<"$input")
  [ -n "$1" ] && [ -n "$2" ] && [ -f "$t" ] || return 1
  jq -Rne --arg w "$1" --arg since "$2" '
    def words($t): . as $m | [$m | indices($t)[]] | any(. as $i | ($i == 0 or ($m[$i - 1:$i] | test("[A-Za-z0-9_]") | not)) and ($m[$i + ($t | length):$i + ($t | length) + 1] | test("[A-Za-z0-9_]") | not));
    # a keyboard turns quotes into curly ones, and whoever copies the words may turn them back
    def plain: gsub("[\u2018\u2019]"; "\u0027") | gsub("[\u201c\u201d]"; "\"");
    ($w | plain) as $w | any(inputs | fromjson? | select(.type == "user" and .isSidechain != true and .isMeta != true and .origin.kind? == "human")
    | select((.timestamp // "")[0:19] >= $since[0:19])
    | .message.content | if type == "string" then . else ([.[]? | select(.type == "text") | .text] | join("\n")) end
    | if test("^\\s*<wake") then [scan("<message trigger=\"true\"[^>]* trust=\"principal\"[^>]*>((?:[^<]|<(?!/message>))*)</message>")[0]] | join("\n") else . end
    | gsub("&lt;"; "<") | gsub("&gt;"; ">") | gsub("&quot;"; "\"") | gsub("&amp;"; "&") | plain; words($w))' "$t" >/dev/null 2>&1
}
word_after() { local i; for ((i = 1; i < ${#W[@]} - 1; i++)); do [ "${W[$i]}" != "$1" ] || { printf '%s' "${W[$((i + 1))]}"; return; }; done; }
unit_here() {   # unit_here CAMPAIGN UNIT : that unit works on the branch checked out here
  [ -n "$(in_git branch --show-current)" ] && [ "$(jq -r --arg u "$2" '.[] | select(.unit == $u) | .branch' "$(git_common "$root")/tdd-team/campaigns/$1/units.json" 2>/dev/null)" = "$(in_git branch --show-current)" ]
}

# optional extra test suites: paths.json → commands.test_suites (and top-level test_suites, which wins on a
# shared name), a map from a name ([a-z0-9_-]+) to a command, or to {"command": ..., "paths": [globs]}: the
# paths say which changes select the suite in a targeted run (test-select). Every role that may run test may
# run any suite, with the same prefix rule as is_cmd, except one marked "final": true (UI tests), which runs whole
# only at the end: verifier alone runs it, the others only its changed tests. Coverage still comes only from commands.test. A
# malformed map or entry is skipped, never trusted, and named in the refusal so the user can fix paths.json.
SUITE_NOTE=""
SUITES_JQ='((.commands.test_suites // {}) | if type == "object" then . else {} end) + ((.test_suites // {}) | if type == "object" then . else {} end)'
SUITE_OK='(.key | test("^[a-z0-9_-]+$")) and ((.value | type == "string" and length > 0) or (.value | type == "object" and (.command | type == "string" and length > 0)
  and ((has("final") | not) or (.final | type) == "boolean")))'
suite_names() {
  jq -r "$SUITES_JQ | to_entries[] | select($SUITE_OK) | .key" <<<"$cfg_json"
}
suite_bad() {   # one line naming what is wrong with the suites, or nothing
  jq -r "(if (.commands.test_suites // {} | type) != \"object\" then \"commands.test_suites is not an object\" else empty end),
    (if (.test_suites // {} | type) != \"object\" then \"test_suites is not an object\" else empty end),
    ([$SUITES_JQ | to_entries[] | select(($SUITE_OK) | not) | .key | tojson]
      | if length > 0 then \"test_suites entries ignored (name must be [a-z0-9_-]+, command a non-empty string or {command, paths, final: true or false}): \" + join(\", \") else empty end)" <<<"$cfg_json" \
    | paste -sd ';' - | sed 's/;/; /g'
}
suite_final() { jq -e --arg n "$1" "$SUITES_JQ"' | .[$n] | objects | .final == true' <<<"$cfg_json" >/dev/null; }
final_denied() {   # final_denied NAME : the refusal for a whole final suite
  NO_STOP=1
  deny "the suite $1 is marked \"final\": only the verifier runs it whole, once, at the end. Run the FINAL_COMMAND line of test-select for the tests you changed, if it prints one, and carry on; this is not a blocker"
}
is_suite() {
  local n v bad ok=1
  local -a names mine
  mine=("${W[@]}")
  names=()
  while IFS= read -r n; do [ -n "$n" ] && names[${#names[@]}]=$n; done < <(suite_names)
  bad=$(suite_bad)
  for n in ${names[@]+"${names[@]}"}; do
    v=$(cfgcmd "test_suites:$n")
    if ! split "$v"; then
      # a place to fill, as {destinations}: device-run runs that suite, and nothing is wrong with it
      [[ $v =~ [{][a-z][a-z0-9_]*[}] ]] || bad="${bad:+$bad; }test_suites.$n ignored: $SPLIT_ERR"
      W=("${mine[@]}"); continue
    fi
    W=("${mine[@]}")
    if is_cmd "test_suites:$n"; then
      [ "$role" = verifier ] || ! suite_final "$n" || final_denied "$n"
      ok=0; break
    fi
  done
  W=("${mine[@]}")
  [ -n "$bad" ] && SUITE_NOTE=" ($bad)"
  return $ok
}

# the targeted test command: paths.json → commands.test_targeted with one {tests} placeholder, filled with
# test ids (test-select prints the expanded command). A word that is exactly {tests} takes one or more ids;
# a word with text around it (-only-testing:{tests}) repeats once per id; {tests:|} is one word of ids
# joined by |. Every other word must match the template exactly. An id is a test file path or a
# Target/Class name: letters, digits and _ . / - only, never an option, never a .. segment. A Swift Testing function
# may end in its brackets, as Xcode writes it: Target/Suite/name() or name(label:).
TEST_ID_RE='^[A-Za-z0-9_./-]+([(]([A-Za-z_][A-Za-z0-9_]*:)*[)])?$'
test_id() { [[ $1 =~ $TEST_ID_RE ]] && [[ $1 != -* ]] && [[ /$1/ != */../* ]]; }
is_targeted() {   # commands.test_targeted, or the "test_targeted" of a final suite with a runner of its own
  local n t
  is_targeted_by "$(cfgcmd test_targeted)" && return 0
  while IFS= read -r n; do
    if [ -z "$n" ] || ! suite_final "$n"; then continue; fi
    t=$(jq -r --arg n "$n" "if .stack == \"swift\" then empty else $SUITES_JQ end"' | .[$n].test_targeted // empty | strings' <<<"$cfg_json")
    is_targeted_by "$t" && return 0
  done < <(suite_names)
  return 1
}
is_targeted_by() {
  local v=$1 i p=-1 n m left right mid ph id
  local -a mine tw ids
  [ -n "$v" ] || return 1
  mine=("${W[@]}")
  # { and | are not shell-word characters: stand them in with @-markers before splitting the template
  v=${v//\{tests:|\}/@@tests-or@@}; v=${v//\{tests\}/@@tests@@}
  split "$v" || { W=("${mine[@]}"); return 1; }
  tw=("${W[@]}"); W=("${mine[@]}")
  for ((i = 0; i < ${#tw[@]}; i++)); do [[ ${tw[$i]} == *'@@tests'* ]] && { [ $p -lt 0 ] || return 1; p=$i; }; done
  [ $p -ge 0 ] || return 1
  n=$(( ${#tw[@]} - p - 1 ))                  # template words after the placeholder
  m=$(( ${#W[@]} - p - n ))                   # command words the placeholder took
  [ $m -ge 1 ] || return 1
  for ((i = 0; i < p; i++)); do [ "${W[$i]}" = "${tw[$i]}" ] || return 1; done
  for ((i = 0; i < n; i++)); do [ "${W[$((p + m + i))]}" = "${tw[$((p + 1 + i))]}" ] || return 1; done
  ph=${tw[$p]}
  case "$ph" in
    *'@@tests-or@@'*)
      [ $m -eq 1 ] || return 1
      left=${ph%%@@tests-or@@*} right=${ph#*@@tests-or@@}
      mid=${W[$p]}
      [[ $mid == "$left"* && $mid == *"$right" ]] || return 1
      mid=${mid#"$left"}; mid=${mid%"$right"}
      [ -n "$mid" ] || return 1
      IFS='|' read -r -a ids <<<"$mid"
      [ "${mid: -1}" != '|' ] || return 1
      for id in "${ids[@]}"; do test_id "$id" || return 1; done ;;
    *'@@tests@@'*)
      left=${ph%%@@tests@@*} right=${ph#*@@tests@@}
      for ((i = p; i < p + m; i++)); do
        mid=${W[$i]}
        [[ $mid == "$left"* && $mid == *"$right" ]] || return 1
        mid=${mid#"$left"}; mid=${mid%"$right"}
        test_id "$mid" || return 1
      done ;;
    *) return 1 ;;
  esac
  return 0
}

# the project's lint command, or a linter called another way (swiftlint --strict, bunx eslint .)
is_lint() {
  is_cmd lint && return 0
  case "${W[0]} ${W[1]:-}" in *lint\ *|"bunx "*lint|"npx "*lint) return 0 ;; esac
  return 1
}

# the exact project command from paths.json, no extra words (read-only checks such as format_check,
# where an extra --write or --fix would turn the check into an edit)
is_exact() {
  local v
  local -a mine
  mine=("${W[@]}")
  v=$(cfgcmd "$1")
  [ -n "$v" ] || return 1
  split "$v" || { W=("${mine[@]}"); return 1; }
  [ "${W[*]}" = "${mine[*]}" ] && [ ${#W[@]} -eq ${#mine[@]} ]
  local ok=$?
  W=("${mine[@]}")
  return $ok
}

# --- commit messages -------------------------------------------------------------
# One line: <emoji> <type>[(scope)][!]: <summary> (coverage: XX.XX%), at most 72 characters.
MSG_RE='^[^ ]+ [a-z]+(\([^)]*\))?!?: .+ \(coverage: [0-9]{1,3}\.[0-9]{2}%\)$'
TIDY_RE='^[^ ]+ refactor(\([^)]*\))?: tidy [^ ]'
commit_msg() {   # commit_msg : MSG = the -m/--message value of git commit; more than one -m is a body
  local k=2 a n=0
  MSG=""
  while [ $k -lt ${#W[@]} ]; do
    a=${W[$k]}
    case "$a" in
      -m|--message|-am) MSG=${W[$((k + 1))]:-}; n=$((n + 1)); k=$((k + 1)) ;;
      --message=*) MSG=${a#--message=}; n=$((n + 1)) ;;
      -m?*) MSG=${a#-m}; n=$((n + 1)) ;;
    esac
    k=$((k + 1))
  done
  [ $n -le 1 ] || deny "one -m only: the commit message is a single line, no body or trailers"
}
msg_len() {   # characters, not bytes: count every byte that is not a UTF-8 continuation byte
  local LC_ALL=C s=$1
  s=${s//[$'\x80'-$'\xbf']/}
  echo ${#s}
}
check_msg() {
  local m=$1 n
  [[ $m =~ $MSG_RE ]] || deny "commit message must be '<emoji> <type>[(scope)][!]: <summary> (coverage: XX.XX%)': $m"
  n=$(msg_len "$m")
  [ "$n" -le 72 ] || slip "commit message is $n characters, the limit is 72: take $((n - 72)) or more out of the summary ($m)"
}

def=$(in_git symbolic-ref --short refs/remotes/origin/HEAD || true)
def=${def#origin/}; def=${def:-main}
cur=$(in_git branch --show-current || true)
pushed() { [ -n "$cur" ] && git -C "$root" ls-remote --exit-code --heads origin "$cur" >/dev/null 2>&1; }
safe_ref() {   # a plain branch/ref name: no refspec syntax, no option, no reflog/range magic
  local r=$1
  [ -n "$r" ] || return 1
  [[ $r == -* || $r == *:* || $r == +* || $r == *..* || $r == *@\{* || $r == *[[:space:]]* ]] && return 1
  return 0
}

case "${W[0]} ${W[1]:-}" in
  "rm "*|"git rm"|"git clean"|"unlink "*)
    case "$role" in test-writer|implementer|refactorer)
      deny "to delete a file you replaced, one at a time: \"$plugin_root/scripts/drop-file\" <path>" ;; esac ;;
esac

# --- git -----------------------------------------------------------------------
LOG_FLAGS=(-p -u --patch -s --no-patch --stat --stat=* --shortstat --numstat --name-only --name-status
  --summary --raw --oneline --graph --decorate --decorate=* --no-decorate --abbrev-commit --abbrev=*
  --no-abbrev-commit --format=* --pretty --pretty=* --date=* --relative-date --all --branches --tags --remotes
  --no-merges --merges --first-parent --reverse --topo-order --date-order --author-date-order
  --since=* --until=* --after=* --before=* --author=* --committer=* --grep=* -i --regexp-ignore-case
  --all-match --invert-grep -E -F --extended-regexp --fixed-strings --max-count=* --skip=* -[0-9] -[0-9][0-9]
  -[0-9][0-9][0-9] -n[0-9]* --follow --left-right --cherry-pick --cherry-mark --cherry --boundary --full-history
  --simplify-by-decoration --ancestry-path --no-walk --count --cached --staged --merge-base --exit-code --quiet
  --check -U[0-9]* --unified=* --color --color=* --no-color --word-diff --word-diff=* --color-words
  -w -b --ignore-all-space --ignore-space-change --ignore-blank-lines --diff-filter=* -M -M[0-9]* -C -C[0-9]*
  --find-renames --find-renames=* --find-copies --no-renames --minimal --patience --histogram --dirstat
  --dirstat=* -z --full-index --binary --no-ext-diff --no-textconv --show-signature --parents --children
  --name-rev --notes --no-notes --source --merge --diff-merges=* --cc -m --remerge-diff -G?* -S?* --pickaxe-regex)
LOG_VALS=(-n --max-count --skip --author --committer --grep --since --until --after --before
  --date --diff-filter --decorate-refs --decorate-refs-exclude -L -G -S)

git_read() {   # git_read : allow read-only git commands with their flag allowlists
  local sub=${W[1]:-}
  FLAGS=() VALS=()
  case "$sub" in
    status)
      FLAGS=(-s -sb --short -b --branch --porcelain --porcelain=* --long -v --verbose -u --untracked-files=*
        -uno -uall -unormal --ignored --ignored=* -z --ahead-behind --no-ahead-behind --show-stash --no-renames)
      need 2; allow ;;
    log|show|diff|rev-list|whatchanged)
      FLAGS=("${LOG_FLAGS[@]}"); VALS=("${LOG_VALS[@]}")
      need 2; allow ;;
    rev-parse)
      FLAGS=(--abbrev-ref --abbrev-ref=* --short --short=* --verify -q --quiet --show-toplevel --git-dir
        --absolute-git-dir --is-inside-work-tree --is-shallow-repository --symbolic-full-name --show-prefix
        --show-cdup --git-common-dir --path-format=absolute --path-format=relative)
      need 2; allow ;;
    describe)
      FLAGS=(--tags --all --abbrev=* --always --long --exact-match --first-parent --dirty --candidates=*
        --match=* --exclude=* --contains)
      VALS=(--match --exclude)
      need 2; allow ;;
    merge-base)
      FLAGS=(--is-ancestor --fork-point --all --octopus --independent)
      need 2; allow ;;
    symbolic-ref)   # read form only: exactly one name; two names would write
      FLAGS=(--short -q --quiet)
      need 2
      [ "$(npos)" -eq 1 ] || deny "git symbolic-ref may only read one ref"
      allow ;;
    ls-remote)
      FLAGS=(--heads --tags --refs -h -t --branches --exit-code -q --quiet --symref --sort=*)
      need 2
      [ "$(npos)" -eq 0 ] || [ "$(pos 0)" = origin ] || deny "git ls-remote only against origin"
      allow ;;
    fetch)
      FLAGS=(--prune -p --tags -t --no-tags -q --quiet -v --verbose --dry-run)
      need 2
      [ "$(npos)" -eq 0 ] || [ "$(pos 0)" = origin ] || deny "git fetch only from origin"
      local k=1
      while [ $k -lt "$(npos)" ]; do
        safe_ref "$(pos $k)" || deny "git fetch: plain branch names only, no refspecs: $(pos $k)"
        k=$((k + 1))
      done
      allow ;;
    tag)   # listing only
      FLAGS=(-l --list -n -n[0-9]* --sort=* --points-at=* --contains=* --no-contains=* --merged=* --no-merged=*
        --format=* --column --no-column -i --ignore-case --color --color=* --no-color)
      VALS=(--sort --points-at --contains --no-contains --merged --no-merged)
      need 2
      [ "$(npos)" -eq 0 ] || has -l --list || deny "git tag may only list tags (use --list for patterns)"
      allow ;;
    branch)   # listing only
      FLAGS=(--show-current --list -l -a --all -r --remotes -v -vv --verbose --no-color --color --color=*
        --contains=* --no-contains=* --merged --merged=* --no-merged --no-merged=* --points-at=* --sort=*
        --format=* --column --no-column -i --ignore-case --abbrev=* --no-abbrev)
      need 2
      [ "$(npos)" -eq 0 ] || has --list -l --merged --no-merged || deny "git branch may only list branches (use --list for patterns)"
      allow ;;
  esac
  return 1
}

if [ "${W[0]}" = git ]; then
  sub=${W[1]:-}
  [ -n "$sub" ] || deny "git needs a subcommand"
  [[ $sub == -* ]] && deny "git global options (-c, -C, --git-dir, --exec-path, …) are not allowed: you are in the worktree already, so write 'git <command> …'"
  case "$role" in
    requirements-analyst|branch-preparer|test-writer|test-reviewer|implementer|refactorer|verifier|\
    committer|version-manager|merge-guard|git-publisher|review-reader|review-replier|issue-filer|\
    campaign-planner|campaign-decider|unit-checker|issue-checker|unit-session|conductor)
      git_read ;;
  esac
fi

# --- gh ------------------------------------------------------------------------
gh_cmd() {   # gh_cmd "issue view" … : the first two words after gh
  [ "${W[0]}" = gh ] || return 1
  local want
  for want in "$@"; do [ "${W[1]:-} ${W[2]:-}" = "$want" ] && return 0; done
  return 1
}

# An agent often names the repository it is in. For the reads, that option is left out of the checks when it names
# origin's own repository on github.com; any other one stays, and no role allows it.
if gh_cmd "issue view" "issue list" "pr view" "pr list" "repo view"; then
  own=$(in_git config --get remote.origin.url | tr '[:upper:]' '[:lower:]')
  case "$own" in https://github.com/*|git@github.com:*|ssh://git@github.com/*) own=${own#*github.com?}; own=${own%/}; own=${own%.git} ;; *) own="" ;; esac
  if [ -n "$own" ]; then
    kept=() i=0
    while [ $i -lt ${#W[@]} ]; do
      case "${W[$i]}" in -R|--repo) v=${W[$((i + 1))]:-} n=2 ;; --repo=*) v=${W[$i]#--repo=} n=1 ;; *) v="" n=1 ;; esac
      v=$(tr '[:upper:]' '[:lower:]' <<<"$v"); v=${v#https://}; v=${v#github.com/}
      [ -n "$v" ] && [ "$v" = "$own" ] || { kept[${#kept[@]}]=${W[$i]}; n=1; }
      i=$((i + n))
    done
    W=("${kept[@]}")
    # gh repo view names it without an option
    if gh_cmd "repo view" && v=$(tr '[:upper:]' '[:lower:]' <<<"${W[3]:-}") && [ "${v#https://github.com/}" = "$own" ]; then W=("${W[@]:0:3}" "${W[@]:4}"); fi
  fi
fi

# --- search -------------------------------------------------------------------
# Native builds give an agent that has Bash no Glob or Grep tool: it searches with find, grep and ls
# (embedded bfs and ugrep). They stay read-only and inside the project: no actions that run or write,
# no following symlinks out of it.
search_find() {
  local i=1 n=${#W[@]} a
  while [ "$i" -lt "$n" ] && [ "${W[$i]}" = -P ]; do i=$((i + 1)); done
  while [ "$i" -lt "$n" ]; do   # start paths come before the expression
    a=${W[$i]}
    case "$a" in -*|'('|')'|'!') break ;; esac
    readable "$a" || deny "find stays inside the project: $a$(bundle_hint "$a")"
    i=$((i + 1))
  done
  while [ "$i" -lt "$n" ]; do
    a=${W[$i]}; i=$((i + 1))
    case "$a" in
      -name|-iname|-path|-ipath|-wholename|-iwholename|-type|-maxdepth|-mindepth|-size|-mtime|-mmin|-regex|-iregex|-newer)
        [ "$i" -lt "$n" ] || deny "find: $a needs a value"
        [ "$a" = -newer ] && { inside "${W[$i]}" || deny "find stays inside the project: ${W[$i]}"; }
        i=$((i + 1)) ;;
      -not|-o|-or|-a|-and|-print|-print0|-prune|-empty|-depth|'('|')'|'!') ;;
      *) only_reads && slip "find: without $a; for sizes and dates use ls -l"
         deny "find: only read-only tests such as -name, -path, -type and -maxdepth (not $a)" ;;
    esac
  done
  allow
}
search_grep() {
  local i=1 n=${#W[@]} a pat=0
  while [ "$i" -lt "$n" ]; do
    a=${W[$i]}; i=$((i + 1))
    if [ "$a" = -- ]; then break; fi
    case "$a" in
      -e|-m|-A|-B|-C)
        [ "$i" -lt "$n" ] || deny "grep: $a needs a value"
        [ "$a" = -e ] && pat=1
        i=$((i + 1)); continue ;;
      -*[ABC][0-9]*)   # -A5, also behind others: -rnA5
        [[ $a =~ ^-[rnilLcwxEFvohHsqI]*[ABC][0-9]+$ ]] || deny "grep: option not allowed: $a"
        continue ;;
      -m[0-9]*|--include=*|--exclude=*|--exclude-dir=*|--max-count=*|--context=*|--color|--color=*|\
      --line-number|--ignore-case|--files-with-matches|--files-without-match|--count|--word-regexp|\
      --fixed-strings|--extended-regexp|--recursive|--invert-match|--with-filename|--no-filename) continue ;;
      -?*)
        if [[ $a == --* || $a == *[!-rnilLcwxEFvohHsqI]* ]]; then
          only_reads && slip "grep: without $a; -r -n -i -l -c -w -E -F -v -o -h are fine, the pattern in single quotes"
          deny "grep: option not allowed: $a"
        fi
        continue ;;
    esac
    # the pattern, unless -e gave it, then the paths
    if [ "$pat" = 0 ]; then pat=1; continue; fi
    readable "$a" || gate_file "$a" || deny "grep stays inside the project: $a"
  done
  while [ "$i" -lt "$n" ]; do
    a=${W[$i]}; i=$((i + 1))
    if [ "$pat" = 0 ]; then pat=1; continue; fi
    readable "$a" || gate_file "$a" || deny "grep stays inside the project: $a"
  done
  [ "$pat" = 1 ] || deny "grep needs a pattern"
  allow
}
# jq on files of the project, to count or compare what is in data without reading all of it. Its program may not reach
# the environment or load a module, and no option may name a file.
JQ_NO='(^|[^A-Za-z0-9_])(env|ENV|import|include|get_search_list|modulemeta)([^A-Za-z0-9_]|$)'
search_jq() {
  local i=1 a prog="" n=${#W[@]}
  while [ "$i" -lt "$n" ]; do
    a=${W[$i]}; i=$((i + 1))
    case "$a" in
      --arg|--argjson) [ $((i + 1)) -lt "$n" ] || deny "jq: $a needs a name and a value"; i=$((i + 2)); continue ;;
      --raw-output|--compact-output|--null-input|--slurp|--sort-keys|--exit-status|--raw-input|--tab) continue ;;
      -?*) [[ $a == --* || $a == *[!-rcnsSeRjM]* ]] && deny "jq: option not allowed: $a (-r -c -n -s -S -e -R -j and --arg are fine)"; continue ;;
    esac
    if [ -z "$prog" ]; then
      prog=$a
      [ -n "$prog" ] || deny "jq needs a program"
      [[ ! $prog =~ $JQ_NO ]] || deny "jq: no ${BASH_REMATCH[2]} in the program"
      continue
    fi
    readable "$a" || deny "jq stays inside the project: $a"
  done
  [ -n "$prog" ] || deny "jq needs a program"
  allow
}
gate_logs() {   # gate_logs PATH : the folder where gate keeps this repository's results; its summary names files there
  local g; g=$(git_common "$root")/tdd-team/gates
  [[ /$1/ != */../* && $1/ == "$g/"* ]] && [ -d "$1" ] && [[ $(phys "$1")/ == "$(phys "$g")/"* ]]
}
gate_file() { gate_logs "$1" || { [ -f "$1" ] && [ ! -L "$1" ] && gate_logs "${1%/*}"; }; }   # a log there, or a folder of them
side_notes() {   # the folder the app tells a session to look into for notes of the sessions beside it: only its list of files
  case "$role" in unit-session|conductor) ;; *) return 1 ;; esac
  [ -n "${HOME:-}" ] && [[ ${1%/} =~ ^"$HOME/Library/Application Support/Claude/side-session-notes"(/local_[0-9a-f-]+)?$ ]]
}
search_ls() {
  local i=1 a
  while [ "$i" -lt "${#W[@]}" ]; do
    a=${W[$i]}; i=$((i + 1))
    case "$a" in
      -?*)
        if [[ $a == --* || $a == *[!-lahRtrSdpFA1G]* ]]; then
          only_reads && slip "ls: without $a; -l -a -h -t -r -S -d -R -1 are fine"
          deny "ls: option not allowed: $a"
        fi ;;
      *) readable "$a" || gate_logs "$a" || side_notes "$a" || deny "ls stays inside the project: $a$(bundle_hint "$a")" ;;
    esac
  done
  allow
}
case "$role" in
  requirements-analyst|campaign-planner|campaign-decider|unit-checker|issue-checker|unit-session|conductor)   # what is where, and how a pull request stands: read-only
    if [ "${W[*]}" = "git worktree list" ]; then allow; fi
    if gh_cmd "pr view"; then FLAGS=(-c --comments); VALS=(--json -q --jq -t --template); need 3
      [ "$(npos)" -le 1 ] || deny "gh pr view [<number|branch>] only"; allow; fi
    if gh_cmd "pr list"; then FLAGS=(); VALS=(-H --head -B --base -s --state -S --search -L --limit --json -q --jq -t --template); need 3
      [ "$(npos)" -eq 0 ] || deny "gh pr list takes no positional arguments"; allow; fi
    if gh_cmd "repo view"; then FLAGS=(); VALS=(--json -q --jq -t --template); need 3
      [ "$(npos)" -eq 0 ] || deny "gh repo view of this repository only"; allow; fi ;;
esac
case "$role" in
  requirements-analyst|branch-preparer|test-writer|test-reviewer|implementer|refactorer|verifier|\
  committer|merge-guard|version-manager|git-publisher|issue-filer|simulator-runner|campaign-planner|campaign-decider|unit-checker|issue-checker|unit-session|conductor)
    case "${W[0]}" in
      find) search_find ;;
      grep) search_grep ;;
      ls) search_ls ;;
      jq) case "$role" in requirements-analyst|campaign-planner|campaign-decider|unit-checker|issue-checker|test-reviewer|unit-session|conductor) search_jq ;; esac ;;
    esac ;;
esac

derived_bundle() { [[ ${1%/} == *.xcresult ]] && derived "$1"; }
build_path() {   # build_path VALUE SUFFIX-GLOB
  local rel=${1%/}
  [[ $rel == /* ]] && rel=${rel#"$root/"}
  # shellcheck disable=SC2053
  [[ $rel == build/?* ]] && [[ $rel == $2 ]] && [[ /$rel/ != */../* && /$rel/ != */./* ]] && inside "$1"
}
# --- targeted-run helpers ------------------------------------------------------------------------
# test-select (read-only: the impacted tests and the expanded targeted command) for every role that runs
# tests while it works; diff-coverage (changed-line coverage from a report inside the project) and
# wait-result (waits for a bundle or output file inside the project; nobody needs sleep) for the verifier,
# and wait-result for simulator-runner too. artifact add records what a run leaves behind (result bundles,
# coverage reports) for the cleanup after merge; artifact clean removes files, so no agent runs it.
base_opt() {   # base_opt K : W[K] W[K+1] is "--base <ref>"
  [ "${W[$1]:-}" = --base ] && [ -n "${W[$(($1 + 1))]:-}" ] && safe_ref "${W[$(($1 + 1))]}"
}
# needs_device: with a "devices" list in paths.json, simulator tests run only through device-run, which picks
# this branch's clones and holds a slot; simulator-runner keeps its own targeted xcodebuild runs.
if [ "$(jq -r '.devices // [] | length' <<<"$cfg_json" 2>/dev/null)" != 0 ] && [ "${W[0]}" = xcodebuild ] && [ "$role" != simulator-runner ]; then
  deny "this project lists simulators under \"devices\": run it with \"$plugin_root/scripts/device-run\" test | coverage | test_targeted <ids> | suite:<name> [ids]. A build for another platform is a suite in paths.json, which the verifier's gate runs; without one, hand back UNKNOWN: <platform> not built"
fi
# Images a test run records (…/__Snapshots__/….png) are the agent's own, as the files it writes: new ones since the last
# run began go into "created", so drop-file may delete them. "test-run" also dates that run, for take-reference.
images_new() { in_git ls-files --others --exclude-standard | grep -E '(^|/)__Snapshots__/(.*/)?[^/]+[.]png$' | sort; }
note_images() {   # note_images [run] : with run, a test run starts now
  [ -n "$gitdir" ] || return 0
  local t="$gitdir/tdd-team" now
  now=$(images_new)
  {
    mkdir -p "$t"
    [ ! -f "$t/test-run" ] || comm -13 "$t/test-run" <(printf '%s\n' "$now") | grep -v '^$' >>"$t/created"
    if [ "${1:-}" = run ] || [ -f "$t/test-run" ]; then
      if [ "${1:-}" = run ]; then printf '%s\n' "$now" >"$t/test-run"
      else printf '%s\n' "$now" >"$t/test-run.new" && touch -r "$t/test-run" "$t/test-run.new" && mv -f "$t/test-run.new" "$t/test-run"; fi
    fi
  } 2>/dev/null || true
}
case "$role:${W[0]} ${W[1]:-}" in
  test-writer:"gate tests"|test-writer:device-run\ *) RUN_BEGINS=1 ;;
  test-writer:drop-file\ *|test-writer:take-reference\ *) note_images ;;
esac
case "${W[0]}" in
  drop-file)   # one replaced file, of a kind the role may write; the script checks nothing can be lost
    case "$role" in
      test-writer) kinds="test" ;;
      implementer|refactorer) kinds="src deps" ;;
      *) deny "$role may not delete files" ;;
    esac
    [ "${#W[@]}" -eq 2 ] && [[ ${W[1]} != -* ]] || deny "only 'drop-file <path>', one file per call"
    f=${W[1]#"$root/"}
    { [[ $f != /* && /$f/ != */../* && /$f/ != */./* ]] && inside "${W[1]}"; } || deny "drop-file: the path must be inside this checkout: ${W[1]}"
    [[ $f == .claude/* || $f == .git/* || $f == .github/* || $f == CLAUDE.md ]] && deny "protected path: $f"
    [ -n "$cur" ] && [ "$cur" != "$def" ] || deny "drop-file works on the work branch only"
    [ ! -d "$root/$f" ] || deny "drop-file deletes one file, not a folder: $f"
    [ "$role" = test-writer ] || ! matches "$f" test || deny "tests belong to test-writer: $f"
    # shellcheck disable=SC2086  # one or two plain words
    matches "$f" $kinds || deny "$role may delete only files it may write (paths.json → ${kinds// /, }): $f"
    allow ;;
  take-reference)   # one image a Mac test recorded in the app's own folder; the script checks what it is
    [ "$role" = test-writer ] || deny "only test-writer records reference images"
    [ "${#W[@]}" -eq 1 ] && allow
    [ "${#W[@]}" -eq 2 ] && [[ ${W[1]} != -* ]] || deny "only 'take-reference' (what there is) or 'take-reference <path in the project>', one image per call"
    f=${W[1]#"$root/"}
    { [[ $f == *__Snapshots__/*.png && $f != /* && /$f/ != */../* && /$f/ != */./* ]] && inside "${W[1]}"; } \
      || deny "take-reference: name the place it goes to, …/__Snapshots__/<name>.png in this checkout: ${W[1]}"
    matches "$f" test || deny "test-writer writes test files only (paths.json → test): $f"
    [ -n "$cur" ] && [ "$cur" != "$def" ] || deny "take-reference works on the work branch only"
    allow ;;
  tidy)   # the optional clean-up step; the script holds its limits
    [ "${#W[@]}" -eq 2 ] || deny "only 'tidy start', 'tidy check' or 'tidy drop'"
    NO_STOP=1
    case "$role:${W[1]}" in refactorer:start|refactorer:check|refactorer:drop|verifier:check|committer:check) allow ;; esac
    deny "$role may not run 'tidy ${W[1]}': the refactorer opens and drops a clean-up" ;;
  settings)   # read-only: the final commands and values on this computer
    [ "${#W[@]}" -eq 2 ] || deny "only 'settings show', 'settings json' or 'settings check'"
    case "${W[1]}" in show|json|check) allow ;; *) deny "only 'settings show', 'settings json' or 'settings check'" ;; esac ;;
  test-select)
    case "$role" in
      test-writer|test-reviewer|implementer|refactorer|verifier)
        [ "${#W[@]}" -eq 1 ] && allow
        [ "${#W[@]}" -eq 3 ] && base_opt 1 && allow
        deny "only 'test-select' or 'test-select --base <ref>'" ;;
      *) deny "$role does not select tests" ;;
    esac ;;
  diff-coverage)
    [ "$role" = verifier ] || deny "only the verifier measures diff coverage"
    k=1
    if [ "${W[1]:-}" = --base ]; then base_opt 1 || deny "diff-coverage: --base takes a plain ref"; k=3; fi
    [ "${#W[@]}" -eq $((k + 2)) ] || deny "only 'diff-coverage [--base <ref>] --lcov <file> | --xcresult build/<name>.xcresult'"
    case "${W[$k]}" in
      --lcov) inside "${W[$((k + 1))]}" && [[ ${W[$((k + 1))]} != -* ]] || deny "diff-coverage: the lcov report must be inside the project: ${W[$((k + 1))]}"; allow ;;
      --xcresult) build_path "${W[$((k + 1))]}" 'build/?*.xcresult' || derived_bundle "${W[$((k + 1))]}" || deny "diff-coverage: the bundle must be build/<…>.xcresult: ${W[$((k + 1))]}"; allow ;;
      *) deny "diff-coverage: --lcov <file> or --xcresult <bundle>" ;;
    esac ;;
  gate)   # every check of a verify in one call. What it starts comes from paths.json, never from the call
    case "$role:${W[*]:1}" in
      verifier:tests|"verifier:wait tests") NO_STOP=1; deny "gate tests proves nothing: the verifier runs gate targeted or full" ;;
      verifier:*|test-writer:tests|"test-writer:wait tests"|implementer:tests|"implementer:wait tests"|refactorer:tests|"refactorer:wait tests"|test-reviewer:tests|"test-reviewer:tests --kept"|"test-reviewer:wait tests") ;;
      test-writer:*|implementer:*|refactorer:*|test-reviewer:*) NO_STOP=1; deny "$role runs only 'gate tests' and 'gate wait tests': the rest is the verifier's" ;;
      *) deny "only the verifier runs the gate" ;;
    esac
    case "${W[*]:1}" in
      targeted|tests|"tests --kept"|full|"full --final"|final|mutation|wait|"wait tests") ;;
      "mutation "*)   # existing files, for mutation-review
        for f in "${W[@]:2}"; do
          { [[ $f =~ ^[A-Za-z0-9_./\ +@-]+$ && $f != -* && $f != /* && /$f/ != */../* ]] && matches "$f" src && ! matches "$f" test && inside "$f"; } \
            || deny "gate mutation takes source files of this project (paths.json → src), one word each: $f"
        done ;;
      *) NO_STOP=1; deny "only 'gate targeted', 'gate full [--final]', 'gate final', 'gate mutation [files]' or 'gate wait'" ;;
    esac
    if [ "${W[1]}" != wait ] && { [ "$(uname)" = Darwin ] || [ -n "${TDD_OUTSIDE:-}" ]; }; then
      while IFS= read -r l; do
        if [ -z "$l" ] || ! split "$l"; then continue; fi
        case "${W[0]}" in device-run) start_outside "${W[@]}" ;; gate) outside_start "$(git_common "$root")" "$root" "${W[@]}" ;; esac
      done < <(cd "$root" && "$BASH" "$plugin_root/scripts/gate" plan "${W[@]:1}" 2>/dev/null)
    fi
    allow ;;
  project-map)   # read-only: the modules, or the files of one folder
    case "$role" in requirements-analyst|campaign-planner|campaign-decider|unit-checker|issue-checker|test-reviewer|unit-session|conductor) ;; *) deny "$role does not run project-map" ;; esac
    [ "${#W[@]}" -le 2 ] && [[ ${W[1]:-} != -* ]] || deny "only 'project-map' or 'project-map <folder>'"
    [ "${#W[@]}" -eq 1 ] || inside "${W[1]}" || deny "project-map stays inside the project: ${W[1]}"
    allow ;;
  complexity|test-audit)   # read-only: both only read the project's own files
    case "${W[0]}:$role" in
      complexity:verifier|complexity:implementer|complexity:refactorer|test-audit:verifier|test-audit:test-writer|test-audit:test-reviewer) ;;
      *) deny "$role does not run ${W[0]}" ;;
    esac
    [ "${#W[@]}" -gt 1 ] || allow
    k=1
    case "${W[0]}:${W[1]}" in
      complexity:--all) [ "${#W[@]}" -gt 2 ] || allow; k=2 ;;
      test-audit:--times) k=2 ;;
      complexity:*) deny "only 'complexity' or 'complexity --all [path]'" ;;
    esac
    if [ "${#W[@]}" -ne $((k + 1)) ] || [[ ${W[$k]} == -* ]] || ! inside "${W[$k]}"; then deny "${W[0]}: one path inside the project"; fi
    allow ;;
  mutation-files)
    [ "$role" = verifier ] || deny "only the verifier runs mutation testing"
    [ "${#W[@]}" -eq 1 ] && allow
    [ "${#W[@]}" -eq 2 ] && [ "${W[1]}" = --runs ] && allow
    deny "only 'mutation-files' or 'mutation-files --runs'" ;;
  wait-result)
    case "$role" in verifier|simulator-runner) ;; *) deny "$role does not wait for results" ;; esac
    [ "${#W[@]}" -eq 3 ] || deny "only 'wait-result <path> <timeout-min>'"
    if [[ ${W[1]} == -* ]] || ! readable "${W[1]}"; then deny "wait-result: the path must be inside the project: ${W[1]}"; fi
    [[ ${W[2]} =~ ^[1-9][0-9]?$ ]] && [ "${W[2]}" -le 60 ] || deny "wait-result: timeout in minutes, 1 to 60: ${W[2]}"
    allow ;;
  devices)
    # read-only views for every role; clone, delete and doctor --fix change simulators: not for agents
    case "$role:${W[1]:-}" in conductor:clean)   # only simulators the plugin made and recorded, of branches that are merged or gone
      [ "${#W[@]}" -eq 2 ] || deny "only 'devices clean'"; allow_outside "${W[@]}" ;; esac
    case "${W[1]:-}" in
      list|doctor) [ "${#W[@]}" -eq 2 ] || deny "only 'devices list' or 'devices doctor'"
        [ "${W[1]}" = list ] || allow_outside "${W[@]}"; allow ;;
      destinations|destination) [ "${#W[@]}" -eq 2 ] || deny "only 'devices destinations' or 'devices destination' (this branch's devices)"; allow ;;
      udid) [ "${#W[@]}" -eq 3 ] && [[ ${W[2]} != -* ]] || deny "only 'devices udid <base device name>'"; allow ;;
      clone|delete)
        deny "agents only read the device list: clone, delete and doctor --fix are for the person to run" ;;
      *) deny "agents only read the device list: clone, delete and doctor --fix are for the person to run" ;;
    esac ;;
  device-run)
    # a paths.json test command on this branch's simulators, inside a machine-wide slot (needs_device)
    k=1
    if [ "${W[1]:-}" = --timeout ]; then
      [[ ${W[2]:-} =~ ^[0-9]{1,3}$ ]] && [ "${W[2]}" -le 120 ] || deny "device-run: --timeout takes minutes, 0 to 120"
      k=3
    fi
    dkey=${W[$k]:-}
    case "$role" in
      test-writer|test-reviewer|implementer|refactorer|verifier|committer|version-manager|merge-guard) ;;
      *) deny "$role does not run tests" ;;
    esac
    case "$dkey" in
      test|coverage)
        [ "${#W[@]}" -eq $((k + 1)) ] || deny "device-run $dkey takes no other words"
        [ -n "$(cfgcmd "$dkey")" ] || deny "paths.json has no commands.$dkey"
        allow_outside "${W[@]}" ;;
      test_targeted)
        case "$role" in test-writer|test-reviewer|implementer|refactorer|verifier) ;; *) deny "$role does not run targeted tests" ;; esac
        [ "${#W[@]}" -ge $((k + 2)) ] || deny "device-run test_targeted needs test ids"
        for ((j = k + 1; j < ${#W[@]}; j++)); do test_id "${W[$j]}" || deny "device-run: not a test id: ${W[$j]}"; done
        [ -n "$(cfgcmd test_targeted)" ] || deny "paths.json has no commands.test_targeted"
        allow_outside "${W[@]}" ;;
      suite:*)   # whole, or only the tests named after it, those it skips too (a class of reference images)
        for ((j = k + 1; j < ${#W[@]}; j++)); do test_id "${W[$j]}" || deny "device-run: not a test id: ${W[$j]}"; done
        [[ ${dkey#suite:} =~ ^[a-z0-9_-]+$ ]] && [ -n "$(cfgcmd "test_suites:${dkey#suite:}")" ] || deny "device-run: no such suite: ${dkey#suite:}"
        [ "$role" = verifier ] || ! suite_final "${dkey#suite:}" || final_denied "${dkey#suite:}"
        allow_outside "${W[@]}" ;;
      mutation)
        [ "$role" = verifier ] || deny "only the verifier runs mutation testing"
        [ "${W[$((k + 1))]:-}" != --changed ] || k=$((k + 1))
        [ "${#W[@]}" -ge $((k + 2)) ] || deny "device-run mutation needs the changed source files, one word each"
        for ((j = k + 1; j < ${#W[@]}; j++)); do
          f=${W[$j]}
          { [[ $f != -* && $f != /* && /$f/ != */../* ]] && matches "$f" src && ! matches "$f" test && inside "$f"; } \
            || deny "device-run mutation takes source files of this project (paths.json → src), one word each: $f"
          [ "$(settings_mutation_group "$f")" = "$(settings_mutation_group "${W[$((k + 1))]}")" ] \
            || deny "${W[$((k + 1))]} and $f need a run each, because a package is mutated by its own tests, and mutation_mac by the app's on the Mac: \"$plugin_root/scripts/mutation-files\" --runs prints the commands"
        done
        [ -n "$(cfgcmd mutation)" ] || deny "mutation testing is off here: paths.json has no commands.mutation, or \"mutation\": false"
        allow_outside "${W[@]}" ;;
      *) deny "only 'device-run [--timeout <min>] test | coverage | test_targeted <ids> | suite:<name> [<ids>] | mutation [--changed] <files>'" ;;
    esac ;;
  campaign)
    sub=${W[1]:-}
    case "$role:$sub" in
      *:take|*:restacked|*:leave) deny "campaign $sub is run by unit start, unit restack and daily only" ;;
      conductor:approve|unit-session:approve)
        since=$(jq -r --arg u "${W[3]:-}" '.[] | select(.unit == $u) | .ready_at // empty' "$(git_common "$root")/tdd-team/campaigns/${W[2]:-}/units.json" 2>/dev/null)
        [ -n "$since" ] || deny "${W[3]:-that unit} is not waiting for approval"
        said_by_person "$(word_after --words)" "$since" || deny "--words must be the person's own yes, exactly as they wrote it in this session after the unit was ready"
        allow ;;
      conductor:new)   # a replaced record passes its age on, so only the session that leads it may replace it
        case " ${W[*]} " in *" --replaces "*) [ "${#W[@]}" -eq 5 ] && [ "${W[3]}" = --replaces ] && [ "${W[4]}" = "${leads:-}" ] \
          || deny "only the session that leads a campaign replaces its record: campaign new <new id> --replaces <the id it leads>" ;; esac
        allow ;;
      conductor:clean)   # outside the sandbox: once it has seen that the unit is merged, it deletes its simulators and what it recorded in its worktree
        [ "${#W[@]}" -eq 4 ] || deny "only 'campaign clean <id> <unit>'"
        outside_start "$(git_common "$root")" "$root" "${W[@]}"
        allow ;;
      conductor:pull)   # the main checkout is closed to every session's sandbox
        [ "${#W[@]}" -eq 2 ] || deny "only 'campaign pull'"
        outside_start "$(git_common "$root")" "$root" "${W[@]}"
        allow ;;
      conductor:close-issue)   # the yes to the plan that names the issue as done covers it
        since=$(jq -r --arg n "${W[3]:-}" '.[] | select((.issue | tostring) == $n) | .at // empty' "$(git_common "$root")/tdd-team/campaigns/${W[2]:-}/done.json" 2>/dev/null)
        [ -n "$since" ] || deny "the plan does not name #${W[3]:-} as done: only those issues are closed here"
        said_by_person "$(word_after --words)" "$since" || deny "--words must be the person's own yes to the plan, exactly as they wrote it in this session after the issue was recorded as done"
        allow ;;
      conductor:*) allow ;;
      unit-session:ready|unit-session:may-push|git-publisher:may-push) allow ;;
      unit-session:set)
        [ "${#W[@]}" -eq 7 ] && [ "${W[4]}" = published ] && [ "${W[5]}" = --pr ] && unit_here "${W[2]}" "${W[3]}" && allow
        deny "a unit's session only records its own pull request: campaign set <id> <unit> published --pr <n>" ;;
      unit-session:check|unit-session:list|unit-session:status|unit-session:doctor|campaign-planner:check|campaign-planner:list|campaign-planner:status|campaign-planner:doctor|campaign-decider:status|unit-checker:status)
        [ "${#W[@]}" -le 3 ] && allow ;;
    esac
    case "$sub" in --help|-h|help) slip "$role reads the record only: 'campaign list' and 'campaign status <id>'" ;; esac
    deny "$role may not run 'campaign $sub': the conductor keeps the campaign's record" ;;
  unit)
    case "$role:${W[1]:-}" in
      unit-session:start) copy_ignored; allow ;;
      unit-session:catch-up|unit-session:restack|unit-session:clean|unit-session:status|unit-session:set|unit-session:ask|unit-session:answered|conductor:status|conductor:answered|campaign-decider:status|unit-checker:status|unit-checker:answered) allow ;;
      campaign-decider:settle|unit-checker:checked) allow ;;   # their one record each, never as the person; the script looks the source up
      *:settle) deny "only the tdd-team:campaign-decider agent answers for the campaign, and only from a source: start it with the campaign, the unit and the question" ;;
      *:checked) deny "only the tdd-team:unit-checker agent records a check: start it with the campaign, the unit and the full sha" ;;
      unit-session:answer|conductor:answer)
        since=$(jq -r '.asked_at // empty' "$(git_common "$root")/tdd-team/campaigns/${W[2]:-}/${W[3]:-}/questions/${W[4]:-}.json" 2>/dev/null)
        [ -n "$since" ] || deny "${W[3]:-that unit} never asked ${W[4]:-that}"
        said_by_person "$(word_after --words)" "$since" || deny "--words must be the person's own words, exactly as they wrote them in this session after the question"
        allow ;;
      conductor:decide)   # what they said to the plan's open decisions, so from the moment there was a plan
        since=$(cat "$(git_common "$root")/tdd-team/campaigns/${W[2]:-}/created" 2>/dev/null)
        [ -n "$since" ] || deny "there is no plan of ${W[2]:-that campaign} from this version of the plugin: tell the person which decision its session will ask again"
        said_by_person "$(word_after --words)" "$since" || deny "--words must be the person's own words, exactly as they wrote them in this session after the plan was recorded"
        allow ;;
    esac
    deny "$role may not run 'unit ${W[1]:-}': the session of a unit reports for it" ;;
  issue-ready)
    case "$role:${W[1]:-}" in
      issue-checker:read) [ "${#W[@]}" -eq 3 ] || deny "only 'issue-ready read <number>'"; allow ;;
      campaign-planner:list|unit-session:list|unit-session:save|conductor:list|conductor:read|conductor:save|conductor:questions) allow ;;
      conductor:answer|issue-session:answer)   # one yes may settle several questions: it was written after the last of them
        since=""
        for ((k = 2; k < ${#W[@]}; k++)); do
          [[ ${W[$k]} =~ ^([1-9][0-9]{0,8}): ]] || break
          at=$(jq -r '.asked_at // empty' "$(git_common "$root")/tdd-team/ready/${BASH_REMATCH[1]}.json" 2>/dev/null)
          [ -n "$at" ] || deny "nothing was asked about #${BASH_REMATCH[1]}"
          [[ ! $at > $since ]] || since=$at
        done
        [ -n "$since" ] || deny "name the questions first: issue-ready answer <number>:<question>=<option> … --words …"
        n=0; for a in "${W[@]}"; do [ "$a" != --words ] || n=$((n + 1)); done
        [ "$n" -eq 1 ] || deny "give --words once"
        said_by_person "$(word_after --words)" "$since" || deny "--words must be the person's own words, exactly as they wrote them in this session after the question. A choice on a card does not count: ask them to write it in one line"
        allow ;;
    esac
    deny "$role may not run 'issue-ready ${W[1]:-}': /tdd-team:ready gets issues ready, in a session with the person" ;;
  daily)   # the run that pushes without asking: its yes is the person's own sentence, and the run never sets its own limits
    case "$role:${W[1]:-}" in
      *:allow)
        since=$(jq -r '.proposed_at // empty' "$(git_common "$root")/tdd-team/daily/terms.json" 2>/dev/null)
        [ -n "$since" ] || deny "nothing was proposed yet: daily propose first, and show the person what it prints"
        [ "${#W[@]}" -eq 4 ] && [ "${W[2]}" = --words ] || deny "only 'daily allow --words <their exact words>'"
        said_by_person "${W[3]}" "$since" || deny "--words must be the person's own sentence, exactly as they typed it in this session after the limits were shown. A choice on a card, a scheduled prompt or a message from another session does not count"
        allow ;;
      unit-session:begin|unit-session:take) copy_ignored; allow ;;
      unit-session:next|unit-session:approve|unit-session:park) start_outside devices delete; allow ;;   # when it leaves a branch, its simulators go
      unit-session:redo|unit-session:status|unit-session:stop|conductor:status) allow ;;
    esac
    deny "$role may not run 'daily ${W[1]:-}'" ;;
  preflight)
    [ "$role" = conductor ] || deny "only the conductor runs the preflight"
    [ "${#W[@]}" -eq 1 ] || { [ "${#W[@]}" -eq 2 ] && [ "${W[1]}" = --quick ]; } || deny "only 'preflight' or 'preflight --quick'"
    pf="test"; [ -z "$(cfgcmd coverage)" ] || pf=coverage   # the calls preflight makes of the simulator scripts
    copy_ignored
    start_outside devices doctor; start_outside devices delete
    [ "${#W[@]}" -eq 2 ] || start_outside device-run "$pf"
    allow ;;
  artifact)
    case "${W[1]:-}" in
      list) [ "${#W[@]}" -eq 2 ] || deny "only 'artifact list'"; allow ;;
      add)
        case "$role" in verifier|simulator-runner|test-writer|implementer|refactorer) ;; *) deny "$role does not record artifacts" ;; esac
        [ "${#W[@]}" -ge 3 ] || deny "only 'artifact add <path>...'"
        for ((k = 2; k < ${#W[@]}; k++)); do
          if [[ ${W[$k]} == -* ]] || ! inside "${W[$k]}"; then deny "artifact add: the path must be inside the project: ${W[$k]}"; fi
        done
        allow ;;
      clean)
        deny "agents only run 'artifact add <path>...' and 'artifact list'; the person runs artifact clean after the merge" ;;
      *) deny "agents only run 'artifact add <path>...' and 'artifact list'; the person runs artifact clean after the merge" ;;
    esac ;;
esac

# --- Xcode test results ------------------------------------------------------------
# xcodebuild prints little about a failing test; the result bundle holds the failure messages.
# Only the read-only test-results queries, only on a bundle under build/ in the project
# (never export, merge, compare or metadata, which write).
XCR_USAGE="only 'xcrun xcresulttool get test-results summary|tests|test-details [--test-id <id>] --path build/<name>.xcresult [--compact]'"
xcresult_read() {
  [ "${#W[@]}" -ge 5 ] && [ "${W[2]}" = get ] && [ "${W[3]}" = test-results ] || deny "$XCR_USAGE"
  local sub=${W[4]} k=5 a v p="" id="" compact=0 rel
  case "$sub" in
    summary|tests|test-details) ;;
    *) deny "xcresulttool: only summary, tests or test-details (not $sub)" ;;
  esac
  while [ "$k" -lt "${#W[@]}" ]; do
    a=${W[$k]}; k=$((k + 1)); v=""
    case "$a" in
      --compact) [ $compact = 0 ] || deny "xcresulttool: --compact given twice"; compact=1; continue ;;
      --path|--test-id)
        [ "$k" -lt "${#W[@]}" ] || deny "xcresulttool: $a needs a value"
        v=${W[$k]}; k=$((k + 1)) ;;
      --path=*|--test-id=*) v=${a#*=}; a=${a%%=*} ;;
      *) deny "xcresulttool: not allowed: $a ($XCR_USAGE)" ;;
    esac
    [ -n "$v" ] && [[ $v != -* ]] || deny "xcresulttool: $a needs a value that does not start with -"
    if [ "$a" = --path ]; then
      [ -z "$p" ] || deny "xcresulttool: one --path only"
      p=$v
    else
      [ "$sub" = test-details ] || deny "xcresulttool: --test-id goes with test-details only"
      [ -z "$id" ] || deny "xcresulttool: one --test-id only"
      id=$v
    fi
  done
  [ -n "$p" ] || deny "xcresulttool: --path build/<name>.xcresult is required"
  [ "$sub" != test-details ] || [ -n "$id" ] || deny "xcresulttool: test-details needs --test-id <id>"
  derived_bundle "$p" && allow
  rel=${p%/}
  [[ $rel == /* ]] && rel=${rel#"$root/"}
  [[ $rel == build/?*.xcresult ]] && [[ /$rel/ != */../* && /$rel/ != */./* ]] \
    || deny "xcresulttool reads only bundles under build/: $p"
  inside "$p" || deny "xcresulttool: bundle must stay inside the project: $p"
  allow
}
# a path for a run's output: a new or existing name under build/ in the project, no . or .. segments
# simulator-runner may also copy a bundle's attachments (UI test screenshots) into build/
xcresult_export() {
  [ "${#W[@]}" -ge 4 ] && [ "${W[2]}" = export ] && [ "${W[3]}" = attachments ] \
    || deny "only 'xcrun xcresulttool export attachments --path build/<name>.xcresult --output-path build/<dir> [--test-id <id>] [--only-failures]'"
  local k=4 a v p="" o="" id="" only=0
  while [ "$k" -lt "${#W[@]}" ]; do
    a=${W[$k]}; k=$((k + 1)); v=""
    case "$a" in
      --only-failures) [ $only = 0 ] || deny "xcresulttool: --only-failures given twice"; only=1; continue ;;
      --path|--output-path|--test-id)
        [ "$k" -lt "${#W[@]}" ] || deny "xcresulttool: $a needs a value"
        v=${W[$k]}; k=$((k + 1)) ;;
      *) deny "xcresulttool export: not allowed: $a" ;;
    esac
    [ -n "$v" ] && [[ $v != -* ]] || deny "xcresulttool: $a needs a value that does not start with -"
    case "$a" in
      --path) [ -z "$p" ] || deny "xcresulttool: one --path only"; p=$v ;;
      --output-path) [ -z "$o" ] || deny "xcresulttool: one --output-path only"; o=$v ;;
      --test-id) [ -z "$id" ] || deny "xcresulttool: one --test-id only"; id=$v ;;
    esac
  done
  [ -n "$p" ] && [ -n "$o" ] || deny "xcresulttool export attachments needs --path and --output-path"
  build_path "$p" 'build/?*.xcresult' || deny "xcresulttool reads only bundles under build/: $p"
  build_path "$o" 'build/?*' || deny "xcresulttool writes attachments only under build/: $o"
  [[ ${o%/} == *.xcresult || ${o%/} == *.xcresult/* ]] && deny "xcresulttool: --output-path may not be a result bundle: $o"
  allow
}
case "$role" in
  test-writer|test-reviewer|implementer|refactorer|verifier)
    [ "${W[0]}" = xcrun ] && [ "${W[1]:-}" = xcresulttool ] && xcresult_read ;;
  simulator-runner)
    if [ "${W[0]}" = xcrun ] && [ "${W[1]:-}" = xcresulttool ]; then
      [ "${W[2]:-}" = export ] && xcresult_export
      xcresult_read
    fi ;;
esac

# --- simulator runs ------------------------------------------------------------------
# simulator-runner runs one targeted xcodebuild test (a test, a class, a plan, a simulator) for the
# person or the orchestrator and reports from the bundle. xcodebuild test runs outside the sandbox
# (excludedCommands), so every option is on an allowlist: no build settings (KEY=VALUE), no
# -xcconfig, -toolchain or -archivePath; output only under build/.
# patterns with spaces live in variables: bash 3.2 and 5 read them the same way
SIM_RE='^platform=(iOS|watchOS|tvOS|visionOS) Simulator,'
NAME_RE='^[A-Za-z0-9][A-Za-z0-9 _.+-]*$'
SIM_UDID_RE='^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$'
xcodebuild_test() {
  local k=2 a v n=0
  [ "${W[1]:-}" = test ] || deny "only 'xcodebuild test …' (build with /tdd-team:fix-build)"
  while [ "$k" -lt "${#W[@]}" ]; do
    a=${W[$k]}; k=$((k + 1))
    case "$a" in
      -quiet|-retry-tests-on-failure|-run-tests-until-failure) continue ;;
      -only-testing:?*|-skip-testing:?*)
        v=${a#*:}
        test_id "$v" || deny "xcodebuild: test identifier must be Target[/Class[/method]], a suite inside a suite and name() too: $v"
        continue ;;
      -scheme|-project|-workspace|-destination|-testPlan|-only-testing|-skip-testing|\
      -only-test-configuration|-skip-test-configuration|-derivedDataPath|-resultBundlePath|\
      -enableCodeCoverage|-configuration|-sdk|-test-iterations|-parallel-testing-enabled|\
      -parallel-testing-worker-count|-maximum-concurrent-test-simulator-destinations|\
      -test-timeouts-enabled|-default-test-execution-time-allowance|-maximum-test-execution-time-allowance|\
      -collect-test-diagnostics|-testLanguage|-testRegion|-destination-timeout)
        [ "$k" -lt "${#W[@]}" ] || deny "xcodebuild: $a needs a value"
        v=${W[$k]}; k=$((k + 1))
        [ -n "$v" ] && [[ $v != -* ]] || deny "xcodebuild: $a needs a value that does not start with -" ;;
      *) deny "xcodebuild option not allowed for $role: $a (build settings, -xcconfig, -toolchain and archives are refused)" ;;
    esac
    case "$a" in
      -project)
        { [[ $v == *.xcodeproj ]] && [[ $v != /* ]] && [[ /$v/ != */../* ]] && inside "$v"; } \
          || deny "xcodebuild: -project must be a .xcodeproj inside the project: $v" ;;
      -workspace)
        { [[ $v == *.xcworkspace ]] && [[ $v != /* ]] && [[ /$v/ != */../* ]] && inside "$v"; } \
          || deny "xcodebuild: -workspace must be a .xcworkspace inside the project: $v" ;;
      -destination)
        [[ $v =~ $SIM_RE ]] && [[ $v != *$'\n'* ]] \
          || deny "xcodebuild: -destination must be a simulator: 'platform=iOS Simulator,name=<device>' (got $v)" ;;
      -only-testing|-skip-testing)
        test_id "$v" || deny "xcodebuild: test identifier must be Target[/Class[/method]], a suite inside a suite and name() too: $v" ;;
      -derivedDataPath)
        build_path "$v" 'build/?*' || deny "xcodebuild: -derivedDataPath must be under build/: $v" ;;
      -resultBundlePath)
        build_path "$v" 'build/?*.xcresult' || deny "xcodebuild: -resultBundlePath must be build/<name>.xcresult: $v"
        [ -e "$root/${v#"$root/"}" ] && deny "xcodebuild: $v already exists; pick a new bundle name" ;;
      -enableCodeCoverage|-parallel-testing-enabled|-test-timeouts-enabled)
        case "$v" in YES|NO) ;; *) deny "xcodebuild: $a takes YES or NO" ;; esac ;;
      -collect-test-diagnostics)
        case "$v" in on-failure|never) ;; *) deny "xcodebuild: $a takes on-failure or never" ;; esac ;;
      -test-iterations|-parallel-testing-worker-count|-maximum-concurrent-test-simulator-destinations|\
      -default-test-execution-time-allowance|-maximum-test-execution-time-allowance|-destination-timeout)
        [[ $v =~ ^[1-9][0-9]{0,4}$ ]] || deny "xcodebuild: $a takes a number" ;;
      *)
        [[ $v =~ $NAME_RE ]] || deny "xcodebuild: $a takes a plain name: $v" ;;
    esac
    case "$a" in -scheme) n=$((n + 1)) ;; esac
  done
  [ "$n" -eq 1 ] || deny "xcodebuild test needs exactly one -scheme"
  allow
}
if [ "$role" = simulator-runner ]; then
  [ "${W[0]}" = xcodebuild ] && xcodebuild_test
  if [ "${W[0]}" = xcrun ] && [ "${W[1]:-}" = simctl ]; then
    # light or dark mode for a run: read or set one simulator's appearance, and boot it by UDID so it
    # can be set before xcodebuild starts. Nothing that erases, deletes or changes other settings.
    if [ "${W[2]:-}" = ui ]; then
      [ "${#W[@]}" -ge 5 ] && [ "${#W[@]}" -le 6 ] && [ "${W[4]}" = appearance ] \
        || deny "only 'xcrun simctl ui <udid|booted> appearance [dark|light]'"
      [[ ${W[3]} =~ $SIM_UDID_RE || ${W[3]} = booted ]] || deny "simctl ui: a UDID or 'booted', not $(printf %q "${W[3]}")"
      [ "${#W[@]}" -eq 5 ] && allow
      case "${W[5]}" in dark|light) allow ;; esac
      deny "simctl ui: appearance dark|light only"
    fi
    if [ "${W[2]:-}" = boot ]; then
      [ "${#W[@]}" -eq 4 ] && [[ ${W[3]} =~ $SIM_UDID_RE ]] || deny "only 'xcrun simctl boot <udid>' (the UDID from simctl list)"
      allow
    fi
    # which simulators exist: read-only
    [ "${W[2]:-}" = list ] || deny "only 'xcrun simctl list …', 'xcrun simctl ui <udid|booted> appearance [dark|light]' or 'xcrun simctl boot <udid>'"
    k=3; while [ "$k" -lt "${#W[@]}" ]; do
      case "${W[$k]}" in devices|runtimes|devicetypes|available|-j|--json) ;;
        *) deny "only 'xcrun simctl list [devices|runtimes|devicetypes] [available] [-j]'" ;; esac
      k=$((k + 1))
    done
    allow
  fi
  only_reads && slip "${W[0]} is not a command here: $READ_HINT"
  deny "simulator-runner runs only 'xcodebuild test …', 'xcrun simctl list|ui|boot …', xcresulttool reads/exports and find/grep/ls: $c"
fi

# --- per-role commands ---------------------------------------------------------
# In the session that leads a campaign, these three act for its units: the person said yes there. Only for a unit
# whose approval is on record, at the commit it was given for, and never for the branch this session is on.
led=""
case "$role" in git-publisher|review-replier|issue-filer)
  read -r leader leads _ 2>/dev/null <"$gitdir/tdd-team/conductor" || leader=""
  if [ -n "$leader" ] && [ "$leader" = "$(jq -r '.session_id // empty' <<<"$input")" ]; then
    led="$(git_common "$root")/tdd-team/campaigns/$leads/units.json"; [ -f "$led" ] || led=""
  fi ;;
esac
led_unit() {   # led_unit KEY VALUE : the unit with that branch or pull request, or refused
  local u why
  u=$(jq -r --arg k "$1" --arg v "$2" '[.[] | select((.[$k] // empty | tostring) == $v)][0].unit // empty' "$led" 2>/dev/null)
  [ -n "$u" ] && [ -n "$2" ] || deny "no unit of campaign $leads has the $1 '$2': only an approved unit's branch and pull request"
  why=$(cd "$root" && "$BASH" "$run_dir/campaign" may-push "$leads" "$u" 2>&1) || deny "${why#campaign: }"
}
if [ -n "$led" ]; then
  if [ "$role" = git-publisher ] && [ "${W[0]} ${W[1]:-}" = "git push" ]; then
    FLAGS=(-q --quiet -v --verbose --porcelain --dry-run -n); VALS=(); need 2
    [ "$(npos)" -eq 2 ] && [ "$(pos 0)" = origin ] || deny "only 'git push origin <the unit's branch>'"
    led_unit branch "$(pos 1)"; allow
  fi
  if [ "$role" = git-publisher ] && gh_cmd "pr create"; then   # what it may hold is checked further down
    v=""
    for ((k = 3; k < ${#W[@]}; k++)); do
      case "${W[$k]}" in -H|--head) h=${W[$((k + 1))]:-} ;; --head=*) h=${W[$k]#--head=} ;; *) continue ;; esac
      [ -z "$v" ] || deny "name the head branch once"
      v=$h
    done
    [ -n "$v" ] || deny "name the unit's branch: gh pr create --head <branch>"
    led_unit branch "$v"
  fi
  if [ "$role" = git-publisher ] && gh_cmd "pr edit"; then
    [[ ${W[3]:-} =~ ^[1-9][0-9]*$ ]] || deny "name the unit's pull request first: gh pr edit <number> …"
    led_unit pr "${W[3]}"
  fi
  [ "$role ${W[0]} ${W[1]:-}" != "review-replier tdd-review reply" ] || led_unit pr "${W[2]:-}"
  if [ "$role ${W[0]} ${W[1]:-}" = "issue-filer tdd-issue file" ]; then
    jq -e 'any(.[]; .state == "approval" and .approved == true and (.found // 0) > 0)' "$led" >/dev/null 2>&1 \
      || deny "no unit of campaign $leads has found items the person approved for filing"
  fi
fi

case "$role" in
  requirements-analyst|campaign-planner|campaign-decider|unit-checker|issue-checker|unit-session|conductor)
    # what earlier runs recorded: read-only
    if [ "${W[0]}" = tdd-issue ]; then
      [ "${#W[@]}" -eq 2 ] && [ "${W[1]}" = list ] && allow
      deny "only 'tdd-issue list'"
    fi
    if [ "$role" = issue-checker ] && gh_cmd "issue view"; then   # its own issue it reads with issue-ready, which leaves strangers' comments out
      [[ " ${W[*]} " != *comments* && " ${W[*]} " != *" -c"* ]] || slip "comments come from \"$plugin_root/scripts/issue-ready\" read <number>, which says whose they are"
    fi
    if gh_cmd "issue view"; then FLAGS=(-c --comments); VALS=(--json -q --jq -t --template); need 3; allow; fi
    if gh_cmd "issue list"; then
      VALS=(-s --state -L --limit -l --label -A --author -a --assignee -S --search -m --milestone --json -q --jq -t --template)
      FLAGS=(); need 3; allow
    fi ;;

  branch-preparer)
    # the issue title names the branch
    if gh_cmd "issue view"; then FLAGS=(); VALS=(--json -q --jq); need 3
      [ "$(npos)" -eq 1 ] || deny "gh issue view <number> only"; allow; fi
    if [ "${W[0]}" = git ]; then
      case "${W[1]}" in
        switch)
          FLAGS=(-q --quiet --no-track); VALS=(-c --create); need 2
          if has -c --create; then [ "$(npos)" -le 1 ] || deny "git switch -c <new-branch> [<start>] only"
          else [ "$(npos)" -eq 1 ] || deny "git switch <branch> only"; fi
          allow ;;
        checkout)
          FLAGS=(-q --quiet); VALS=(-b); need 2
          [ "$DASHDASH" -lt 0 ] || deny "git checkout of paths is not allowed"
          if has -b; then [ "$(npos)" -le 1 ] || deny "git checkout -b <new-branch> [<start>] only"; allow; fi
          [ "$(npos)" -eq 1 ] || deny "git checkout <branch> only"
          b=$(pos 0)
          safe_ref "$b" || deny "not a branch name: $b"
          in_git rev-parse --verify --quiet "refs/heads/$b" >/dev/null \
            || in_git rev-parse --verify --quiet "refs/remotes/origin/$b" >/dev/null \
            || deny "git checkout only switches to an existing branch: $b"
          [ -e "$root/$b" ] && deny "ambiguous: $b is also a path, use git switch"
          allow ;;
        pull)
          FLAGS=(--ff-only -q --quiet -v --verbose --prune -p --tags --no-tags); need 2
          has --ff-only || deny "git pull needs --ff-only"
          [ "$(npos)" -eq 0 ] || [ "$(pos 0)" = origin ] || deny "git pull only from origin"
          [ "$(npos)" -le 2 ] || deny "git pull --ff-only [origin [<branch>]] only"
          [ "$(npos)" -lt 2 ] || safe_ref "$(pos 1)" || deny "git pull: plain branch name only: $(pos 1)"
          allow ;;
      esac
    fi ;;

  test-writer)
    is_cmd test coverage coverage_report && allow
    is_targeted && allow
    is_suite && allow
    is_exact format_check && allow
    if is_lint; then
      NO_STOP=1
      deny "test-writer does not lint: the verifier runs lint after you. Carry on without it; this is not a blocker"
    fi ;;

  test-reviewer)
    is_cmd test coverage coverage_report && allow
    is_targeted && allow
    is_suite && allow ;;

  implementer|refactorer)
    is_cmd test coverage coverage_report lint format deps_add && allow
    is_targeted && allow
    is_suite && allow
    is_exact format_check && allow ;;

  verifier)
    is_cmd test coverage coverage_report lint && allow
    # one mutation job at a time on the whole computer: device-run holds the turn and removes the copies
    # without a "devices" list device-run is not needed for Swift, and it may not reach the simulator service:
    # it runs inside the sandbox, which only plain xcodebuild and muter commands are let out of
    if jq -e '.stack == "swift" and (.devices | type) != "array"' <<<"$cfg_json" >/dev/null && is_cmd mutation; then
      IFS=, read -ra files <<<"${W[${#W[@]}-1]}"
      for f in ${files[@]+"${files[@]}"}; do
        [ -z "$(settings_mutation_group "$f")" ] || deny "$f is mutated by its package's own tests, or on the Mac: \"$plugin_root/scripts/mutation-files\" --runs prints the commands"
      done
      allow
    fi
    is_cmd mutation && deny "run mutation testing as: \"$plugin_root/scripts/device-run\" mutation <file> <file>…"
    is_targeted && allow
    is_suite && allow
    is_exact format_check && allow ;;

  committer|version-manager|merge-guard)
    if [ "$role" = version-manager ]; then
      # the read-only release preview; every other tdd-release mode is for CI
      if [ "${W[0]}" = tdd-release ]; then
        [ "${#W[@]}" -eq 2 ] && [ "${W[1]}" = --dry-run ] && allow
        deny "only 'tdd-release --dry-run'"
      fi
      if ci_release; then
        case "${W[0]} ${W[1]:-}" in
          "git add"|"git commit"|"tdd-changelog ")
            deny "release is \"ci\" in paths.json: no 🔖 commit on branches, CI makes the release after the merge" ;;
        esac
      fi
    fi
    if [ "$role" = merge-guard ] && [ -n "$(paused_branch)" ]; then
      case "${W[*]}" in "git add "*|"git commit "*|"git rebase --continue"|"git merge --continue")
        left=$(unsolved | paste -sd ',' - | sed 's/,/, /g')
        [ -z "$left" ] || { NO_STOP=1; deny "still in conflict: $left. Hand the files to their owners first, and stage them when no marker is left"; } ;;
      esac
    fi
    if [ "${W[0]}" = git ]; then
      case "${W[1]}" in
        add)
          FLAGS=(-A --all -u --update -v --verbose --dry-run -n); need 2
          [ "$(npos)" -gt 0 ] || has -A --all -u --update || deny "git add needs paths, -A or -u"
          allow ;;
        commit)
          FLAGS=(-q --quiet -a --all -m?* --message=* -v --verbose --no-edit); VALS=(-m --message -am)
          [ "$role" = committer ] && FLAGS[${#FLAGS[@]}]=--amend
          need 2
          [ "$(npos)" -eq 0 ] || deny "git commit of selected paths is not allowed: stage with git add"
          [ -n "$cur" ] || deny "HEAD is detached: commit on the work branch"
          [ "$cur" != "$def" ] || deny "on the default branch $def: commit on the work branch"
          has -m --message -am -m?* --message=* || has --no-edit || deny "git commit needs -m <message>"
          if has -m --message -am -m?* --message=*; then commit_msg; check_msg "$MSG"; fi
          if has --amend; then   # only to fix an approved message, before the first push
            has --no-edit && deny "git commit --amend needs -m <new message>"
            [ -n "$cur" ] && [ "$cur" != "$def" ] || deny "amend only on a feature branch"
            pushed && deny "branch $cur is already pushed: never rewrite it"
            subj=$(in_git log -1 --format=%s || true)
            [[ $subj == 🔖* ]] && deny "HEAD is a 🔖 release commit: merge-guard drops it before an amend"
          fi
          if tidy_open && [ -n "$(in_git status --porcelain)" ]; then   # a clean-up is one commit of its own
            NO_STOP=1
            ! has --amend || deny "a clean-up is open: it gets a commit of its own, never an amend"
            [[ ${MSG:-} =~ $TIDY_RE ]] || deny "a clean-up is open: its commit reads '♻️ refactor[(scope)]: tidy <what> (coverage: XX.XX%)', not: ${MSG:-no message}"
            why=$(cd "$root" && "$BASH" "$run_dir/tidy" check 2>&1) || deny "${why#tidy: }"
            has -a -am --all || in_git diff --quiet || deny "stage the whole clean-up: it is one commit"
          fi
          allow ;;
      esac
    fi
    case "$role" in
      version-manager)
        # the plugin's changelog generator; --backfill and --file are for maintainers only
        if [ "${W[0]}" = tdd-changelog ]; then
          [ "${#W[@]}" -eq 1 ] && allow
          [ "${#W[@]}" -eq 2 ] && [ "${W[1]}" = --check ] && allow
          deny "only 'tdd-changelog' or 'tdd-changelog --check'"
        fi ;;
      committer)
        if [ "${W[0]}" = git ] && [ "${W[1]}" = restore ]; then
          FLAGS=(--staged -S -q --quiet); need 2
          has --staged -S || deny "git restore --staged only"
          [ "$(npos)" -gt 0 ] || deny "git restore --staged needs paths"
          allow
        fi ;;
      merge-guard)
        if [ "${W[0]}" = git ]; then
          case "${W[1]}" in
            reset)
              [ "${#W[@]}" -eq 4 ] && [ "${W[2]}" = --hard ] && [ "${W[3]}" = "HEAD~1" ] \
                || deny "only 'git reset --hard HEAD~1' is allowed, to drop the 🔖 release commit"
              subj=$(in_git log -1 --format=%s || true)
              [[ $subj == 🔖* ]] || deny "HEAD is not a 🔖 release commit: $subj"
              pushed && deny "branch $cur is already pushed: never rewrite it"
              allow ;;
            rebase)
              if [ "${#W[@]}" -eq 3 ]; then
                case "${W[2]}" in --continue|--abort) allow ;; esac
                pushed && deny "branch $cur is already pushed: merge origin/$def instead of rebasing"
                [ "${W[2]}" = "origin/$def" ] && allow
              fi
              deny "only 'git rebase origin/$def', --continue or --abort" ;;
            merge)
              if [ "${#W[@]}" -eq 3 ]; then case "${W[2]}" in --abort|--continue) allow ;; esac; fi
              FLAGS=(--no-ff --no-edit -q --quiet); need 2
              has --no-ff || deny "git merge needs --no-ff"
              [ "$(npos)" -eq 1 ] && [ "$(pos 0)" = "origin/$def" ] || deny "only 'git merge --no-ff origin/$def'"
              allow ;;
            checkout)
              [ "${#W[@]}" -ge 5 ] && [ "${W[3]}" = -- ] || deny "only 'git checkout --theirs|--ours -- <files>'"
              case "${W[2]}" in --theirs|--ours) ;; *) deny "only 'git checkout --theirs|--ours -- <files>'" ;; esac
              # only derived files may take a side blindly: version-manager regenerates them afterwards
              for f in "${W[@]:4}"; do
                matches "$f" version notes || deny "take a side only on version and release-notes files; real conflict in: $f"
              done
              allow ;;
          esac
        fi ;;
    esac
    is_cmd test coverage coverage_report && allow
    is_suite && allow ;;

  review-reader)
    # the reviewer-team review of one PR, read through the plugin's own tool
    if [ "${W[0]}" = tdd-review ]; then
      [ "${#W[@]}" -eq 3 ] && [ "${W[1]}" = read ] && [[ ${W[2]} =~ ^[1-9][0-9]{0,8}$ ]] && allow
      deny "only 'tdd-review read <pr-number>'"
    fi ;;

  review-replier)
    # one answer per call; tdd-review checks the item is open and the text, and never resolves
    if [ "${W[0]}" = tdd-review ]; then
      item='^R[0-9]{1,3}-[0-9]{1,4}$'
      [ "${#W[@]}" -eq 4 ] && [ "${W[1]}" = reply ] && [[ ${W[2]} =~ ^[1-9][0-9]{0,8}$ ]] && [[ ${W[3]} =~ $item ]] && allow
      deny "only 'tdd-review reply <pr-number> R<round>-<k>'"
    fi ;;

  issue-filer)
    # found items go to GitHub only through the plugin's own tool: it checks the text, dedupes, and
    # sends security problems on a public repository to a draft private advisory, never an issue
    if [ "${W[0]}" = tdd-issue ]; then
      [ "${#W[@]}" -eq 2 ] && [ "${W[1]}" = list ] && allow
      if [ "${#W[@]}" -eq 3 ] && [ "${W[1]}" = file ]; then
        case "${W[2]}" in bug|debt|test|docs|question) allow ;; esac
      fi
      if [ "${#W[@]}" -eq 4 ] && [ "${W[1]}" = file ] && [ "${W[2]}" = security ]; then
        case "${W[3]}" in low|medium|high|critical) allow ;; esac
      fi
      deny "only 'tdd-issue list', 'tdd-issue file <bug|debt|test|docs|question>' or 'tdd-issue file security <low|medium|high|critical>'"
    fi ;;

  git-publisher)
    if [ "${W[0]}" = git ] && [ "${W[1]}" = push ]; then
      FLAGS=(-u --set-upstream -q --quiet -v --verbose --porcelain --dry-run -n); need 2
      [ -n "$cur" ] || deny "not on a branch"
      [ "$cur" != "$def" ] || deny "never push from $def"
      [ "$(npos)" -eq 2 ] && [ "$(pos 0)" = origin ] || deny "only 'git push origin $cur'"
      [ "$(pos 1)" = "$cur" ] || deny "push exactly the current branch, no refspecs: 'git push origin $cur'"
      why=$(cd "$root" && "$BASH" "$run_dir/campaign" may-push 2>&1) || deny "${why#campaign: }"
      allow
    fi
    if gh_cmd "pr create" "pr edit"; then
      FLAGS=(-d --draft); VALS=(-B --base -H --head -t --title -b --body -F --body-file -l --label -a --assignee
        -r --reviewer -m --milestone --add-label --remove-label --add-reviewer --add-assignee)
      need 3
      if gh_cmd "pr create"; then
        [ "$(npos)" -eq 0 ] || deny "gh pr create takes no positional arguments"
      else
        [ "$(npos)" -le 1 ] || deny "gh pr edit [<number>] only"
        has -B --base -H --head -d --draft && deny "gh pr edit may not change base, head or draft state"
      fi
      # what the page will say: no assistant or tool that wrote it, in the open or in a hidden comment
      said="" k=3
      while [ $k -lt ${#W[@]} ]; do
        case "${W[$k]}" in
          -t|--title|-b|--body) said="$said${W[$((k + 1))]:-}"$'\n' ;;
          --title=*|--body=*) said="$said${W[$k]#*=}"$'\n' ;;
          -F|--body-file|--body-file=*) [ ! -f "$body_file" ] || [ -L "$body_file" ] || said="$said$(cat "$body_file")"$'\n' ;;
        esac
        k=$((k + 1))
      done
      ! v=$(ai_ref "$said") || slip "the pull request's title or body names an assistant or a tool that wrote it ($v; a hidden comment and a path such as .claude/ count): take it out"
      # body file: only the publisher's own file
      k=3
      while [ $k -lt ${#W[@]} ]; do
        a=${W[$k]}; v=""
        case "$a" in
          -F|--body-file) v=${W[$((k + 1))]:-} ;;
          --body-file=*) v=${a#--body-file=} ;;
        esac
        if [ -n "$v" ] || [ "$a" = -F ] || [ "$a" = --body-file ]; then
          [ "$v" = "$body_file" ] || deny "--body-file must be $body_file"
          [ -L "$v" ] || [ -L "$own" ] && deny "body file is a symlink"
        fi
        # base and head must be plain names, base must be the default branch
        case "$a" in
          -B|--base) [ "${W[$((k + 1))]:-}" = "$def" ] || deny "PR base must be $def" ;;
          --base=*) [ "${a#--base=}" = "$def" ] || deny "PR base must be $def" ;;
        esac
        k=$((k + 1))
      done
      allow
    fi
    if gh_cmd "pr view"; then FLAGS=(-c --comments); VALS=(--json -q --jq -t --template); need 3
      [ "$(npos)" -le 1 ] || deny "gh pr view [<number|branch>] only"; allow; fi
    if gh_cmd "pr list"; then
      VALS=(-H --head -B --base -s --state -L --limit -A --author --json -q --jq -t --template); FLAGS=(); need 3
      [ "$(npos)" -eq 0 ] || deny "gh pr list takes no positional arguments"; allow
    fi
    if gh_cmd "repo view"; then VALS=(--json -q --jq -t --template); FLAGS=(); need 3
      [ "$(npos)" -eq 0 ] || deny "gh repo view of this repository only"; allow; fi ;;
esac

only_reads && slip "${W[0]} ${W[1]:-} is not a command of $role: $READ_HINT"
deny "command not allowed for $role: $c$SUITE_NOTE"
