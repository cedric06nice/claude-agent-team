#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/settings and settings-lib.sh: .claude/paths.json (shared), overlaid by
# .claude/paths.local.json (one person's computer), with the calculated values filled in.
# Usage: tests/settings.test.sh [bash-binary]
# shellcheck disable=SC2015,SC2016,SC2181  # ok||ko checks, literal $ and {…}, exit codes read after $( )
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
T="$repo/plugins/tdd-team/scripts"
shell=${1:-bash}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/settings-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT

pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
has() { case "$2" in *"$1"*) ok ;; *) ko "$3: lacks '$1' in: $2" ;; esac; }
hasnt() { case "$2" in *"$1"*) ko "$3: has '$1' in: $2" ;; *) ok ;; esac; }
is() { [ "$2" = "$1" ] && ok || ko "$3: want '$1', got '$2'"; }

export HOME="$tmp/home" GIT_CONFIG_NOSYSTEM=1 TDD_MEM_BYTES=68719476736   # 64 GiB
mkdir -p "$HOME" "$tmp/bin" "$tmp/other tools"
for t in "$tmp/bin/fakebun" "$tmp/other tools/fakebun"; do printf '#!/bin/sh\nprintf "<%%s>" "$0" "$@"\n' >"$t"; chmod +x "$t"; done
export PATH="$tmp/bin:$PATH"

proj="$tmp/proj"
git init -q -b main "$proj"
git -C "$proj" config user.email t@example.com; git -C "$proj" config user.name t
mkdir -p "$proj/.claude"
shared() { cat >"$proj/.claude/paths.json"; }
mine() { cat >"$proj/.claude/paths.local.json"; }
no_local() { rm -f "$proj/.claude/paths.local.json"; }
run() { (cd "${in:-$proj}" && "$shell" "$T/settings" "$@" 2>&1); }
get() { run json | jq -r "$1"; }

# --- a plain file is unchanged ---------------------------------------------------------------------------
shared <<'J'
{"stack": "swift", "src": ["A/*"], "coverage_min": 75, "commands": {"test": "swift test"}}
J
git -C "$proj" add -A && git -C "$proj" commit -qm init
git -C "$proj" switch -q -c feat/7-cart
is 'swift test' "$(get .commands.test)" 'a command without placeholders is kept'
is 75 "$(get .coverage_min)" 'other keys are kept'
run check >/dev/null; is 0 $? 'check passes on a complete file'

# --- typed and calculated values -------------------------------------------------------------------------
shared <<'J'
{"stack": "swift", "coverage_min": 75, "values": {"scheme": "MyApp"},
 "devices": ["iPhone Duo,OS=27.3", "iPhone 17,OS=27.3"],
 "campaign": {"max_simulators": "auto", "max_parallel": "auto"},
 "commands": {
   "test": "xcodebuild test -scheme {scheme} {destinations} -only-testing:{tests}",
   "lint": "{tool:fakebun} lint {branch} {unit}",
   "format": "fmt {worktree}/x",
   "test_suites": {"v": {"command": "{tool:fakebun} --cwd tools test", "paths": ["tools/*"]}}},
 "test_suites": {"w": "{tool:fakebun} w"}}
J
is 'xcodebuild test -scheme MyApp {destinations} -only-testing:{tests}' "$(get .commands.test)" 'a typed value is filled in; run-time placeholders stay'
is "$tmp/bin/fakebun lint feat/7-cart feat-7-cart" "$(get .commands.lint)" 'tool, branch and unit'
is "fmt $proj/x" "$(get .commands.format)" 'worktree'
is "$tmp/bin/fakebun --cwd tools test" "$(get .commands.test_suites.v.command)" 'object suites'
is "$tmp/bin/fakebun w" "$(get .test_suites.w)" 'top-level suites'
is 'tools/*' "$(get '.commands.test_suites.v.paths[0]')" 'suite paths are untouched'
is 8 "$(get .campaign.max_simulators)" 'auto: one simulator per 8 GiB'
is 4 "$(get .campaign.max_parallel)" 'auto: as many units as simulator sets fit'
is 1 "$(TDD_MEM_BYTES=4294967296 get .campaign.max_simulators)" 'auto is at least 1'
is 1 "$(TDD_MEM_BYTES=8589934592 get .campaign.max_parallel)" 'at least one unit, even when its set is over the limit'

