#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/device-run: runs a paths.json test command with its device placeholders
# filled in ({destinations}, {device:Name}, and {tests} for test_targeted), holding one of N machine-wide
# simulator slots while it runs. xcrun is a stub; slots live in $TDD_DEVICE_SLOTS.
# Usage: tests/device-run.test.sh [bash-binary]
# shellcheck disable=SC2015,SC2016,SC2181  # ok||ko checks, literal $ in -c, exit codes read after $( )
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
dr="$repo/plugins/tdd-team/scripts/device-run"
shell=${1:-bash}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/device-run-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$tmp"' EXIT

pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
has() { case "$2" in *"$1"*) ok ;; *) ko "$3: lacks '$1' in: $2" ;; esac; }
hasnt() { case "$2" in *"$1"*) ko "$3: has '$1' in: $2" ;; *) ok ;; esac; }
is() { [ "$2" = "$1" ] && ok || ko "$3: want '$1', got '$2'"; }

mkdir -p "$tmp/bin"
cat >"$tmp/bin/xcrun" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$SIM_LOG"
case "$1 $2" in
  "simctl list") cat "$SIM_JSON" ;;
  "simctl create") n=$(grep -c 'simctl create' "$SIM_LOG"); u=$(printf 'C0FFEE00-0000-0000-0000-1%011d' "$n")
    jq --arg n "$3" --arg u "$u" '.devices[] += [{name: $n, udid: $u, state: "Shutdown", isAvailable: true}]' "$SIM_JSON" >"$SIM_JSON.t" && mv "$SIM_JSON.t" "$SIM_JSON"; echo "$u" ;;
  "simctl shutdown") exit 0 ;;
  *) exit 9 ;;
esac
EOF
printf '#!/bin/sh\nfor a in "$@"; do printf "<%%s>" "$a"; case "$a" in -sleep*) sleep "${a#-sleep}" ;; -exit7) exit 7 ;; esac; done; [ -z "$XC_SAY" ] || printf "%%s\\n" "" "$XC_SAY"\n' >"$tmp/bin/xcodebuild"
# muter: prints its arguments and the config it was given; leaves the copies the real one leaves
cat >"$tmp/bin/muter" <<'EOF'
#!/usr/bin/env bash
printf '<%s>' "$@"; echo; [ -f .git ] && echo 'IN-A-LINKED-WORKTREE'; [ -f MyApp/A.swift ] && echo HAS-SOURCE; [ -e build/big ] && echo HAS-BUILD
while [ $# -gt 0 ]; do [ "$1" = -c ] && cat "$2"; shift; done
mkdir -p "${PWD}_mutated" "${PWD}_muter_logs"; echo log >"${PWD}_muter_logs/l"; echo copy >"${PWD}_mutated/f"
[ -z "${MUTER_SLEEP:-}" ] || sleep "$MUTER_SLEEP"
exit "${MUTER_EXIT:-0}"
EOF
chmod +x "$tmp/bin/"*
export SIM_LOG="$tmp/sim.log" SIM_JSON="$tmp/sims.json"; : >"$SIM_LOG"
cat >"$SIM_JSON" <<'J'
{"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-26-0": [
  {"name": "iPhone 16", "udid": "AAAA0000-0000-0000-0000-000000000001", "state": "Shutdown", "isAvailable": true},
  {"name": "tdd-team feat-7-cart iPhone 16", "udid": "C0FFEE00-0000-0000-0000-000000000001", "state": "Shutdown", "isAvailable": true}]}}
J
export PATH="$tmp/bin:$PATH" TDD_DEVICE_SLOTS="$tmp/slots" TDD_DEVICE_POLL=1

proj="$tmp/proj"
git init -q -b main "$proj"
git -C "$proj" config user.email t@example.com; git -C "$proj" config user.name t
mkdir -p "$proj/.claude"
cat >"$proj/.claude/paths.json" <<'EOF'
{"stack": "swift", "src": ["MyApp/*"], "test": ["MyAppTests/*"],
 "devices": ["iPhone 16"],
 "campaign": {"max_devices_running": 1},
 "commands": {
   "test": "xcodebuild test {destinations} -quiet",
   "test_targeted": "xcodebuild test {destinations} -only-testing:{tests}",
   "coverage": "xcodebuild test cov '{device:iPhone 16}'",
   "test_suites": {"ui": {"command": "xcodebuild test ui {destinations}", "paths": ["MyAppUITests/*"]}, "fails": "xcodebuild test -exit7"}}}
EOF
git -C "$proj" add -A && git -C "$proj" commit -qm init
git -C "$proj" switch -q -c feat/7-cart
mkdir -p "$proj/.git/tdd-team"
echo '[{"unit": "feat/7-cart", "base": "iPhone 16", "name": "tdd-team feat-7-cart iPhone 16", "udid": "C0FFEE00-0000-0000-0000-000000000001"}]' >"$proj/.git/tdd-team/devices.json"
run() { (cd "$proj" && "$shell" "$dr" "$@" 2>&1); }

# --- placeholders ----------------------------------------------------------------------------------------
out=$(run test); code=$?
[ "$code" -eq 0 ] && ok || ko "test: exit $code ($out)"
has '<test><-destination><platform=iOS Simulator,id=C0FFEE00-0000-0000-0000-000000000001><-quiet>' "$out" '{destinations} → the unit clone, as separate words'
has 'slot 1 of 1' "$out" 'says which slot it holds'
out=$(run test_targeted 'AppTests/CartTests/total()' 'AppTests/CartTests/adds(count:to:)')
has '<-only-testing:AppTests/CartTests/total()><-only-testing:AppTests/CartTests/adds(count:to:)>' "$out" 'Swift Testing functions, as Xcode writes them'
out=$(run test_targeted AppTests/CartTests AppTests/PriceTests/testA)
has '<-only-testing:AppTests/CartTests><-only-testing:AppTests/PriceTests/testA>' "$out" '{tests} repeated per test'
out=$(run coverage)
has '<cov><C0FFEE00-0000-0000-0000-000000000001>' "$out" '{device:Name} → that clone udid'
out=$(run suite:ui)
has '<ui><-destination>' "$out" 'object-form suite'
out=$(run suite:fails); [ $? -eq 7 ] && ok || ko "the command's exit code comes back: $out"
# a suite with test ids: its own command, with these tests instead of those it chooses or skips
jq '.commands.test_suites += {"mac": "xcodebuild test -scheme Mac -skip-testing:MacTests/CardSnapshotTests -only-testing MacTests -quiet", "script": "sh run.sh"}' "$proj/.claude/paths.json" >"$tmp/pj" && cp "$proj/.claude/paths.json" "$tmp/pj.kept" && cp "$tmp/pj" "$proj/.claude/paths.json"
out=$(XC_SAY="Test case 'CardSnapshotTests/home()' passed on 'My Mac' (0.1 seconds)" run suite:mac MacTests/CardSnapshotTests); [ $? -eq 0 ] && ok || ko "one class of a suite: $out"
has '<test><-scheme><Mac><-quiet><-only-testing:MacTests/CardSnapshotTests>' "$out" 'also one the suite skips'
out=$(XC_SAY='Executed 0 tests, with 0 failures' run suite:mac MacTests/Nope); [ $? -eq 1 ] && ok || ko "none of them ran: $out"
out=$(run suite:mac -x); [ $? -eq 2 ] && ok || ko "no options: $out"
out=$(run suite:script A/B); [ $? -ne 0 ] && ok || ko "only for xcodebuild test: $out"
# neither a build for any device nor a run on the Mac takes a simulator
jq '.commands.test_suites += {"vision": "xcodebuild build -scheme A -destination \u0027generic/platform=visionOS Simulator\u0027", "mac": "xcodebuild test -scheme A -destination platform=macOS", "both": "xcodebuild test -destination platform=macOS -destination \u0027platform=iOS Simulator,name=iPhone 16\u0027"}' "$tmp/pj.kept" >"$proj/.claude/paths.json"
hasnt 'slot 1 of' "$(run suite:vision)" 'a build for any device'; hasnt 'slot 1 of' "$(run suite:mac)" 'a run on the Mac'; has 'slot 1 of' "$(run suite:both)" 'a simulator beside it counts'
cp "$tmp/pj.kept" "$proj/.claude/paths.json"
[ -z "$(ls -A "$TDD_DEVICE_SLOTS" 2>/dev/null)" ] && ok || ko "slot left behind: $(ls "$TDD_DEVICE_SLOTS")"

