#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/test-select: the impacted tests per stack, extra suites by paths,
# gaps for unmapped source, and the targeted command with its placeholders.
# Usage: tests/test-select.test.sh [bash-binary]
# shellcheck disable=SC2015,SC2016,SC2181  # ok||ko checks, literal $ in -c, exit codes read after $( )
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
sel="$repo/plugins/tdd-team/scripts/test-select"
shell=${1:-bash}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-select-test.XXXXXX")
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
hasnt() { case "$2" in *"$1"*) ko "$3: has '$1' in:
$2" ;; *) ok ;; esac; }
line() { grep -E "^$1" <<<"$2"; }

n=0
repo_for() {   # repo_for STACK PATHS_JSON : a fresh repo with an origin, on a work branch; cd into it
  n=$((n + 1))
  local o="$tmp/o$n.git" p="$tmp/p$n"
  git init -q --bare "$o"
  git init -q "$p"; cd "$p" || exit 1
  git checkout -q -b main
  mkdir -p .claude && printf '%s\n' "$2" >.claude/paths.json
}
seed() { git add -A && git commit -qm seed && git remote add origin "$1" 2>/dev/null; git push -q origin main 2>/dev/null
  git remote set-head origin main >/dev/null 2>&1; git fetch -q origin; git checkout -q -b feat/1-x; }
run() { "$shell" "$sel" "$@" 2>&1; }

# --- Flutter --------------------------------------------------------------------------------------
repo_for flutter '{"stack":"flutter","src":["lib/*"],"test":["test/*"],"docs":["README.md"],
 "commands":{"test":"flutter test","test_targeted":"flutter test --coverage {tests}",
 "test_suites":{"golden":{"command":"flutter test --tags golden","paths":["assets/goldens/*"]},"legacy":"zsh run.zsh"}}}'
mkdir -p lib/cart test/cart test/other assets/goldens
echo 'class Cart {}' >lib/cart/cart.dart
echo 'class Price {}' >lib/cart/price.dart
echo 'class Orphan {}' >lib/orphan.dart
echo "import 'package:shop/cart/cart.dart';" >test/cart/cart_test.dart
echo "import 'package:shop/cart/price.dart';" >test/other/checkout_test.dart
echo "import 'package:shop/other/thing.dart';" >test/other/unrelated_test.dart
echo '# readme' >README.md
seed "$tmp/o$n.git"
echo 'class Cart { int n = 0; }' >lib/cart/cart.dart
echo 'class Price { int c = 0; }' >lib/cart/price.dart
echo 'class Orphan { int x = 0; }' >lib/orphan.dart
echo '# more' >>README.md
echo 'png' >assets/goldens/a.png
out=$(run); code=$?
[ "$code" -eq 0 ] && ok || ko "flutter: exit $code: $out"
has 'TEST test/cart/cart_test.dart <- lib/cart/cart.dart (same name)' "$out" 'flutter same name'
has 'TEST test/other/checkout_test.dart <- lib/cart/price.dart (imports it)' "$out" 'flutter importer'
hasnt 'unrelated_test' "$out" 'flutter leaves unrelated tests out'
has 'GAP lib/orphan.dart (no test maps to it)' "$out" 'flutter gap'
has 'SKIP README.md' "$out" 'flutter docs skipped'
has 'SUITE golden <- assets/goldens/a.png (matches assets/goldens/*)' "$out" 'flutter suite by paths'
hasnt 'SUITE legacy' "$out" 'string-form suite has no paths: not selected by a change'
has 'COMMAND: flutter test --coverage test/cart/cart_test.dart test/other/checkout_test.dart' "$out" 'flutter {tests} expands to words'
has 'SUITES: golden' "$out" 'flutter suites line'
# a changed test file selects itself; an uncommitted change counts
git add -A && git commit -qm wip
echo '// more' >>test/other/unrelated_test.dart
out=$(run)
has 'TEST test/other/unrelated_test.dart <- test/other/unrelated_test.dart (changed test)' "$out" 'flutter changed test, uncommitted'

# nothing changed → no command at all, never "run everything"
git stash -q 2>/dev/null; git checkout -q main
out=$(run --base main)
has 'TESTS: none' "$out" 'no change: no tests'
has 'COMMAND: none' "$out" 'no change: no command'

# --- TypeScript -----------------------------------------------------------------------------------
repo_for typescript '{"stack":"typescript","src":["src/*"],"test":["test/*","src/*.test.ts"],
 "commands":{"test":"bun test","test_targeted":"bun test {tests}"}}'
