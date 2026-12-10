#!/usr/bin/env bash
# tdd-team guard — PreToolUse hook enforcing least privilege per agent.
# Applies only inside tdd-team agents; the main session and other agents pass through.
# Rules come from the project's .claude/paths.json. Exit 2 blocks the tool call.
set -uo pipefail

input=$(cat)
command -v jq >/dev/null 2>&1 || { echo "tdd-team guard: jq is required (brew install jq)" >&2; exit 2; }

agent=$(jq -r '.agent_type // empty' <<<"$input")
[ -z "$agent" ] && exit 0
role=${agent##*:}

case "$role" in
  orchestrator|requirements-analyst|architect|branch-preparer|test-writer|test-reviewer|implementer|\
  verifier|code-reviewer|architecture-guard|security-reviewer|comment-cleaner|refactorer|doc-writer|\
  committer|merge-guard|version-manager|git-publisher) ;;
  *) exit 0 ;;
esac

tool=$(jq -r '.tool_name // empty' <<<"$input")
root=${CLAUDE_PROJECT_DIR:-$(jq -r '.cwd // empty' <<<"$input")}
root=${root%/}
cfg="$root/.claude/paths.json"

deny() { echo "tdd-team guard ($role): $*" >&2; exit 2; }
[ -f "$cfg" ] || deny "missing $cfg — copy the template for this stack first"

# --- helpers -----------------------------------------------------------------
globs()  { jq -r --arg k "$1" '(.[$k] // [])[]' "$cfg"; }
cfgcmd() { jq -r --arg k "$1" '.commands[$k] // empty' "$cfg"; }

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

