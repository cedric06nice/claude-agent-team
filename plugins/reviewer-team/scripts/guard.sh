#!/usr/bin/env bash
# reviewer-team guard — PreToolUse hook enforcing least privilege per agent.
# Applies only inside reviewer-team agents; the main session and other plugins' agents pass through.
# No agent runs git, gh or a project command directly: each role may call only its own plugin
# commands (scripts/review-gh, review-workspace, review-run, review-merge, by full path) with arguments of a fixed shape, and
# those commands do the work. Only pr-commenter writes a file, its own review.json; only merger may
# call review-merge N, which merges only where the repository opted in. Exit 2 blocks the call.
# Written for bash 3.2 (macOS /bin/bash).
set -uo pipefail
export LC_ALL=C

# Fail closed: an internal error must block, never let the call through (exit 1 does not block).
# shellcheck disable=SC2329  # invoked by the EXIT trap
fail_closed() {
  local rc=$?
  [ "$rc" -eq 0 ] || [ "$rc" -eq 2 ] || { echo "reviewer-team guard: internal error ($rc), blocking" >&2; exit 2; }
}
trap fail_closed EXIT

input=$(cat)
command -v jq >/dev/null 2>&1 || { echo "reviewer-team guard: jq is required (brew install jq)" >&2; exit 2; }

agent=$(jq -r '.agent_type // empty' <<<"$input")
[ -z "$agent" ] && exit 0
# ours: reviewer-team:<role>, or the bare role name of a --agent main session
[[ $agent == *:* && $agent != reviewer-team:* ]] && exit 0
role=${agent#reviewer-team:}
case "$role" in
  review-lead|pr-scout|workspace-preparer|validator|correctness-auditor|test-auditor|security-auditor|\
  conventions-auditor|pr-commenter|merger) ;;
  *) exit 0 ;;
esac

tool=$(jq -r '.tool_name // empty' <<<"$input")
root=${CLAUDE_PROJECT_DIR:-$(jq -r '.cwd // empty' <<<"$input")}
root=${root%/}

here=${BASH_SOURCE[0]%/*}
run_log="$here/run-log.sh"
# every refusal also goes to the run log; the logger can neither fail nor print, so the decision stands
deny() {
  { "$BASH" "$run_log" refusal "$role" "$*" <<<"$input"; } >/dev/null 2>&1 || true
  echo "reviewer-team guard ($role): $*" >&2; exit 2
}
allow() { exit 0; }

case "$tool" in
  Write|Edit|MultiEdit|NotebookEdit|Bash) ;;
  *) exit 0 ;;
esac
if [ "$tool" = Bash ]; then
  [ "$(jq -r '.tool_input.dangerouslyDisableSandbox // false | tostring' <<<"$input")" = false ] \
    || deny "commands run inside the sandbox: dangerouslyDisableSandbox is not allowed"
fi
gitdir=$(git -C "$root" rev-parse --absolute-git-dir 2>/dev/null) || deny "not inside a git repository: $root"
work="$gitdir/reviewer-team"

# physical path of an existing directory, or empty
phys() { (cd "$1" 2>/dev/null && pwd -P); }

# --- file writes: pr-commenter's review file only ---------------------------------
if [ "$tool" != Bash ]; then
  fp=$(jq -r '.tool_input.file_path // .tool_input.notebook_path // empty' <<<"$input")
  [ "$role" = pr-commenter ] || deny "$role may not write files"
  [ -n "$fp" ] || deny "no file path in $tool call"
  [[ $fp == *$'\n'* ]] && deny "path must not contain newlines"
  [[ /$fp/ == */../* || /$fp/ == */./* ]] && deny "path must not contain . or .. segments: $fp"
  rest=${fp#"$work/pr-"}
  [ "$rest" != "$fp" ] && [[ $rest =~ ^[0-9]+/review[.]json$ ]] \
    || deny "pr-commenter writes only $work/pr-<number>/review.json: $fp"
  d=${fp%/*}
  [ -d "$d" ] && [ ! -L "$d" ] || deny "no workspace for this PR (run review-workspace prepare first): ${d##*/}"
  [ "$(phys "$d")" = "$(phys "$work")/${d##*/}" ] || deny "write through a symlink: $fp"
  [ -L "$fp" ] && deny "write through a symlink: $fp"
  allow
fi

