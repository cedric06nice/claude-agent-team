#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/diff-coverage: changed-line coverage from lcov and from a result bundle
# (with a faked xcrun), the gate from coverage_changed_min or coverage_min, and test files left out.
# Usage: tests/diff-coverage.test.sh [bash-binary]
# shellcheck disable=SC2015,SC2016,SC2181  # ok||ko checks, literal $ in -c, exit codes read after $( )
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
dc="$repo/plugins/tdd-team/scripts/diff-coverage"
shell=${1:-bash}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/diff-coverage-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home"
mkdir -p "$HOME"

pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
has() { case "$2" in *"$1"*) ok ;; *) ko "$3: lacks '$1' in:
$2" ;; esac; }

git init -q --bare "$tmp/o.git"
git init -q "$tmp/p" && cd "$tmp/p" || exit 1
git checkout -q -b main
mkdir -p .claude lib test
echo '{"stack":"flutter","src":["lib/*"],"test":["test/*"],"coverage_min":75}' >.claude/paths.json
printf 'a\nb\nc\nd\ne\n' >lib/a.dart
printf 't\n' >test/a_test.dart
git add -A && git commit -qm seed && git remote add origin "$tmp/o.git" && git push -q origin main 2>/dev/null
git remote set-head origin main >/dev/null 2>&1; git fetch -q origin
git checkout -q -b feat/1-x
# lines 2, 3 and 4 change; line 6 is new; the test file changes too
printf 'a\nB\nC\nD\ne\nf\n' >lib/a.dart
printf 't\nu\n' >test/a_test.dart
git add -A && git commit -qm change

lcov() { printf '%s\n' "SF:$1" "${@:2}" 'end_of_record' >"$tmp/lcov.info"; }
# 2 covered, 3 not, 4 not executable, 6 covered → 2/3
lcov "$tmp/p/lib/a.dart" 'DA:1,1' 'DA:2,4' 'DA:3,0' 'DA:5,1' 'DA:6,2'
out=$("$shell" "$dc" --lcov "$tmp/lcov.info" 2>&1); code=$?
has 'DIFF_COVERAGE: 66.67% (2/3 changed lines)' "$out" 'lcov: only executable changed lines count'
has 'lib/a.dart: not covered: 3' "$out" 'lcov: names the uncovered line'
has 'GATE: failed (coverage_changed_min 75)' "$out" 'gate falls back to coverage_min'
[ "$code" -eq 3 ] && ok || ko "below the gate exits 3, got $code"

# relative SF paths, uncommitted change, all covered
lcov 'lib/a.dart' 'DA:2,1' 'DA:3,1' 'DA:6,1' 'DA:7,1'
printf 'a\nB\nC\nD\ne\nf\ng\n' >lib/a.dart
out=$("$shell" "$dc" --lcov "$tmp/lcov.info" 2>&1); code=$?
has 'DIFF_COVERAGE: 100.00% (4/4 changed lines)' "$out" 'lcov: relative paths and uncommitted lines'
[ "$code" -eq 0 ] && ok || ko "passing gate exits 0, got $code"

# coverage_changed_min wins over coverage_min, never lowered
jq '.coverage_changed_min = 90' .claude/paths.json >x && mv x .claude/paths.json
lcov 'lib/a.dart' 'DA:2,1' 'DA:3,1' 'DA:6,1' 'DA:7,0'
out=$("$shell" "$dc" --lcov "$tmp/lcov.info" 2>&1)
has 'GATE: failed (coverage_changed_min 90)' "$out" 'coverage_changed_min is the gate'

# no executable changed lines → n/a, passes
lcov 'lib/a.dart' 'DA:1,1'
out=$("$shell" "$dc" --lcov "$tmp/lcov.info" 2>&1); code=$?
has 'DIFF_COVERAGE: n/a' "$out" 'nothing executable changed'
[ "$code" -eq 0 ] && ok || ko "n/a exits 0"

# test files are never measured
lcov 'test/a_test.dart' 'DA:2,0'
out=$("$shell" "$dc" --lcov "$tmp/lcov.info" 2>&1)
has 'DIFF_COVERAGE: n/a' "$out" 'test files left out'

# Swift: result bundle through a faked xcrun xccov
mkdir -p "$tmp/bin" build/R.xcresult
cat >"$tmp/bin/xcrun" <<'EOF'
#!/usr/bin/env bash
[ "$1 $2 $3 $4" = "xccov view --archive --file" ] || exit 9
printf '    1: *\n    2: 3\n    3: 0 [\n    4: *\n    6: 1\n    7: 0\n'
EOF
chmod +x "$tmp/bin/xcrun"
jq '.coverage_changed_min = 50' .claude/paths.json >x && mv x .claude/paths.json
out=$(PATH="$tmp/bin:$PATH" "$shell" "$dc" --xcresult build/R.xcresult 2>&1); code=$?
has 'DIFF_COVERAGE: 50.00% (2/4 changed lines)' "$out" 'xccov: counts executable changed lines'
has 'lib/a.dart: not covered: 3,7' "$out" 'xccov: lists the misses'
[ "$code" -eq 0 ] && ok || ko "xccov at the gate passes, got $code"

# usage and errors
"$shell" "$dc" >/dev/null 2>&1; [ $? -eq 2 ] && ok || ko 'no report: usage'
"$shell" "$dc" --lcov a --xcresult b >/dev/null 2>&1; [ $? -eq 2 ] && ok || ko 'both reports: usage'
"$shell" "$dc" --lcov "$tmp/none" >/dev/null 2>&1; [ $? -eq 1 ] && ok || ko 'missing report fails'

echo "diff-coverage tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