# --- file writes -------------------------------------------------------------
case "$tool" in
  Write|Edit|MultiEdit|NotebookEdit)
    fp=$(jq -r '.tool_input.file_path // .tool_input.notebook_path // empty' <<<"$input")
    [ -z "$fp" ] && deny "no file path in $tool call"
    case "$fp" in /*) ;; *) fp="$root/$fp" ;; esac
    [[ $fp == *"/../"* || $fp == *"/.." || $fp == *"/./"* ]] && deny "path must not contain . or .. segments: $fp"
    [[ $fp == "$root/"* ]] || deny "write outside the project: $fp"
    rel=${fp#"$root/"}
    [[ $rel == .claude/* || $rel == .git/* || $rel == .github/* || $rel == CLAUDE.md ]] && deny "protected path: $rel"
    case "$role" in
      test-writer)
        matches "$rel" test || deny "test-writer writes test files only (paths.json → test): $rel" ;;
      implementer|refactorer)
        matches "$rel" test && deny "tests belong to test-writer: $rel"
        matches "$rel" src deps || deny "$role writes source files only (paths.json → src, deps): $rel" ;;
      doc-writer)
        matches "$rel" docs || deny "doc-writer writes docs only (paths.json → docs): $rel" ;;
      version-manager)
        matches "$rel" version notes || deny "version-manager writes version and release-notes files only: $rel" ;;
      *)
        deny "$role may not write files" ;;
    esac
    exit 0 ;;
  Bash) ;;
  *) exit 0 ;;
esac

# --- shell commands ----------------------------------------------------------
c=$(jq -r '.tool_input.command // empty' <<<"$input")
c=${c#"${c%%[![:space:]]*}"}; c=${c%"${c##*[![:space:]]}"}
[ -z "$c" ] && deny "empty command"
[[ $c == *$'\n'* ]] && deny "one command per call, no newlines"
if grep -qE '[;&|`<>]|\$\(' <<<"$c"; then deny "no chaining, pipes, redirects or substitutions: $c"; fi

# project command from paths.json (exact, or followed by arguments)
is_cmd() {
  local k v
  for k in "$@"; do
    v=$(cfgcmd "$k")
    [ -n "$v" ] && { [[ $c == "$v" || $c == "$v "* ]] && return 0; }
  done
  return 1
}

read -r -a w <<<"$c"
git_ok() {   # git_ok SUB... : command is "git <sub> ..." with sub in the list
  [ "${w[0]}" = git ] || return 1
  local s
  for s in "$@"; do [ "${w[1]:-}" = "$s" ] && return 0; done
  return 1
}
GIT_READ=(status log diff show rev-parse describe ls-remote symbolic-ref rev-list merge-base fetch branch)

if [ "${w[0]}" = git ]; then
  [[ $c == *"--no-verify"* ]] && deny "--no-verify is never allowed"
  [[ " $c " == *" -c "* || " $c " == *" -C "* ]] && deny "git -c / -C options are not allowed"
  if [ "${w[1]:-}" = branch ]; then
    [[ " $c " == *" -d "* || " $c " == *" -D "* || " $c " == *" -m "* || " $c " == *" -M "* || " $c " == *" --delete "* ]] && deny "branch deletion or renaming is not allowed"
  fi
fi

def=$(git -C "$root" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null || true)
def=${def#origin/}; def=${def:-main}

allow() { exit 0; }

case "$role" in
  requirements-analyst)
    git_ok "${GIT_READ[@]}" && allow
    [[ $c == "gh issue view"* || $c == "gh issue list"* ]] && allow ;;

  branch-preparer)
    git_ok "${GIT_READ[@]}" switch checkout && allow
    git_ok pull && [[ " $c " == *" --ff-only "* ]] && allow ;;

  test-writer|test-reviewer)
    git_ok "${GIT_READ[@]}" && allow
    is_cmd test coverage coverage_report && allow ;;

  implementer|refactorer)
    git_ok "${GIT_READ[@]}" && allow
    is_cmd test coverage coverage_report lint format deps_add && allow ;;

  verifier)
    git_ok "${GIT_READ[@]}" && allow
    is_cmd test coverage coverage_report lint format_check && allow ;;

  committer)
    git_ok "${GIT_READ[@]}" add commit && allow
    git_ok restore && [[ " $c " == *" --staged "* ]] && allow
    is_cmd test coverage coverage_report && allow ;;

  version-manager)
    git_ok "${GIT_READ[@]}" add commit && allow
    is_cmd test coverage coverage_report && allow ;;

  merge-guard)
    git_ok "${GIT_READ[@]}" add commit && allow
    if git_ok reset; then
      [ "$c" = "git reset --hard HEAD~1" ] || deny "only 'git reset --hard HEAD~1' is allowed, to drop the 🔖 release commit"
      subj=$(git -C "$root" log -1 --format=%s 2>/dev/null || true)
      [[ $subj == 🔖* ]] || deny "HEAD is not a 🔖 release commit: $subj"
      cur=$(git -C "$root" branch --show-current 2>/dev/null || true)
      git -C "$root" ls-remote --exit-code --heads origin "$cur" >/dev/null 2>&1 && deny "branch $cur is already pushed: never rewrite it"
      allow
    fi
    if git_ok rebase; then
      cur=$(git -C "$root" branch --show-current 2>/dev/null || true)
      git -C "$root" ls-remote --exit-code --heads origin "$cur" >/dev/null 2>&1 && deny "branch $cur is already pushed: merge origin/$def instead of rebasing"
      [[ $c == "git rebase origin/"* || $c == "git rebase --continue" || $c == "git rebase --abort" ]] && allow
    fi
    git_ok merge && [[ $c == "git merge --no-ff origin/"* || $c == "git merge --abort" || $c == "git merge --continue" ]] && allow
    git_ok checkout && [[ $c == "git checkout --theirs -- "* || $c == "git checkout --ours -- "* ]] && allow
    is_cmd test coverage coverage_report && allow ;;

  git-publisher)
    git_ok "${GIT_READ[@]}" && allow
    if git_ok push; then
      [[ " $c " =~ \ (-f|--force|--force-with-lease|--mirror|--delete|-d|--all|--tags)(=|\ ) ]] && deny "forbidden push option: $c"
      [[ $c == *" +"* ]] && deny "forced refspecs are not allowed"
      cur=$(git -C "$root" branch --show-current 2>/dev/null || true)
      [ "$cur" = "$def" ] && deny "never push from $def"
      for a in "${w[@]:2}"; do
        [[ $a == "$def" || $a == *":$def" || $a == "HEAD" ]] && deny "never push to $def"
      done
      allow
    fi
    [[ $c == "gh pr create"* || $c == "gh pr view"* || $c == "gh pr edit"* || $c == "gh pr list"* || $c == "gh repo view"* ]] && allow ;;
esac

deny "command not allowed for $role: $c"
