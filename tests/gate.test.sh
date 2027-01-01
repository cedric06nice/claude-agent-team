#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/gate: what each mode runs, the figures it reads, the proof it keeps per commit,
# waiting for a run, and which commands leave the sandbox. The project's tools are stubs.
# Usage: tests/gate.test.sh [bash-binary]
# shellcheck disable=SC2015,SC2016,SC2181  # ok||ko checks, literal $ in stubs, exit codes read after $( )
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
T="$repo/plugins/tdd-team/scripts"
shell=${1:-bash}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/gate-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home" TDD_DEVICE_SLOTS="$tmp/slots" TDD_DEVICE_POLL=1; mkdir -p "$HOME/.claude" "$tmp/bin"
pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
has() { case "$2" in *"$1"*) ok ;; *) ko "$3: lacks '$1' in: $2" ;; esac; }
hasnt() { case "$2" in *"$1"*) ko "$3: has '$1' in: $2" ;; *) ok ;; esac; }
is() { [ "$2" = "$1" ] && ok || ko "$3: want '$1', got '$2'"; }

# stub WORDS… : every tool is one script. It logs its words, prints out/<name> and ends with rc/<name>
export OUT="$tmp/out" LOG="$tmp/log"; mkdir -p "$OUT"
cat >"$tmp/bin/tool" <<'S'
#!/bin/sh
n=${0##*/}; echo "$n $*" >>"$LOG"
[ ! -f "$OUT/$n.do" ] || . "$OUT/$n.do"
[ ! -f "$OUT/$n" ] || cat "$OUT/$n"
exit "$(cat "$OUT/$n.rc" 2>/dev/null || echo 0)"
S
chmod +x "$tmp/bin/tool"
for t in unit-tests linter formatter e2e ui mutate muter xcrun xcodebuild one; do ln -s tool "$tmp/bin/$t"; done
PATH="$tmp/bin:$PATH"

# --- fixture -------------------------------------------------------------------------------------------------------
app="$tmp/app"; git init -q --bare -b main "$tmp/origin.git"; git clone -q "$tmp/origin.git" "$app" 2>/dev/null
mkdir -p "$app/.claude" "$app/src" "$app/test"; cd "$app" || exit 1
cat >"$tmp/base.json" <<'J'
{"stack": "typescript", "src": ["src/*"], "test": ["test/*"], "coverage_file": "coverage/lcov.info", "coverage_min": 80,
 "commands": {"test": "unit-tests", "coverage": "unit-tests --coverage", "lint": "linter --strict", "format_check": "formatter --check", "test_targeted": "one {tests}",
   "test_suites": {"e2e": {"command": "e2e run", "paths": ["src/a*"]}, "ui": {"command": "ui run", "final": true}}}}
J
cp "$tmp/base.json" .claude/paths.json; printf 'coverage/\nbuild/\n' >.gitignore
git add -A; git commit -qm init; git push -q origin HEAD:main 2>/dev/null; git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
git switch -qc feat/1-a
printf 'export const a = 1\nexport const b = 2\n' >src/a.ts; echo 'import "../src/a"' >test/a.test.ts; git add -A; git commit -qm a
gate() { "$shell" "$T/gate" "$@" 2>&1; }
D="$app/.git/tdd-team"; G="$D/gates/feat-1-a"
ev() { jq -r "$1" "$D/evidence/$(git rev-parse HEAD).json" 2>/dev/null; }
fresh() { date +%N >>notes; echo "$RANDOM" >>notes; git add notes; git commit -q -m next; : >"$LOG"; }   # other files, so nothing is known about them
settings() { jq "$1" "$tmp/base.json" >.claude/paths.json; git add -A; git commit -qm settings; : >"$LOG"; }
lcov() { cat >"$OUT/unit-tests.do" <<S
mkdir -p coverage; printf 'SF:src/a.ts\nDA:1,1\nDA:2,$1\nLF:2\nLH:$2\nend_of_record\n' >coverage/lcov.info
S
}
lcov 1 2; echo ' 12 pass' >"$OUT/unit-tests"

# --- full ----------------------------------------------------------------------------------------------------------
out=$(gate full); is 0 $? "full: $out"
is 'linter --strict|formatter --check|unit-tests --coverage|e2e run' "$(paste -sd '|' - <"$LOG")" 'the quick checks first, each once'
for l in 'MODE: full' 'LINT: passed' 'FORMAT: passed' 'TESTS: passed (12 tests)' 'COVERAGE: 100.00%' 'SUITE e2e: passed' 'DIFF_COVERAGE: 100.00%' 'COMPLEXITY: passed' 'SUITE ui: waits for the final step'; do has "$l" "$out" 'the summary'; done
is 'RESULT: passed' "$(tail -1 <<<"$out")" 'its last line'
is 'passed passed passed passed passed' "$(ev '.checks | [.coverage, .lint, .format_check, ."test_suites:e2e", .diff_coverage] | map(.result) | join(" ")')" 'the proof'
is 'passed 100.00%' "$(jq -r '"\(.state) \(.coverage)"' "$G/result.json")" 'the result file'
is "$out" "$(gate wait)" 'gate wait prints it again'
is 6 "$(grep -c . "$D/gate-log.jsonl")" 'a time for every check'
: >"$LOG"; out=$(gate full); is 0 $? 'again on the same commit'; is '' "$(cat "$LOG")" 'nothing runs twice'
has 'COVERAGE: 100.00%' "$out" 'its figure is kept'; has 'passed on these files already (12 tests)' "$out" 'and it says so'
out=$(gate full --final); is 0 $? "with the final suites: $out"; has 'SUITE ui: passed' "$out" 'run at the end'; is 'ui run' "$(cat "$LOG")" 'and only they'
is 'passed' "$(ev '.checks["test_suites:ui"].result')" 'recorded'
grep -q 'coverage/lcov.info' "$D/artifacts.json" && ok || ko 'the report goes after the merge'

fresh; echo 1 >"$OUT/linter.rc"; echo 'src/a.ts:1:1 error: unused' >"$OUT/linter"; echo 1 >"$OUT/e2e.rc"
out=$(gate full --final); is 3 $? 'a failure'
has 'LINT: failed (exit 1)' "$out" 'named'; has '  src/a.ts:1:1 error: unused' "$out" 'with the useful line'; has 'TESTS: passed' "$out" 'and everything else still ran'
has 'SUITE e2e: failed' "$out" 'all failures in one run'; has 'SUITE ui: not run (waits' "$out" 'no final suite on a failure'; hasnt 'ui run' "$(cat "$LOG")" 'really'
is 'RESULT: failed (lint, suite:e2e)' "$(tail -1 <<<"$out")" 'the last line sums up'
is failed "$(ev .checks.lint.result)" 'a failure is recorded too'
: >"$LOG"; echo 0 >"$OUT/linter.rc"; echo 0 >"$OUT/e2e.rc"; out=$(gate full); is 0 $? 'fixed outside the commit'
is 'linter --strict|e2e run' "$(paste -sd '|' - <"$LOG")" 'only what failed runs again'
fresh; echo 'Checked 0 files in 2ms.' >"$OUT/linter"; out=$(gate full); is 3 $? 'a check of no files'; has 'LINT: failed (checked no files' "$out" 'is a failure'; is empty "$(ev .checks.lint.result)" 'recorded as empty'; : >"$OUT/linter"
settings '.coverage_mins = {"src": 40}'; lcov 0 1; out=$(gate full); has 'COVERAGE src: 50.00%, minimum 40 (1 source files)' "$out" 'a folder with a minimum of its own'
lcov 1 2; : >"$LOG"; echo '// c' >>src/a.ts; gate full >/dev/null; : >"$LOG"; out=$(gate full); has 'COVERAGE src: 100.00%, minimum 40' "$out" 'kept with the run'; is '' "$(grep unit-tests "$LOG")" 'which is not repeated'; git checkout -q src/a.ts; settings .
fresh; lcov 0 1; out=$(gate full); is 3 $? 'coverage'; has 'COVERAGE: 50.00%, below coverage_min 80' "$out" 'below the limit'
has 'DIFF_COVERAGE: 50.00%' "$out" 'and on the changed lines'; has 'src/a.ts: not covered: 2' "$out" 'which ones'; is 'RESULT: failed (coverage, diff coverage)' "$(tail -1 <<<"$out")" 'both'
fresh; printf 'File | %% Funcs | %% Lines | Uncovered\nAll files | 90.00 | 85.50 |\n' >"$OUT/unit-tests"; : >"$OUT/unit-tests.do"; touch -t 202001010000 coverage/lcov.info
out=$(gate full); has 'COVERAGE: 85.50%' "$out" 'an old report is not this run: the table it prints'; echo ' 12 pass' >"$OUT/unit-tests"
fresh; out=$(gate full); has 'COVERAGE: unknown' "$out" 'no figure is said, never guessed'; lcov 1 2
fresh; rm "$tmp/bin/linter"; out=$(gate full); is 6 $? 'a missing tool'; has 'LINT: not run' "$out" 'is no fault of the code'; has 'RESULT: blocked' "$out" 'blocked'; ln -s tool "$tmp/bin/linter"

# what counts as proof
fresh; echo 3 >>src/a.ts; out=$(gate full); has '+ uncommitted changes' "$out" 'uncommitted'; is '' "$(ev .)" 'proves nothing about the commit'; git checkout -q src/a.ts
fresh; h=$(git rev-parse HEAD); echo 'git commit -q --allow-empty -m during' >"$OUT/linter.do"; gate full >/dev/null; rm "$OUT/linter.do"
is null "$(jq -r '.checks.lint' "$D/evidence/$h.json" 2>/dev/null || echo null)" 'a commit made during the run: neither'

# the same files, committed or not, are checked once
fresh; echo '// c' >>src/a.ts; echo 'export const n = 1' >src/new.ts; out=$(gate full); is 0 $? "before the commit: $out"; [ -s "$LOG" ] && ok || ko 'it ran'
: >"$LOG"; git add -A; git commit -qm kept; out=$(gate full --final); is 0 $? "after it: $out"
is 'ui run' "$(cat "$LOG")" 'only what is left runs'; has 'TESTS: passed on these files already (12 tests)' "$out" 'and it says so'; has 'COVERAGE: 100.00%' "$out" 'with the figure'
is 'passed passed passed passed passed passed' "$(ev '.checks | [.coverage, .lint, .format_check, ."test_suites:e2e", ."test_suites:ui", .diff_coverage] | map(.result) | join(" ")')" 'all of it proof for the commit'
echo '// d' >>src/new.ts; : >"$LOG"; gate full >/dev/null; has 'unit-tests' "$(cat "$LOG")" 'one more change: all again'
git checkout -q src/new.ts; : >"$LOG"; gate full >/dev/null; is '' "$(cat "$LOG")" 'taken back: known'
fresh; echo 'x' >loose; gate full >/dev/null; : >"$LOG"; echo 'y' >loose; gate full >/dev/null; has 'unit-tests' "$(cat "$LOG")" 'an untracked file counts'; rm loose
fresh; echo '// e' >>src/a.ts; echo 'echo late >>src/new.ts' >"$OUT/linter.do"; gate full >/dev/null; rm "$OUT/linter.do"; : >"$LOG"; gate full >/dev/null; has linter "$(cat "$LOG")" 'files changed during a check: it says nothing'; git checkout -q src
fresh; echo '// f' >>src/a.ts; gate full >/dev/null; lcov 0 1; echo '// f2' >>src/a.ts; gate full >/dev/null; lcov 1 2; git add -A; git commit -qm f2; : >"$LOG"
out=$(gate full); is 3 $? 'a figure below the limit stays below it'; is '' "$(cat "$LOG")" 'without a new run'
fresh; gate full >/dev/null; git update-ref refs/remotes/origin/main HEAD~1; echo '// other run' >>coverage/lcov.info; : >"$LOG"; gate full >/dev/null
is 'unit-tests --coverage' "$(cat "$LOG")" 'the branch moved and the report is not that run: tests again, for the changed lines'; git update-ref refs/remotes/origin/main "$(git rev-list --max-parents=0 HEAD)"
fresh; echo 1 >"$OUT/linter.rc"; gate full >/dev/null; git commit -q --allow-empty -m same; echo 0 >"$OUT/linter.rc"; : >"$LOG"; gate full >/dev/null; is 'linter --strict' "$(cat "$LOG")" 'what failed on these files runs again'
git rm -q src/new.ts; printf 'export const a = 1\nexport const b = 2\n' >src/a.ts; git add -A; git commit -qm back

# documents change no test: what tests proved holds, what reads every file runs again
settings '.docs = ["README.md", "src/*.md"] | .notes = ["CHANGES.md"] | .commands.test_suites.build = "xcodebuild build -scheme App"'
echo '// g' >>src/a.ts; out=$(gate full); is 0 $? "before the document: $out"; has 'SUITE build: passed (built)' "$out" 'a suite that only builds says so'
echo words >README.md; : >"$LOG"; out=$(gate full); is 0 $? "a document: $out"
is 'linter --strict|formatter --check' "$(paste -sd '|' - <"$LOG")" 'only lint and format run'; has 'COVERAGE: 100.00%' "$out" 'the figure is kept'
echo 1.0 >CHANGES.md; git add -A; git commit -qm docs; : >"$LOG"; out=$(gate full --final); is 0 $? "committed, with release notes: $out"
is 'linter --strict|formatter --check|ui run' "$(paste -sd '|' - <"$LOG")" 'the same'
is 'passed passed passed' "$(ev '.checks | [.coverage, .lint, ."test_suites:e2e"] | map(.result) | join(" ")')" 'all of it proof for the commit'
echo x >src/help.md; : >"$LOG"; gate full >/dev/null; has unit-tests "$(cat "$LOG")" 'a document that is source too counts'; rm src/help.md
echo x >other.txt; : >"$LOG"; gate full >/dev/null; has unit-tests "$(cat "$LOG")" 'so does a file no setting names'; rm other.txt
git rm -q README.md CHANGES.md; printf 'export const a = 1\nexport const b = 2\n' >src/a.ts; git add -A; git commit -qm back
# files that only some checks read: the others keep their proof when those change, and are not needed on a branch of them alone
mkdir -p tools; echo t >tools/lint.py; git add -A; git commit -qm tools
settings '.affects = {"tools/*": ["tool"], "src/a*": ["test", "e2e"]} | .commands.test_suites.tool = "one tool"'
echo '// h' >>src/a.ts; out=$(gate full); is 0 $? "all of it first: $out"
echo u >>tools/lint.py; : >"$LOG"; out=$(gate full); is 'linter --strict|formatter --check|one tool' "$(paste -sd '|' - <"$LOG")" 'a tool: its own suite, and what reads every file'
has 'COVERAGE: 100.00%' "$out" 'the figure of the same code'; has 'SUITE e2e: passed on these files already' "$out" 'and it says why'
git add -A; git commit -qm h; is passed "$(gate full >/dev/null; ev .checks.coverage.result)" 'proof for the commit'
echo '// i' >>src/a.ts; : >"$LOG"; gate full >/dev/null; is 'linter --strict|formatter --check|unit-tests --coverage|e2e run' "$(paste -sd '|' - <"$LOG")" 'code: everything but the suite that does not read it'
echo '// j' >src/z.ts; : >"$LOG"; gate full >/dev/null; is 'linter --strict|formatter --check|unit-tests --coverage|e2e run|one tool' "$(paste -sd '|' - <"$LOG")" 'a file not listed is read by all'; rm src/z.ts; git checkout -q src/a.ts
echo lock >tools/a.lock; settings '.affects = {"tools/*": ["tool"]} | .deps = ["tools/*.lock"] | .commands.test_suites.tool = {"command": "one tool", "paths": ["tools/*"]} | .commands.test_suites.e2e.paths = ["tools/lint*"]'; gate full >/dev/null
echo v >>tools/lint.py; : >"$LOG"; gate full >/dev/null; is 'linter --strict|formatter --check|e2e run|one tool' "$(paste -sd '|' - <"$LOG")" 'a suite reads what it names in its paths'; git checkout -q tools
# a branch of such files alone
settings '.affects = {"tools/*": ["tool"]} | .docs = ["*.md"] | .commands.mutation = "mutate" | .commands.test_suites.tool = "one tool"'
kept=$(git rev-parse origin/main) work=$(git branch --show-current)
git commit -q --allow-empty -m '✨ feat: x (coverage: 91.50%)'; git update-ref refs/remotes/origin/main HEAD
echo '// main' >>src/a.ts; git commit -qam 'unproven on the default branch'; git update-ref refs/remotes/origin/main HEAD
git switch -qc feat/2-tool; echo w >>tools/lint.py; git commit -qam tool; : >"$LOG"; out=$(gate full --final); is 0 $? "tools alone: $out"
is 'linter --strict|formatter --check|one tool' "$(paste -sd '|' - <"$LOG")" 'neither the app tests nor the final suite'
has 'TESTS: not needed' "$out" 'said'; has 'COVERAGE: 91.50%, unchanged' "$out" 'with the last figure'; has 'SUITE ui: not needed' "$out" 'the final one too'; hasnt 'DIFF_COVERAGE: not run' "$out" 'nothing blocked'
is 'unaffected unaffected unaffected passed' "$(ev '.checks | [.coverage, ."test_suites:e2e", ."test_suites:ui", ."test_suites:tool"] | map(.result) | join(" ")')" 'recorded as what it is'
hasnt unaffected "$(cat "$D"/evidence/trees/*.json)" 'never as proof for the files'
echo '// k' >>src/a.ts; : >"$LOG"; gate full >/dev/null; has 'unit-tests --coverage' "$(cat "$LOG")" 'one line of code: the full check'; git checkout -q src/a.ts
echo x >odd.txt; : >"$LOG"; gate full >/dev/null; has 'unit-tests --coverage' "$(cat "$LOG")" 'a new file nobody listed: the full check'; rm odd.txt
jq '.coverage_min = 95' .claude/paths.json >"$tmp/pj"; git switch -q "$work"; cp "$tmp/pj" .claude/paths.json; git commit -qam 'min'; git update-ref refs/remotes/origin/main HEAD
git switch -qc feat/3-tool; echo y >>tools/lint.py; git commit -qam tool; : >"$LOG"; gate full >/dev/null; has 'unit-tests --coverage' "$(cat "$LOG")" 'a last figure under the limit: measured'
git update-ref refs/remotes/origin/main "$kept"; git switch -q "$work"; git branch -q -D feat/2-tool feat/3-tool
settings '.affects = {"tools/*": ["tool"]} | .commands.test_suites.tool = "one tool"'; gate full >/dev/null; : >"$LOG"; echo z >>tools/lint.py; gate targeted >/dev/null; hasnt 'not needed' "$(gate targeted)" 'the inner loop runs what the change selects'
git rm -rqf tools; printf 'export const a = 1\nexport const b = 2\n' >src/a.ts; git add -A; git commit -qm back
# a computer that slept
fresh; echo 'sleep 7' >"$OUT/linter.do"; out=$(TDD_SLEPT=5 gate full); has 'NOTE: the computer slept for' "$out" 'a pause is named'; rm "$OUT/linter.do"; hasnt 'slept' "$(gate full)" 'the next run has its own'
# reference images that a suite does not compare
settings '.commands.test_suites.mac = "ui mac -skip-testing:MacTests/CardSnapshotTests"'
hasnt 'IMAGES:' "$(gate full)" 'no image changed'
mkdir -p test/__Snapshots__; echo x >test/__Snapshots__/home.png; out=$(gate full)
has 'IMAGES: 1 reference images changed; not compared by every suite, some skip: MacTests/CardSnapshotTests' "$out" 'an image, and the class that no run compares'; rm -r test/__Snapshots__
settings .

# --- targeted --------------------------------------------------------------------------------------------------------
fresh; out=$(gate targeted); is 0 $? "targeted: $out"
is 'linter --strict|formatter --check|one test/a.test.ts|e2e run' "$(paste -sd '|' - <"$LOG")" 'the selected tests only'
has 'SELECTED: test/a.test.ts' "$out" 'which'; hasnt COVERAGE "$out" 'no figure from a part'
echo 'export const lonely = 1' >src/lonely.ts; out=$(gate targeted); is 3 $? 'a file no test covers'; has 'GAP src/lonely.ts' "$out" 'named'; rm src/lonely.ts
{ echo 'export function knot(a) {'; for i in 1 2 3 4 5 6 7 8; do echo "if (a > $i) go()"; done; echo '}'; } >>src/a.ts
out=$(gate targeted); is 3 $? 'a function over the limit'; has 'OVER src/a.ts:3 knot 9' "$out" 'named'; git checkout -q src/a.ts
settings 'del(.commands.test_targeted)'; gate targeted >/dev/null; has 'unit-tests' "$(cat "$LOG")" 'no targeted command: all tests'

# the changed tests of a final suite: when their own files changed, or when they failed and nothing else does
settings '.test += ["ui/*"] | .commands.test_suites.ui = {"command": "ui run", "final": true, "paths": ["ui/*"], "test_targeted": "ui {tests}"}'
mkdir -p ui; echo 'test("home")' >ui/home.test.ts; echo 1 >"$OUT/one.rc"; echo 1 >"$OUT/ui.rc"
out=$(gate tests); is 3 $? "both red: $out"; has 'ui ui/home.test.ts' "$(cat "$LOG")" 'a new one is seen failing, whatever else fails'
echo '// 1' >>src/a.ts; : >"$LOG"; out=$(gate tests); hasnt 'ui ui' "$(cat "$LOG")" 'not again while unit tests fail'; has 'FINAL_TESTS: not run (they failed last time' "$out" 'and it says why'
echo 'test("more")' >>ui/home.test.ts; : >"$LOG"; gate tests >/dev/null; has 'ui ui/home.test.ts' "$(cat "$LOG")" 'its own file changed: again'
echo 'src/a.ts(1,1): error: Build failed' >"$OUT/ui"; echo '// built' >>ui/home.test.ts; gate tests >/dev/null; : >"$LOG"; gate tests >/dev/null; rm "$OUT/ui"
echo 0 >"$OUT/one.rc"; echo '// 2' >>src/a.ts; : >"$LOG"; out=$(gate tests); is 3 $? 'the others pass'; has 'ui ui/home.test.ts' "$(cat "$LOG")" 'one that failed runs then'; has 'FINAL_TESTS: failed' "$out" 'and still counts'
echo 0 >"$OUT/ui.rc"; echo '// 3' >>src/a.ts; : >"$LOG"; out=$(gate tests); is 0 $? "green: $out"; has 'ui ui/home.test.ts' "$(cat "$LOG")" 'until it passes'
echo '// 4' >>src/a.ts; : >"$LOG"; out=$(gate tests); hasnt 'ui ui' "$(cat "$LOG")" 'not after that, whatever the code does'; has 'the final step runs them all' "$out" 'says where it is checked'
: >"$LOG"; gate targeted >/dev/null; hasnt 'ui ui' "$(cat "$LOG")" 'nor in the verifier'"'"'s targeted run'
echo 'x' >ui/helper.ts; : >"$LOG"; gate tests >/dev/null; has 'ui ui/helper.ts ui/home.test.ts' "$(cat "$LOG")" 'one more file'
echo 'y' >ui/helper.ts; : >"$LOG"; gate tests >/dev/null; has 'ui ui/helper.ts' "$(cat "$LOG")" 'a helper counts as their own file'
git checkout -q src/a.ts; git add -A; git commit -qm ui; : >"$LOG"; gate full --final >/dev/null; has 'ui run' "$(cat "$LOG")" 'the final step runs the whole suite'
git rm -rqf ui; git commit -qm 'no ui'; rm -f "$OUT/one.rc" "$OUT/ui.rc"

# --- final ------------------------------------------------------------------------------------------------------------
settings .; out=$(gate final); is 0 $? 'final'; is 'ui run' "$(cat "$LOG")" 'only the final suites'
fresh; echo x >x; out=$(gate final); is 6 $? 'final on uncommitted files'; is '' "$(cat "$LOG")" 'runs nothing'; rm x

# --- turned off ---------------------------------------------------------------------------------------------------------
settings '.mutation = false | .commands.mutation = "mutate --files" | .mutation_min = 70'
: >"$LOG"; out=$(gate full); is 0 $? "mutation off: $out"; hasnt MUTATION "$out" 'a full run says nothing about it'; hasnt mutate "$(cat "$LOG")" 'nor starts it'
has 'MUTATION: none ("mutation": false' "$(gate mutation)" 'asked for it, the gate says why there is none'
# --- mutation -----------------------------------------------------------------------------------------------------------
settings '.commands.mutation = "mutate --files" | .mutation_min = 70'
cat >"$OUT/mutate" <<'S'
[Survived] ConditionalExpression
src/a.ts:2:7
-     if (a > 1) {
+     if (true) {
Tests ran:
[Killed] x
File      |  total | covered | # killed | # timeout | # survived | # no cov | # errors |
All files |  75.00 |   75.00 |        5 |         1 |          2 |        0 |        0 |
S
out=$(gate full); is 0 $? "mutation: $out"; has 'MUTATION: 75.00%' "$out" 'its score'; has 'survived: src/a.ts:2:7 ConditionalExpression: if (a > 1) { → if (true) {' "$out" 'its survivors'
is 'ran ["src/a.ts"]' "$(ev '.checks.mutation | "\(.result) \(.files | tojson)"')" 'its files recorded'
: >"$LOG"; out=$(gate mutation); is '' "$(cat "$LOG")" 'not run again on this commit'; has 'MUTATION: 75.00%' "$out" 'the score kept'
echo 'export const n = 1' >src/0.ts; echo 'import "../src/0"' >test/0.test.ts; gate mutation >/dev/null; is '["src/a.ts","src/0.ts"]' "$(jq -c .checks.mutation.runs[0].files "$D/evidence/trees/$(jq -r .tree "$G/result.json").json")" 'a new file comes last'
git add -A; git commit -qm n; : >"$LOG"; out=$(gate mutation); is '' "$(cat "$LOG")" 'the same files in another order after the commit: not run again'; git rm -q src/0.ts test/0.test.ts; git commit -qm o
fresh; sed -i.bak 's/|        5 |         1 |          2 /|        1 |         0 |          3 /' "$OUT/mutate"; echo 1 >"$OUT/mutate.rc"; echo 'Final mutation score 25 under breaking threshold 50' >>"$OUT/mutate"
out=$(gate mutation); is 3 $? 'a low score'; has 'MUTATION: 25.00%, below mutation_min 70' "$out" 'is a failure'; is ran "$(ev .checks.mutation.result)" 'of a run that happened'
fresh; echo 'mutate: command not found: "node"' >"$OUT/mutate"; out=$(gate full); is 6 $? 'mutation testing that cannot run'
has 'MUTATION: not run (src/a.ts: mutate: command not found: "node")' "$out" 'with its reason'; is failed "$(ev .checks.mutation.result)" 'recorded'; has 'command not found' "$(ev .checks.mutation.reason)" 'with it'; is '[]' "$(ev '.checks.mutation.files | tojson')" 'covering nothing'
fresh; echo 1 >"$OUT/linter.rc"; : >"$LOG"; out=$(gate full); has 'MUTATION: not run yet' "$out" 'waits for the rest'; hasnt mutate "$(cat "$LOG")" 'really'; echo 0 >"$OUT/linter.rc"; echo 0 >"$OUT/mutate.rc"
# files named one by one, changed or not (mutation-review)
echo 'export const old = 1' >src/old.ts; git add -A; git commit -qm old; git update-ref refs/remotes/origin/main HEAD; : >"$LOG"
out=$(gate mutation); has 'MUTATION: skipped (no changed' "$out" 'nothing changed'
echo 'all fine' >"$OUT/mutate"; gate mutation src/old.ts >/dev/null; has 'src/old.ts' "$(cat "$LOG")" 'a file that did not change'; is '["src/old.ts"]' "$(ev '.checks.mutation.files | tojson')" 'and is recorded'
out=$(gate mutation README.md); has 'no source file among those' "$out" 'nothing it can mutate'
git update-ref refs/remotes/origin/main "$(git rev-list --max-parents=0 HEAD)"
fresh; echo 'all fine' >"$OUT/mutate"; out=$(gate mutation); is 0 $? 'a score nobody can read'; has 'MUTATION: unknown (no score' "$out" 'is said'
# muter: a file name, a line, an operator; build errors count for nothing; two runs are added up, not averaged
settings '.stack = "swift" | .src = ["src/*", "Pk/*"] | del(.coverage_file) | .commands.mutation = "muter run --files-to-mutate" | .mutation_packages = ["Pk"]'
echo s >src/A.swift; mkdir -p Pk; echo s >Pk/P.swift; echo x >Pk/Package.swift; printf 'executable: /usr/bin/swift\narguments:\n- test\n' >Pk/muter.conf.yml; git add -A; git commit -qm swift; : >"$LOG"
cat >"$OUT/muter" <<'S'
File            Applied Mutation Operator       Mutation Test Result
----            -------------------------       --------------------
A.swift:3   RelationalOperatorReplacement   mutant survived
A.swift:4   RelationalOperatorReplacement   mutant killed (test failure)
A.swift:5   RemoveSideEffects   build error
A.swift:6   RemoveSideEffects   mutant killed (time out)
Of the 4 mutants introduced into your code, your test suite killed 2.
Mutation Score of Test Suite: 66%
S
out=$(gate mutation); is 0 $? "muter: $out"; is 2 "$(grep -c '^muter run' "$LOG")" 'one run for the package, one for the rest'
has 'MUTATION: 66.67%' "$out" 'the score over both'; has 'survived: src/A.swift:3 RelationalOperatorReplacement' "$out" 'with the whole path'
fresh; echo "Muter wasn't able to discover any code it could mutation test." >"$OUT/muter"; echo 255 >"$OUT/muter.rc"; out=$(gate mutation); is 0 $? 'nothing to change'; has 'MUTATION: n/a' "$out" 'is no failure'

# only the mutants on changed lines: device-run says so in its output, and that proves nothing about the whole file
rm "$OUT/muter.rc"; settings '.stack = "swift" | .src = ["Pk/*"] | del(.coverage_file) | .commands.mutation = "muter run --files-to-mutate" | .mutation_packages = ["Pk"]'
cat >"$OUT/muter" <<'S'
device-run: 2 of 9 mutants on the changed lines
P.swift:3   RelationalOperatorReplacement   mutant survived
P.swift:4   RelationalOperatorReplacement   mutant killed (test failure)
Mutation Score of Test Suite: 50%
S
fresh; out=$(gate mutation); has 'MUTATION: 50.00% (changed lines)' "$out" 'a score of the changed lines'; is '["Pk/P.swift","Pk/Package.swift"] changed' "$(ev '.checks.mutation | "\(.files | tojson) \(.runs[0].lines)"')" 'recorded as such'
: >"$LOG"; gate mutation >/dev/null; is '' "$(cat "$LOG")" 'not run again'
cp "$OUT/muter" "$OUT/muter.was"; { echo 'device-run: mutant left out, it does not compile: Pk/P.swift:5 changed ... to ..<'; cat "$OUT/muter.was"; } >"$OUT/muter"
fresh; out=$(gate mutation); has 'MUTATION: 50.00%' "$out" 'the others have their score'; has 'not tested, the mutant does not compile: Pk/P.swift:5 changed ... to ..<' "$out" 'and it is named'
has 'not tested, the mutant does not compile' "$(gate mutation)" 'the next time too'
printf 'Muter has encountered an error: x\nThe build failed, sorry: error\n/x/P.swift:38:89: error: cannot convert value\n' >"$OUT/muter"; echo 1 >"$OUT/muter.rc"; fresh; out=$(gate mutation)
has 'not run (Pk/P.swift, Pk/Package.swift: a mutant does not compile, so none ran: P.swift: cannot convert value (line 38 of the tool'"'"'s temporary copy, not of your file))' "$out" 'says what, and that the line is not one of the project'; rm "$OUT/muter.rc"
echo 'Mutation Score of Test Suite: 0%' >"$OUT/muter"; echo 'P.swift:3   RelationalOperatorReplacement   mutant survived' >>"$OUT/muter"
out=$(gate mutation Pk/P.swift); has 'MUTATION: 0.00%' "$out" 'the file by name: run whole'; hasnt 'changed lines' "$out" 'and said so'
fresh; echo 'device-run: no mutants on the changed lines (muter found 9 in these files)' >"$OUT/muter"; out=$(gate mutation); is 0 $? 'none on the changed lines'
has 'MUTATION: n/a (no mutants on the changed lines)' "$out" 'is no failure'; is '["Pk/P.swift","Pk/Package.swift"]' "$(ev '.checks.mutation.files | tojson')" 'and the files are covered'

printf 'Mutation Score of Test Suite: 50%%\ndevice-run: no score: tests that do not belong to these files fail without any mutant:\n' >"$OUT/muter"; echo 1 >"$OUT/muter.rc"; fresh; out=$(gate mutation)
has 'tests outside these files fail without any mutant' "$out" 'a score that was taken back'; hasnt '50.00%' "$out" 'is not used'; rm "$OUT/muter.rc"

# --- Xcode: counts, failures and coverage come from the bundle -------------------------------------------------------------
settings '.stack = "swift" | .test += ["src/T/**"] | del(.coverage_file) | .commands = {test: "xcodebuild test -scheme A", lint: "linter --strict"}'
echo 'mkdir -p build/r.xcresult; echo "	$PWD/build/r.xcresult"' >"$OUT/xcodebuild.do"
cat >"$OUT/xcrun.do" <<'S'
case "$*" in
  *test-results*) printf '%s' '{"passedTests": 41, "failedTests": 1, "testFailures": [{"targetName": "ATests", "testIdentifierString": "CartTests/testAdd()", "failureText": "expected 2\ngot 3"}]}' ;;
  *--json*) sed "s|@|$PWD/|" <<'J' ;;
{"targets": [
  {"name": "A.app", "files": [{"path": "@src/a.ts", "coveredLines": 40, "executableLines": 50}]},
  {"name": "Core", "files": [{"path": "@src/old.ts", "coveredLines": 8, "executableLines": 50}]},
  {"name": "CoreTests", "files": [{"path": "@src/old.ts", "coveredLines": 10, "executableLines": 50},
    {"path": "@src/T/x.swift", "coveredLines": 900, "executableLines": 900}, {"path": "@test/a.test.ts", "coveredLines": 900, "executableLines": 900},
    {"path": "@build/checkouts/B.swift", "coveredLines": 900, "executableLines": 900}]},
  {"name": "Other", "files": [{"path": "/elsewhere/src/c.swift", "coveredLines": 900, "executableLines": 900}]}]}
J
esac
S
out=$(gate full); is 3 $? "Xcode: $out"; has 'TESTS: passed (41 tests)' "$out" 'the count'; has 'COVERAGE: 50.00%, below coverage_min 80 (2 source files)' "$out" 'coverage of the sources, each once, not of the tests'
fresh; settings_now=$(cat .claude/paths.json); jq 'del(.coverage_min) | .coverage_mins = {"src/": 90, "src/none": 90}' <<<"$settings_now" >.claude/paths.json; git commit -qam mins
out=$(gate full); has 'COVERAGE src/none: unknown' "$out" 'a folder the report does not have'; has 'blocked: coverage of src/none' "$out" 'is no pass'; has 'COVERAGE src: 50.00%, below its minimum 90 (2 source files)' "$out" 'its own minimum'
printf '%s\n' "$settings_now" >.claude/paths.json; git commit -qam 'mins off'
sed -i.bak 's/"passedTests": 41, "failedTests": 1/"passedTests": 0, "failedTests": 0/' "$OUT/xcrun.do"; fresh; out=$(gate full); has 'TESTS: failed (no test ran' "$out" 'nothing ran: no pass'
is failed "$(ev .checks.test.result)" 'and no proof'; hasnt 'TESTS: passed' "$(gate full)" 'so it is run again'
sed -i 's/"failedTests": 0/"skippedTests": 3/' "$OUT/xcrun.do" 2>/dev/null || sed -i '' 's/"failedTests": 0/"skippedTests": 3/' "$OUT/xcrun.do"; fresh; out=$(gate full); has 'TESTS: passed (0 passed: all were skipped)' "$out" 'skipped tests are there, and meant to be skipped'
mv "$OUT/xcrun.do.bak" "$OUT/xcrun.do"
# what the command names has to be in the run: xcodebuild says nothing about a name it does not know
mkdir -p t; printf '#if os(iOS)\nstruct PhoneTests {}\n#endif\n' >t/P.swift; echo 'struct GoneTests {}' >t/G.swift
cp "$OUT/xcrun.do" "$tmp/xcrun.keep"; cat >"$OUT/xcrun.do" <<'S'
case "$*" in *test-results\ tests*) printf '%s' '{"testNodes": [{"nodeType": "Test Plan", "name": "A", "children": [{"nodeType": "Unit test bundle", "name": "ATests", "children": [
  {"nodeType": "Test Suite", "name": "The cart", "children": [{"nodeType": "Test Case", "name": "adds", "nodeIdentifier": "CartTests/adds()"}, {"nodeType": "Test Case", "name": "x", "nodeIdentifier": "OldTests/testX()"}]}]}]}]}' ;;