# without clones, the base devices by name
git -C "$proj" switch -q -c feat/8-other
out=$(run test)
has '<platform=iOS Simulator,name=iPhone 16>' "$out" 'no clones: base device by name'
git -C "$proj" switch -q feat/7-cart

# --- refusals ----------------------------------------------------------------------------------------------
# xcodebuild says "succeeded" too when it finds none of the tests it was given
out=$(XC_SAY='Executed 0 tests, with 0 failures' run test_targeted AppTests/Nope); [ $? -eq 1 ] && ok || ko "no test ran: $out"; has 'device-run: failed: no test ran' "$out" 'says so'
out=$(XC_SAY='Executed 0 tests, with 0 failures
Test run with 3 tests in 1 suite passed' run test_targeted AppTests/CartTests); [ $? -eq 0 ] && ok || ko "Swift Testing only: $out"; has 'with 3 tests' "$out" 'the output is shown'
for x in 'Testing started' "Testing started
Testing passed on 'iPhone 16'" '** TEST SUCCEEDED **'; do
  out=$(XC_SAY=$x run test_targeted AppTests/Nope); [ $? -eq 1 ] && ok || ko "no test in its output: $out"
done
out=$(XC_SAY="Testing started
Test case 'CartTests/total()' passed on 'iPhone 16' (0.1 seconds)" run test_targeted AppTests/CartTests); [ $? -eq 0 ] && ok || ko "a test in its output: $out"
out=$(XC_SAY='Executed 0 tests, with 0 failures' run test); [ $? -eq 0 ] && ok || ko "only for named tests: $out"
for a in 'test_targeted' 'test_targeted -x' 'test_targeted ../a' 'test_targeted "a;b"' 'lint' 'suite:nope' 'suite:../x' 'test extra' '--timeout' '--timeout x test' '--timeout 999 test' ''; do
  eval "set -- $a"
  out=$(run "$@"); code=$?
  [ "$code" -eq 2 ] || [ "$code" -eq 1 ] && ok || ko "refused '$a': exit $code ($out)"
  hasnt '<test>' "$out" "nothing ran for '$a'"
done

# --- capacity -----------------------------------------------------------------------------------------------
# a live holder: no slot within --timeout 0 → exit 5, nothing runs
mkdir -p "$TDD_DEVICE_SLOTS/slot-1"; sleep 30 & holder=$!; echo "$holder" >"$TDD_DEVICE_SLOTS/slot-1/pid"
out=$(run --timeout 0 test); code=$?
[ "$code" -eq 5 ] && ok || ko "busy: exit 5, got $code ($out)"
has 'all 1 simulator slots are busy' "$out" 'busy message'
hasnt '<test>' "$out" 'nothing ran while busy'
# the holder ends while we wait: the run goes ahead
( sleep 2; kill "$holder" 2>/dev/null; rm -rf "$TDD_DEVICE_SLOTS/slot-1" ) &
out=$(run --timeout 1 test); code=$?
[ "$code" -eq 0 ] && ok || ko "waited for a slot: exit $code ($out)"
has 'waiting for a simulator slot' "$out" 'says it waits'
wait 2>/dev/null
# a stale slot (its process is gone) is taken over
mkdir -p "$TDD_DEVICE_SLOTS/slot-1"; echo 999999 >"$TDD_DEVICE_SLOTS/slot-1/pid"
out=$(run --timeout 0 test); [ $? -eq 0 ] && ok || ko "stale slot reclaimed: $out"
# on Linux a sandbox may have processes of its own: a pid from another one does not say that its run is over
mkdir -p "$tmp/linux"; printf '#!/bin/sh\necho "pid:[2]"\n' >"$tmp/linux/readlink"; chmod +x "$tmp/linux/readlink"
mkdir -p "$TDD_DEVICE_SLOTS/slot-1"; echo "999999 pid:[1]" >"$TDD_DEVICE_SLOTS/slot-1/pid"
out=$(PATH="$tmp/linux:$PATH" run --timeout 0 test); [ $? -eq 5 ] && ok || ko "took the slot of a run it cannot see: $out"
touch -t 202001010000 "$TDD_DEVICE_SLOTS/slot-1/pid"
out=$(PATH="$tmp/linux:$PATH" run --timeout 0 test); [ $? -eq 0 ] && ok || ko "a run that died in another sandbox keeps its slot: $out"
# max from RAM when not configured: 8 GiB per running simulator, at least 1
jq 'del(.campaign)' "$proj/.claude/paths.json" >"$tmp/p" && cp "$tmp/p" "$proj/.claude/paths.json"
out=$(TDD_MEM_BYTES=34359738368 run test); has 'of 4' "$out" '32 GiB → 4 slots'
out=$(TDD_MEM_BYTES=4294967296 run test); has 'of 1' "$out" '4 GiB → 1 slot'


# --- the project's command runs without a shell, and on Swift only what the sandbox exclusion is for ------
cfgset() { jq "$1" "$tmp/base.json" >"$proj/.claude/paths.json"; }
cp "$proj/.claude/paths.json" "$tmp/base.json"
for bad in 'xcodebuild test; touch pwned' 'xcodebuild test $(touch pwned)' 'xcodebuild test > pwned' 'touch pwned' 'xcodebuild archive' '/usr/bin/xcodebuild test'; do
  jq --arg c "$bad" '.commands.test = $c' "$tmp/base.json" >"$proj/.claude/paths.json"
  out=$(run test); [ $? -eq 1 ] && ok || ko "refused: $bad ($out)"
  [ ! -e "$proj/pwned" ] && ok || { ko "it ran: $bad"; rm -f "$proj/pwned"; }
done

# --- the limit counts simulators, not runs ----------------------------------------------------------------
cfgset '.devices = ["iPhone 16", "iPhone 17"] | .campaign.max_simulators = 3 | .commands.test = "xcodebuild test {destinations} -sleep6"'
jq '. + [{"unit": "feat/7-cart", "base": "iPhone 17", "name": "tdd-team feat-7-cart iPhone 17", "udid": "C0FFEE00-0000-0000-0000-000000000002"}]' "$proj/.git/tdd-team/devices.json" >"$tmp/m" && mv "$tmp/m" "$proj/.git/tdd-team/devices.json"
jq '.devices[] += [{name: "tdd-team feat-7-cart iPhone 17", udid: "C0FFEE00-0000-0000-0000-000000000002", state: "Shutdown", isAvailable: true}]' "$SIM_JSON" >"$tmp/j" && mv "$tmp/j" "$SIM_JSON"
key="test"; run "$key" >"$tmp/a.out" &
for _ in $(seq 1 100); do [ -s "$TDD_DEVICE_SLOTS/slot-2/pid" ] && break; sleep 0.2; done   # a busy computer needs more than a second
held=("$TDD_DEVICE_SLOTS"/slot-*)
[ ${#held[@]} = 2 ] && ok || ko "a run on two devices holds two slots: $(ls "$TDD_DEVICE_SLOTS")"
out=$(run --timeout 0 test); [ $? -eq 5 ] && ok || ko "2 + 2 is over 3: $out"
wait
has 'slots 1 2 of 3' "$(cat "$tmp/a.out")" 'names its slots'
grep -q 'simctl shutdown C0FFEE00-0000-0000-0000-000000000001' "$SIM_LOG" && ok || ko 'its own simulators are shut down afterwards'
grep -q 'shutdown AAAA' "$SIM_LOG" && ko 'another simulator was shut down' || ok
# a set larger than the limit still runs, alone
cfgset '.devices = ["iPhone 16", "iPhone 17"] | .campaign.max_simulators = 1 | .commands.test = "xcodebuild test {destinations}"'
out=$(run --timeout 0 test); [ $? -eq 0 ] && ok || ko "a set over the limit runs when nothing else does: $out"
# simulators the person has open count, and are left alone
cfgset '.campaign.max_simulators = 2 | .commands.test = "xcodebuild test {destination}"'
cp "$SIM_JSON" "$tmp/closed.json"
jq '(.devices[][] | select(.udid | startswith("AAAA"))).state = "Booted"' "$SIM_JSON" >"$tmp/j" && mv "$tmp/j" "$SIM_JSON"
mkdir -p "$TDD_DEVICE_SLOTS/slot-1"; sleep 30 & holder=$!; echo "$holder" >"$TDD_DEVICE_SLOTS/slot-1/pid"
out=$(run --timeout 0 test); [ $? -eq 5 ] && ok || ko "one open by the person and one running fill 2: $out"
kill "$holder"; rm -rf "$TDD_DEVICE_SLOTS/slot-1"
out=$(run --timeout 0 test); [ $? -eq 0 ] && ok || ko "with one open there is room for one: $out"
has '<-destination><platform=iOS Simulator,id=C0FFEE00-0000-0000-0000-000000000001>' "$out" '{destination}: the first simulator only'
hasnt '000000000002' "$out" 'and not the second'
cp "$tmp/closed.json" "$SIM_JSON"

# --- a linked worktree gets its own set the first time -----------------------------------------------------
cfgset '.commands.test = "xcodebuild test {destinations}"'
git -C "$proj" add -A; git -C "$proj" commit -qm cfg
git -C "$proj" worktree add -q -b feat/9-w "$tmp/w9"
out=$(cd "$tmp/w9" && "$shell" "$dr" test 2>&1); [ $? -eq 0 ] && ok || ko "worktree run: $out"
has 'id=C0FFEE00-0000-0000-0000-1' "$out" 'on a simulator made for it'
[ "$(jq '[.[] | select(.unit == "feat/9-w")] | length' "$proj/.git/tdd-team/devices.json")" = 1 ] && ok || ko 'recorded for its branch'

# --- mutation: one job on the machine, on this unit's simulator, nothing left behind -----------------------
w="$tmp/w9"
printf '%s\n' 'executable: /usr/bin/xcodebuild' 'arguments:' '- test' '- -destination' '- platform=iOS Simulator,name=iPhone Duo,OS=27.3' 'exclude: []' >"$w/muter.conf.yml"
jq '.commands.mutation = "muter run --files-to-mutate"' "$w/.claude/paths.json" >"$tmp/p" && cp "$tmp/p" "$w/.claude/paths.json"
mut() { (cd "$w" && "$shell" "$dr" "$@" 2>&1); }
keep=$(cat "$w/muter.conf.yml")
mkdir -p "$w/MyApp" "$w/build"; echo a >"$w/MyApp/A.swift"; echo b >"$w/build/big"
out=$(mut mutation MyApp/A.swift MyApp/B.swift); [ $? -eq 0 ] && ok || ko "mutation: $out"
has '<--files-to-mutate><MyApp/A.swift,MyApp/B.swift>' "$out" 'files joined for the option'
has 'platform=iOS Simulator,id=C0FFEE00-0000-0000-0000-1' "$out" 'muter runs on the unit simulator'
hasnt 'iPhone Duo' "$out" 'not on the one written in its file'
has "executable: \"$repo/plugins/tdd-team/scripts/mutation-tools/xcodebuild\"" "$out" 'xcodebuild builds in the copy'
x=$(cd "$tmp" && TDD_XCODEBUILD="$tmp/bin/xcodebuild" "$shell" "$repo/plugins/tdd-team/scripts/mutation-tools/xcodebuild" test-without-building -xctestrun 'a b'); [ "$x" = "<test-without-building><-xctestrun><a b><-derivedDataPath><$tmp/DerivedData>" ] && ok || ko "each mutant's build folder: $x"
x=$(TDD_XCODEBUILD="$tmp/bin/xcodebuild" "$shell" "$repo/plugins/tdd-team/scripts/mutation-tools/xcodebuild" test -derivedDataPath d); [ "$x" = '<test><-derivedDataPath><d>' ] && ok || ko "one named already: $x"
xt() { TDD_XCODEBUILD="$tmp/bin/xcodebuild" "$shell" "$repo/plugins/tdd-team/scripts/mutation-tools/xcodebuild" "$@" -derivedDataPath d; }
has '<-parallel-testing-enabled><NO>' "$(xt test -destination 'platform=iOS Simulator,id=A')" 'no copies of the one simulator'
hasnt '<NO>' "$(xt test -destination 'platform=iOS Simulator,id=A' -parallel-testing-enabled YES)" 'unless the project says so'; hasnt parallel "$(xt test -destination platform=macOS)" 'not on the Mac'; hasnt parallel "$(xt build -destination 'platform=iOS Simulator,id=A')" 'nor for a build'
[ "$(cat "$w/muter.conf.yml")" = "$keep" ] && ok || ko 'the project file is not changed'
hasnt 'IN-A-LINKED-WORKTREE' "$out" 'muter copies a linked worktree incompletely: it runs in a plain copy'
has 'HAS-SOURCE' "$out" 'with the sources, uncommitted ones too'; hasnt 'HAS-BUILD' "$out" 'without build output'
left=$(cd "$tmp" && ls -d w9_* 2>/dev/null); [ -z "$left" ] && ok || ko "mutation leftovers: $left"
[ "$(jq length "$proj/.git/tdd-team/artifacts.json" 2>/dev/null || echo 0)" = 0 ] && ok || ko 'its record stayed'
# mutation_device: another simulator than the one the tests use, made for the branch the first time
jq '.mutation_device = "iPad mini"' "$w/.claude/paths.json" >"$tmp/p2" && cp "$tmp/p2" "$w/.claude/paths.json"
out=$(mut mutation MyApp/A.swift); [ $? -eq 0 ] && ok || ko "mutation_device: $out"
u=$(jq -r '.[] | select(.unit == "feat/9-w" and .base == "iPad mini") | .udid' "$proj/.git/tdd-team/devices.json")
[ -n "$u" ] && ok || ko 'its simulator was not made'
has "platform=iOS Simulator,id=$u" "$out" 'muter runs on mutation_device'
grep -q "simctl shutdown $u" "$SIM_LOG" && ok || ko 'and it is shut down afterwards'
hasnt "$u" "$(mut test)" 'the tests stay on their own'
cp "$tmp/p" "$w/.claude/paths.json"
# however it ends, the exit trap gives back the slot and the turn, and removes the copies and the log
clean() {   # clean WHAT : nothing of the last run is left
  local l; l=$(find "$TDD_DEVICE_SLOTS" -mindepth 1 -maxdepth 1 \( -name 'slot-*' -o -name 'mutation.lock*' \); cd "$tmp" && ls -d w9_* own-tmp/device-run.* 2>/dev/null)
  [ -z "$l" ] && ok || ko "$1: left $l"
}
mkdir -p "$tmp/own-tmp"
TMPDIR="$tmp/own-tmp" mut mutation MyApp/A.swift >/dev/null; clean 'a mutation run that passed'
out=$(TMPDIR="$tmp/own-tmp" MUTER_EXIT=3 mut mutation MyApp/A.swift); [ $? -eq 3 ] && ok || ko "muter failed: $out"; clean 'one that failed'
MUTER_SLEEP=3 mut mutation MyApp/A.swift >/dev/null & sleep 1.5
jq -e --arg p "${w}_muter_mutated" 'any(.[]; .path == $p and .kind == "mutation")' "$proj/.git/tdd-team/artifacts.json" >/dev/null && ok || ko 'the copy is recorded while it exists, in case the run dies'
out=$(mut --timeout 0 mutation MyApp/B.swift); [ $? -eq 5 ] && ok || ko "a second mutation job waits: $out"
has 'mutation' "$out" 'says what it waits for'
wait
mkdir "${w}_muter"; out=$(mut mutation MyApp/A.swift); [ $? -eq 1 ] && ok || ko "a copy nobody recorded: $out"
[ -d "${w}_muter" ] && ok || ko 'a folder this plugin did not make was deleted'
for a in 'mutation' 'mutation ../x.swift' 'mutation -x' 'mutation /etc/hosts' 'mutation "a;b"'; do
  eval "set -- $a"; out=$(mut "$@"); [ $? -eq 2 ] && ok || ko "usage: $a ($out)"
done

rmdir "${w}_muter"
# mutation_packages: swift test in the package, in a plain copy, without a simulator or its slot or turn
jq '.src += ["Packages/*"] | .mutation_packages = ["Packages/Core", "Packages/Core Kit"]' "$tmp/p" >"$w/.claude/paths.json"
for p in Core 'Core Kit'; do
  mkdir -p "$w/Packages/$p/Sources" "$w/Packages/$p/.build"; echo p >"$w/Packages/$p/Package.swift"; echo s >"$w/Packages/$p/Sources/C.swift"; echo b >"$w/Packages/$p/.build/big"
  printf '%s\n' 'executable: /usr/bin/swift' 'arguments:' '- test' '- --disable-sandbox' >"$w/Packages/$p/muter.conf.yml"
done
mv "$tmp/bin/muter" "$tmp/bin/muter.app"
cat >"$tmp/bin/muter" <<'X'
#!/usr/bin/env bash
echo "PWD=$PWD"; find . -name big; [ -f Sources/C.swift ] && [ -f Package.swift ] && echo HAS-PACKAGE; [ -f ../../MyApp/A.swift ] && echo HAS-REST
exec "$(dirname "$0")/muter.app" "$@"
X
chmod +x "$tmp/bin/muter"; : >"$SIM_LOG"
out=$(mut mutation Packages/Core/Sources/C.swift Packages/Core/Sources/D.swift); [ $? -eq 0 ] && ok || ko "package run: $out"
has "PWD=${w}_muter_package/Packages/Core" "$out" 'in the package folder of the copy'
has '<run><--files-to-mutate><Sources/C.swift,Sources/D.swift>' "$out" 'files named from the package, no -c'
has HAS-PACKAGE "$out" 'the package is there'; has HAS-REST "$out" 'and what lies beside it'; hasnt '/big' "$out" 'without build output'
[ ! -s "$SIM_LOG" ] && ok || ko "a simulator was asked for: $(cat "$SIM_LOG")"
clean 'a package run'
out=$(mut mutation 'Packages/Core Kit/Sources/C.swift'); has "PWD=${w}_muter_package/Packages/Core Kit" "$out" 'a folder with a space, beside one whose name it starts with'
out=$(cd "$proj" && cp "$w/.claude/paths.json" .claude/paths.json && cp -R "$w/Packages" . && "$shell" "$dr" mutation Packages/Core/Sources/C.swift 2>&1); has "PWD=${proj}_muter_package/Packages/Core" "$out" 'a copy in the main checkout too'
git -C "$proj" checkout -q -- .claude; rm -r "$proj/Packages"; [ ! -e "${proj}_muter_package" ] && ok || ko 'its copy stayed'
for a in 'Packages/Core/Sources/C.swift MyApp/A.swift' 'MyApp/A.swift Packages/Core/Sources/C.swift' 'Packages/Core/Sources/C.swift "Packages/Core Kit/Sources/C.swift"'; do
  eval "set -- $a"; out=$(mut mutation "$@"); [ $? -eq 2 ] && ok || ko "mixed: $a ($out)"; has 'a run each' "$out" 'says why'
done
MUTER_SLEEP=4 mut mutation MyApp/A.swift >/dev/null & sleep 1.5
out=$(mut --timeout 0 mutation Packages/Core/Sources/C.swift); [ $? -eq 0 ] && ok || ko "a package does not wait for the simulator's run: $out"
wait
MUTER_SLEEP=3 mut mutation Packages/Core/Sources/C.swift >/dev/null & sleep 1.5
jq -e --arg p "${w}_muter_package" 'any(.[]; .path == $p and .kind == "mutation")' "$proj/.git/tdd-team/artifacts.json" >/dev/null && ok || ko 'its copy is recorded'
out=$(mut --timeout 0 mutation Packages/Core/Sources/C.swift); [ $? -eq 5 ] && ok || ko "one package at a time: $out"
wait; clean 'package runs'
sed -i.bak 's/^- test$/- build/' "$w/Packages/Core/muter.conf.yml"; out=$(mut mutation Packages/Core/Sources/C.swift); [ $? -eq 1 ] && ok || ko "not swift test: $out"; has 'must run swift test' "$out" 'says so'
printf 'executable: /usr/bin/xcodebuild\narguments:\n- test\n' >"$w/Packages/Core/muter.conf.yml"; has 'must run swift test' "$(mut mutation Packages/Core/Sources/C.swift)" 'xcodebuild would need a simulator'
rm "$w/Packages/Core/muter.conf.yml"; has 'no muter.conf.yml' "$(mut mutation Packages/Core/Sources/C.swift)" 'no configuration'
echo '{"executable": "/usr/bin/swift", "arguments": ["test"]}' >"$w/Packages/Core/muter.conf.json"; out=$(mut mutation Packages/Core/Sources/C.swift); [ $? -eq 0 ] && ok || ko "json configuration: $out"
# mutation_mac: the app's own tests on the Mac, with a configuration of their own, no simulator, and the package turn
jq '.mutation_mac = ["MyApp/Core"] | .mutation_packages = ["Packages/Core"]' "$tmp/p" >"$w/.claude/paths.json"
mkdir -p "$w/MyApp/Core"; echo c >"$w/MyApp/Core/C.swift"; : >"$SIM_LOG"
has 'no muter.mac.conf.yml' "$(mut mutation MyApp/Core/C.swift)" 'no configuration for the Mac'
printf '%s\n' 'executable: /usr/bin/xcodebuild' 'arguments:' '- test' '- -destination' '- platform=macOS' '- CODE_SIGN_ENTITLEMENTS=' >"$w/muter.mac.conf.yml"
out=$(mut mutation MyApp/Core/C.swift); [ $? -eq 1 ] && ok || ko "the app under its own name: $out"; has 'PRODUCT_BUNDLE_IDENTIFIER=' "$out" 'says what is missing'; hasnt '<run>' "$out" 'and muter never starts'
echo '- PRODUCT_BUNDLE_IDENTIFIER=mutation.app' >>"$w/muter.mac.conf.yml"
out=$(mut mutation MyApp/Core/C.swift MyApp/Core/D.swift); [ $? -eq 0 ] && ok || ko "Mac run: $out"
has "PWD=${w}_muter_mac" "$out" 'in a plain copy'; has '<run><-c><muter.mac.conf.yml><--files-to-mutate><MyApp/Core/C.swift,MyApp/Core/D.swift>' "$out" 'with the configuration for the Mac'
hasnt '/big' "$out" 'without build output'; [ ! -s "$SIM_LOG" ] && ok || ko "a simulator was asked for: $(cat "$SIM_LOG")"; clean 'a Mac run'
for a in 'MyApp/Core/C.swift MyApp/A.swift' 'Packages/Core/Sources/C.swift MyApp/Core/C.swift'; do
  eval "set -- $a"; out=$(mut mutation "$@"); [ $? -eq 2 ] && ok || ko "mixed: $a ($out)"; has 'a run each' "$out" 'says why'
done
MUTER_SLEEP=3 mut mutation MyApp/Core/C.swift >/dev/null & sleep 1.5
for c in "${w}_muter_mac" "${w}_muter_mac_mutated" "${w}_muter_mac_muter_logs"; do jq -e --arg p "$c" 'any(.[]; .path == $p and .kind == "mutation")' "$proj/.git/tdd-team/artifacts.json" >/dev/null && ok || ko "not recorded: $c"; done
out=$(mut --timeout 0 mutation Packages/Core/Sources/C.swift); [ $? -eq 5 ] && ok || ko "a package and a Mac run take turns: $out"
wait; clean 'Mac runs'
mv "$tmp/bin/muter.app" "$tmp/bin/muter"

# --changed: muter's plan holds every mutant of the files, and only those that touch a changed line are run
mv "$tmp/bin/muter" "$tmp/bin/muter.ok"
cat >"$tmp/bin/muter" <<'X'
#!/usr/bin/env bash
case "$PWD" in */tdd-look.*)   # the first look, in a folder of its own
  echo "$*" >>"$LOOK_LOG"; find . -name '*.swift' >>"$LOOK_LOG"; echo "In total, Muter discovered ${LOOK_SEES:-1} Swift files"
  case "${LOOK:-}" in
    none) echo "Muter wasn't able to discover any code it could mutation test."; exit 255 ;;
    line*) jq -n --arg p "${PWD}_mutated" --argjson l "${LOOK#line}" '{mutatedProjectPath: $p, mappings: [{filePath: "\($p)/MyApp/L.swift", mappings: [{id: 1, filePath: "\($p)/MyApp/L.swift", position: {line: $l}}]}]}' >muter-mappings.json; exit 0 ;;
  esac; echo 'error: it does not build'; exit 1 ;;
esac
echo "<$1>" >>"$MUTER_LOG"; [ "$2" = -c ] && cp "$3" "$MUTER_CONF"
case "$1" in
  run) echo 'Mutation Score of Test Suite: 0%'; exit ;;
  run-without-mutating) jq -c '[.mappings[].mappings[].id]' "${!#}"; echo 'Mutation Score of Test Suite: 100%'; exit ;;