mkdir -p src/menu test/menu
echo 'export const f = 1' >src/menu/filter.ts
echo 'export const g = 1' >src/menu/sort.ts
echo 'export const h = 1' >src/menu/lonely.ts
echo "import { f } from './filter'" >src/menu/filter.test.ts
echo "import { g } from '../../src/menu/sort'" >test/menu/list.test.ts
echo "import { z } from '../../src/menu/other'" >test/menu/other.test.ts
seed "$tmp/o$n.git"
for f in filter sort lonely; do echo 'export const y = 2' >>"src/menu/$f.ts"; done
out=$(run)
has 'TEST src/menu/filter.test.ts <- src/menu/filter.ts (same name)' "$out" 'ts same name'
has 'TEST test/menu/list.test.ts <- src/menu/sort.ts (imports it)' "$out" 'ts importer'
hasnt 'other.test.ts' "$out" 'ts leaves unrelated tests out'
has 'GAP src/menu/lonely.ts' "$out" 'ts gap'
has 'COMMAND: bun test src/menu/filter.test.ts test/menu/list.test.ts' "$out" 'ts command'
# a test id a command cannot take is a gap, never passed on
echo 'x' >'test/menu/sp ace.test.ts'
out=$(run); has 'GAP test/menu/sp ace.test.ts (test id' "$out" 'a path with a space is not passed to a command'
hasnt 'sp ace.test.ts test' "$out" 'nor in the command'

# --- Swift ----------------------------------------------------------------------------------------
repo_for swift '{"stack":"swift","src":["MyApp/*"],"test":["MyAppTests/*"],
 "commands":{"test":"xcodebuild test -scheme MyApp -destination '"'"'platform=iOS Simulator,name=iPhone 16'"'"' -quiet",
 "test_targeted":"xcodebuild test -scheme MyApp -destination '"'"'platform=iOS Simulator,name=iPhone 16'"'"' -only-testing:{tests} -quiet",
 "test_suites":{"shell":{"command":"zsh -f tools/x/tests/run.zsh","paths":["tools/x/*"]}}}}'
mkdir -p MyApp/Cart MyAppTests tools/x
printf 'struct Cart {\n  var n = 0\n}\n' >MyApp/Cart/Cart.swift
printf 'final class Pricing {\n}\n' >MyApp/Cart/Pricing.swift
printf 'enum Unused {}\n' >MyApp/Unused.swift
printf 'import XCTest\n@testable import MyApp\nfinal class CartTests: XCTestCase {\n}\n' >MyAppTests/CartTests.swift
printf 'import Testing\n@testable import MyApp\n@Suite struct CheckoutTests {\n  let p = Pricing()\n}\n' >MyAppTests/CheckoutTests.swift
printf 'echo hi\n' >tools/x/run.sh
seed "$tmp/o$n.git"
printf 'struct Cart {\n  var n = 1\n}\n' >MyApp/Cart/Cart.swift
printf 'final class Pricing {\n  var c = 0\n}\n' >MyApp/Cart/Pricing.swift
printf 'enum Unused { case a }\n' >MyApp/Unused.swift
printf 'echo hello\n' >tools/x/run.sh
out=$(run)
has 'TEST MyAppTests/CartTests <- MyApp/Cart/Cart.swift (tests Cart)' "$out" 'swift Type → TypeTests'
has 'TEST MyAppTests/CheckoutTests <- MyApp/Cart/Pricing.swift (uses Pricing)' "$out" 'swift test that uses the type'
has 'GAP MyApp/Unused.swift' "$out" 'swift gap'
has 'SUITE shell <- tools/x/run.sh (matches tools/x/*)' "$out" 'swift shell suite selected by paths'
has "COMMAND: xcodebuild test -scheme MyApp -destination 'platform=iOS Simulator,name=iPhone 16' -only-testing:MyAppTests/CartTests -only-testing:MyAppTests/CheckoutTests -quiet" "$out" 'swift -only-testing repeated per test, quotes kept'
# only the shell suite's paths changed: the suite, and no xcodebuild at all
git checkout -q -- MyApp
out=$(run)
has 'SUITES: shell' "$out" 'swift: suite only'
has 'COMMAND: none' "$out" 'swift: no simulator run for a shell-only change'
hasnt 'GAP tools' "$out" 'a suite path is not a gap'

