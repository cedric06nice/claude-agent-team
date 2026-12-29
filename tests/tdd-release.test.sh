#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/tdd-release.
# Usage: tests/tdd-release.test.sh [bash-binary]   (default: bash on PATH; CI also runs macOS /bin/bash 3.2)
# Each case builds a throwaway repo with fixed commit dates and checks the printed release and the files.
# shellcheck disable=SC2016  # the bash version is expanded by the shell under test, not here
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
rel="$repo/plugins/tdd-team/scripts/tdd-release"
shell=${1:-bash}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/release-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home"
mkdir -p "$HOME"

pass=0 fail=0 n=0

# --- fixture helpers ---------------------------------------------------------------
proj=""
fresh() {   # fresh STACK : new repo in $proj with paths.json and a version file for STACK
  n=$((n + 1))
  proj="$tmp/p$n"
  mkdir -p "$proj/.claude"
  git init -q "$proj"
  case "$1" in
    typescript)
      printf '%s\n' '{"stack": "typescript", "version": ["package.json"], "notes": ["CHANGELOG.md"], "changelog": "CHANGELOG.md"}' >"$proj/.claude/paths.json"
      printf '%s\n' '{' '  "name": "app",' '  "version": "1.0.0",' '  "dependencies": {' '    "x": "^2.0.0"' '  }' '}' >"$proj/package.json" ;;
    flutter)
      printf '%s\n' '{"stack": "flutter", "version": ["pubspec.yaml"], "notes": ["CHANGELOG.md"]}' >"$proj/.claude/paths.json"
      printf '%s\n' 'name: app' 'version: 1.0.0+37' 'environment:' '  sdk: ^3.0.0' >"$proj/pubspec.yaml" ;;
    swift)
      printf '%s\n' '{"stack": "swift", "version": ["App.xcodeproj/project.pbxproj"], "notes": ["CHANGELOG.md"]}' >"$proj/.claude/paths.json"
      mkdir -p "$proj/App.xcodeproj"
      printf '\t\t\t\t%s\n' 'CURRENT_PROJECT_VERSION = 12;' 'MARKETING_VERSION = 1.0.0;' 'PRODUCT_NAME = App;' \
        'CURRENT_PROJECT_VERSION = 12;' 'MARKETING_VERSION = 1.0.0;' 'CURRENT_PROJECT_VERSION = 11;' 'MARKETING_VERSION = 1.0.0;' \
        >"$proj/App.xcodeproj/project.pbxproj" ;;
  esac
  git -C "$proj" add -A
  commit 2026-01-01 "${INIT:-🎉 chore: init (coverage: 0.00%)}"
}
commit() {   # commit DATE SUBJECT [BODY]
  local args=(-q --allow-empty -m "$2")
  [ -n "${3:-}" ] && args+=(-m "$3")
  GIT_AUTHOR_DATE="$1T12:00:00+00:00" GIT_COMMITTER_DATE="$1T12:00:00+00:00" git -C "$proj" commit "${args[@]}"
}
tag() { git -C "$proj" tag "$1" "${2:-HEAD}"; }
rel() { (cd "$proj" && "$shell" "$rel" "$@" >"$tmp/out" 2>"$tmp/err"); }
val() { sed -n "s/^$1=//p" "$tmp/out"; }

ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
expect_code() {   # expect_code NAME WANT GOT
  if [ "$3" -eq "$2" ]; then ok; else ko "$1: exit $3, want $2 ($(cat "$tmp/out" "$tmp/err"))"; fi
}
expect_val() {   # expect_val NAME KEY WANT
  local got
  got=$(val "$2")
  if [ "$got" = "$3" ]; then ok; else ko "$1: $2='$got', want '$3' ($(cat "$tmp/out" "$tmp/err"))"; fi
}
expect_err() {   # expect_err NAME TEXT : TEXT appears on stderr
  if grep -qF -- "$2" "$tmp/err"; then ok; else ko "$1: stderr lacks '$2' ($(cat "$tmp/err"))"; fi
}
expect_lacks_err() {   # expect_lacks_err NAME TEXT : TEXT does not appear on stderr
  if grep -qF -- "$2" "$tmp/err"; then ko "$1: stderr has '$2' ($(cat "$tmp/err"))"; else ok; fi
}
expect_same() {   # expect_same NAME WANT GOT
  if [ "$2" = "$3" ]; then ok; else ko "$1"; diff <(printf '%s\n' "$2") <(printf '%s\n' "$3") | sed 's/^/      /'; fi
}
expect_clean() {   # expect_clean NAME : the dry run or refusal wrote nothing
  if [ -z "$(git -C "$proj" status --porcelain)" ]; then ok; else ko "$1: tree changed: $(git -C "$proj" status --porcelain)"; fi
}

