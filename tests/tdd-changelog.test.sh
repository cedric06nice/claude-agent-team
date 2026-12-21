#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/tdd-changelog.
# Usage: tests/tdd-changelog.test.sh [bash-binary]   (default: bash on PATH; CI also runs macOS /bin/bash 3.2)
# Each case builds a throwaway repo with fixed commit dates, runs the generator and compares the whole file.
# shellcheck disable=SC2016  # the bash version is expanded by the shell under test, not here
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
gen="$repo/plugins/tdd-team/scripts/tdd-changelog"
shell=${1:-bash}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/changelog-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home"
mkdir -p "$HOME"

pass=0 fail=0 n=0

# --- fixture helpers ---------------------------------------------------------------
proj=""
default_cfg='{"notes": ["CHANGELOG.md", "fastlane/metadata/*"], "changelog": "CHANGELOG.md"}'
fresh() {   # fresh [paths.json content] : new repo in $proj with .claude/paths.json
  n=$((n + 1))
  proj="$tmp/p$n"
  mkdir -p "$proj/.claude"
  git init -q "$proj"
  printf '%s\n' "${1:-$default_cfg}" >"$proj/.claude/paths.json"
}
commit() {   # commit DATE SUBJECT [BODY]
  local args=(-q --allow-empty -m "$2")
  [ -n "${3:-}" ] && args+=(-m "$3")
  GIT_AUTHOR_DATE="$1T12:00:00+00:00" GIT_COMMITTER_DATE="$1T12:00:00+00:00" git -C "$proj" commit "${args[@]}"
}
tag() { git -C "$proj" tag "$1"; }
gen() { (cd "$proj" && "$shell" "$gen" "$@" >"$tmp/out" 2>&1); }
file() { cat "$proj/CHANGELOG.md" 2>/dev/null; }

ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
expect_code() {   # expect_code NAME WANT GOT
  if [ "$3" -eq "$2" ]; then ok; else ko "$1: exit $3, want $2 ($(cat "$tmp/out"))"; fi
}
expect_file() {   # expect_file NAME  (expected content on stdin)
  local want got
  want=$(cat)
  got=$(file)
  if [ "$got" = "$want" ]; then ok; else ko "$1"; diff <(printf '%s\n' "$want") <(printf '%s\n' "$got") | sed 's/^/      /'; fi
}
expect_out() {   # expect_out NAME TEXT : TEXT appears in the generator's output
  if grep -qF -- "$2" "$tmp/out"; then ok; else ko "$1: output lacks '$2' ($(cat "$tmp/out"))"; fi
}
expect_no_file() {
  if [ -e "$proj/CHANGELOG.md" ]; then ko "$1: CHANGELOG.md was written"; else ok; fi
}

header='# Changelog

All notable changes to this project. Generated from commit history at each release commit: do not edit by hand.
Format: Keep a Changelog 1.1.0. Versions follow Semantic Versioning.'

# --- configuration -----------------------------------------------------------------
fresh '{"notes": ["CHANGELOG.md"]}'
commit 2026-01-01 '🎉 chore: init'; tag v1.0.0; commit 2026-01-02 '✨ feat: a (coverage: 1.00%)'
gen; expect_code 'no changelog key: nothing to do' 0 $?
expect_out 'no changelog key: says so' 'no changelog'
expect_no_file 'no changelog key'

fresh; rm "$proj/.claude/paths.json"
commit 2026-01-01 '🎉 chore: init'; tag v1.0.0
gen; expect_code 'no paths.json: nothing to do' 0 $?
expect_no_file 'no paths.json'

fresh '{"notes": ["docs/*"], "changelog": "CHANGELOG.md"}'
commit 2026-01-01 '🎉 chore: init'; tag v1.0.0; commit 2026-01-02 '✨ feat: a (coverage: 1.00%)'
gen; expect_code 'changelog outside notes globs is refused' 1 $?
expect_no_file 'changelog outside notes'

fresh '{"notes": ["*"], "changelog": "../CHANGELOG.md"}'
commit 2026-01-01 '🎉 chore: init'; tag v1.0.0
gen; expect_code 'changelog path with .. is refused' 1 $?