*) . "$OUT/xcrun.real" ;; esac
S
cp "$tmp/xcrun.keep" "$OUT/xcrun.real"
missing() { "$shell" -c 'W=(); . "$1/words-lib.sh"; . "$1/tests-lib.sh"; not_run "$2" build/r.xcresult' - "$T" "$1" | tr '\t\n' ' |'; }
is '' "$(missing "xcodebuild test {destinations} -only-testing:ATests -only-testing:ATests/CartTests '-only-testing:ATests/CartTests/adds()' -only-testing ATests/OldTests/testX")" 'a target, a class, a function, an old test without its ()'
is 'missing ATests/CartTests/removes|missing BTests|missing ATests/GoneTests|elsewhere ATests/PhoneTests|' "$(missing 'xcodebuild test -only-testing:ATests/CartTests/removes -only-testing:BTests -only-testing:ATests/GoneTests -only-testing:ATests/PhoneTests')" 'wrong names, and a class for another platform'
printf 'import Testing\n#if os(iOS)\n#endif\nstruct NewTests {\n  @Test func adds() {}\n}\n' >t/N.swift
is 'missing ATests/NewTests/adds|elsewhere ATests/NewTests/adds()|' "$(missing "xcodebuild test -only-testing:ATests/NewTests/adds '-only-testing:ATests/NewTests/adds()'")" 'without its () no platform finds it'
is 'missing ATests/NoTests|' "$(missing '"/x y/device-run" test_targeted ATests/CartTests ATests/NoTests')" 'the ids device-run is given'
counted() { printf '%b' "$1" >"$tmp/count"; "$shell" -c '. "$1/tests-lib.sh"; count "$2" ""' - "$T" "$tmp/count"; }
is ' (12 tests)| (0 tests)| (0 tests)| (0 passed: all were skipped)||' "$(for l in "Executed 2 tests, with 0 failures\nExecuted 5 tests, with 0 failures (0 unexpected)\n✔ Test run with 7 tests in 2 suites passed after 0.1 seconds." "warning: No matching test cases were run\nExecuted 0 tests, with 0 failures" "✔ Test run with 0 tests in 0 suites passed" " 0 pass\n 3 skip" "all good"; do printf '%s|' "$(counted "$l")"; done)" 'swift test, and a run that skips all'
settings_now=$(cat .claude/paths.json)
jq '.commands.test = "xcodebuild test -scheme A -only-testing:ATests/CartTests -only-testing:ATests/NobodyTests -only-testing:ATests/PhoneTests"' <<<"$settings_now" >.claude/paths.json; git add -A; git commit -qm named
out=$(gate full); has 'no test of them ran' "$out" 'is a failure'; has '
  ATests/NobodyTests
