#!/usr/bin/env bash
# root-lib.sh — sourced by the hooks, gate, preflight and device-run: which checkout a tool call works in, which files
# it holds, and what a check or a mutation run looked at.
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
# What the files of a checkout are, committed or not: the tree a commit of everything would have. Two runs on the same
# tree looked at the same files, so a check that passed before the commit has passed on the commit too.
# work_tree ROOT [LIST] : its hash; LIST names the untracked files that count (NUL between them), else all do. Nothing
# is printed when it cannot be told: no commit yet, a submodule (its own changes would not show), a listed file is gone.
# With TREE_WITHOUT, a file of paths (NUL between them), those are left out of the tree.
# It works on a copy of the index, and what it writes goes away with it.
work_tree() {
  local t objects
  [ ! -e "$1/.gitmodules" ] || return 1
  objects="$(git_common "$1")/objects"
  t=$(mktemp -d "${TMPDIR:-/tmp}/tdd-tree.XXXXXX") || return 1
  (
    cd "$1" && git rev-parse -q --verify HEAD >/dev/null && mkdir "$t/objects" || exit 1
    cp "$(git rev-parse --git-path index)" "$t/index" 2>/dev/null
    export GIT_INDEX_FILE="$t/index" GIT_OBJECT_DIRECTORY="$t/objects" GIT_ALTERNATE_OBJECT_DIRECTORIES="$objects"
    if [ $# -lt 2 ]; then git add -A
    else git add -u && { [ ! -s "$2" ] || git add --pathspec-from-file="$2" --pathspec-file-nul; }; fi \
      && { [ -z "${TREE_WITHOUT:-}" ] || git update-index -z --force-remove --stdin <"$TREE_WITHOUT"; } && git write-tree
  ) 2>/dev/null
  rm -rf "${t:?}"
}
# Where the copies of a mutation run go: their paths begin with what this prints, beside the checkout. macOS asks the
# person before an app may open their Documents, Desktop, Downloads or iCloud Drive, and an app under test that was built
# there waits for the answer, for hours when nobody is there. So for a checkout in one of those it is a cache folder.
mutation_base() {   # mutation_base ROOT : ROOT is a physical path
  local h
  h=$(cd "${HOME:-/nonexistent}" 2>/dev/null && pwd -P) || h=""
  if [ -n "$h" ] && { [ "$(uname)" = Darwin ] || [ -n "${TDD_OUTSIDE:-}" ]; }; then
    case "$1" in "$h/Documents/"*|"$h/Desktop/"*|"$h/Downloads/"*|"$h/Library/Mobile Documents/"*)
      printf '%s/Library/Caches/tdd-team/mutation/%s-%s\n' "$h" "${1##*/}" "$(printf '%s' "$1" | cksum | cut -d' ' -f1)"; return ;; esac
  fi
  printf '%s\n' "$1"
}
# A formatter or linter that found no file to look at still exits 0. Worktrees sit in .claude/worktrees, which many
# projects exclude, so there such a check would pass on anything. checked_nothing OUTPUT : it says it looked at none.
# (SwiftFormat, SwiftLint, Biome, dart format, Ruff.)
checked_nothing() {
  grep -qE '^(0 files formatted|0/0 files (require formatting|formatted)|Checked 0 files|Formatted no files|No files were processed|No lintable files found)|serious in 0 files|No Python files found' <<<"$1"
}
# A mutation tool may end with an error although it did its work: a score under the tool's own limit (Stryker,
# mutation_test), or files that hold nothing it could change (muter). mutation_ran : its output, on stdin, says it ran.
# device-run takes a score back when the tests turned out to fail without any mutant.
mutation_ran() {
  local out; out=$(cat)
  ! grep -q '^device-run: no score' <<<"$out" || return 1
  grep -qE 'Final mutation score .* under breaking threshold|Quality rating:|Mutation Score of Test Suite:|able to discover any code it could mutation test' <<<"$out"
}