# a test file for the Mac alone: the Mac suite runs it, never the simulator
jq '.commands.test_suites.mac = {"command": "xcodebuild test -scheme MyApp -destination platform=macOS", "paths": ["MyApp/*", "MyAppTests/*"]}' .claude/paths.json >p && mv p .claude/paths.json
printf '// why\n#if os(macOS)\nimport XCTest\nfinal class MacCartTests: XCTestCase {\n  #if DEBUG\n  let c = Cart()\n  #else\n  #endif\n}\n#endif\n' >MyAppTests/MacCartTests.swift
printf '#if os(macOS)\nimport XCTest\n#else\nimport XCTest\nfinal class BothTests: XCTestCase {}\n#endif\n' >MyAppTests/BothTests.swift
printf 'import XCTest\n#if os(macOS)\nlet x = 1\n#endif\nfinal class AfterTests: XCTestCase {}\n' >MyAppTests/AfterTests.swift
out=$(run)
has 'SKIP MyAppTests/MacCartTests.swift (Mac only: the suite mac runs it)' "$out" 'swift: Mac only'
has 'TEST MyAppTests/BothTests' "$out" 'with an #else it is not'; has 'TEST MyAppTests/AfterTests' "$out" 'nor with a test outside the block'
rm MyAppTests/BothTests.swift MyAppTests/AfterTests.swift; out=$(run); [ "$(grep '^COMMAND:' <<<"$out")" = 'COMMAND: none' ] && ok || ko "Mac only: no simulator run: $out"
printf 'struct Cart {\n  var n = 5\n}\n' >MyApp/Cart/Cart.swift; out=$(run); has 'TESTS: MyAppTests/CartTests' "$out" 'a source file selects its other tests'; hasnt 'TEST MyAppTests/MacCartTests' "$out" 'not that one'
has MyAppTests/MacCartTests "$(run --files MyApp/Cart/Cart.swift)" 'mutation testing on the Mac does'
cp .claude/paths.json "$tmp/keep.json"; jq '.commands.test_suites.mac.paths = ["Other/*"]' "$tmp/keep.json" >.claude/paths.json; has 'GAP MyAppTests/MacCartTests.swift (Mac only' "$(run)" 'no Mac suite for it'
jq '.commands.test_targeted |= sub("platform=[^\u0027]*"; "platform=macOS")' "$tmp/keep.json" >.claude/paths.json; has 'TEST MyAppTests/MacCartTests' "$(run)" 'a project that tests on the Mac'
git checkout -q -- .claude MyApp; rm MyAppTests/MacCartTests.swift

# --- placeholders and configuration ---------------------------------------------------------------
printf 'struct Cart {\n  var n = 2\n}\n' >MyApp/Cart/Cart.swift
jq '.commands.test_targeted = "swift test --filter '"'"'{tests:|}'"'"'"' .claude/paths.json >p && mv p .claude/paths.json
out=$(run); has "COMMAND: swift test --filter 'MyAppTests/CartTests'" "$out" 'join placeholder, one test'
printf 'final class Pricing {\n  var c = 9\n}\n' >MyApp/Cart/Pricing.swift
out=$(run); has "COMMAND: swift test --filter 'MyAppTests/CartTests|MyAppTests/CheckoutTests'" "$out" 'join placeholder, two tests'
jq '.devices = ["iPhone 16"]' .claude/paths.json >p && mv p .claude/paths.json
out=$(run); has "COMMAND: \"$repo/plugins/tdd-team/scripts/device-run\" test_targeted MyAppTests/CartTests MyAppTests/CheckoutTests" "$out" 'with a simulator pool the command goes through device-run'
jq 'del(.devices)' .claude/paths.json >p && mv p .claude/paths.json
jq 'del(.commands.test_targeted)' .claude/paths.json >p && mv p .claude/paths.json
out=$(run); has 'COMMAND: none (commands.test_targeted is not set: run commands.test)' "$out" 'no targeted command configured: say so'
has 'TESTS: MyAppTests/CartTests MyAppTests/CheckoutTests' "$out" 'tests still listed without a targeted command'
jq '.commands.test_targeted = "swift test"' .claude/paths.json >p && mv p .claude/paths.json
out=$(run); has 'COMMAND: none (commands.test_targeted has no {tests} placeholder)' "$out" 'template without placeholder'

# Swift ids come from the class, not the file name
printf 'final class Weird_Tests: XCTestCase {}\n' >'MyAppTests/We ird.swift'
out=$(run); has 'TEST MyAppTests/Weird_Tests <- MyAppTests/We ird.swift (changed test)' "$out" 'swift id from the class'

# --- Swift Testing: suites found by what they hold, not only by their name ---------------------------------------
repo_for swift '{"stack":"swift","src":["MyApp/*","Packages/Core/Sources/*"],"test":["MyAppTests/*","Packages/Core/Tests/*"],
 "commands":{"test":"xcodebuild test","test_targeted":"xcodebuild test -only-testing:{tests}"}}'