# --- arguments and setup -----------------------------------------------------------
fresh typescript; tag v1.0.0
rel --bogus; expect_code 'unknown option is refused' 1 $?
rel --range a..b; expect_code '--range alone is refused' 1 $?
rel --dry-run --pending-tag; expect_code 'two modes are refused' 1 $?
rel --check-title; expect_code '--check-title needs a title' 1 $?

fresh typescript
commit 2026-01-02 '✨ feat: a (coverage: 50.00%)'
rel --dry-run; expect_code 'no tag is refused' 1 $?
expect_err 'no tag: says so' 'no vX.Y.Z tag'

fresh typescript; tag v1.0.0; rm "$proj/.claude/paths.json"
commit 2026-01-02 '✨ feat: a (coverage: 50.00%)'
rel --dry-run; expect_code 'no paths.json is refused' 1 $?
expect_err 'no paths.json: says so' 'paths.json'

fresh typescript; tag v1.0.0
printf '%s\n' '{"stack": "typescript", "version": ["src/*.json"]}' >"$proj/.claude/paths.json"
commit 2026-01-02 '✨ feat: a (coverage: 50.00%)'
rel; expect_code 'a glob as version file is refused' 1 $?
expect_err 'glob version file: says so' 'exact file'

fresh typescript; tag v1.0.0
printf '%s\n' '{"stack": "cobol", "version": ["package.json"]}' >"$proj/.claude/paths.json"
commit 2026-01-02 '✨ feat: a (coverage: 50.00%)'
rel; expect_code 'unknown stack is refused' 1 $?

fresh typescript; tag v1.0.0
printf '%s\n' '{"stack": "typescript", "version": ["gone.json"]}' >"$proj/.claude/paths.json"
commit 2026-01-02 '✨ feat: a (coverage: 50.00%)'
rel; expect_code 'missing version file is refused' 1 $?

# --- nothing to release ------------------------------------------------------------
fresh typescript; tag v1.0.0
commit 2026-01-02 '♻️ refactor: a (coverage: 50.00%)'
commit 2026-01-03 '📝 docs: b (coverage: 50.00%)'
rel --dry-run; expect_code 'no tier: runs' 0 $?
expect_val 'no tier: release false' release false
expect_val 'no tier: tier none' tier none
expect_val 'no tier: version stays' version 1.0.0
rel; expect_code 'no tier, write mode: runs' 0 $?
expect_val 'no tier, write mode: release false' release false
expect_clean 'no tier: writes nothing'

# --- typescript: no build number ---------------------------------------------------
fresh typescript; tag v1.0.0
commit 2026-01-02 '✨ feat(menu): add filter (coverage: 81.50%)'
commit 2026-01-03 '🐛 fix: crash (coverage: 82.25%)'
commit 2026-01-04 '♻️ refactor: tidy (coverage: 82.30%)'
rel --dry-run; expect_code 'ts dry run: runs' 0 $?
expect_val 'ts: base' base v1.0.0
expect_val 'ts: tier' tier minor
expect_val 'ts: version' version 1.1.0
expect_val 'ts: no build' build ''
expect_val 'ts: coverage is the newest figure' coverage 82.30
expect_val 'ts: subject has no build' subject '🔖 chore(release): 1.1.0 (coverage: 82.30%)'
expect_val 'ts: release true' release true
expect_clean 'ts dry run writes nothing'
rel; expect_code 'ts write: runs' 0 $?
expect_val 'ts write: version' version 1.1.0
expect_same 'ts write: only the top-level version changes' \
  "$(printf '%s\n' '{' '  "name": "app",' '  "version": "1.1.0",' '  "dependencies": {' '    "x": "^2.0.0"' '  }' '}')" \
  "$(cat "$proj/package.json")"