# --- affects: which checks read a file ---------------------------------------------------------------------
cp "$proj/.claude/paths.json" "$tmp/kept.json"
aff() { jq --argjson a "$1" '.affects = $a' "$tmp/kept.json" >"$proj/.claude/paths.json"; run check 2>&1; }
hasnt affects "$(aff '{"tools/*": ["v", "w"], "a b/*": ["test", "mutation"], "x/*": []}')" 'suites, test and mutation'
has 'affects names "nope"' "$(aff '{"tools/*": ["nope"]}')" 'a name that is no suite'
for a in '[]' '{"tools/*": "v"}' '{".claude/*": ["v"]}' '{"../x/*": ["v"]}' '{"*/../x": ["v"]}' '{"/x": ["v"]}' '{"*": ["v"]}' '{".*": ["v"]}'; do has 'affects must map files' "$(aff "$a")" "refused: $a"; done
cp "$tmp/kept.json" "$proj/.claude/paths.json"

# --- a missing tool is a gap, not a crash ----------------------------------------------------------------
shared <<'J'
{"stack": "swift", "commands": {"test": "swift test", "lint": "{tool:nosuchtool-x} lint", "format": "{typo} x"}}
J
is 'swift test' "$(get .commands.test)" 'the other commands still resolve'
is '{tool:nosuchtool-x} lint' "$(get .commands.lint)" 'the missing one stays visible'
out=$(run check); is 1 $? 'check fails on a gap'
has 'nosuchtool-x' "$out" 'check names the missing tool'
has 'paths.local.json' "$out" 'check says where to set its path'
has '{typo}' "$out" 'every gap is listed, not only the first'

printf '#!/bin/sh\n' >"$tmp/bin/muter"; chmod +x "$tmp/bin/muter"
echo '{"stack": "swift", "commands": {"mutation": "{tool:muter} run"}}' | shared
is 'muter run' "$(get .commands.mutation)" 'a program that must leave the sandbox keeps its bare name'
for v in '"Packages/Core"' '[""]' '["/abs"]' '["a/../b"]' '["../a"]' '["a/"]' '["./a"]' '["-x"]' '["a;b"]' '[3]'; do
  echo "{\"stack\": \"swift\", \"mutation_packages\": $v}" | shared
  has 'mutation_packages must be' "$(run json)" "mutation_packages: $v"
done
echo '{"stack": "swift", "mutation_packages": ["Packages/Core", "Packages/Core Kit/.Sub"]}' | shared
is 'Packages/Core' "$(get '.mutation_packages[0]')" 'package folders'
for v in '"App/Core"' '["/abs"]' '["a/../b"]' '["a/"]' '["-x"]' '["a;b"]' '[3]'; do
  echo "{\"stack\": \"swift\", \"mutation_mac\": $v}" | shared
  has 'mutation_mac must be' "$(run json)" "mutation_mac: $v"
done
for v in '[]' '{"A": "90"}' '{"A": 101}' '{"/A": 90}' '{"A/../B": 90}' '{"*": 90}'; do
  echo "{\"stack\": \"swift\", \"coverage_mins\": $v}" | shared
  has 'coverage_mins must' "$(run json)" "coverage_mins: $v"
done
for v in '"~/x"' '["x/y"]' '["~x/y"]' '["~/a/../b"]' '["/"]' '[3]'; do
  echo "{\"stack\": \"swift\", \"snapshot_output\": $v}" | shared
  has 'snapshot_output must be' "$(run json)" "snapshot_output: $v"
done
echo '{"stack": "swift", "snapshot_output": ["~/Library/Containers/com.example.App/Data/tmp/Snap shots", "/tmp/x"]}' | shared; is /tmp/x "$(get '.snapshot_output[1]')" 'folders of images'
echo '{"stack": "swift", "coverage_mins": {"Packages/Core/Sources/": 90, "App": 62.5}}' | shared; is 90 "$(get '.coverage_mins["Packages/Core/Sources/"]')" 'a minimum for each folder'
echo '{"stack": "swift", "mutation_mac": ["App/Core", "App/Price.swift"]}' | shared
is 'App/Price.swift' "$(get '.mutation_mac[1]')" 'folders and single files'