esac
[ -z "${MUTER_FAIL:-}" ] || { echo 'error: it does not build'; exit 255; }
echo "In total, Muter discovered ${MUTER_SEES:-1} Swift files"
jq -n --arg p "${PWD}_mutated" --arg f "${MUTER_FILE:-MyApp/L.swift}" 'def m($i; $a; $b): {id: $i, filePath: "\($p)/\($f)", position: {line: $b}, range: {start: {line: $a}, end: {line: $b}}};
  {mutatedProjectPath: $p, projectCoverage: 0, ignoredMutants: [1], mappings: [{filePath: "\($p)/\($f)", mappings: [m(1; 1; 1), m(2; 2; 6), m(3; 4; 4), m(4; 5; 5), (m(5; 9; 9) | del(.range)), m(6; 8; 8)]}]}' >muter-mappings.json
X
chmod +x "$tmp/bin/muter"; export MUTER_LOG="$tmp/muter.log" MUTER_CONF="$tmp/muter.conf" LOOK_LOG="$tmp/look.log"
printf '%s\n' 'executable: /usr/bin/xcodebuild' 'exclude:' '- /Tests/' '' '  # why' '- L.swift' 'arguments:' '- test' 'coverageThreshold: 5' >"$w/muter.conf.yml"
cp "$tmp/p" "$w/.claude/paths.json"; seq 9 >"$w/MyApp/L.swift"; echo o >"$w/MyApp/O.swift"; git -C "$w" add -A; git -C "$w" commit -qm lines
git -C "$w" update-ref refs/remotes/origin/main HEAD; sed -i.bak -e '4s/4/four/' -e '9s/9/nine/' -e 1d "$w/MyApp/L.swift"; rm "$w/MyApp/L.swift.bak"   # now lines 3 and 8 are the edited ones
lines() { : >"$MUTER_LOG"; mut mutation --changed "$@"; }
out=$(lines MyApp/L.swift); [ $? -eq 0 ] && ok || ko "--changed: $out"
has '[2,6]' "$out" 'a mutant over several lines counts when one of them changed'; has 'device-run: 2 of 6 mutants on the changed lines' "$out" 'says how many'
[ "$(paste -sd ' ' "$MUTER_LOG")" = '<mutate-without-running> <run-without-mutating>' ] && ok || ko "its two steps: $(cat "$MUTER_LOG")"
c=$(cat "$MUTER_CONF"); has '"./MyApp/O.swift"' "$c" 'the other files are left out'; hasnt 'L.swift' "$c" 'never the wanted one, whatever the project excludes'; has '- test' "$c" 'the rest stays'
has 'coverageThreshold: -1' "$c" 'a file without coverage stays in'; [ "$(grep -c '^exclude:\|^coverageThreshold:' "$MUTER_CONF")" = 2 ] && ok || ko "one of each: $c"
clean 'a run on changed lines'
has 'mutation-tools/xcodebuild"' "$c" 'and its builds go with the copy'
sed -i.bak 8s/nine/9/ "$w/MyApp/L.swift"; sed -i.bak '7s/$/x/' "$w/MyApp/L.swift"; sed -i.bak 3s/four/4/ "$w/MyApp/L.swift"; rm "$w/MyApp/L.swift.bak"
out=$(lines MyApp/L.swift); [ $? -eq 0 ] && ok || ko "no mutant there: $out"; has 'no mutants on the changed lines (muter found 6' "$out" 'nothing to run'; hasnt '<run' "$(cat "$MUTER_LOG")" 'and nothing is run'
git -C "$w" checkout -q -- MyApp; sed -i.bak 1d "$w/MyApp/L.swift"; rm "$w/MyApp/L.swift.bak"; out=$(lines MyApp/L.swift); has 'no mutants on the changed lines (no line of code' "$out" 'lines that only went away'; [ ! -s "$MUTER_LOG" ] && ok || ko 'muter was started for them'
# a moved file is no new one: nothing to run for the move alone, committed or not, and only the edited lines after it
git -C "$w" checkout -q -- MyApp; mkdir -p "$w/MyApp/Sub"; mv "$w/MyApp/L.swift" "$w/MyApp/Sub/L.swift"
out=$(MUTER_FILE=MyApp/Sub/L.swift lines MyApp/Sub/L.swift); has 'no mutants on the changed lines (no line of code' "$out" 'moved, git not told'; [ ! -s "$MUTER_LOG" ] && ok || ko 'muter was started for a move'
[ "$(git -C "$w" status --porcelain | wc -l | tr -d ' ')" = 2 ] && ok || ko "the index is as it was: $(git -C "$w" status --porcelain)"
sed -i.bak 4s/4/four/ "$w/MyApp/Sub/L.swift"; rm "$w/MyApp/Sub/L.swift.bak"; out=$(MUTER_FILE=MyApp/Sub/L.swift lines MyApp/Sub/L.swift); has '[2,3]' "$out" 'moved and edited: that line'; has '2 of 6 mutants' "$out" 'not all of it'
git -C "$w" add -A; git -C "$w" commit -qm move; out=$(MUTER_FILE=MyApp/Sub/L.swift lines MyApp/Sub/L.swift); has '2 of 6 mutants' "$out" 'the same once committed'; git -C "$w" reset -q --hard HEAD~1; rm -rf "$w/MyApp/Sub"
cp "$w/MyApp/L.swift" "$w/MyApp/K.swift"; out=$(MUTER_FILE=MyApp/K.swift lines MyApp/K.swift); has '6 of 6 mutants' "$out" 'a copy is new code'; rm "$w/MyApp/K.swift"
sed -i.bak 1d "$w/MyApp/L.swift"; rm "$w/MyApp/L.swift.bak"
echo n >"$w/MyApp/N.swift"; out=$(MUTER_FILE=MyApp/N.swift lines MyApp/N.swift); has '6 of 6 mutants' "$out" 'a new file, not in git yet: every line'
echo x >>"$w/MyApp/L.swift"
out=$(MUTER_SEES=0 lines MyApp/L.swift); has 'whole files, not only the changed lines' "$out" 'a file muter leaves out by its name'; has '<run>' "$(cat "$MUTER_LOG")" 'is run whole'
out=$(MUTER_SEES=472 lines MyApp/L.swift); has 'muter took 472 files for 1' "$out" 'more files than asked for'
ln -s O.swift "$w/MyApp/Link.swift"; lines MyApp/L.swift >/dev/null; has '"./MyApp/Link.swift"' "$(cat "$MUTER_CONF")" 'a linked file is left out'; has '"/DerivedData/"' "$(cat "$MUTER_CONF")" 'and what the build fetches later'; rm "$w/MyApp/Link.swift"
git -C "$w" checkout -q -- MyApp/L.swift; { echo 'import Foundation'; echo '  // why'; echo; cat "$w/MyApp/L.swift"; } >"$w/MyApp/L2" && mv "$w/MyApp/L2" "$w/MyApp/L.swift"
out=$(lines MyApp/L.swift); has 'no mutants on the changed lines (no line of code' "$out" 'only a comment, an import and an empty line'; [ ! -s "$MUTER_LOG" ] && ok || ko 'muter was started for them'; echo x >>"$w/MyApp/L.swift"
out=$(MUTER_FILE=MyApp/O.swift lines MyApp/L.swift); [ $? -eq 1 ] && ok || ko "a plan with other files: $out"; hasnt 'Mutation Score' "$out" 'gives no score'
# before all that, a look at these files alone: no simulator and no test for code that has nothing to change
looks() { : >"$LOOK_LOG"; : >"$SIM_LOG"; lines "$@"; }
at=$(wc -l <"$w/MyApp/L.swift" | tr -d ' ')   # the changed line
out=$(LOOK=none looks MyApp/L.swift); [ $? -eq 0 ] && ok || ko "nothing to change: $out"; has 'no mutants on the changed lines (muter finds nothing' "$out" 'says so'
[ ! -s "$MUTER_LOG" ] && [ ! -s "$SIM_LOG" ] && ok || ko 'without tests or a simulator'; has '--skip-coverage' "$(cat "$LOOK_LOG")" 'muter runs no test for it'
is ./MyApp/L.swift "$(grep '^[.]/' "$LOOK_LOG")" 'it sees that file alone'; [ -z "$(find "${TMPDIR:-/tmp}" -maxdepth 1 -name 'tdd-look.*' -newer "$LOOK_LOG" 2>/dev/null)" ] && ok || ko 'its folder goes'
out=$(LOOK=line1 looks MyApp/L.swift); has 'finds nothing' "$out" 'a mutant on another line only'
out=$(LOOK="line$at" looks MyApp/L.swift); has 'muter found 6' "$out" 'one on a changed line gets the real run'
out=$(LOOK=none LOOK_SEES=0 looks MyApp/L.swift); hasnt 'finds nothing' "$out" 'a file muter did not look at'
out=$(looks MyApp/L.swift); hasnt 'finds nothing' "$out" 'a look that failed'
for x in 'let y = a + b' 'if a <= b { f() }' 'for i in 0...n { f() }' 'let s = "a \" b" + c' 'let s = "\(a + b)"' 'let s = "\(a)" + "b"' '""" + "b"' 'let s = #"a"b"# + "c"' 'let u = "http://x" + b' '/* " */ a + b /* " */'; do   # muter finds these mutants only with coverage
  cp "$w/MyApp/L.swift" "$tmp/L"; echo "$x" >>"$w/MyApp/L.swift"; out=$(LOOK=none looks MyApp/L.swift); hasnt 'finds nothing' "$out" "never trusted for: $x"; cp "$tmp/L" "$w/MyApp/L.swift"