fresh '{"notes": ["*"], "changelog": "/tmp/CHANGELOG.md"}'
commit 2026-01-01 '🎉 chore: init'; tag v1.0.0
gen; expect_code 'absolute changelog path is refused' 1 $?

fresh
commit 2026-01-01 '🎉 chore: init'; tag v1.0.0
ln -s "$tmp/elsewhere.md" "$proj/CHANGELOG.md"
gen; expect_code 'symlinked changelog is refused' 1 $?
if [ -e "$tmp/elsewhere.md" ]; then ko 'symlink target was written'; else ok; fi

fresh
commit 2026-01-01 '✨ feat: a (coverage: 1.00%)'
gen; expect_code 'no release tag is refused' 1 $?
expect_out 'no release tag: says so' 'no vX.Y.Z tag'
expect_no_file 'no release tag'

fresh
commit 2026-01-01 '🎉 chore: init'; tag v1.0.0
gen --bogus; expect_code 'unknown option is refused' 1 $?

# --- a full section: grouping, order, cleaning ---------------------------------------
fresh
commit 2026-01-01 '🎉 chore: init (coverage: 0.00%)'; tag v1.0.0
commit 2026-01-02 '✨ feat(menu): add category filter (coverage: 80.00%)'
commit 2026-01-03 '🐛 fix: crash on empty cart (#12) (coverage: 80.10%)'
commit 2026-01-04 '🔒 fix(auth): reject expired tokens (coverage: 80.20%)'
commit 2026-01-05 '♻️ refactor: split views (coverage: 80.20%)'
commit 2026-01-06 '✨ feat(api)!: rename session endpoint (coverage: 80.30%)'
commit 2026-01-07 '🐛 fix(sync): keep order' 'BREAKING CHANGE: order is now stable'
commit 2026-01-08 'Merge pull request #4 from someone/branch'
commit 2026-01-09 '✨ feat: export as csv (coverage: 81.00%)'
commit 2026-01-10 '🔖 chore(release): 2.0.0 (build 3) (coverage: 81.00%)'
gen; expect_code 'full section: runs' 0 $?
expect_out 'full section: reports the version' '2.0.0'
expect_file 'full section: exact file' <<EOF
$header

## [2.0.0] - 2026-01-09

### Changed

- **BREAKING:** **sync:** Keep order
- **BREAKING:** **api:** Rename session endpoint

### Added

- Export as csv
- **menu:** Add category filter

### Fixed

- Crash on empty cart

### Security

- **auth:** Reject expired tokens
EOF

gen; expect_code 'second run: runs' 0 $?
expect_out 'second run: nothing changed' 'up to date'
gen --check; expect_code '--check passes on a current file' 0 $?
printf '\nhand edit\n' >>"$proj/CHANGELOG.md"
gen --check; expect_code '--check fails on a stale file' 1 $?
expect_out '--check: says what to run' 'tdd-changelog'
case "$(file)" in *'hand edit'*) ok ;; *) ko '--check must not write' ;; esac

# --- tiers -------------------------------------------------------------------------
fresh
commit 2026-01-01 '🎉 chore: init'; tag v1.4.2
commit 2026-01-02 '✨ feat: a (coverage: 1.00%)'
commit 2026-01-03 '🐛 fix: b (coverage: 1.00%)'
gen; expect_code 'minor: runs' 0 $?
case "$(file)" in *'## [1.5.0] - 2026-01-03'*) ok ;; *) ko 'feat bumps minor and resets patch' ;; esac

fresh
commit 2026-01-01 '🎉 chore: init'; tag v1.4.2
commit 2026-01-02 '🐛 fix: b (coverage: 1.00%)'
gen; case "$(file)" in *'## [1.4.3] - 2026-01-02'*) ok ;; *) ko 'fix bumps patch' ;; esac

fresh
commit 2026-01-01 '🎉 chore: init'; tag v1.4.2
commit 2026-01-02 '🚀 feat: launch (coverage: 1.00%)'
gen; case "$(file)" in *'## [2.0.0] - 2026-01-02'*) ok ;; *) ko '🚀 bumps major' ;; esac

fresh
commit 2026-01-01 '✨ feat: first (coverage: 1.00%)'; tag v1.0.0
commit 2026-01-02 '📝 docs: readme (coverage: 1.00%)'
gen; expect_code 'nothing user-facing: runs' 0 $?
expect_file 'nothing user-facing: header only' <<EOF
$header
EOF