mkdir -p MyApp MyAppTests Packages/Core/Sources Packages/Core/Tests/CoreTests
echo 'struct Seed {}' >MyApp/Seed.swift
seed "$tmp/o$n.git"
printf 'import Testing\n\nstruct CartBehaviour {\n    @Test func adds() {}\n\n    struct Helper {}\n}\n' >MyAppTests/A.swift
printf 'import Testing\n\n@Suite("A class of prices", .serialized)\n@MainActor\nfinal class PriceRules {\n    struct Inner {\n        @Test func rounds() {}\n    }\n}\n' >MyAppTests/B.swift
printf 'import Testing\n\n#if os(iOS)\n    @Suite(.tags(.menu)) struct MenuChecks {\n        @Test func opens() {}\n    }\n#endif\n' >MyAppTests/C.swift
printf 'import Testing\n\nextension CartBehaviour {\n    @Test func removes() {}\n}\n' >MyAppTests/D.swift
printf 'import Testing\n\n@Test func totalIsZero() {}\n' >MyAppTests/E.swift
printf 'struct FakeStore {}\n\nextension XCTestCase {\n    func wait() {}\n}\n' >MyAppTests/F.swift
printf 'struct Sample {\n    let code = """\n    struct Hidden {\n        @Test func no() {}\n    }\n    """\n    // @Test in a comment\n}\n' >MyAppTests/G.swift
printf 'import Testing\n\n@Suite\nstruct SumRules {}\n' >Packages/Core/Tests/CoreTests/SumRules.swift
out=$(run)
has 'TEST MyAppTests/CartBehaviour <- MyAppTests/A.swift (changed test)' "$out" 'a type that holds @Test needs no @Suite and no Tests in its name'
has 'TEST MyAppTests/PriceRules <- MyAppTests/B.swift (changed test)' "$out" '@Suite on a line of its own; the outer type runs the nested ones'
hasnt '/Inner' "$out" 'a nested suite is not an id of its own'
hasnt '/Helper' "$out" 'nor is a nested helper'
has 'TEST MyAppTests/MenuChecks <- MyAppTests/C.swift (changed test)' "$out" 'indented inside #if'
hasnt 'SKIP MyAppTests/D.swift' "$out" 'an extension that holds @Test selects the type it extends'
has 'GAP MyAppTests/E.swift (its @Test functions are in no type: put them in a struct, so they can be run alone)' "$out" 'a free @Test function has no id a command can take'
has 'SKIP MyAppTests/F.swift (test helper' "$out" 'helpers stay helpers'
has 'SKIP MyAppTests/G.swift (test helper' "$out" '@Test in a string or a comment is no test'
has 'TEST CoreTests/SumRules <- Packages/Core/Tests/CoreTests/SumRules.swift (changed test)' "$out" 'a package test belongs to the target after Tests/'

# --- final suites: UI tests run last, never in a loop --------------------------------------------------------------
repo_for swift '{"stack":"swift","src":["MyApp/*"],"test":["MyAppTests/*","MyAppUITests/*"],
 "commands":{"test":"xcodebuild test -skip-testing:MyAppUITests","test_targeted":"xcodebuild test -only-testing:{tests}",
 "test_suites":{"ui":{"command":"xcodebuild test -only-testing:MyAppUITests","paths":["MyAppUITests/*"],"final":true}}}}'