done
cp "$w/MyApp/L.swift" "$tmp/L"; echo 'func f(_ s: String) -> Int { g("a-b + c") } // a + b' >>"$w/MyApp/L.swift"; out=$(LOOK=none looks MyApp/L.swift); has 'finds nothing' "$out" 'an arrow, text and a comment are no operators'; cp "$tmp/L" "$w/MyApp/L.swift"
# a mutant that does not compile stops the build of all: it goes, and the rest run
cp "$tmp/bin/muter" "$tmp/bin/muter.lines"
cat >"$tmp/bin/muter" <<'X'
#!/usr/bin/env bash
case "$PWD" in */tdd-look.*) exit 1 ;; esac
echo "<$1>" >>"$MUTER_LOG"; m="${PWD}_mutated" f=MyApp/L.swift
if [ "$1" = mutate-without-running ]; then
  echo 'In total, Muter discovered 1 Swift files'; mkdir -p "$m/MyApp"; cp "$SWIFT_IN" "$m/$f"
  jq -n --arg p "$m" --arg f "$f" --slurpfile s "$SNAPS" '{mutatedProjectPath: $p, projectCoverage: 0, ignoredMutants: [], mappings: [{filePath: "\($p)/\($f)", mappings: ($s[0] | map(. + {filePath: "\($p)/\($f)", mutationOperatorId: "Op"}))}]}' >muter-mappings.json; exit
