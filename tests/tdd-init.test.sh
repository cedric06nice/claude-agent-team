#!/usr/bin/env bash
# Tests for plugins/tdd-team/bin/tdd-init.
# Usage: tests/tdd-init.test.sh [bash-binary]   (default: bash on PATH; CI also runs macOS /bin/bash 3.2)
# The script runs from a copy of plugins/tdd-team alone, as installed: it must find its templates
# inside the plugin, never in this repository.
# shellcheck disable=SC2016  # the bash version is expanded by the shell under test, not here
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
shell=${1:-bash}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/init-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home"
mkdir -p "$HOME"

cp -R "$repo/plugins/tdd-team" "$tmp/plugin"
init="$tmp/plugin/bin/tdd-init"
tpl="$tmp/plugin/templates/project"

pass=0 fail=0 n=0

# --- fixture helpers ---------------------------------------------------------------
proj=""
fresh() {   # fresh [NAME] : new git repo in $proj with one commit
  n=$((n + 1))
  proj="$tmp/r$n/${1:-app}"
  mkdir -p "$proj"
  git init -q "$proj"
  git -C "$proj" commit -q --allow-empty -m init
}
run() { (cd "${dir:-$proj}" && "$shell" "$init" "$@" >"$tmp/out" 2>&1); }
paths() { cat "$proj/.claude/paths.json" 2>/dev/null; }
md() { cat "$proj/CLAUDE.md" 2>/dev/null; }

ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
expect_code() {   # expect_code NAME WANT GOT
  if [ "$3" -eq "$2" ]; then ok; else ko "$1: exit $3, want $2 ($(cat "$tmp/out"))"; fi
}
expect_out() {   # expect_out NAME TEXT : TEXT appears in the output
  if grep -qF -- "$2" "$tmp/out"; then ok; else ko "$1: output lacks '$2' ($(cat "$tmp/out"))"; fi
}
expect_has() {   # expect_has NAME HAYSTACK TEXT
  case "$2" in *"$3"*) ok ;; *) ko "$1: lacks '$3'" ;; esac
}
expect_lacks() {   # expect_lacks NAME HAYSTACK TEXT
  case "$2" in *"$3"*) ko "$1: contains '$3'" ;; *) ok ;; esac
}
expect_same() {   # expect_same NAME WANT GOT
  if [ "$2" = "$3" ]; then ok; else ko "$1"; diff <(printf '%s\n' "$2") <(printf '%s\n' "$3") | sed 's/^/      /'; fi
}
expect_absent() {   # expect_absent NAME PATH
  if [ -e "$2" ]; then ko "$1"; else ok; fi
}
expect_files() {   # expect_files NAME PATH... : every PATH is a regular file
  local name=$1 f; shift
  for f in "$@"; do
    if [ ! -f "$f" ]; then ko "$name: no $f"; return; fi
  done
  ok
}
count() { printf '%s\n' "$1" | grep -cxF -- "$2"; }

# --- preconditions -----------------------------------------------------------------
mkdir -p "$tmp/nogit"
dir="$tmp/nogit" run; expect_code 'outside git: refused' 1 $?
expect_out 'outside git: says so' 'not inside a git repository'

fresh
run --stack cobol; expect_code 'unknown stack: refused' 1 $?
run --bogus; expect_code 'unknown flag: refused' 1 $?

# --- stack detection ---------------------------------------------------------------
fresh
run; expect_code 'nothing to detect: asks for --stack' 3 $?
expect_out 'nothing to detect: names the flag' '--stack'
expect_absent 'nothing to detect: wrote paths.json' \"$proj/.claude/paths.json\"
expect_absent 'nothing to detect: wrote CLAUDE.md' \"$proj/CLAUDE.md\"

fresh; touch "$proj/pubspec.yaml" "$proj/package.json"
run; expect_code 'two stacks: asks for --stack' 3 $?
expect_out 'two stacks: lists them' 'flutter'
expect_out 'two stacks: lists them' 'typescript'
run --stack flutter; expect_code 'two stacks: --stack settles it' 0 $?
expect_has 'two stacks: --stack flutter' "$(paths)" '"stack": "flutter"'