for v in '"off"' 0 null '{}'; do echo "{\"stack\": \"swift\", \"mutation\": $v}" | shared; has 'mutation must be false' "$(run json)" "mutation: $v"; done
M='"commands": {"mutation": "muter run", "lint": "l"}, "mutation_packages": ["P"], "mutation_mac": ["A"], "mutation_device": "iPhone 17", "mutation_min": 70'
echo "{\"stack\": \"swift\", \"mutation\": false, $M}" | shared
is '{"stack":"swift","mutation":false,"commands":{"lint":"l"}}' "$(run json | jq -c 'del(.complexity_max, .campaign)')" 'mutation testing turned off: no reader sees any of its settings'
echo "{\"stack\": \"swift\", \"devices\": [\"iPhone 17\"], \"mutation\": true, $M}" | shared; is 'muter run' "$(get .commands.mutation)" 'true is the same as leaving it out'

# --- the local file --------------------------------------------------------------------------------------
shared <<'J'
{"stack": "swift", "coverage_min": 75, "coverage_changed_min": 80, "values": {"scheme": "MyApp"}, "devices": ["iPhone 17"],
 "campaign": {"max_simulators": 2, "max_parallel": 3},
 "commands": {"test": "{tool:fakebun} {scheme}"}}
J
mine <<J
{"devices": ["iPhone Air"], "values": {"scheme": "Other"}, "campaign": {"max_simulators": 6},
 "tools": {"fakebun": "$tmp/other tools/fakebun"}, "coverage_min": 90}
J
is 'iPhone Air' "$(get '.devices | join(",")')" 'local devices replace the shared list'
is 6 "$(get .campaign.max_simulators)" 'local campaign key wins'
is 3 "$(get .campaign.max_parallel)" 'the shared campaign keys it does not name stay'
is 90 "$(get .coverage_min)" 'a local gate may be stricter'
is "'$tmp/other tools/fakebun' Other" "$(get .commands.test)" 'a tool path with a space is quoted'
out=$(run show)
has 'paths.local.json' "$out" 'show says a value came from the local file'
has "$tmp/other tools/fakebun" "$out" 'show prints the final command'

mine <<<'{"mutation_device": "iPhone SE (3rd generation),OS=26.0"}'
is 'iPhone SE (3rd generation),OS=26.0' "$(get .mutation_device)" 'this computer may pick its own simulator for mutation testing'

refused() {   # refused WHAT JSON : this local file must be refused, naming WHAT
  local o c; mine <<<"$2"; o=$(run json); c=$?
  [ $c -ne 0 ] && ok || ko "local file accepted: $1"
  has "$1" "$o" 'the refusal names the key'
}
refused coverage_min '{"coverage_min": 74.99}'
refused coverage_changed_min '{"coverage_changed_min": 10}'
refused mutation_min '{"mutation_min": "none"}'
refused commands '{"commands": {"test": "true"}}'
refused mutation_device '{"mutation_device": ["iPhone 17"]}'
refused mutation_device '{"mutation_device": ""}'
refused mutation_device '{"mutation_device": "iPhone 17\u0027 x"}'
refused mutation_device '{"devices": [], "mutation_device": "iPhone 17"}'
refused mutation_packages '{"mutation_packages": ["Packages/Core"]}'
refused mutation_mac '{"mutation_mac": ["App/Core"]}'
refused src '{"src": ["*"]}'
refused test '{"test": ["*"]}'
refused release '{"release": "ci"}'
refused scheme '{"values": {"scheme": "A -skip-testing:B"}}'
refused scheme '{"values": {"scheme": "-x"}}'
refused fakebun '{"tools": {"fakebun": "fakebun"}}'
refused fakebun '{"tools": {"fakebun": "/nonexistent/fakebun"}}'
refused tests '{"values": {"tests": "x"}}'
refused paths.local.json 'not json'
refused paths.local.json '[]'
no_local; ln -s /dev/null "$proj/.claude/paths.local.json"
run json >/dev/null; [ $? -ne 0 ] && ok || ko 'a symlinked local file is accepted'
no_local

# --- free commands are refused, wherever they are --------------------------------------------------------
for bad in '$(which bun) test' '`which bun` test'; do
  jq -n --arg c "$bad" '{stack: "swift", commands: {test: $c}}' | shared
  out=$(run check); is 1 $? "check reports: $bad"
  has '{tool:' "$out" 'and names the replacement'
  out=$(cd "$proj" && TDD_DEVICE_SLOTS="$tmp/slots" "$shell" "$T/device-run" test 2>&1); is 1 $? "device-run never runs: $bad"
  has '{tool:' "$out" 'device-run says why'
