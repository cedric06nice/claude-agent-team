#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/project-map (project_map.py) and map-for-agent.sh, the hook that hands the map over.
# Usage: tests/project-map.test.sh [bash-binary]
# shellcheck disable=SC2015,SC2016  # ok||ko checks; source code in single quotes
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
T=$(cd "$here/../plugins/tdd-team/scripts" && pwd -P)
shell=${1:-bash}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/project-map-test.XXXXXX"); tmp=$(cd "$tmp" && pwd -P)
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
map() { "$shell" "$T/project-map" "$@" 2>&1; }
project() { mkdir -p "$tmp/$1/.claude" && cd "$tmp/$1" && git init -q -b main . || exit 1; cat >.claude/paths.json; }
file() { mkdir -p "$(dirname "$1")"; cat >"$1"; }

# --- Swift: a module uses another when it names a type of it ---------------------------------------
project swift <<<'{"stack":"swift","src":["App/*","Packages/*/Sources/*"],"test":["AppTests/*"],"modules":["App/*","Packages/*/Sources/*"],"commands":{"test":"true"}}'
file Packages/Core/Sources/Core/Lesson.swift <<<'public struct Lesson { let id: String }
private struct Hidden {}
extension Lesson { func title() -> String { id } }
public func unlock(_ lesson: Lesson) -> Bool { true }'
file App/Cart/CartView.swift <<<'struct CartView { let lesson: Lesson
  func show() -> Bool { unlock(lesson) } }
struct Row {}'
file App/Home/HomeView.swift <<<'struct HomeView { let cart = CartView(lesson: lesson); let x = value.Lesson }
struct Row {}'
file App/Home/Use.swift <<<'struct Use { let r = Row() }'
file AppTests/CartTests.swift <<<'struct CartTests { let l: Lesson }'
out=$(map); is 0 $? 'a map'
has '4 source files in 3 modules' "$out" 'tests do not count'
has 'Packages/Core/Sources/Core: 1 file, 4 lines, used by 1' "$out" 'a package, through its single folders; a member of that name is another thing'
has 'Lesson, unlock()' "$out" 'its types and functions'; hasnt Hidden "$out" 'not what is private to a file'
has 'App/Cart: 1 file, 3 lines, used by 1; uses Core' "$out" 'who uses whom, by the end of its path'
has 'App/Home: 2 files, 3 lines, used by 0; uses Cart' "$out" 'a name in two files says nothing about which is meant'
out=$(map App/Cart); has 'App/Cart/CartView.swift: 3 lines, used by 1 files' "$out" 'the files of a folder'; has '1 CartView: show' "$out" 'with what each declares and where'; hasnt Home "$out" 'only those'
has 'extension of Lesson: title' "$(map ./Packages/)" 'extensions too'
out=$(map Nowhere); is 1 $? 'no such folder'; has 'no source file under Nowhere' "$out" 'it says so'
out=$(map a b); is 2 $? 'usage'
# names that are not what they look like, and what a file adds to a type of the system
project names <<<'{"stack":"swift","src":["App/*","tools/*"],"test":[],"modules":["App/*","tools"],"commands":{}}'
file tools/types.ts <<<'export interface Palette { a: string }
export interface Plain { a: string }'
file App/Look/Glow.swift <<<'struct Style {}
extension View { func glow() -> some View { self }
  func move() -> some View { self }
  private func own() {} }
private extension View { func secret() {} }
extension View { func body2() {} }'
file App/Edit/Edit.swift <<<'struct Edit { struct Palette {}
  let p: Palette; let q: Plain }'
file App/Shop/Shop.swift <<<'struct Shop { struct Style {}
  let s: Style; let t = x.own(); let u = x.secret() }'