fresh; touch "$proj/pubspec.yaml"
run; expect_code 'flutter detected' 0 $?
expect_same 'flutter: template copied as is' "$(cat "$tpl/flutter/.claude/paths.json")" "$(paths)"

fresh; echo '{}' >"$proj/package.json"
run; expect_code 'typescript detected' 0 $?
expect_same 'typescript: template copied as is' "$(cat "$tpl/typescript/.claude/paths.json")" "$(paths)"

fresh; mkdir -p "$proj/ColorSort.xcodeproj"
run; expect_code 'swift detected from .xcodeproj' 0 $?
expect_has 'swift: project name substituted' "$(paths)" '"src": ["ColorSort/*"]'
expect_has 'swift: scheme substituted' "$(paths)" '-scheme ColorSort '
expect_has 'swift: pbxproj substituted' "$(paths)" '"version": ["ColorSort.xcodeproj/project.pbxproj"]'
expect_lacks 'swift: no MyApp left' "$(paths)" 'MyApp'

fresh; touch "$proj/Package.swift"
run; expect_code 'swift detected from Package.swift' 0 $?
expect_has 'swift package: stack' "$(paths)" '"stack": "swift"'
expect_out 'swift package: asks to replace MyApp' 'MyApp'

fresh; mkdir -p "$proj/A.xcodeproj" "$proj/B.xcodeproj"
run; expect_code 'two xcodeprojs: placeholder kept' 0 $?
expect_has 'two xcodeprojs: MyApp left for the user' "$(paths)" 'MyApp'
expect_out 'two xcodeprojs: asks to replace MyApp' 'MyApp'

# --- paths.json is never overwritten without --force ------------------------------
fresh; touch "$proj/pubspec.yaml"
run; first=$(paths)
run; expect_code 'rerun: succeeds' 0 $?
expect_out 'rerun: paths.json unchanged' 'unchanged'
expect_same 'rerun: paths.json identical' "$first" "$(paths)"

fresh; touch "$proj/pubspec.yaml"; mkdir -p "$proj/.claude"
echo '{"stack": "flutter", "src": ["app/*"]}' >"$proj/.claude/paths.json"
run; expect_code 'customised paths.json: kept, still succeeds' 0 $?
expect_out 'customised paths.json: says it was kept' 'kept'
expect_out 'customised paths.json: names --force' '--force'
expect_same 'customised paths.json: untouched' '{"stack": "flutter", "src": ["app/*"]}' "$(paths)"
expect_files 'customised paths.json: CLAUDE.md still merged' "$proj/CLAUDE.md"
run --force; expect_code '--force: replaces' 0 $?
expect_out '--force: says so' 'replaced'
expect_same '--force: template written' "$(cat "$tpl/flutter/.claude/paths.json")" "$(paths)"

fresh; mkdir -p "$proj/.claude"; touch "$proj/pubspec.yaml" "$proj/package.json"
echo '{"stack": "typescript", "src": ["lib/*"]}' >"$proj/.claude/paths.json"
run; expect_code 'ambiguous repo with paths.json: its stack wins' 0 $?
expect_has 'ambiguous repo with paths.json: TypeScript versioning kept' "$(md)" 'TypeScript / Bun'
expect_lacks 'ambiguous repo with paths.json: Flutter versioning dropped' "$(md)" '**Flutter**'

fresh; touch "$proj/pubspec.yaml"; mkdir -p "$proj/.claude"
ln -s "$tmp/elsewhere.json" "$proj/.claude/paths.json"
run --force; expect_code 'symlinked paths.json: refused' 1 $?
expect_absent 'symlinked paths.json: wrote through the link' \"$tmp/elsewhere.json\"