expect_same 'ts write: changelog written by tdd-changelog' '## [1.1.0] - 2026-01-04' "$(grep '^## ' "$proj/CHANGELOG.md")"
rel; expect_code 'ts rerun: runs' 0 $?
expect_same 'ts rerun: same files' '1.1.0' "$(jq -r .version "$proj/package.json")"

fresh typescript; tag v1.0.0
printf '%s\n' '{' '  "name": "app",' '  "nested": { "version": "9.9.9" },' '  "version": "1.0.0"' '}' >"$proj/package.json"
git -C "$proj" add -A; commit 2026-01-02 '✨ feat: a (coverage: 50.00%)'
rel; expect_code 'ts nested version before the top-level one is refused' 1 $?
expect_err 'ts nested version: says so' 'package.json'
expect_same 'ts nested version: file restored' '9.9.9 1.0.0' "$(jq -r '.nested.version + " " + .version' "$proj/package.json")"

# --- flutter: version: x.y.z+N ------------------------------------------------------
fresh flutter; tag v1.0.0
commit 2026-01-02 '🐛 fix: crash (coverage: 75.00%)'
rel --dry-run; expect_code 'flutter: runs' 0 $?
expect_val 'flutter: patch' version 1.0.1
expect_val 'flutter: build = current + 1' build 38
expect_val 'flutter: subject' subject '🔖 chore(release): 1.0.1 (build 38) (coverage: 75.00%)'
rel; expect_code 'flutter write: runs' 0 $?
expect_same 'flutter write: version line' 'version: 1.0.1+38' "$(grep '^version:' "$proj/pubspec.yaml")"
expect_same 'flutter write: other lines kept' '  sdk: ^3.0.0' "$(tail -n 1 "$proj/pubspec.yaml")"
if [ -e "$proj/CHANGELOG.md" ]; then ko 'flutter: no changelog key, no changelog'; else ok; fi
expect_lacks_err 'flutter: no CHANGELOG.md, no warning' 'changelog'

fresh flutter; tag v1.0.0
echo '# Changelog' >"$proj/CHANGELOG.md"; git -C "$proj" add -A
commit 2026-01-02 '🐛 fix: crash (coverage: 75.00%)'
rel; expect_code 'flutter, CHANGELOG.md without key: still releases' 0 $?
expect_err 'flutter, CHANGELOG.md without key: warns' 'no "changelog" key'
expect_same 'flutter, CHANGELOG.md without key: file untouched' '# Changelog' "$(cat "$proj/CHANGELOG.md")"

fresh flutter; tag v1.0.0
printf '%s\n' 'name: pkg' 'version: 1.0.0' >"$proj/pubspec.yaml"
git -C "$proj" add -A; commit 2026-01-02 '✨ feat: a (coverage: 75.00%)'
rel; expect_code 'flutter without build: runs' 0 $?
expect_val 'flutter without build: no build' build ''
expect_same 'flutter without build: version line' 'version: 1.1.0' "$(grep '^version:' "$proj/pubspec.yaml")"