fi
n=$(awk '/activeMutant == [0-9]+ [{][^}]*BAD/ || (own && /BAD/) { print NR; exit } { own = /activeMutant == [0-9]+ [{]$/ }' "$m/$f")
if [ -n "$n" ]; then
  c=$(awk -v n="$n" 'NR == n { print index($0, "BAD") }' "$m/$f")
  printf 'error: SwiftCompile normal arm64 x failed with a nonzero exit code\n\033[31m%s:%s:%s: error: cannot convert value\033[0m\n %s |  code\nerror: Build failed\n' "$m/$f" "$n" "$c" "$n"; exit 1
fi
cat "$m/$f" >"$SWIFT_OUT"; jq -c '[.mappings[].mappings[].id]' "${!#}"; echo 'Mutation Score of Test Suite: 100%'
X
export SWIFT_IN="$tmp/in.swift" SWIFT_OUT="$tmp/out.swift" SNAPS="$tmp/snaps"
at=$(wc -l <"$w/MyApp/L.swift" | tr -d ' ')   # the changed line
snap() { jq -n --argjson n "$at" --argjson o "$1" '$o | map({id: .[0], position: {line: (if .[3] == "off" then 1 else $n end)}, snapshot: {after: .[1], before: .[2], description: "changed \(.[2]) to \(.[1])"}})' >"$SNAPS"; }
printf '%s\n' 'let x = "é", y = { if __SwiftMutator.activeMutant == 7 { f("a", 0 BAD< m) } else if __SwiftMutator.activeMutant == 8 { f("a", 1 OK m) } else { f("a", 0 ... m) }}' 'z' 'v = { if __SwiftMutator.activeMutant == 9 { 0 BAD< 2 } else { 0 ... 2 }}' >"$SWIFT_IN"
snap '[[7, "BAD<", "..."], [8, "OK", "KO"], [9, "BAD<", "...", "off"]]'
out=$(lines MyApp/L.swift); is0=$?; [ $is0 -eq 0 ] && ok || ko "the rest is tested: $out"; has '[8]' "$out" 'without the broken one'
has "device-run: mutant left out, it does not compile: MyApp/L.swift:$at changed ... to BAD<" "$out" 'which is named'
[ "$(grep -c 'left out' <<<"$out")" = 1 ] && ok || ko "one off the changed lines is only made to build: $out"
[ "$(cat "$SWIFT_OUT")" = "$(sed 's/BAD</.../' "$SWIFT_IN")" ] && ok || ko "only that code changed: $(cat "$SWIFT_OUT")"
[ "$(grep -c '<run-without' "$MUTER_LOG")" = 3 ] && ok || ko "a build for each: $(cat "$MUTER_LOG")"
snap '[[7, "BAD<", "..."], [8, "OK", "KO", "off"], [9, "BAD<", "...", "off"]]'; out=$(lines MyApp/L.swift); [ $? -eq 1 ] && ok || ko "none left: $out"; has 'none of the mutants on the changed lines compiles' "$out" 'is not a pass'; hasnt 'Mutation Score' "$out" 'and has no score'
printf '%s\n' 'y = { if __SwiftMutator.activeMutant == 7 {0 BAD 1} else {0 BAD 1}}' >"$SWIFT_IN"; snap '[[7, "BAD 1} else", "x"]]'
out=$(lines MyApp/L.swift); [ $? -eq 1 ] && ok || ko "its change is not in its code: $out"; [ "$(grep -c '<run-without' "$MUTER_LOG")" = 1 ] && ok || ko 'stops as before'
printf '%s\n' 'y = { if __SwiftMutator.activeMutant == 7 {0 BAD 1 BAD 2} else {0}}' >"$SWIFT_IN"; snap '[[7, "BAD", "x"], [8, "OK", "KO"]]'; lines MyApp/L.swift >/dev/null; [ $? -eq 1 ] && ok || ko 'twice in it: no guess'
# muter's other form, for a whole statement: the code on a line of its own
printf '%s\n' 'if __SwiftMutator.activeMutant == 6 {' 'x = a > b ? { 1 }() : f(0 ... m)' '} else if __SwiftMutator.activeMutant == 7 {' 'x = a >= b ? { 1 }() : f(0 BAD< m)' '} else {' 'x = a >= b ? { 1 }() : f(0 ... m)' '}' >"$SWIFT_IN"
snap '[[6, ">", ">="], [7, "BAD<", "..."]]'; out=$(lines MyApp/L.swift); [ $? -eq 0 ] && ok || ko "a block of its own: $out"; has '[6]' "$out" 'the rest of it is tested'
[ "$(cat "$SWIFT_OUT")" = "$(sed 's/BAD</.../' "$SWIFT_IN")" ] && ok || ko "only that line changed: $(cat "$SWIFT_OUT")"
printf '%s\n' 'if __SwiftMutator.activeMutant == 7 {' 'x = 1' '} else {' 'x = 2' '}' 'y = 0 BAD< 1' >"$tmp/behind.swift"
[ -z "$(eval "$(sed -n '/^in_block()/,/^}/p' "$dr")"; in_block "$tmp/behind.swift" 6)" ] && ok || ko 'a line behind the block is no mutant'
# an error on the function or the stack around the mutants: that function goes back to its own code, and those nobody tests
cat >"$tmp/orig.swift" <<'S'
struct Card: View {
  var title: some View {
    VStack { Text(a > b ? "x" : "y") }
  }
  func far() -> Bool {
    return a > b
  }
  func kept() -> Int {
    return a + b
  }
}
S
cat >"$SWIFT_IN" <<'S'
import class Foundation.ProcessInfo
struct Card: View {
  var title: some View { // BADHERE
    VStack { if __SwiftMutator.activeMutant == 1 {
      Text(a >= b ? "x" : "y")
    } else {
      Text(a > b ? "x" : "y")
    } }
  }
  func far() -> Bool {
    if __SwiftMutator.activeMutant == 2 {
      return a >= b
    } else {
      return a > b
    }
  }
  func kept() -> Int {
    return { if __SwiftMutator.activeMutant == 3 { a - b } else { a + b } }()
  }
}
S
cp "$w/MyApp/L.swift" "$tmp/L"; cp "$tmp/orig.swift" "$w/MyApp/L.swift"
at=3; snap '[[1, ">=", ">"], [2, ">=", ">"], [3, "-", "+"]]'; jq '.[1].position.line = 99' "$SNAPS" >"$tmp/s" && mv "$tmp/s" "$SNAPS"
sed -i.bak "s/(own \&\& \/BAD\/)/\/BADHERE\/ || (own \&\& \/BAD\/)/" "$tmp/bin/muter"; rm "$tmp/bin/muter.bak"
ln -s "$tmp" "$tmp.link"; sed -i.bak 's|"$m/$f" "$n" "$c" "$n"; exit 1|"${ERR_AT:-$m}/$f" "$n" "$c" "$n"; exit 1|' "$tmp/bin/muter"
out=$(ERR_AT="$tmp.link/w9_muter_mutated" lines MyApp/L.swift); [ $? -eq 0 ] && ok || ko "the compiler writes the path through a link: $out"; rm "$tmp.link"
# (muter puts an import at the top, which has the word class in it)
out=$(lines MyApp/L.swift); [ $? -eq 0 ] && ok || ko "an error on the function: $out"; has '[3]' "$out" 'the mutant of the other function is tested'
has '(with all of title: Swift does not say which part)' "$out" 'the function is named'; [ "$(grep -c 'left out' <<<"$out")" = 1 ] && ok || ko "the one off the changed lines is not: $out"
sed -n '2,9p' "$SWIFT_OUT" | cmp -s - <(sed -n '1,7p' "$tmp/orig.swift"; echo '  func kept() -> Int {') && ok || ko "both functions have their own code: $(cat "$SWIFT_OUT")"
has 'activeMutant == 3' "$(cat "$SWIFT_OUT")" 'the third keeps its mutant'; [ "$(grep -c '<run-without' "$MUTER_LOG")" = 2 ] && ok || ko 'one more build'
sed -i.bak 's/ [/][/] BADHERE//; 1s/$/ \/\/ BADHERE/' "$SWIFT_IN"; out=$(lines MyApp/L.swift); [ $? -eq 1 ] && ok || ko "an error in no function: $out"; hasnt 'Mutation Score' "$out" 'gives no score'
cp "$tmp/L" "$w/MyApp/L.swift"
mv "$tmp/bin/muter.lines" "$tmp/bin/muter"
out=$(MUTER_FAIL=1 lines MyApp/L.swift); [ $? -eq 255 ] && ok || ko "the first step fails: $out"; hasnt '<run' "$(cat "$MUTER_LOG")" 'nothing after it'
sed -i.bak 's/^exclude:$/exclude: [a,/' "$w/muter.conf.yml"; out=$(lines MyApp/L.swift); has 'cannot be rewritten' "$out" 'a list over several lines'; [ "$(cat "$MUTER_LOG")" = '<run>' ] && ok || ko "run whole: $(cat "$MUTER_LOG")"
printf '{"executable": "x", "exclude": ["L.swift"]}' >"$w/muter.conf.json"; rm "$w/muter.conf.yml" "$w/muter.conf.yml.bak"; lines MyApp/L.swift >/dev/null; [ "$(jq -c '[.exclude, .coverageThreshold]' "$MUTER_CONF")" = "$(cd "$w" && find . -name '*.swift' -type f ! -path ./MyApp/L.swift | jq -Rnc '[["/DerivedData/", "/SourcePackages/", "/.build/"] + [inputs], -1]')" ] && ok || ko "json: $(cat "$MUTER_CONF")"
printf '{"executable": "/usr/bin/xcodebuild", "arguments": ["test"]}' >"$w/muter.conf.json"; lines MyApp/L.swift >/dev/null; [ "$(jq -r .executable "$MUTER_CONF")" = "$repo/plugins/tdd-team/scripts/mutation-tools/xcodebuild" ] && ok || ko "json, its xcodebuild: $(cat "$MUTER_CONF")"
jq '.commands.mutation = "muter run --operators SwapTernary --files-to-mutate"' "$tmp/p" >"$w/.claude/paths.json"; out=$(lines MyApp/L.swift); has 'commands.mutation has --operators' "$out" 'an option the two steps do not have'; [ "$(cat "$MUTER_LOG")" = '<run>' ] && ok || ko 'is run whole'
out=$(mut mutation --changed); [ $? -eq 2 ] && ok || ko "--changed without a file: $out"
cp "$tmp/p" "$w/.claude/paths.json"; echo p >"$w/MyApp/Package.swift"; out=$(lines MyApp/Package.swift); has 'no mutants on the changed lines' "$out" 'the manifest of a package'; rm "$w/MyApp/Package.swift"
clean 'all of them'; git -C "$w" checkout -q -- .; mv "$tmp/bin/muter.ok" "$tmp/bin/muter"