' "$out" 'that names it'; has 'not in this run, their files have a #if: ATests/PhoneTests' "$out" 'and only mentions the other platform'
printf '%s\n' "$settings_now" >.claude/paths.json; rm -r t; git add -A; git commit -qm 'names off'; mv "$OUT/xcrun.real" "$OUT/xcrun.do"
# a suite without -derivedDataPath: its bundle is in Xcode's own folder, beside those of other checkouts
xd="$HOME/Library/Developer/Xcode/DerivedData"; settings_now=$(cat .claude/paths.json); jq '.commands.test_suites = {mac: "xcodebuild test -scheme A -destination platform=macOS"}' <<<"$settings_now" >.claude/paths.json; git commit -qam mac
cat >"$OUT/xcodebuild.do" <<S
for i in "a $app/A.xcodeproj" "z $app/.claude/worktrees/w/A.xcodeproj" "y /else/A.xcodeproj"; do
  rm -rf "$xd/\${i%% *}"; mkdir -p "$xd/\${i%% *}/Logs/Test/T.xcresult"; echo "\${i%% *}" >"$xd/\${i%% *}/Logs/Test/T.xcresult/of"; printf '<key>WorkspacePath</key>\n\t<string>%s</string>\n' "\${i#* }" >"$xd/\${i%% *}/info.plist"