# --- tagged sections are frozen, untagged ones rebuilt --------------------------------
fresh
commit 2026-01-01 '✨ feat: first (coverage: 1.00%)'; tag v1.0.0
commit 2026-01-02 '🐛 fix: second (coverage: 1.00%)'
cat >"$proj/CHANGELOG.md" <<'EOF'
# Old title

Some old preamble.

## [1.1.0] - 2025-12-31

### Added

- Stale section from a branch that never shipped

## [1.0.0] - 2026-01-01

### Added

-   Hand-made entry, kept as it is
EOF
gen; expect_code 'frozen: runs' 0 $?
expect_file 'frozen: tagged section kept byte for byte, untagged one rebuilt' <<EOF
$header

## [1.0.1] - 2026-01-02

### Fixed

- Second

## [1.0.0] - 2026-01-01

### Added

-   Hand-made entry, kept as it is
EOF

tag v1.0.1
commit 2026-01-05 '✨ feat: third (coverage: 1.00%)'
gen; expect_file 'after a release: new section on top of frozen ones' <<EOF
$header

## [1.1.0] - 2026-01-05

### Added

- Third

## [1.0.1] - 2026-01-02

### Fixed

- Second

## [1.0.0] - 2026-01-01

### Added

-   Hand-made entry, kept as it is
EOF

# --- backfill ------------------------------------------------------------------------
fresh
commit 2026-01-01 '🎉 chore: init'; tag v0.1.0
commit 2026-01-02 '✨ feat: one (coverage: 1.00%)'
commit 2026-01-03 '🔖 chore(release): 0.2.0 (coverage: 1.00%)'
GIT_COMMITTER_DATE='2026-01-04T12:00:00+00:00' git -C "$proj" tag -a v0.2.0 -m release
commit 2026-01-05 '🐛 fix: two (coverage: 1.00%)'
commit 2026-01-06 '♻️ refactor: three (coverage: 1.00%)'; tag v0.2.1
commit 2026-01-07 '✨ feat: four (coverage: 1.00%)'
echo 'whatever was here' >"$proj/CHANGELOG.md"
gen --backfill; expect_code 'backfill: runs' 0 $?
expect_file 'backfill: one section per tag, dated by the tagged commit, plus the untagged work' <<EOF
$header

## [0.3.0] - 2026-01-07

### Added

- Four

## [0.2.1] - 2026-01-06

### Fixed

- Two

## [0.2.0] - 2026-01-03

### Added

- One
EOF
gen --check; expect_code 'backfill: --check agrees afterwards' 0 $?

# --- --file: for repos without paths.json (maintainers, not agents) -------------------
fresh; rm "$proj/.claude/paths.json"
commit 2026-01-01 '🎉 chore: init'; tag v1.0.0
commit 2026-01-02 '✨ feat: a (coverage: 1.00%)'
gen --file CHANGELOG.md; expect_code '--file: runs without paths.json' 0 $?
case "$(file)" in *'- A'*) ok ;; *) ko '--file writes the given file' ;; esac
gen --file ../x.md; expect_code '--file with .. is refused' 1 $?

# --- a hand-written changelog is never emptied ----------------------------------------
fresh
commit 2026-01-01 '✨ feat: first (coverage: 1.00%)'; tag v1.0.0
commit 2026-01-02 '🐛 fix: second (coverage: 1.00%)'
printf '%s\n' '# Changelog' '' '## 1.0.0' '' '- Hand-written entry' >"$proj/CHANGELOG.md"
before=$(file)
gen; expect_code 'hand-written headings: refused' 1 $?
expect_out 'hand-written headings: names the heading' '## 1.0.0'
expect_out 'hand-written headings: points at --backfill' '--backfill'
if [ "$(file)" = "$before" ]; then ok; else ko 'hand-written headings: file untouched'; fi
gen --backfill; expect_code 'hand-written headings: --backfill rebuilds it' 0 $?
case "$(file)" in *'## [1.0.0] - 2026-01-01'*) ok ;; *) ko 'hand-written headings: --backfill writes tagged sections' ;; esac

echo "tdd-changelog tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