# --- swift: every pbxproj occurrence, build = highest + 1 ---------------------------
fresh swift; tag v1.0.0
commit 2026-01-02 '✨ feat!: new api (coverage: 90.00%)'
rel; expect_code 'swift: runs' 0 $?
expect_val 'swift: major' version 2.0.0
expect_val 'swift: build = highest + 1' build 13
expect_same 'swift: 3 marketing versions' 3 "$(grep -c 'MARKETING_VERSION = 2.0.0;' "$proj/App.xcodeproj/project.pbxproj")"
expect_same 'swift: 3 build numbers' 3 "$(grep -c 'CURRENT_PROJECT_VERSION = 13;' "$proj/App.xcodeproj/project.pbxproj")"
expect_same 'swift: other settings kept' 1 "$(grep -c 'PRODUCT_NAME = App;' "$proj/App.xcodeproj/project.pbxproj")"

# the JSON form of newer projects
fresh swift; tag v1.0.0; x="$proj/App.xcodeproj/project.xcproj"
jq '.version = ["App.xcodeproj/project.xcproj"]' "$proj/.claude/paths.json" >"$tmp/pj" && cp "$tmp/pj" "$proj/.claude/paths.json"; rm "$proj/App.xcodeproj/project.pbxproj"
printf '%s\n' '{"a": {' '  "CURRENT_PROJECT_VERSION": "4",' '  "MARKETING_VERSION" : "1.0",' '  "PRODUCT_NAME": "App"}, "b": {' '  "MARKETING_VERSION": "1.0", "CURRENT_PROJECT_VERSION": "7"' '}}' >"$x"
git -C "$proj" add -A; commit 2026-01-02 '✨ feat: a (coverage: 50.00%)'
rel; expect_code 'xcproj: runs' 0 $?
expect_val 'xcproj: build = highest + 1' build 8
expect_same 'xcproj: every occurrence, and nothing else' '["8","1.1.0","App","1.1.0","8"]' "$(jq -c '[.a.CURRENT_PROJECT_VERSION, .a.MARKETING_VERSION, .a.PRODUCT_NAME, .b.MARKETING_VERSION, .b.CURRENT_PROJECT_VERSION]' "$x")"

fresh swift; tag v1.0.0
printf '\t%s\n' 'CURRENT_PROJECT_VERSION = 1.2;' 'MARKETING_VERSION = 1.0.0;' >"$proj/App.xcodeproj/project.pbxproj"
git -C "$proj" add -A; commit 2026-01-02 '✨ feat: a (coverage: 50.00%)'
rel; expect_code 'swift non-integer build is refused' 1 $?
expect_clean 'swift non-integer build: nothing written'

# --- tiers -------------------------------------------------------------------------
tier_case() {   # tier_case NAME WANT-VERSION SUBJECT [BODY]
  fresh typescript; tag v1.4.2
  commit 2026-01-02 "$3" "${4:-}"
  commit 2026-01-03 '🧪 test: more (coverage: 60.00%)'
  rel --dry-run; expect_val "$1" version "$2"
}
tier_case 'fix → patch' 1.4.3 '🐛 fix: a (coverage: 1.00%)'
tier_case '🔒 fix → patch' 1.4.3 '🔒 fix(auth): a (coverage: 1.00%)'
tier_case 'feat → minor' 1.5.0 '✨ feat: a (coverage: 1.00%)'
tier_case 'bang → major' 2.0.0 '♻️ refactor(api)!: a (coverage: 1.00%)'
tier_case 'BREAKING CHANGE footer → major' 2.0.0 '🐛 fix: a (coverage: 1.00%)' 'BREAKING CHANGE: b'
tier_case '🚀 → major' 2.0.0 '🚀 release the big one'
tier_case 'free-form subject → none' 1.4.2 'Merge pull request #4 from x/y'

fresh typescript; tag v1.0.0
commit 2026-01-02 '🔖 chore(release): 9.0.0 (coverage: 1.00%)' 'BREAKING CHANGE: ignored'
commit 2026-01-03 '🐛 fix: a (coverage: 1.00%)'
rel --dry-run; expect_val '🔖 commits are ignored' version 1.0.1

INIT='🎉 chore: init' fresh typescript; tag v1.0.0
commit 2026-01-02 '✨ feat: a'
rel --dry-run; expect_code 'no coverage figure in history is refused' 1 $?
expect_err 'no coverage figure: says so' 'coverage'