done
echo "Test case 'FixtureTests/x()' recorded an expected failure on 'My Mac - A (1)'"; echo "Test case 'StoreTests/failed()' passed on 'My Mac - A (1)' (0.1 seconds)"
echo "Test case 'FlowTests/line(_:)' failed on 'My Mac - A (1)' (0.2 seconds)"; echo '** TEST FAILED **'
S
cp "$OUT/xcrun.do" "$tmp/xcrun.keep"; echo 'echo "$*" >>"$LOG.x"; . "$OUT/xcrun.real"' >"$OUT/xcrun.do"; cp "$tmp/xcrun.keep" "$OUT/xcrun.real"; echo 65 >"$OUT/xcodebuild.rc"
out=$(gate full); has 'SUITE mac: failed' "$out" 'the suite fails'; has "/suite-mac.xcresult" "$(cat "$LOG.x")" 'this checkout has its bundle there, and it is read from a copy'; hasnt "DerivedData/a/" "$(cat "$LOG.x")" 'reading writes into a bundle, which a sandbox forbids there'
is a "$(cat "$(sed -n 's/.*--path \([^ ]*\).*/\1/p' "$LOG.x" | tail -1)/of")" 'not the one of a worktree inside it, nor of another project'; hasnt 'result bundle: ' "$out" 'no agent may open it, so it is not named'
echo 'exit 1' >"$OUT/xcrun.real"; fresh; out=$(gate full); has "  Test case 'FlowTests/line(_:)' failed
" "$out" 'without a bundle, the tests that failed'; hasnt 'StoreTests/failed()' "$out" 'not one that passed'; hasnt 'expected failure' "$out" 'nor one that was meant to fail'
cp "$tmp/xcrun.keep" "$OUT/xcrun.do"; rm "$OUT/xcrun.real" "$OUT/xcodebuild.rc"; echo 'mkdir -p build/r.xcresult; echo "	$PWD/build/r.xcresult"' >"$OUT/xcodebuild.do"
printf '%s\n' "$settings_now" >.claude/paths.json; git commit -qam 'mac off'
fresh; echo 65 >"$OUT/xcodebuild.rc"; out=$(gate full); has '  ATests/CartTests/testAdd(): expected 2 got 3' "$out" 'the failure in one line'; echo 0 >"$OUT/xcodebuild.rc"

