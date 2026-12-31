#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/code-audit (code_audit.py) and mutation-files --runs FILE...
# Usage: tests/code-audit.test.sh [bash-binary]
# shellcheck disable=SC2015,SC2016  # ok||ko checks; source code in single quotes
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
T=$(cd "$here/../plugins/tdd-team/scripts" && pwd -P)
shell=${1:-bash}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/code-audit-test.XXXXXX"); tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home"
mkdir -p "$HOME"
pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
is() { [ "$1" = "$2" ] && ok || ko "$3: expected '$1', got '$2'"; }
has() { case "$2" in *"$1"*) ok ;; *) ko "$3: lacks '$1' in:
$2" ;; esac; }
hasnt() { case "$2" in *"$1"*) ko "$3: has '$1' in:
$2" ;; *) ok ;; esac; }
a() { "$shell" "$T/code-audit" "$@" 2>&1; }
project() { mkdir -p "$tmp/$1/.claude" && cd "$tmp/$1" && git init -q -b main . || exit 1; cat >.claude/paths.json; }
file() { mkdir -p "$(dirname "$1")"; cat >"$1"; }

# --- TypeScript: layers by folder, imports by path -----------------------------------------------
project ts <<<'{"stack":"typescript","src":["src/*"],"test":["test/*"],"commands":{"mutation":"bunx stryker run --mutate"}}'
file src/features/cart/domain/cart.ts <<<"import axios from 'axios'
import { row } from '../data/row'
import { money } from '@/core/money'
export function total(a: number) { if (a > 1 && a < 5) return money(a); return row(a) }"
file src/features/cart/data/row.ts <<<"import type { Cart } from '../domain/cart'
export function row(a: number) { return a > 0 ? a : 0 }"
file src/features/shop/presentation/page.tsx <<<"import { total } from '../../cart/domain/cart'
import { row } from '../../cart/data/row'
let visits = 0
export default function Page() { items.forEach(async (i) => { await save(i) }); return total(visits) }
function neverCalled() { return 1 }
export function onlyTested() { return 2 }
export function fromSettings() { return 3 }
const table = { hook() { return 4 } }"
file src/core/money.ts <<<"export const money = (a: number) => a"
file test/page.test.ts <<<"test('x', () => { expect(onlyTested()).toBe(2) })"
file app.json <<<'{"handler": "fromSettings"}'
git add -A; git commit -qm seed; git update-ref refs/remotes/origin/main HEAD
out=$(a architecture); is 0 $? 'architecture'
has 'MODULE src/features/cart/domain/cart.ts:1 domain imports axios' "$out" 'a module the domain may not have'
has 'LAYER src/features/cart/domain/cart.ts:2 domain uses row from data' "$out" 'the wrong way'
has 'src/features/shop/presentation/page.tsx:2 presentation uses row from data' "$out" 'presentation on data'
is 2 "$(grep -c '^LAYER' <<<"$out")" 'and nothing else: domain, core and own layer are fine'
is 1 "$(a architecture src/features/shop | grep -c '^LAYER')" 'one folder'
out=$(a concurrency); has 'SHARED src/features/shop/presentation/page.tsx:3 visits' "$out" 'a module variable'; has 'FOREACH src/features/shop/presentation/page.tsx:4' "$out" 'async forEach'
out=$(a dead-code)
has 'DEAD src/features/shop/presentation/page.tsx:5 neverCalled' "$out" 'nothing refers to it'
has 'TESTONLY src/features/shop/presentation/page.tsx:6 onlyTested' "$out" 'only tests do'
for x in Page fromSettings hook total row; do hasnt " $x" "$(grep -E '^(DEAD|MAYBE|TESTONLY)' <<<"$out")" "used, exported by default or named in a setting: $x"; done
out=$(a mutation); is 'NEVER src/features/cart/domain/cart.ts (2 decisions, tests)' "$(head -1 <<<"$out")" 'mutation: most decisions first'
hasnt money "$out" 'nothing to decide, nothing to mutate'
mkdir -p .git/tdd-team/evidence; echo '{"checks":{"mutation":{"files":["src/features/cart/domain/cart.ts"]}}}' >.git/tdd-team/evidence/a.json; echo '{}' >.git/tdd-team/evidence/b.json; echo x >.git/tdd-team/evidence/c.json
hasnt cart.ts "$(a mutation)" 'covered by a recorded run'
E='{"checks":{"mutation":{"files":["src/features/cart/domain/cart.ts"],"runs":[{"files":["src/features/cart/domain/cart.ts"],"lines":"changed"}]}}}'
echo "$E" >.git/tdd-team/evidence/a.json; has cart.ts "$(a mutation)" 'a run on its changed lines does not cover it'
jq -c '.checks.mutation.runs += [{files: ["src/features/cart/domain/cart.ts"]}]' <<<"$E" >.git/tdd-team/evidence/a.json; hasnt cart.ts "$(a mutation)" 'one on the whole file as well does'
out=$("$shell" "$T/mutation-files" --runs src/features/cart/data/row.ts src/core/money.ts); has 'device-run" mutation src/' "$out" '--runs with files that did not change'
"$shell" "$T/mutation-files" --runs nope.ts >/dev/null 2>&1; is 1 $? 'a file that is not there'
"$shell" "$T/mutation-files" src/core/money.ts >/dev/null 2>&1; is 2 $? 'files only with --runs'
jq 'del(.commands)' .claude/paths.json >x && mv x .claude/paths.json; has 'no mutation tool' "$(a mutation)" 'no tool'
echo 'function broken() { if (a) {' >src/broken.ts; out=$(a dead-code); is 1 $? 'a file it cannot follow'; has 'UNREAD src/broken.ts' "$out" 'is named'; rm src/broken.ts
a nope >/dev/null; is 2 $? 'usage'; a architecture --x >/dev/null; is 2 $? 'no options'
[ ! -e "$T/__pycache__" ] && ok || ko 'nothing is written into the plugin'