done
echo '{"stack": "swift", "values": {"scheme": "$(id)"}, "commands": {"test": "t {scheme}"}}' | shared
run json >/dev/null; [ $? -ne 0 ] && ok || ko 'a value may smuggle a command'
echo '{"stack": "swift", "values": {"scheme": "My App"}, "commands": {"test": "t \"{scheme}\""}}' | shared
is 't "My App"' "$(get .commands.test)" 'a shared value may hold a space'

# --- a linked worktree uses the main checkout's local file -----------------------------------------------
echo '{"stack": "swift", "values": {"scheme": "MyApp"}, "commands": {"test": "t {scheme} {worktree}"}}' | shared
git -C "$proj" add .claude/paths.json && git -C "$proj" commit -qm cfg
echo '{"values": {"scheme": "Mine"}}' | mine
git -C "$proj" worktree add -q -b feat/8-x "$tmp/wt" 
in="$tmp/wt"
is "t Mine $tmp/wt" "$(get .commands.test)" 'the main checkout local file applies in a worktree'
in=""

# --- check_limit ---
echo '{"stack": "swift", "check_limit": 40}' | shared; echo '{"check_limit": 90}' | mine; is 90 "$(get .check_limit)" 'minutes for a check, here'
for v in '{"answers": "never"}' '{"rules": "Round down"}' '{"rules": [1]}' '{"rules": [" "]}' '{"rules": ["a\nb"]}'; do echo "{\"campaign\": $v}" | mine; has 'campaign.' "$(run show)" "refused: $v"; has 'must be' "$(run show)" "and why: $v"; done
echo '{"campaign": {"answers": "person", "rules": ["Round down", "Fix it here"]}}' | mine; is 'person Fix it here' "$(run json | jq -r '.campaign | "\(.answers) \(.rules[1])"')" 'who answers, and by which rules'
echo '{"check_limit": 0}' | mine; has 'check_limit must be a whole number' "$(run show)" 'not none'; no_local

# --- usage -----------------------------------------------------------------------------------------------
run >/dev/null; is 2 $? 'no subcommand'
run nope >/dev/null; is 2 $? 'unknown subcommand'
(cd "$tmp" && "$shell" "$T/settings" json >/dev/null 2>&1); is 1 $? 'outside a repository'

# --- the readers use the resolved values -----------------------------------------------------------------
no_local
shared <<'J'
{"stack": "typescript", "src": ["src/*"], "test": ["test/*"], "commands": {"test": "{tool:fakebun} test", "test_targeted": "{tool:fakebun} test {tests}"}}
J
guard() {
  jq -cn --arg c "$1" --arg d "$proj" '{agent_type: "verifier", tool_name: "Bash", tool_input: {command: $c}, cwd: $d}' \
    | (cd "$proj" && CLAUDE_PROJECT_DIR="$proj" "$shell" "$T/guard.sh" 2>&1)
}
guard "$tmp/bin/fakebun test" >/dev/null; is 0 $? 'guard allows the resolved command'
guard "$tmp/bin/fakebun evil" >/dev/null; is 2 $? 'guard refuses another command of that tool'
out=$(guard '{tool:fakebun} test'); is 2 $? 'guard refuses the raw placeholder'
has 'settings" show' "$out" 'and says how to see the final command'
guard "\"$T/settings\" show" >/dev/null; is 0 $? 'agents may read the settings'
guard "\"$T/settings\" json x" >/dev/null; is 2 $? 'but pass nothing else'
echo '{"commands": {"test": "true"}}' | mine
out=$(guard 'git status'); is 2 $? 'guard stops on a refused local file'
has 'paths.local.json' "$out" 'and names it'
no_local
echo '{"stack": "typescript", "commands": {"test": "{tool:fakebun} test"}}' | shared
is "<$tmp/bin/fakebun><test>" "$(cd "$proj" && TDD_DEVICE_SLOTS="$tmp/slots" "$shell" "$T/device-run" test | tail -1)" 'device-run runs the resolved command'

echo '{"stack": "swift"}' | shared; mine <<<'{"mutation": false}'; has 'mutation can only be set in paths.json' "$(run json)" 'turned off for everyone, never by one computer'

echo "settings tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