# --- one at a time, waiting, a run that was stopped --------------------------------------------------------------------------
settings '.commands.test_suites.e2e.paths = ["src/*"]'; echo 'sleep 3' >"$OUT/linter.do"; gate targeted >"$tmp/first" & sleep 1.5
out=$(gate targeted); is 4 $? 'a second one'; has 'running on feat/1-a already' "$out" 'is refused'
out=$(TDD_GATE_WAIT=1 gate wait); is 4 $? 'still going'; has 'wait again' "$out" 'says so'
: >"$G/beat"; out=$(gate wait); is 0 $? 'wait, even when a beat cannot be read'; wait; is "$out" "$(cat "$tmp/first")" 'the same summary'
fresh; echo 'sleep 30' >"$OUT/linter.do"; ("$shell" "$T/gate" targeted >/dev/null 2>&1) & sleep 1.5; pkill -TERM -f "$T/gate targeted"; wait
out=$(gate wait); is 6 $? 'stopped'; has 'RESULT: blocked (stopped before it ended)' "$out" 'is not a pass'
jq '.state = "running"' "$G/result.json" >"$tmp/r"; cp "$tmp/r" "$G/result.json"; echo 1 >"$G/beat"; out=$(gate wait); is 6 $? 'killed outright'; has 'was stopped before it ended' "$out" 'noticed by its silence'
rm "$OUT/linter.do"; out=$(gate targeted); is 0 $? 'and the next one runs'
# a check that never ends
settings '.check_limit = 2'; echo 'sleep 43' >"$OUT/linter.do"
out=$(TDD_LIMIT_TICK=1 gate full); is 6 $? "a check that hangs: $out"; has 'LINT: not run (lint was stopped: still running after 2 minutes' "$out" 'says so'; has 'RESULT: blocked (lint could not run' "$out" 'and it is no failure of the code'
pgrep -f 'sleep 43' >/dev/null && ko 'what it started still runs' || ok; rm "$OUT/linter.do"
limit() { common="$app/.git" cfg_json=$2 "$shell" -c '. "$1/lock-lib.sh"; . "$1/run-lib.sh"; run_limit "$2"' - "$T" "$1"; }
cp "$D/gate-log.jsonl" "$tmp/gl"; printf '%s\n' '{"gate":"mutation","result":"passed","seconds":2207}' 'broken' '{"gate":"mutation","result":"blocked","seconds":9999}' '{"gate":"test_suites:e2e","result":"passed","seconds":30}' >"$D/gate-log.jsonl"
is '74 30 120 9' "$(limit mutation:1 '{}') $(limit suite:e2e '{}') $(limit coverage '{}') $(limit mutation '{"check_limit": 9}')" 'twice the longest pass, at least 30, two hours when none is known, or the setting'
cp "$tmp/gl" "$D/gate-log.jsonl"
for bad in "" all "full now" "targeted src" "plan" "step"; do
  # shellcheck disable=SC2086  # words
  gate $bad >/dev/null; is 2 $? "usage: $bad"
