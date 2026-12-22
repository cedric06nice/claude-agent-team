#!/usr/bin/env bash
# root-lib.sh — sourced by the hooks and preflight: which checkout a tool call works in, and what a check looked at.
#
# The app starts a session's hooks with CLAUDE_PROJECT_DIR set to the main checkout even when the session works
# in a linked worktree; the payload's cwd is the worktree. work_root PROJECT_DIR CWD prints:
#   - the worktree, when CWD is in a linked worktree of PROJECT_DIR's own repository;
#   - CWD's repository, when PROJECT_DIR is in none (a session started above the repository);
#   - PROJECT_DIR otherwise: another repository never becomes the root.
# Written for bash 3.2 (macOS /bin/bash).

checkout_of() {   # checkout_of DIR : the top of DIR's checkout, spelled as DIR spells it
  local d=${1%/} prefix
  prefix=$(git -C "$d" rev-parse --show-prefix 2>/dev/null) || return 1
  prefix=${prefix%/}
  [ -z "$prefix" ] || d=${d%"/$prefix"}
  printf '%s\n' "$d"
}
git_common() { (cd "$1" 2>/dev/null && cd "$(git rev-parse --git-common-dir 2>/dev/null || echo /nonexistent)" 2>/dev/null && pwd -P); }
work_root() {
  local project=${1%/} cwd=${2%/} common
  [ -n "$project" ] || project=$cwd
  if [ -n "$cwd" ] && [ -d "$cwd" ] && [ "$cwd" != "$project" ]; then
    common=$(git_common "$cwd")
    if [ -n "$common" ]; then
      if ! git -C "$project" rev-parse --git-dir >/dev/null 2>&1; then checkout_of "$cwd"; return; fi
      if [ "$common" = "$(git_common "$project")" ] \
         && [ "$(cd "$cwd" && cd "$(git rev-parse --git-dir)" && pwd -P)" != "$common" ]; then checkout_of "$cwd"; return; fi
    fi
  fi
  printf '%s\n' "$project"
}
# A formatter or linter that found no file to look at still exits 0. Worktrees sit in .claude/worktrees, which many
# projects exclude, so there such a check would pass on anything. checked_nothing OUTPUT : it says it looked at none.
# (SwiftFormat, SwiftLint, Biome, dart format, Ruff.)
checked_nothing() {
  grep -qE '^(0 files formatted|0/0 files (require formatting|formatted)|Checked 0 files|Formatted no files|No files were processed|No lintable files found)|serious in 0 files|No Python files found' <<<"$1"
}