# --- shell commands -----------------------------------------------------------------
# shellcheck source=SCRIPTDIR/../lib/shell-words.sh
. "$here/../lib/shell-words.sh" || deny "cannot load lib/shell-words.sh"
c=$(jq -r '.tool_input.command // empty' <<<"$input")
[[ $c == *$'\n'* || $c == *$'\r'* ]] && deny "one command per call, no newlines"
c=${c#"${c%%[![:space:]]*}"}; c=${c%"${c##*[![:space:]]}"}
[ -n "$c" ] || deny "empty command"
SPLIT_ERR=""
split "$c" || deny "$SPLIT_ERR: $c"
n=${#W[@]}
[ "$n" -gt 0 ] || deny "empty command"

# The plugin's commands are called by full path, "${CLAUDE_PLUGIN_ROOT}/scripts/<name>": nothing relies on
# them being on PATH. The path must be this plugin's scripts folder; the rules below then see the name.
plugin_root=$(cd "$here/.." 2>/dev/null && pwd -P)
w0=${W[0]}
case "${w0##*/}" in
  review-gh|review-loop|review-merge|review-report|review-run|review-workspace)
    case "$w0" in
      */*)
        [ "$(phys "${w0%/*}")" = "$plugin_root/scripts" ] \
          || deny "${w0##*/} runs only from this plugin's scripts folder: \"$plugin_root/scripts/${w0##*/}\" (got $w0)"
        W[0]=${w0##*/} ;;
      *) deny "call plugin scripts by full path: \"$plugin_root/scripts/$w0\"" ;;
    esac ;;
esac

num() { [[ $1 =~ ^[1-9][0-9]{0,8}$ ]]; }
words() { [ "$n" -eq "$1" ] || deny "${W[0]} ${W[1]:-} takes $(($1 - 2)) argument(s): $c"; }
cmd="${W[0]} ${W[1]:-}"

case "$role:$cmd" in
  pr-scout:"review-gh prs"|pr-scout:"review-merge mode") words 2; allow ;;
  pr-scout:"review-gh pr"|pr-scout:"review-gh threads"|pr-commenter:"review-gh pr"|pr-commenter:"review-gh threads"|\
  pr-commenter:"review-gh review")
    words 3; num "${W[2]}" || deny "not a PR number: ${W[2]}"; allow ;;

  pr-commenter:"review-gh resolve")
    words 3; [[ ${W[2]} =~ ^PRRT_[A-Za-z0-9_-]+$ ]] || deny "not a review thread id: ${W[2]}"; allow ;;
  pr-commenter:"review-gh verdict")
    words 5; num "${W[2]}" || deny "not a PR number: ${W[2]}"
    case "${W[3]}" in success|failure|pending) ;; *) deny "verdict is success, failure or pending: ${W[3]}" ;; esac
    allow ;;
  pr-commenter:"review-gh label")
    words 5; num "${W[2]}" || deny "not a PR number: ${W[2]}"
    case "${W[3]}" in add|remove) ;; *) deny "label add|remove: ${W[3]}" ;; esac
    case "${W[4]}" in ready-to-merge|needs-cedric|reviewer:changes|reviewer:questions) ;;
      *) deny "not a reviewer-team label: ${W[4]}" ;; esac
    allow ;;

  merger:"review-merge "*)
    words 2; num "${W[1]}" || deny "review-merge takes a PR number: ${W[1]}"; allow ;;

  workspace-preparer:"review-workspace prepare")
    words 4; num "${W[2]}" || deny "not a PR number: ${W[2]}"
    [[ ${W[3]} =~ ^[0-9a-f]{40}$ ]] || deny "the head sha in full (40 hex characters): ${W[3]}"
    allow ;;
  workspace-preparer:"review-workspace remove")
    words 3; num "${W[2]}" || deny "not a PR number: ${W[2]}"; allow ;;
  workspace-preparer:"review-workspace list") words 2; allow ;;

  validator:"review-run "*)
    [ "$n" -ge 3 ] || deny "review-run <pr> <gate>: $c"
    num "${W[1]}" || deny "not a PR number: ${W[1]}"
    case "${W[2]}" in
      install|test|coverage|lint|format_check|release-dry-run|check-title) words 3; allow ;;
      mutation)
        k=3
        while [ "$k" -lt "$n" ]; do
          f=${W[$k]}
          [[ $f == -* || $f == /* || /$f/ == */../* ]] && deny "mutation takes the changed files, relative to the PR: $f"
          k=$((k + 1))
        done
        allow ;;
      *) deny "not a gate: ${W[2]}" ;;
    esac ;;
esac

deny "command not allowed for $role: $c"