done

# --- gate tests: for the agents at work, apart from the verifier's own result ---------------------------------------------------
settings .; gate targeted >/dev/null; cp "$G/result.json" "$tmp/r"; fresh
out=$(gate tests); is 0 $? "tests: $out"; is 'one test/a.test.ts|e2e run' "$(paste -sd '|' - <"$LOG")" 'the tests and their suite, no lint'
has 'SELECTED: test/a.test.ts' "$out" 'names them'; : >"$LOG"; out2=$(gate targeted)
is 'linter --strict|formatter --check' "$(paste -sd '|' - <"$LOG")" 'what passed on these files is not run again'; has 'TESTS: passed on these files already' "$out2" 'and it says so'
cp "$tmp/r" "$G/result.json"; echo '//' >>src/a.ts; : >"$LOG"; gate targeted >/dev/null; has 'one test/a.test.ts' "$(cat "$LOG")" 'one more line, and it runs'; git checkout -q src/a.ts; cp "$tmp/r" "$G/result.json"; gate tests >/dev/null; cmp -s "$tmp/r" "$G/result.json" && ok || ko 'the result of the verify was touched'
has 'TESTS: passed on these files already' "$(gate wait tests)" 'its own wait'
fresh
echo 1 >"$OUT/one.rc"; echo 'a.test.ts:3 error: expected 2 got 3' >"$OUT/one"; out=$(gate tests); is 3 $? 'a failure'; has 'expected 2 got 3' "$out" 'with its reason'; has 'SUITE e2e' "$out" 'the rest still runs'
# --kept: the same files give the same reds, so the reviewer reads them without another run
: >"$LOG"; k=$(gate tests --kept); is 3 $? 'a red run is kept'; is '' "$(cat "$LOG")" 'nothing runs'; is "KEPT: no file changed since this run
$out" "$k" 'its summary, word for word'; is '' "$(gate plan tests --kept)" 'nothing has to leave the sandbox either'
: >"$LOG"; gate tests >/dev/null; has 'one test/a.test.ts' "$(cat "$LOG")" 'without the word, a failure runs again'
echo '// more' >>test/a.test.ts; : >"$LOG"; k=$(gate tests --kept); is 3 $? 'after a change'; hasnt KEPT "$k" 'it is run'; has 'one test/a.test.ts' "$(cat "$LOG")" 'as always'; git checkout -q test/a.test.ts
gate targeted --kept >/dev/null; is 2 $? 'only for gate tests'
echo 'Testing cancelled because the build failed.' >>"$OUT/one"; : >"$LOG"; out=$(gate tests); has 'the code does not build' "$out" 'code that does not build'; is 'one test/a.test.ts' "$(cat "$LOG")" 'is built once'
hasnt 'NOT BUILT' "$k" 'a failed check did run'; has 'NOT BUILT: ' "$out" 'code that does not build is no failing test'; has 'NOT BUILT: ' "$(gate tests --kept)" 'and the reviewer is told too'
built() { printf '%b' "$1" >"$tmp/built"; "$shell" -c '. "$1/tests-lib.sh"; if unbuilt "$2"; then echo no; else echo yes; fi' - "$T" "$tmp/built"; }
while IFS='|' read -r want line; do is "$want" "$(built "$line")" "built? $line"; done <<'L'
no|/p/PackTests.swift:9:13: error: cannot find 'PackIdentifier' in scope
no|Testing failed:\n\tTesting cancelled because the build failed.
no|** BUILD FAILED **
no|Failed to load "test/cart_test.dart": Compilation failed for testPath=/p/test/cart_test.dart
no|error: Cannot find module '../src/cart' from '/p/test/cart.test.ts'
no|SyntaxError: Export named 'total' not found in module '/p/src/cart.ts'.
no|Error: Failed to resolve import "../src/cart" from "test/cart.test.ts"
yes|/p/PackTests.swift:9: error: -[AppTests.PackTests testId] : XCTAssertEqual failed: ("-1") is not equal to ("3")
yes|Test id() recorded an issue at PackTests.swift:9:5: Expectation failed: (id -> -1) == 3
yes|/p/PackTests.swift:9:5: error: Expectation failed: (id -> -1) == 3
yes|** TEST FAILED **
yes|  Expected: <3>\n  Actual: <-1>
yes|error: expect(received).toBe(expected)
yes|(fail) says "Cannot find module" when the file is gone
L
rm "$OUT/one" "$OUT/one.rc"; echo 'export const z = 1' >src/zz.ts; out=$(gate tests); is 0 $? 'a gap is no failure here'; has 'GAP src/zz.ts' "$out" 'but it is named'; rm src/zz.ts
echo 'sleep 3' >"$OUT/one.do"; gate tests >/dev/null & sleep 1.5
out=$(gate tests); is 4 $? 'two writers at once'; has 'wait tests, then run this again' "$out" 'the second one waits and runs after it'; wait; rm "$OUT/one.do"