# an xcodebuild configuration: the tests of the files first, all of them only for a mutant those let through
rel="$tmp/rel"; mkdir "$rel"
cat >"$rel/xcodebuild" <<'X'
#!/usr/bin/env bash
some=all; for a in "$@"; do case "$a" in -only-testing:MyAppTests/*) some=related ;; esac; done
echo "$some ${MUTER_ACTIVE_MUTANT:--} $*" >>"$XC_LOG"
case " $* " in *' -showBuildSettings '*) exit ;; *' -enableCodeCoverage '*) mkdir -p DerivedData/Build; echo x >DerivedData/Build/Coverage.profdata; echo "$PWD/r.xcresult" ;; esac
case " ${XC_FAIL:-} " in *" $some:${MUTER_ACTIVE_MUTANT:--} "*) echo "Test run with 9 tests failed after 1 second with 1 issue. ($some)"; exit 65 ;; *" hang:$some:${MUTER_ACTIVE_MUTANT:--} "*) sleep 60 ;;
  *" slow:$some:${MUTER_ACTIVE_MUTANT:--} "*) echo "Test case 'ShopTests.adds()' failed on 'My Mac' (0.1 seconds)"; sleep 60; exit 65 ;;
  *" named:$some:${MUTER_ACTIVE_MUTANT:--} "*) echo "Test case 'ShopTests.saysItFailed()' passed on 'My Mac' (0.1 seconds)"; echo '✔ Test "a run that failed after 2 seconds" passed after 0.1 seconds.'; sleep 2 ;;
  *" again:$some:${MUTER_ACTIVE_MUTANT:--} "*) echo "Test case 'ShopTests.adds()' failed on 'My Mac' (0.1 seconds)"; sleep 2; echo "Test case 'ShopTests.adds()' passed on 'My Mac' (0.1 seconds)" ;; esac
echo "passed ($some)"
X
cat >"$rel/muter" <<'X'
#!/usr/bin/env bash
c=$3; cp "$c" "$MUTER_CONF"; x=$(sed -n 's/^executable: "\(.*\)"/\1/p' "$c")
say() { case "$2" in *'failed after'*|*'TEST FAILED'*) echo "$1 mutant killed" ;; *error:*) echo "$1 build error" ;; *) echo "$1 mutant survived" ;; esac; }
"$x" test -scheme A $XC_ARGS -showBuildSettings
"$x" test -scheme A $XC_ARGS -enableCodeCoverage YES | grep -c xcresult; [ -e DerivedData/Build/Coverage.profdata ] && echo HAS-PROFILE
export IS_MUTER_RUNNING=YES; out=$("$x" test -scheme A $XC_ARGS) || { echo "baseline failed: $out"; exit 255; }
for m in 1 2 3; do say $m "$(MUTER_ACTIVE_MUTANT=$m "$x" test-without-building -xctestrun m $XC_ARGS)"; done
echo 'Mutation Score of Test Suite: 50%'
X
printf '#!/bin/sh\ncase "$1" in xccov) exit "${XCCOV:-0}" ;; esac; exec "%s/bin/xcrun" "$@"\n' "$tmp" >"$rel/xcrun"; chmod +x "$rel/"*
printf '%s\n' "executable: $rel/xcodebuild" 'arguments:' '- test' 'mutationTestTimeout: 9' >"$w/muter.conf.yml"
mkdir -p "$w/MyAppTests"; echo 'struct Shop {}' >"$w/MyApp/Shop.swift"; echo 'final class ShopTests: XCTestCase {}' >"$w/MyAppTests/ShopTests.swift"; echo 'enum Lone {}' >"$w/MyApp/Lone.swift"
export XC_LOG="$tmp/xc.log" XC_ARGS=""
related() { : >"$XC_LOG"; TMPDIR="$tmp/own-tmp" PATH="$rel:$PATH" mut mutation "${1:-MyApp/Shop.swift}"; }
ran() { cut -d ' ' -f 1,2 "$XC_LOG" | paste -sd , -; }
out=$(XC_FAIL='related:1 all:2' related); [ $? -eq 0 ] && ok || ko "related tests first: $out"
[ "$(ran)" = 'all -,related -,related -,related 1,related 2,all 2,all -,related 3,all 3' ] && ok || ko "what ran: $(ran)"
has '1 mutant killed' "$out" 'caught by them'; has '2 mutant killed' "$out" 'caught by another test only'; has '3 mutant survived' "$out" 'missed by all'
has '1 mutants caught by the test classes for these files, 2 needed all tests' "$out" 'says how it went'; has 'MyAppTests/ShopTests' "$out" 'and names them'
hasnt HAS-PROFILE "$out" 'code they do not reach is not left out'
has 'mutationTestTimeout: 86400' "$(cat "$MUTER_CONF")" 'the limit is kept outside muter'; hasnt 'mutationTestTimeout: 9' "$(cat "$MUTER_CONF")" 'instead of there'
clean 'a run with related tests'
out=$(XC_FAIL='all:2 all:-' related); [ $? -eq 1 ] && ok || ko "all tests fail without a mutant: $out"; has 'device-run: no score' "$out" 'gives no score'; has 'failed after 1 second' "$out" 'shows the failing test'
[ "$(ran)" = 'all -,related -,related -,related 1,all 1,related 2,all 2,all -' ] && ok || ko "and stops testing: $(ran)"
out=$(XC_FAIL='related:-' related); has 'all tests ran for every mutant' "$out" 'they fail without a mutant: all run'; has 'their coverage run failed' "$out" 'says why'; [ "$(ran)" = 'all -,related -,all -,all -,all 1,all 2,all 3' ] && ok || ko "all: $(ran)"
has HAS-PROFILE "$(XCCOV=1 related)" 'no coverage from them: all run, coverage kept'
has 'no test class belongs to these files' "$(related MyApp/Lone.swift)" 'a file without tests of its own'; hasnt related "$(ran)" 'runs all of them'
out=$(XC_ARGS='-only-testing:MyAppTests -skip-testing:MyAppTests/Slow' related); hasnt 'all tests ran' "$out" 'a target the project chose'; hasnt '-only-testing:MyAppTests ' "$(grep ^related "$XC_LOG")" 'is narrowed'; has '-skip-testing:MyAppTests/Slow' "$(grep ^related "$XC_LOG")" 'what it leaves out stays out'
has 'none of them is among the tests' "$(XC_ARGS='-only-testing Other' related)" 'another target'
# the run of a mutant ends at its first failing test
has '1 mutant killed' "$(SECONDS=0; XC_FAIL='slow:related:1' related; echo "took $SECONDS" >"$tmp/took")" 'a failing test, and the rest of a long run'; [ "$(cut -d ' ' -f 2 "$tmp/took")" -lt 25 ] && ok || ko "the rest was waited for: $(cat "$tmp/took")"; [ "$(ran)" = 'all -,related -,related -,related 1,related 2,all 2,related 3,all 3' ] && ok || ko "and no other tests: $(ran)"
out=$(XC_FAIL='named:related:1' related); has '1 mutant survived' "$out" 'a test that passed, with failed in its name, is no failure'
out=$(XC_ARGS='-retry-tests-on-failure' XC_FAIL='again:related:1' related); has '1 mutant survived' "$out" 'a test that may try again is left to do so'
sed -i.bak 's/Timeout: 9/Timeout: 1/' "$w/muter.conf.yml"; rm "$w/muter.conf.yml.bak"; out=$(XC_FAIL='hang:related:1' related); grep -q 'related 1' "$XC_LOG" && [ "$(ran)" = 'all -,related -,related -,related 1,related 2,all 2,related 3,all 3' ] && ok || ko "a mutant that never ends is ended and caught: $(ran)"
rm "$w/MyApp/Shop.swift" "$w/MyApp/Lone.swift" "$w/MyAppTests/ShopTests.swift"; git -C "$w" checkout -q -- .; clean 'all of these'

# the score is the verifier's to judge: a run that gave one, or found nothing to change, ends with 0 whatever the tool says
p2="$tmp/ts"; git init -q -b main "$p2"; mkdir -p "$p2/.claude" "$p2/src"; echo 1 >"$p2/src/a.ts"
echo '{"stack": "typescript", "src": ["src/*"], "test": ["test/*"], "commands": {"mutation": "mutool run"}}' >"$p2/.claude/paths.json"
printf '#!/bin/sh\necho "$MU_OUT"; exit "$MU_EXIT"\n' >"$tmp/bin/mutool"; chmod +x "$tmp/bin/mutool"
mu() { (cd "$p2" && MU_OUT=$1 MU_EXIT=$2 "$shell" "$dr" mutation src/a.ts 2>&1); }
for x in 'ERROR Final mutation score 40.00 under breaking threshold 80, setting exit code to 1 (failure).' 'Success: false, Quality rating: E' 'Mutation Score of Test Suite: 12%' "Muter wasn't able to discover any code it could mutation test."; do
  out=$(mu "$x" 255); [ $? -eq 0 ] && ok || ko "it ran: $out"; has "$x" "$out" 'and its output is shown'
done
out=$(mu 'There were failed tests in the initial test run.' 1); [ $? -eq 1 ] && ok || ko "it never began: $out"
out=$(mu 'all killed' 0); [ $? -eq 0 ] && ok || ko "a plain pass: $out"
mv "$tmp/bin/mutool" "$tmp/bin/gone"; out=$(mu x 0); [ $? -eq 127 ] && ok || ko "the tool is missing: $out"; has 'not found' "$out" 'says so'

# a run that never ends is stopped with all it started, gives everything back and says so
jq '.check_limit = 2' "$tmp/p" >"$w/.claude/paths.json"
printf '#!/bin/sh\necho $$ >"%s/hung"; trap "" TERM; sleep 41 & echo $! >>"%s/hung"; wait; sleep 42\n' "$tmp" "$tmp" >"$tmp/bin/hang"; chmod +x "$tmp/bin/hang"
gone() { local p i; while read -r p; do i=0; while kill -0 "$p" 2>/dev/null; do i=$((i + 1)); [ $i -lt 20 ] || return 1; sleep 0.2; done; done <"$tmp/hung"; }   # a killed process may take a moment to go
mv "$tmp/bin/muter" "$tmp/bin/muter.ok"; cp "$tmp/bin/hang" "$tmp/bin/muter"
out=$(TDD_LIMIT_TICK=1 mut mutation MyApp/A.swift); [ $? -eq 124 ] && ok || ko "a mutation run that hangs: $out"
has 'mutation was stopped: still running after 2 minutes' "$(tail -1 <<<"$out")" 'its last line'; gone && ok || ko 'muter or what it started still runs'; clean 'a run that hung'
mv "$tmp/bin/muter.ok" "$tmp/bin/muter"; mv "$tmp/bin/xcodebuild" "$tmp/bin/xcodebuild.ok"; cp "$tmp/bin/hang" "$tmp/bin/xcodebuild"
out=$(TDD_LIMIT_TICK=1 mut test); [ $? -eq 124 ] && ok || ko "tests that hang: $out"; gone && ok || ko 'the tests still run'; clean 'tests that hung'
mv "$tmp/bin/xcodebuild.ok" "$tmp/bin/xcodebuild"
# in a folder macOS guards, the copy goes to the cache folder; elsewhere it stays beside the checkout
h="$tmp/home dir"; mkdir -p "$h/Documents"; cp "$tmp/p" "$w/.claude/paths.json"; d="$h/Documents/proj"; cp -R "$proj" "$d"; rm -rf "$d/.git/worktrees" "$d/.git/tdd-team"; cp "$w/.claude/paths.json" "$d/.claude/paths.json"; mkdir -p "$d/MyApp"; echo a >"$d/MyApp/A.swift"
mv "$tmp/bin/muter" "$tmp/bin/muter.ok"; printf '#!/bin/sh\necho "PWD=$PWD"; cp "%s" "%s"; exec "%s/bin/muter.ok" "$@"\n' "$d/.git/tdd-team/artifacts.json" "$tmp/seen" "$tmp" >"$tmp/bin/muter"; chmod +x "$tmp/bin/muter"
out=$(cd "$d" && HOME="$h" TDD_OUTSIDE=1 TDD_OUTSIDE_RUN=1 "$shell" "$dr" mutation MyApp/A.swift 2>&1); [ $? -eq 0 ] && ok || ko "in Documents: $out"
has "PWD=$h/Library/Caches/tdd-team/mutation/proj-" "$out" 'not in Documents'; has HAS-SOURCE "$out" 'with the sources'
[ "$(ls "$h/Documents")" = proj ] && [ -z "$(ls "$h/Library/Caches/tdd-team/mutation")" ] && ok || ko 'nothing stays, there or in the cache'
jq -e --arg p "$h/Library/Caches/tdd-team/mutation/proj-" 'length == 3 and all(.[]; .path | startswith($p))' "$tmp/seen" >/dev/null && ok || ko "recorded: $(cat "$tmp/seen")"
mv "$tmp/bin/muter.ok" "$tmp/bin/muter"

echo "device-run tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