# --- CLAUDE.md: written when missing -----------------------------------------------
fresh myapp; echo '{}' >"$proj/package.json"
git -C "$proj" tag v0.4.2
run; expect_code 'new CLAUDE.md' 0 $?
expect_out 'new CLAUDE.md: says so' 'wrote CLAUDE.md'
expect_has 'new CLAUDE.md: titled after the repo' "$(md)" '# myapp'
expect_lacks 'new CLAUDE.md: placeholder title gone' "$(md)" '<Project name>'
expect_lacks 'new CLAUDE.md: copy instruction gone' "$(md)" 'Copy to the repository root'
expect_lacks 'new CLAUDE.md: keep-only comment gone' "$(md)" 'Keep only your stack'
expect_has 'new CLAUDE.md: own stack kept' "$(md)" '**TypeScript / Bun**'
expect_lacks 'new CLAUDE.md: Flutter dropped' "$(md)" '**Flutter**'
expect_lacks 'new CLAUDE.md: Swift dropped' "$(md)" '**Swift / Xcode**'
expect_has 'new CLAUDE.md: last release filled in' "$(md)" 'Last released: `v0.4.2`'
expect_has 'new CLAUDE.md: other sections kept' "$(md)" '## Architecture'

fresh; touch "$proj/pubspec.yaml"
run; expect_out 'no release tag: warns' 'no vX.Y.Z tag'
expect_has 'no release tag: placeholder kept' "$(md)" 'v?.?.?'

fresh; touch "$proj/pubspec.yaml"
run; first=$(md)
run; expect_code 'CLAUDE.md rerun: succeeds' 0 $?
expect_out 'CLAUDE.md rerun: nothing to add' 'already has every section'
expect_same 'CLAUDE.md rerun: byte-identical' "$first" "$(md)"

# --- CLAUDE.md: merged into an existing file ---------------------------------------
fresh; touch "$proj/pubspec.yaml"
existing='# Mine

Intro I wrote.

## Architecture
My own architecture notes.

## Extra
Something only this repo has.'
printf '%s\n' "$existing" >"$proj/CLAUDE.md"
run; expect_code 'merge: succeeds' 0 $?
expect_out 'merge: lists what it added' 'Stack'
got=$(md)
expect_same 'merge: existing text untouched, at the top' "$existing" "$(printf '%s\n' "$got" | head -n "$(printf '%s\n' "$existing" | wc -l)")"
expect_same 'merge: Architecture not duplicated' 1 "$(count "$got" '## Architecture')"
expect_same 'merge: Stack added once' 1 "$(count "$got" '## Stack')"
expect_same 'merge: Coverage added once' 1 "$(count "$got" '## Coverage')"
expect_lacks 'merge: template title not added' "$got" '# app'
expect_lacks 'merge: template architecture body not added' "$got" 'core/                       shared'
expect_lacks 'merge: other stacks dropped' "$got" '**TypeScript / Bun**'
run; expect_same 'merge: rerun is byte-identical' "$got" "$(md)"

fresh; touch "$proj/pubspec.yaml"
printf '# No newline at end' >"$proj/CLAUDE.md"
run; expect_code 'merge without trailing newline' 0 $?
expect_has 'merge without trailing newline: heading on its own line' "$(md)" '# No newline at end
'
expect_same 'merge without trailing newline: Stack heading intact' 1 "$(count "$(md)" '## Stack')"

fresh; touch "$proj/pubspec.yaml"
ln -s "$tmp/elsewhere.md" "$proj/CLAUDE.md"
run; expect_code 'symlinked CLAUDE.md: refused' 1 $?
expect_absent 'symlinked CLAUDE.md: wrote through the link' \"$tmp/elsewhere.md\"

# --- runs from a subfolder, writes at the repository root ---------------------------
fresh; touch "$proj/pubspec.yaml"; mkdir -p "$proj/lib/deep"
dir="$proj/lib/deep" run; expect_code 'subfolder: succeeds' 0 $?
expect_files 'subfolder: files at the root' "$proj/.claude/paths.json" "$proj/CLAUDE.md"

echo "tdd-init tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