file App/Page/Page.swift <<<'struct Page { let v = Text(a).glow() }'
file App/Slide/Slide.swift <<<'struct Slide { func f() { g(.move); switch a { case .move: break } } }'
file App/Twice/A.swift <<<'extension View { func same() {} }
struct Twice { func body2() {} }'
file App/User/User.swift <<<'struct User { let v = x.body2() }'
file App/Edit/More.swift <<<'extension Edit { func more() {} }'
out=$(map); has 'tools: 1 file, 2 lines, used by 0' "$out" 'Swift does not mean a TypeScript type of that name'
has 'App/Page: 1 file, 1 lines, used by 0; uses Look' "$out" 'a function added to a type of the system'
has 'App/Look: 1 file, 6 lines, used by 1' "$out" 'nobody else: a nested type of that name, a private function, a value of the system, a name that others have too'
out=$(map App/Edit); has 'More.swift: 1 lines
' "$out" 'whether anyone uses an extension of an own type is not known'; has 'Edit.swift: 2 lines, used by 1 files' "$out" 'the type itself is counted'
# two modules whose paths end alike
project alike <<<'{"stack":"swift","src":["A/*","B/*","C/*"],"test":[],"modules":["A/*","B/*","C/*"],"commands":{}}'
file A/Shop/a.swift <<<'struct InA {}'
file B/Shop/b.swift <<<'struct InB {}'
file C/User/c.swift <<<'struct User { let a: InA; let b: InB }'
has 'C/User: 1 file, 1 lines, used by 0; uses A/Shop, B/Shop' "$(map)" 'named by as much of the path as it takes'
cd "$tmp/swift" || exit 1
# never behind the code
git add -A; git commit -qm x; rm -r .git/tdd-team/map; map >/dev/null; is 1 "$(find .git/tdd-team/map -type f | wc -l | tr -d ' ')" 'kept'
echo 'poisoned' >"$(find .git/tdd-team/map -type f)"; is poisoned "$(map)" 'and used again while nothing changes'
echo 'struct Extra {}' >>App/Cart/CartView.swift; has '4 lines, used by 1' "$(map)" 'an edit gives a new one'
git commit -qam y; echo 'struct New {}' >App/Cart/New.swift; has 'App/Cart: 2 files' "$(map)" 'a new file too'; echo 'struct New { let l: Row }
struct Newer {}' >App/Cart/New.swift; has '6 lines' "$(map)" 'and what is in it'
jq '.modules = ["App"]' .claude/paths.json >p && mv p .claude/paths.json; has 'App: 4 files' "$(map)" '"modules" says what a module is'
jq 'del(.modules)' .claude/paths.json >p && mv p .claude/paths.json; out=$(map); has '5 source files in 2 modules' "$out" 'without it, folders: small ones stay whole'; has 'Packages/Core/Sources/Core: 1 file' "$out" 'under the name of the folder that holds them'
jq '.modules = "App"' .claude/paths.json >p && mv p .claude/paths.json; out=$(map); is 1 $? 'a wrong setting'; has 'modules must be a list' "$out" 'is named'

# --- TypeScript and Dart: by import ------------------------------------------------------------------
project ts <<<'{"stack":"typescript","src":["src/*"],"test":["test/*"],"commands":{}}'
file src/domain/cart.ts <<<'export interface Cart { items: string[] }
export type Id = string
function inner() {}
export const total = (c: Cart) => c.items.length'
file src/ui/page.ts <<<"import { total, type Cart } from '../domain/cart.js'
export function page(c: Cart) { return total(c) }"
file src/data/index.ts <<<'export class Store {}'
file src/ui/other.ts <<<"import { Store } from '../data'
export const Cart = 1"
out=$(map); has 'src/domain: 1 file, 4 lines, used by 1' "$out" 'an import with its built ending'; has 'src/data: 1 file, 1 lines, used by 1' "$out" 'a folder with an index'; has 'src/ui: 2 files, 4 lines, used by 0; uses data, domain' "$out" 'what it uses'; hasnt inner "$out" 'only what is exported'
project dart <<<'{"stack":"flutter","src":["lib/*"],"test":["test/*"],"commands":{}}'
file pubspec.yaml <<<'name: shop'
file lib/a/a.dart <<<'class A {}
class _P {}'
file lib/b/b.dart <<<"import 'package:shop/a/a.dart';
class B { A a = A(); }"
out=$(map); has 'lib/a: 1 file, 2 lines, used by 1' "$out" 'a package import of its own'

# --- a large one still fits, and the hook hands it over -------------------------------------------------
project big <<<'{"stack":"swift","src":["App/*"],"test":[],"commands":{}}'
for i in $(seq 1 90); do mkdir -p "App/Features/Feature$i"; for j in 1 2 3; do printf 'struct Feature%dHasAQuiteLongTypeName%d { let a: Feature%dHasAQuiteLongTypeName1 }\n' "$i" "$j" "$((i % 90 + 1))" >"App/Features/Feature$i/F$j.swift"; done; done
out=$(map); [ ${#out} -le 9000 ] && ok || ko "a hook hands over 10,000 characters: ${#out}"; has '270 source files' "$out" 'the whole project'
hook() { jq -nc --arg a "$1" --arg d "$PWD" '{hook_event_name: "SubagentStart", agent_type: $a, cwd: $d, session_id: "s"}' | "$shell" "$T/map-for-agent.sh"; }
told() { jq -r '.hookSpecificOutput | select(.hookEventName == "SubagentStart") | .additionalContext' <<<"$1"; }
out=$(told "$(hook tdd-team:requirements-analyst)"); has '270 source files' "$out" 'the analyst starts with it'; has 'project-map" <folder>' "$out" 'and knows how to see more'; [ ${#out} -lt 10000 ] && ok || ko "within the limit: ${#out}"
out=$(told "$(hook tdd-team:architect)"); has '270 source files' "$out" 'the architect too'; hasnt '<folder>' "$out" 'who has no shell'
jq '.project_map = false' .claude/paths.json >p && mv p .claude/paths.json; is '' "$(hook tdd-team:architect)" 'it can be turned off'
cd "$tmp/ts" || exit 1; is '' "$(hook tdd-team:architect)" 'a small project needs none'
cd "$tmp" || exit 1; out=$(hook tdd-team:architect); is '0 ' "$? $out" 'no project: quiet'; out=$(echo garbage | "$shell" "$T/map-for-agent.sh"); is '0 ' "$? $out" 'garbage: quiet'

echo "project-map tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
