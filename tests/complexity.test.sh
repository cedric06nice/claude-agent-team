#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/complexity and test-audit (both read source through code_scan.py).
# Usage: tests/complexity.test.sh [bash-binary]
# shellcheck disable=SC2015,SC2016  # ok||ko checks; source code in single quotes
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
T=$(cd "$here/../plugins/tdd-team/scripts" && pwd -P)
shell=${1:-bash}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/complexity-test.XXXXXX"); tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home" PYTHONDONTWRITEBYTECODE=1
mkdir -p "$HOME"
pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
is() { [ "$1" = "$2" ] && ok || ko "$3: expected '$1', got '$2'"; }
has() { case "$2" in *"$1"*) ok ;; *) ko "$3: lacks '$1' in:
$2" ;; esac; }
hasnt() { case "$2" in *"$1"*) ko "$3: has '$1' in:
$2" ;; *) ok ;; esac; }
scores() { python3 "$T/code_scan.py" "$1" 2>&1 | sed -E 's/^([0-9]+)[^ ]*'$'\t''[^'$'\t'']*'$'\t''(.*)$/\2=\1/' | paste -sd ' ' -; }

# --- what counts, per language ---------------------------------------------------------
cat >"$tmp/a.swift" <<'SRC'
struct V: View {
  let f: (Int) -> Void = { x in if x > 1 { go() } }
  var body: some View { VStack { if a > 1 { Text("a \(b ? "x" : "y")") } else if c { D() } }.move(for: a, if: b) }
  init(for x: Int, `case`: Int) { self.x = x }
  func go(while x: Int?) throws -> String? {
    guard let x, case .a = y, x > 1 && z else { return nil }   // if && || while
    func inner() { if a { } }
    enum L { case p, q }
    repeat { x += 1 } while x < 3
    do { try foo?.bar() } catch { }
    #if DEBUG
    #endif
    let r = #"raw " if \(no)"#; let t = """
      "quoted" { \(a ?? b)
      """
    return a ? b : c
  }
  var lookup: Int { switch self { case .a: 1
    case .b, .c: 2
    default: 3 } }
  var said: String { switch self { case .a: "a \(n)"
    case .b: "\(n) b \(m)"
    case .c: "\(n)"
    default: "" } }
  var worked: Int { switch self { case .a: if x { return 1 }; return 2
    case .b: return 2
    default: return 3 } }
}
SRC
is 'f=2 body=4 init=1 go=6 inner=2 lookup=2 said=2 worked=4' "$(scores "$tmp/a.swift")" 'Swift'
cat >"$tmp/a.dart" <<'SRC'
@immutable
class Cart<T> extends Base with M {
  const Cart({required this.a, this.b = const {}}) : c = a ?? 1, super(key: k);
  final Map<String, int> m = {'a': 1};
  String? name;
  int get total => a > 1 && b > 2 ? 1 : 2;
  @override
  Widget build(BuildContext context) {
    int local(int x) { if (x > 1) return 2; return x; }
    return Column(children: [if (a) Text("it's ${b ? 'x' : "y"}"), for (final i in l) Text('$i')]);
  }
  Future<void> load() async { try { await x(); } on E catch (e) { log(e); } list.forEach((e) { if (e) go(); }); }
  String label(K k) => switch (k) { K.a => 'a', K.b => 'b', _ => 'c' };
}
enum E { a, b; bool get x => this == a; }
SRC
is 'total=3 build=4 local=2 load=3 label=2 x=1' "$(scores "$tmp/a.dart")" 'Dart'
cat >"$tmp/a.tsx" <<'SRC'
import { a, b } from './x'
export type P = { a?: string }
const cfg = { a: 1, run: (x) => { if (x) go() } }
export const pick = (a: number) => a > 1 && a < 3 ? 'x' : 'y'
export default function App({ items }: Props): JSX.Element {
  const onClick = useCallback(() => { if (items) go() }, [])
  const handle = (e: Event) => { if (e && items) go() }
  const re = /[/"']\d{2}/.test(x)
  return <div onClick={handle}>Don't {items && <b>x</b>} {items?.length ?? 0}</div>
}
class A<T> extends B {
  get v(): Promise<{ a: string }> { return this.y ? a : b }
  static async m<T>(a: T): Promise<void> { for (const x of a) { promise.catch(() => {}) } }
}
const said = (k: K) => { switch (k) { case 1: return `a ${n}`
  case 2: return `${n} b ${m}`
  case 3: return `${n}`
  default: return '' } }
app.get('/', async (req, res) => { if (req) { res.send(`a ${req ? "}" : '{'} b`) } })
SRC
is 'run=2 pick=3 App=3 handle=3 v=2 m=2 said=2 (closure)=3' "$(scores "$tmp/a.tsx")" 'TypeScript'

# --- the branch's own functions ----------------------------------------------------------
fn() { printf 'export function %s(a: number) {\n' "$1"; local i; for ((i = 1; i < $2; i++)); do printf '  if (a > %s) go()\n' "$i"; done; printf '}\n'; }
git init -q -b main "$tmp/p" && cd "$tmp/p" || exit 1
mkdir -p .claude src test
echo '{"stack":"typescript","src":["src/*"],"test":["test/*","src/*.test.ts"]}' >.claude/paths.json
{ fn old 12; fn worse 9; fn untouched 20; fn fine 8; } >src/a.ts
fn moved 11 >src/b.ts
git add -A && git commit -qm seed && git update-ref refs/remotes/origin/main HEAD
c() { "$shell" "$T/complexity" "$@" 2>&1; }
out=$(c); is 0 $? 'nothing changed'; has 'COMPLEXITY: passed (0 functions, limit 8)' "$out" 'nothing changed'
out=$(c --all); is 3 $? '--all over the limit'
is 'OVER src/a.ts:24 untouched 20' "$(head -1 <<<"$out")" '--all: the worst first'
has 'COMPLEXITY: failed (4 of 5 functions over 8)' "$out" '--all counts'
has '1 of 1 functions' "$(c --all src/b.ts)" '--all of one file'
git checkout -q -b feat/1-x
{ fn old 11; fn worse 10; fn untouched 20; fn fine 8; } >src/a.ts
git mv src/b.ts src/c.ts; fn fresh 9 >src/new.ts; fn intest 30 >src/a.test.ts
out=$(c); is 3 $? 'a worse and a new function'
has 'OVER src/a.ts:13 worse 10' "$out" 'more complex than it was'
has 'OVER src/new.ts:1 fresh 9' "$out" 'an untracked file'
has 'OLD src/a.ts:1 old 11' "$out" 'changed and still over, but better'
hasnt untouched "$out" 'not changed'; hasnt moved "$out" 'a renamed file'; hasnt intest "$out" 'a test file'; hasnt fine "$out" 'at the limit'
set_max() { jq --argjson v "$1" '.complexity_max = $v' .claude/paths.json >x && mv x .claude/paths.json; }
set_max 10; out=$(c); is 0 $? 'the project raises the limit'; has 'limit 10' "$out" 'the raised limit'
set_max 0; has 'complexity_max must be a whole number' "$(c)" 'a wrong limit'
set_max 8.5; has 'complexity_max must be a whole number' "$(c)" 'half a decision'
set_max 10; echo '{"complexity_max": 20}' >.claude/paths.local.json
has 'complexity_max can only be set in paths.json' "$(c)" 'not for one computer'; rm .claude/paths.local.json
printf 'function broken() { if (a) {\n' >src/new.ts
out=$(c); is 1 $? 'a file it cannot follow is a failure'; has 'not measured: src/new.ts' "$out" 'and is named'
"$shell" "$T/complexity" --nope >/dev/null 2>&1; is 2 $? 'usage'

# --- test-audit ----------------------------------------------------------------------------
git init -q -b main "$tmp/s" && cd "$tmp/s" || exit 1
mkdir -p .claude App AppTests AppUITests
echo '{"stack":"swift","src":["App/*"],"test":["AppTests/*","AppUITests/*"]}' >.claude/paths.json
cat >AppTests/CartTests.swift <<'SRC'
import Testing
@Test func alone() { #expect(sum([1, 2]) == 3) }
struct CartTests {
  @Test("adds two prices") func a() { #expect(sum([1, 2], tax: 0) == 3) }
  @Test("adds three prices") func b() { #expect(sum([1, 2, 3], tax: 0) == 3) }
  @Test func same1() { let c = Cart(items: [1]); #expect(c.total == 1) }
  @Test func same2() { let c = Cart(items: [1]); #expect(c.total == 1) }
  @Test func like1() { #expect(Cart(items: [1]).total(tax: 2) == 3) }
  @Test func like2() { #expect(Cart(items: [4]).total(tax: 5) == 9) }
  @Test func like3() { #expect(Cart(items: [7]).total(tax: 8) == 15) }
  @Test(.disabled("later")) func off() { #expect(a == b) }
  @Test func waits() async { try? await Task.sleep(for: .seconds(1)); #expect(done) }
  @Test func silent() { _ = Cart() }
  @Test func works() { #expect(a == b) }
  func helper() {}
}
SRC
cat >AppTests/OldTests.swift <<'SRC'
import XCTest
final class OldTests: XCTestCase {
  func testAdds() { XCTAssertEqual(1 + 1, 2) }
  func testSpeed() { measure { go() } }
}
SRC
cat >AppUITests/TabUITests.swift <<'SRC'
import XCTest
final class TabUITests: XCTestCase {
  // UI test: navigation between tabs
  @MainActor
  func testTabs() { XCTAssert(XCUIApplication().tabBars.element.exists) }

  func testTitle() { XCTAssert(XCUIApplication().staticTexts["Cart"].exists) }
}
SRC
a() { "$shell" "$T/test-audit" "$@" 2>&1; }
out=$(a); is 0 $? 'test-audit'
has 'UI AppUITests/TabUITests.swift (2 tests, 1 without a reason)' "$out" 'UI tests and their reasons'
has 'XCTEST AppTests/OldTests.swift (1 tests)' "$out" 'XCTest, performance tests left out'
has 'SAME AppTests/CartTests.swift:6 same1 = AppTests/CartTests.swift:7 same2' "$out" 'the same test twice'
has 'like1 = AppTests/CartTests.swift:9 like2 = AppTests/CartTests.swift:10 like3' "$out" 'tests that differ in values only'
has 'FREE AppTests/CartTests.swift:2 alone' "$out" 'a test outside a type'
has 'SKIPPED AppTests/CartTests.swift:11 off' "$out" 'a disabled test'
has 'WAIT AppTests/CartTests.swift:12 waits' "$out" 'a fixed wait'
is 'NOCHECK AppTests/CartTests.swift:13 silent' "$(grep '^NOCHECK' <<<"$out")" 'a test without a check'
is 'NAME AppTests/CartTests.swift:14 works' "$(grep '^NAME' <<<"$out")" 'an empty name'
has 'TESTS: 16 in 3 files, 2 of them UI tests, 4 XCTest' "$out" 'the counts'
has 'TESTS: 2 in 1 files' "$(a AppUITests)" 'one folder'
cat >"$tmp/j.xml" <<'SRC'
<testsuites><testsuite><testcase name="quick" file="a.test.ts" time="0.1"/><testcase name="slow" file="a.test.ts" time="2.5"/></testsuite></testsuites>
SRC
out=$(a --times "$tmp/j.xml"); is 'SLOW 2.50s a.test.ts: slow' "$(head -1 <<<"$out")" 'times from JUnit'
printf '%s\n' '{"test":{"id":1,"name":"slow"},"type":"testStart","time":100}' '{"testID":1,"hidden":false,"type":"testDone","time":1600}' >"$tmp/f.json"
has 'SLOW 1.50s slow' "$(a --times "$tmp/f.json")" 'times from Flutter'
a --times "$tmp/none.json" >/dev/null; is 1 $? 'no such report'
cd "$tmp/p" && cat >test/a.test.ts <<'SRC'
describe('cart', () => { it.skip('later', () => { expect(1).toBe(1) }); test('adds', async () => { expect(add(1, 2)).toBe(3) }) })
SRC
set_max 8; out=$(a); has 'TESTS: 2 in 1 files' "$out" 'TypeScript tests'; has 'SKIPPED test/a.test.ts:1 later' "$out" 'it.skip'

echo "complexity: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