# --- Swift: layers of its own, uses by type name --------------------------------------------------------
project swift <<<'{"stack":"swift","src":["App/*"],"test":["Tests/*"]}'
file App/Core/Hearts.swift <<<'import SwiftUI
struct Hearts { var left = 3; func lose() { Session.shared.log() } }
struct Orphan {}'
file App/Services/Session.swift <<<'import Foundation
final class Session: @unchecked Sendable {
  static var shared = Session()
  static let fine = 1
  static var computed: Int { 1 }
  @MainActor static var isolated = 2
  nonisolated(unsafe) var x = 1
  func log() { DispatchQueue.main.async { }; Task.detached { } }
  func unused() {}
}
@preconcurrency import Other
var global = 1'
file App/Features/HomeView.swift <<<'struct HomeView: View { let h = Hearts(); let s = Session.shared; var body: some View { Text("") } }
struct Bridge: UIViewRepresentable { func makeUIView() -> Int { 1 } }
extension Bridge { func helper() {} }
@main struct TheApp: App { let v = HomeView(); let b = Bridge() }'
file App.xcodeproj/project.pbxproj <<<'SWIFT_VERSION = 5.0;'
git add -A; git commit -qm seed
jq '.layers = {"base": {"paths": ["App/Core/*"], "without": ["SwiftUI"]}, "services": {"paths": ["App/Services/*"], "may_use": ["base"]}, "features": {"paths": ["App/Features/*"], "may_use": ["base", "services"]}}' .claude/paths.json >x && mv x .claude/paths.json
out=$(a architecture)
has 'MODULE App/Core/Hearts.swift:1 base imports SwiftUI' "$out" 'its own forbidden module'
has 'LAYER App/Core/Hearts.swift:2 base uses Session from services' "$out" 'its own layers'
is 1 "$(grep -c '^LAYER' <<<"$out")" 'and what may be used is fine'
jq '.layers.base.may_use = ["nope"]' .claude/paths.json >"$tmp/x"; cp .claude/paths.json "$tmp/keep"; cp "$tmp/x" .claude/paths.json
has 'layers must map' "$(a architecture)" 'a layer that does not exist'; cp "$tmp/keep" .claude/paths.json
out=$(a concurrency)
for x in 'MODE App.xcodeproj' 'UNCHECKED App/Services/Session.swift:2' 'SHARED App/Services/Session.swift:3 shared' 'UNSAFE App/Services/Session.swift:7' 'QUEUE App/Services/Session.swift:8 DispatchQueue' \
  'DETACHED App/Services/Session.swift:8' 'PRECONCURRENCY App/Services/Session.swift:11' 'SHARED App/Services/Session.swift:12 global'; do has "$x" "$out" 'concurrency'; done
