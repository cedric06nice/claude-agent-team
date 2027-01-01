#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/project-review: one block per area, the command it names, and its exit codes.
# Usage: tests/project-review.test.sh [bash-binary]
# shellcheck disable=SC2015  # ok||ko checks
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
T=$(cd "$here/../plugins/tdd-team/scripts" && pwd -P)
shell=${1:-bash}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/project-review-test.XXXXXX"); tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home"
unset GH_HOST
mkdir -p "$HOME"
pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
is() { [ "$1" = "$2" ] && ok || ko "$3: expected '$1', got '$2'"; }
has() { case "$2" in *"$1"*) ok ;; *) ko "$3: lacks '$1' in:
$2" ;; esac; }
hasnt() { case "$2" in *"$1"*) ko "$3: has '$1' in:
$2" ;; *) ok ;; esac; }
r() { "$shell" "$T/project-review" "$@" 2>&1; }

cd "$tmp" || exit 1
out=$(r); is 1 $? 'outside a repository'; has 'not inside a git repository' "$out" 'says so'
git init -q -b main "$tmp/p" && cd "$tmp/p" || exit 1
echo '{}' >package.json; git add -A; git commit -qm seed
out=$(r); is 1 $? 'not set up'; has 'run: /tdd-team:init' "$out" 'init first'; has 'REVIEW: 1 to work on, 1 not scanned' "$out" 'and the rest unknown'
r x >/dev/null; is 2 $? 'usage'

"$shell" "$T/tdd-init" >/dev/null 2>&1
mkdir -p src/core test
echo 'export function add(a: number, b: number) { return a + b }; add(1, 2)' >src/core/add.ts
echo "test('adds two numbers', () => { expect(add(1, 2)).toBe(3) })" >test/add.test.ts
git add -A; git commit -qm code; before=$(git status --porcelain; git rev-parse HEAD)
"$shell" "$T/tdd-init" --check-facts >"$tmp/facts" 2>&1
out=$(r); is 0 $? "a project in order: $out $(cat "$tmp/facts")"
has 'ok    setup' "$out" 'setup'; has 'ok    functions: 1 functions, limit 8' "$out" 'functions'; has 'ok    tests: 1 in 1 files' "$out" 'tests'
hasnt 'run:' "$out" 'nothing to run'

{ echo 'export function knot(a) {'; for i in 1 2 3 4 5 6 7 8; do echo "if (a > $i) go()"; done; echo '}'; } >src/core/knot.ts
echo "test.skip('subtracts two numbers', () => { expect(sub(3, 2)).toBe(1) })" >test/sub.test.ts
out=$(r); is 3 $? 'something to do'
has '  - src/core/knot.ts:1 knot 9' "$out" 'the worst functions'; has 'run: /tdd-team:cyclomatic-complexity-review' "$out" 'and their command'
has '  - 1 tests switched off' "$out" 'the audit in words'; has 'run: /tdd-team:tests-review' "$out" 'and its command'
has 'REVIEW: 4 to work on' "$out" 'the count'
has 'run: /tdd-team:mutation-review' "$out" 'mutation'; has 'run: /tdd-team:dead-code-review' "$out" 'dead code'; has 'ok    architecture' "$out" 'layers'
rm src/core/knot.ts test/sub.test.ts

jq '.commands.lint = "{tool:no-such-tool-here} ."' .claude/paths.json >"$tmp/x"; cp .claude/paths.json "$tmp/keep"; cp "$tmp/x" .claude/paths.json
out=$(r); is 3 $? 'a setting that does not resolve'; has 'no-such-tool-here' "$out" 'is named'; has 'fix: correct .claude/paths.json' "$out" 'with its fix'
cp "$tmp/keep" .claude/paths.json
echo 'function broken() { if (a) {' >src/broken.ts
out=$(r); is 1 $? 'a file it cannot follow'; has '??    functions: complexity: not measured: src/broken.ts' "$out" 'never passes as fine'; rm src/broken.ts
rm -r test; out=$(r); is 3 $? 'no tests at all'; has 'tests: none found' "$out" 'says so'; git checkout -q -- test
is "$before" "$(git status --porcelain; git rev-parse HEAD)" 'it changed nothing'

# "mutation": false: the setting alone is enough, the command and its details may stay
jq '.mutation = false' "$tmp/keep" >.claude/paths.json
out=$(r); hasnt mutation "$out" 'a project without mutation testing hears nothing about it'
has 'AUDIT: turned off' "$("$shell" "$T/code-audit" mutation 2>&1)" 'and the scan says why'
cp "$tmp/keep" .claude/paths.json

echo "project-review: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