fresh typescript; tag v1.0.0
commit 2026-01-02 '✨ feat: a (coverage: 70.00%)'; tag v1.1.0
commit 2026-01-03 '🐛 fix: b (coverage: 71.00%)'
rel --dry-run; expect_val 'counts from the latest tag only' version 1.1.1

# --- the changelog and tdd-release agree ---------------------------------------------
fresh typescript; tag v1.0.0
commit 2026-01-02 '✨ feat: a (coverage: 70.00%)'
commit 2026-01-03 '🐛 fix(sync): b (coverage: 70.00%)'
rel; expect_code 'changelog agrees: runs' 0 $?
expect_same 'changelog agrees: section' '## [1.1.0] - 2026-01-03' "$(grep '^## ' "$proj/CHANGELOG.md")"
expect_err 'changelog agrees: reports the changelog' 'CHANGELOG.md'

# --- --pending-tag -------------------------------------------------------------------
fresh typescript; tag v1.0.0
commit 2026-01-02 '✨ feat: a (coverage: 70.00%)'
rel --pending-tag; expect_code 'pending: none yet' 0 $?
expect_val 'pending: no 🔖 → empty tag' tag ''
commit 2026-01-03 '🔖 chore(release): 1.1.0 (coverage: 70.00%)'
want_sha=$(git -C "$proj" rev-parse HEAD)
commit 2026-01-04 'Merge pull request #9 from x/release/next'
rel --pending-tag; expect_code 'pending: runs' 0 $?
expect_val 'pending: tag of the 🔖 commit' tag v1.1.0
expect_val 'pending: sha of the 🔖 commit' sha "$want_sha"
tag v1.1.0 "$want_sha"
rel --pending-tag; expect_val 'pending: tagged already → empty' tag ''

fresh typescript; tag v1.2.0
commit 2026-01-02 '🔖 chore(release): 1.1.0 (build 4) (coverage: 70.00%)'
rel --pending-tag; expect_val 'pending: 🔖 not above the latest tag → empty' tag ''

fresh typescript; tag v1.0.0
commit 2026-01-02 '🔖 chore(release): 1.1.0 (build 4) (coverage: 70.00%)'
commit 2026-01-03 '🔖 chore(release): 1.2.0 (build 5) (coverage: 70.00%)'
rel --pending-tag; expect_val 'pending: the newest 🔖 wins' tag v1.2.0

fresh typescript; tag v1.1.0
commit 2026-01-02 '🔖 chore(release): 1.1.1 (coverage: 70.00%)'
rel --pending-tag; expect_val 'pending: a patch above the tag' tag v1.1.1

# --- --check-title -------------------------------------------------------------------
fresh typescript; tag v1.0.0
base=$(git -C "$proj" rev-parse HEAD)
commit 2026-01-02 '✨ feat: a (coverage: 70.00%)'
commit 2026-01-03 '🐛 fix: b (coverage: 70.00%)'
rel --check-title '✨ feat(menu): add filter' --range "$base..HEAD"; expect_code 'title: same tier passes' 0 $?
rel --check-title '✨ feat!: add filter (coverage: 70.00%)' --range "$base..HEAD"; expect_code 'title: higher tier passes' 0 $?
rel --check-title '🐛 fix: add filter' --range "$base..HEAD"; expect_code 'title: lower tier fails' 1 $?
expect_err 'title: lower tier names the tiers' 'minor'
rel --check-title 'Add filter' --range "$base..HEAD"; expect_code 'title: wrong format fails' 1 $?
expect_err 'title: wrong format says the format' '<emoji> <type>'
rel --check-title '✨ feat: add filter'; expect_code 'title: format only, no range' 0 $?
rel --check-title '🔖 chore(release): 1.1.0 (coverage: 70.00%)' --range "HEAD..HEAD"; expect_code 'title: release PR passes' 0 $?
rel --check-title '✨ feat: x' --range 'nope..HEAD'; expect_code 'title: bad range fails' 1 $?

echo "tdd-release tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