is 2 "$(grep -c '^SHARED' <<<"$out")" 'constants, computed and isolated ones are fine'
out=$(a dead-code)
has 'DEAD App/Core/Hearts.swift:3 Orphan' "$out" 'a type'; has 'MAYBE App/Services/Session.swift:9 unused' "$out" 'its type conforms to something'
has 'MAYBE App/Features/HomeView.swift:2 makeUIView' "$out" 'a framework may call it'; hasnt TheApp "$out" '@main'; hasnt 'body' "$out" 'body'

project flat <<<'{"stack":"typescript","src":["src/*"],"test":["test/*"]}'
file src/a.ts <<<'export const a = 1'
has 'NOLAYERS' "$(a architecture)" 'no layer folders: said, not passed as fine'

# --- Dart -----------------------------------------------------------------------------------------------
project dart <<<'{"stack":"flutter","src":["lib/*"],"test":["test/*"]}'
echo 'name: shop' >pubspec.yaml
file lib/features/cart/domain/cart.dart <<<"import 'package:flutter/material.dart';
import 'package:shop/features/cart/data/row.dart';
class Cart { static int count = 0; static const max = 3; static int twice(int a) => a * 2; int unusedHere() => 1; @override String toText() => ''; }"
file lib/features/cart/data/row.dart <<<"import '../domain/cart.dart';
void run(List<int> l) { l.forEach((e) async { await go(e); }); Cart.twice(1); run(l); }"
out=$(a architecture); has 'domain imports flutter' "$out" 'Dart: a framework'; has 'domain uses row.dart from data' "$out" 'Dart: its own package'; is 1 "$(grep -c '^LAYER' <<<"$out")" 'Dart: data may use domain'
out=$(a concurrency); has 'SHARED lib/features/cart/domain/cart.dart:3 count' "$out" 'Dart: a static variable'; is 1 "$(grep -c '^SHARED' <<<"$out")" 'Dart: not constants, not methods'; has 'FOREACH lib/features/cart/data/row.dart:2' "$out" 'Dart: async forEach'
out=$(a dead-code); has 'DEAD lib/features/cart/domain/cart.dart:3 unusedHere' "$out" 'Dart: dead'; hasnt toText "$out" 'Dart: an override'

# --- dead code: words in texts, and stored properties ---------------------------------------------------
project words <<<'{"stack":"swift","src":["App/*"],"test":["Tests/*"]}'
file App/Shop.swift <<<'import SwiftUI
struct Shelf: Sendable {
  let fragile: Bool
  let label: String
  private var spare = 3
  static let grid = [1, 2]
  var summary: String { "x" }
  var watched = 1 { didSet { print(label) } }
  init(fragile: Bool, label: String) {
    self.fragile = fragile
    self.label = label
    if fragile { print("a") }
  }
  func rewind(by steps: Int) { }
}
final class Till {
  func named() { }
  private(set) var newest: String?
  var seen: String?
  var visits = 0
  var total = 0
  func go(_ other: Shelf) {
    let newest = compute()
    self.newest = newest
    print(newest)
    if let seen { print(seen) }
    visits += 1
    total += 1
    [1].forEach { spare in print(spare) }
    print("total: \(total)", other.label, other.summary)
  }
}
struct Row: Codable { let width: Int }
struct Plain: Equatable { let height: Int; let depth: Int }
protocol Priced { var price: Int { get } }
func start(p: Priced) { let t = Till(); t.go(Shelf(fragile: true, label: "l")); _ = Row(width: 1); _ = Plain(height: 1, depth: 2).depth; print(p.price); var s = Shelf(fragile: true, label: "l"); s.watched = 2 }
struct Screen: View { @State private var on = false; @State private var off = false
  var body: some View { Toggle(isOn: $on) { Text("rewind when the shelf is full") } } }