mkdir -p MyApp MyAppTests MyAppUITests
echo 'struct Tab {}' >MyApp/Tab.swift
printf 'import XCTest\nfinal class TabTests: XCTestCase {}\n' >MyAppUITests/TabTests.swift
echo 'png' >MyAppUITests/a.png
seed "$tmp/o$n.git"
echo 'struct Tab { var n = 0 }' >MyApp/Tab.swift
out=$(run)
has 'GAP MyApp/Tab.swift (no test maps to it)' "$out" 'a UI test does not stand in for a unit test'
has 'TESTS: none' "$out" 'and is not selected by a source change'
hasnt 'FINAL_' "$out" 'no final test changed: no line about them'
printf 'import Testing\n@Suite struct FlowTests {}\n' >MyAppUITests/FlowTests.swift
printf 'import Testing\n@Suite struct TabRules { let t = Tab() }\n' >MyAppTests/TabRules.swift
echo 'png2' >MyAppUITests/a.png
out=$(run)
has 'TEST MyAppTests/TabRules' "$out" 'the unit test is selected'
has 'FINAL_TEST MyAppUITests/FlowTests <- MyAppUITests/FlowTests.swift (changed test of the final suite ui)' "$out" 'a changed UI test is listed apart'
hasnt 'SUITE ui' "$out" 'the whole final suite is never selected'
has 'SUITES: none' "$out" 'nor listed'
has 'TESTS: MyAppTests/TabRules' "$out" 'TESTS holds the unit tests only'
has 'COMMAND: xcodebuild test -only-testing:MyAppTests/TabRules' "$out" 'COMMAND too'
has 'FINAL_COMMAND: xcodebuild test -only-testing:MyAppUITests/FlowTests' "$out" 'the changed UI test has a command of its own'
hasnt 'TabTests' "$out" 'the other UI tests wait for the end'
jq '.devices = ["iPhone 17"]' .claude/paths.json >p && mv p .claude/paths.json
out=$(run); has "FINAL_COMMAND: \"$repo/plugins/tdd-team/scripts/device-run\" test_targeted MyAppUITests/FlowTests" "$out" 'on the branch simulators'
jq 'del(.devices, .commands.test_targeted)' .claude/paths.json >p && git show :.claude/paths.json >q; cp p .claude/paths.json
out=$(run); has 'FINAL_COMMAND: none (no targeted command: they run at the end)' "$out" 'never sent to the main command, which leaves them out'
cp q .claude/paths.json; rm p q
jq 'del(.devices) | .commands.test_suites.ui.final = false' .claude/paths.json >p && mv p .claude/paths.json
out=$(run); has 'SUITES: ui' "$out" 'not final: selected by its paths as before'; hasnt 'FINAL_' "$out" 'and nothing final'

repo_for typescript '{"stack":"typescript","src":["src/*"],"test":["test/*","e2e/*"],
 "commands":{"test":"bun test","test_targeted":"bun test {tests}"},
 "test_suites":{"e2e":{"command":"bunx playwright test","test_targeted":"bunx playwright test {tests}","paths":["e2e/*"],"final":true}}}'
mkdir -p src test e2e
echo 'export const f = 1' >src/menu.ts
echo "import { f } from '../src/menu'" >e2e/menu.test.ts
seed "$tmp/o$n.git"
echo 'export const f = 2' >src/menu.ts; echo '// more' >>e2e/menu.test.ts
out=$(run)
has 'GAP src/menu.ts' "$out" 'typescript: an end-to-end test closes no gap'
has 'FINAL_COMMAND: bunx playwright test e2e/menu.test.ts' "$out" 'a suite may name its own targeted command'
has $'\nCOMMAND: none' "$out" 'and nothing for the main runner'

# --files: the tests of given files, changed or not, for mutation testing
repo_for swift '{"stack":"swift","src":["MyApp/*"],"test":["MyAppTests/*"],"commands":{}}'
mkdir -p MyApp MyAppTests
printf 'extension Home {\n  struct Content {}\n}\n' >MyApp/Home.swift; printf '  struct Inner {}\n' >MyApp/Inner.swift; echo 'enum Alone {}' >MyApp/Alone.swift
printf 'import XCTest\nfinal class HomeTests: XCTestCase {}\n' >MyAppTests/HomeTests.swift
printf 'import XCTest\nfinal class HomeContentTests: XCTestCase {\n  let c = Home.Content()\n}\n' >MyAppTests/HomeContentTests.swift
printf 'import XCTest\nfinal class HUDTests: XCTestCase {\n  let c = HUD.Content()\n  let i = Inner()\n}\n' >MyAppTests/HUDTests.swift
seed "$tmp/o$n.git"
out=$(run --files MyApp/Home.swift); [ "$(sort <<<"$out" | paste -sd ' ' -)" = 'MyAppTests/HomeContentTests MyAppTests/HomeTests' ] && ok || ko "--files, by the types at the top: $out"
out=$(run --files MyApp/Inner.swift MyApp/Alone.swift); [ "$out" = MyAppTests/HUDTests ] && ok || ko "--files, only an indented type: $out"
out=$(run --files MyApp/Alone.swift); [ $? -eq 0 ] && [ -z "$out" ] && ok || ko "--files, no test: $out"
out=$(run --files); [ $? -eq 2 ] && ok || ko "--files without one: $out"

# usage and errors
out=$(run --bogus); [ $? -eq 2 ] && ok || ko "usage: $out"
out=$(run --base nope); [ $? -eq 1 ] && ok || ko "unknown base: $out"
has 'unknown base' "$out" 'unknown base says so'
out=$(cd "$tmp" && "$shell" "$sel" 2>&1); [ $? -eq 1 ] && ok || ko "outside git: $out"

echo "test-select tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