# --- what leaves the sandbox: device-run's runs, and exactly what the person's settings exclude ---------------------------------
export TDD_OUTSIDE=1; settings '.stack = "swift" | del(.coverage_file, .coverage_min) | .commands = {test: "xcodebuild test -scheme A", lint: "linter --strict", format_check: "formatter --check", test_suites: {pk: "e2e run"}}'
is '' "$(gate plan full)" 'nothing excluded: nothing leaves'
echo '{"sandbox": {"excludedCommands": ["xcodebuild *", "linter --strict", "formatter"]}}' >"$HOME/.claude/settings.json"
is 'gate step lint|gate step test' "$(gate plan full | paste -sd '|' -)" 'a prefix with *, else the whole command'
settings '.stack = "swift" | del(.coverage_file) | .devices = ["iPhone 17"] | .commands = {test: "xcodebuild test {destinations}", lint: "linter --strict", mutation: "muter run --files-to-mutate"}'
echo s >src/B.swift; git add -A; git commit -qm b
is "gate step lint|device-run --timeout 120 test|device-run --timeout 120 mutation --changed src/A.swift src/B.swift|" "$(gate plan full | grep -v Pk | paste -sd '|' -)|" 'with a pool of simulators'
is 'device-run --timeout 120 mutation src/B.swift' "$(gate plan mutation src/B.swift)" 'one named file'
cp .claude/paths.json "$tmp/pool.json"; jq 'del(.devices)' "$tmp/pool.json" >.claude/paths.json; cp "$HOME/.claude/settings.json" "$tmp/s.json"
echo '{"sandbox": {"excludedCommands": ["muter run *"]}}' >"$HOME/.claude/settings.json"
is 'gate step mutation:1 src/B.swift' "$(gate plan mutation src/B.swift)" 'one named file, muter on its own'
: >"$LOG"; (TDD_OUTSIDE_RUN=1 "$shell" "$T/gate" step mutation:1 src/B.swift >/dev/null 2>&1); is 'muter run --files-to-mutate src/B.swift' "$(cat "$LOG")" 'and the step runs on that file'
cp "$tmp/pool.json" .claude/paths.json; cp "$tmp/s.json" "$HOME/.claude/settings.json"
guard() {   # guard ROLE COMMAND : outside, as hooks run
  jq -cn --arg a "$1" --arg c "$2" --arg d "$app" --arg s "s$RANDOM$RANDOM" '{agent_type: $a, agent_id: "x", session_id: $s, tool_use_id: "t", tool_name: "Bash", tool_input: {command: $c}, cwd: $d}' \
    | CLAUDE_PROJECT_DIR="$app" "$shell" "$T/guard.sh" 2>&1
}
settings '.stack = "swift" | del(.coverage_file) | .commands = {test: "unit-tests", lint: "linter --strict"}'
echo 'echo "outside=${TDD_OUTSIDE_RUN:-0}" >>"$LOG"' >"$OUT/linter.do"; cp "$OUT/linter.do" "$OUT/unit-tests.do"
out=$(guard verifier "\"$T/gate\" full"); is 0 $? "the guard lets the verifier: $out"
gate full >/dev/null; is 'linter --strict|outside=1|unit-tests|outside=0' "$(sed 's/ $//' "$LOG" | paste -sd '|' -)" 'only the excluded command ran outside'
guard verifier "\"$T/gate\" full" >/dev/null; sleep 1; fresh; echo 'sleep 2' >"$OUT/linter.do"; gate full >/dev/null; for _ in 1 2 3 4 5; do [ -n "$(ls "$D/outside" 2>/dev/null)" ] || break; sleep 1; done
is '' "$(ls "$D/outside")" 'nothing stays behind'
(TDD_OUTSIDE_RUN=1 "$shell" "$T/gate" step test >/dev/null 2>&1); [ $? -ne 0 ] && ok || ko 'a command the settings do not name never runs outside'
for a in test-writer test-reviewer implementer refactorer; do for c in tests 'wait tests'; do guard $a "\"$T/gate\" $c" >/dev/null; is 0 $? "$a runs gate $c"; done; done
guard test-reviewer "\"$T/gate\" tests --kept" >/dev/null; is 0 $? 'the reviewer may take the kept result'
guard test-writer "\"$T/gate\" tests --kept" >/dev/null; is 2 $? 'whoever changes files runs them'
guard verifier "\"$T/gate\" tests" >/dev/null; is 2 $? 'not the verifier: it proves nothing'
for a in test-writer implementer code-reviewer committer orchestrator; do guard $a "\"$T/gate\" full" >/dev/null; is 2 $? "not for $a"; done
for bad in 'plan full' 'step lint' '' 'full now' 'targeted --base x'; do guard verifier "\"$T/gate\" $bad" >/dev/null; is 2 $? "the guard refuses gate $bad"; done
guard verifier "\"$T/gate\" wait" >/dev/null; is 0 $? 'gate wait'

echo "gate tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