@main struct TheApp: App { let s = Screen(); func x() { start(p: s) } }'
file Tests/ShopTests.swift <<<'@Test("spare and grid") func shelf() { #expect(Shelf.grid == [1, 2]); Shelf(fragile: false, label: "").rewind(by: 1) }'
file App/hints.json <<<'{"hint": "named after the shelf"}'
git add -A; out=$(a dead-code)
has 'SETONLY App/Shop.swift:3 fragile' "$out" 'set in init, and only the parameter of that name is read'
has 'SETONLY App/Shop.swift:18 newest' "$out" 'a local of the same name is read, not the property'
has 'SETONLY App/Shop.swift:20 visits' "$out" 'adding to it does not read it'
has 'DEAD App/Shop.swift:5 spare' "$out" 'a closure parameter of the same name is not a use, nor is a text in a test'
has 'DEAD App/Shop.swift:37 off' "$out" 'a second property on the line'
has 'TESTONLY App/Shop.swift:6 grid' "$out" 'a stored property only tests read'
has 'TESTONLY App/Shop.swift:14 rewind, in a text: App/Shop.swift:38' "$out" 'a sentence does not make it used'
has 'NAMED App/Shop.swift:17 named, in a text: App/hints.json:1' "$out" 'a word in a file: said, with its place'
has 'MAYBE App/Shop.swift:33 width' "$out" 'generated code reads a Codable type'; has 'MAYBE App/Shop.swift:34 height' "$out" 'and compares an Equatable one'
for x in label summary watched seen total depth price on body; do hasnt " $x" "$(grep -E '^(DEAD|MAYBE|NAMED|SETONLY|TESTONLY) ' <<<"$out" | sed 's/,.*//')" "in use: $x"; done
has 'SETONLY App/Shop.swift:19 seen' "$(sed -i.bak 's/if let seen { print(seen) }/seen("x")/; s/func named() { }/func named() { }; func seen(_ a: String) { print(a) }/; s/var seen: String?/var seen = ""/; s/visits += 1/seen = "y"/' App/Shop.swift; a dead-code; mv App/Shop.swift.bak App/Shop.swift)" 'calling a function of the same name does not read the property'
has 'NOTCHECKED enum cases, parameters, local variables' "$out" 'what it cannot see is said'
file App/Shop.swift <<<'@main struct TheApp { func go() { } }'; rm Tests/ShopTests.swift App/hints.json; git add -A
out=$(a dead-code Tests 2>&1; a dead-code App/Shop.swift); has NOTCHECKED "$out" 'also when little is left'
project props <<<'{"stack":"typescript","src":["src/*"],"test":["test/*"]}'
file src/till.ts <<<"class Till {
  private spare = 1
  private last = 0
  readonly kept = 2
  constructor(private readonly clock: number, private lost: number) { this.last = clock }
  tick() { this.last = 3; return this.kept + this.clock }
}
new Till(1, 2).tick()"
git add -A; out=$(a dead-code); has 'src/till.ts:2 spare' "$out" 'TypeScript: a field'; has 'SETONLY src/till.ts:3 last' "$out" 'TypeScript: set only'; hasnt ' kept' "$out" 'TypeScript: read through this'
project dprops <<<'{"stack":"flutter","src":["lib/*"],"test":["test/*"]}'
file lib/till.dart <<<"class Till {
  Till({required this.label, required this.lost});
  final String label;
  final int lost;
  int spare = 0;
  String show() => 'till \$label';
}
void main() { print(Till(label: 'a', lost: 1).show()); }"
git add -A; out=$(a dead-code); has 'SETONLY lib/till.dart:4 lost' "$out" 'Dart: only its constructor sets it'; has 'DEAD lib/till.dart:5 spare' "$out" 'Dart: never used'; hasnt ' label' "$out" 'Dart: read inside a string'

echo "code-audit: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
