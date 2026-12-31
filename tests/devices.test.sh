#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/devices: per-unit simulator clones (xcrun simctl clone) recorded in
# <git common dir>/tdd-team/devices.json, listed, turned into -destination words, deleted, and checked by
# doctor. xcrun is a stub on PATH that keeps a fake device list in $SIM_DB.
# Usage: tests/devices.test.sh [bash-binary]
# shellcheck disable=SC2015,SC2016,SC2181  # ok||ko checks, literal $ in -c, exit codes read after $( )
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
dev="$repo/plugins/tdd-team/scripts/devices"
shell=${1:-bash}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/devices-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT

pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
has() { case "$2" in *"$1"*) ok ;; *) ko "$3: lacks '$1' in: $2" ;; esac; }
hasnt() { case "$2" in *"$1"*) ko "$3: has '$1' in: $2" ;; *) ok ;; esac; }

# xcrun stub: simctl list devices available -j | clone UDID NAME | delete UDID | shutdown UDID
mkdir -p "$tmp/bin"
cat >"$tmp/bin/xcrun" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$SIM_LOG"
until mkdir "$SIM_DB.lock" 2>/dev/null; do sleep 0.05; done; trap 'rmdir "$SIM_DB.lock"' EXIT   # the fake list is one file
[ "$1" = simctl ] || exit 9
shift
case "$1" in
  list) [ -z "${SIM_FAIL_LIST:-}" ] || { echo "CoreSimulatorService connection became invalid" >&2; exit 1; }
    jq '{devices: (group_by(.rt) | map({key: .[0].rt, value: map(del(.rt))}) | from_entries)}' "$SIM_DB" ;;
  create)   # create NAME TYPE [RUNTIME]
    case "$3" in *99*) echo "Invalid device type: $3" >&2; exit 2 ;; esac
    n=$(jq '[length, (.[].udid | select(startswith("C0FFEE00")) | .[-12:] | tonumber + 1)] | max' "$SIM_DB"); new=$(printf 'C0FFEE00-0000-0000-0000-%012d' "$n")
    jq --arg t "$3" --arg r "${4:-com.apple.CoreSimulator.SimRuntime.iOS-26-0}" --arg n "$2" --arg u "$new" \
      '. + [{rt: $r, deviceTypeIdentifier: $t, name: $n, udid: $u, state: "Shutdown", isAvailable: true}]' "$SIM_DB" >"$SIM_DB.t" && mv "$SIM_DB.t" "$SIM_DB"
    echo "$new" ;;
  delete) jq --arg u "$2" 'map(select(.udid != $u))' "$SIM_DB" >"$SIM_DB.t" && mv "$SIM_DB.t" "$SIM_DB" ;;
  shutdown) exit 0 ;;
  *) exit 9 ;;
esac
EOF
chmod +x "$tmp/bin/xcrun"
cat >"$tmp/sims.json" <<'EOF'
[
 {"rt": "com.apple.CoreSimulator.SimRuntime.iOS-18-2", "name": "iPhone 16", "deviceTypeIdentifier": "type.iPhone-16", "udid": "AAAA0000-0000-0000-0000-000000000182", "state": "Shutdown", "isAvailable": true},
 {"rt": "com.apple.CoreSimulator.SimRuntime.iOS-26-0", "name": "iPhone 16", "deviceTypeIdentifier": "type.iPhone-16", "udid": "AAAA0000-0000-0000-0000-000000000260", "state": "Shutdown", "isAvailable": true},
 {"rt": "com.apple.CoreSimulator.SimRuntime.iOS-26-0", "name": "iPad Pro 13-inch (M4)", "deviceTypeIdentifier": "type.iPad-M4", "udid": "BBBB0000-0000-0000-0000-000000000260", "state": "Booted", "isAvailable": true}
]
EOF
export PATH="$tmp/bin:$PATH" SIM_DB="$tmp/sims.json" SIM_LOG="$tmp/sim.log"
: >"$SIM_LOG"

proj="$tmp/proj"
git init -q -b main "$proj"
git -C "$proj" config user.email t@example.com; git -C "$proj" config user.name t
mkdir -p "$proj/.claude"
cat >"$proj/.claude/paths.json" <<'EOF'
{"stack": "swift", "src": ["MyApp/*"], "test": ["MyAppTests/*"],
 "devices": ["iPhone 16,OS=26.0", "iPad Pro 13-inch (M4)"],
 "commands": {"test": "xcodebuild test -scheme MyApp {destinations} -quiet"}}
EOF
git -C "$proj" add -A && git -C "$proj" commit -qm init
git -C "$proj" switch -q -c feat/7-cart
manifest="$proj/.git/tdd-team/devices.json"
run() { (cd "${CWD:-$proj}" && "$shell" "$dev" "$@" 2>&1); }

# --- clone ---------------------------------------------------------------------------------------------
out=$(run clone); code=$?
[ "$code" -eq 0 ] && ok || ko "clone: exit $code ($out)"
has 'cloned iPhone 16,OS=26.0 → tdd-team feat-7-cart iPhone 16' "$out" 'clone names the copy'
[ "$(jq length "$manifest")" = 2 ] && ok || ko "two clones recorded: $(cat "$manifest" 2>/dev/null)"
grep -q 'create tdd-team feat-7-cart iPhone 16 type.iPhone-16 com.apple.CoreSimulator.SimRuntime.iOS-26-0' "$SIM_LOG" && ok || ko "OS=26.0 picks the 26.0 runtime: $(cat "$SIM_LOG")"
grep -q 'shutdown' "$SIM_LOG" && ko 'a simulator someone is using was shut down' || ok
[ "$(jq -r '.[0].unit' "$manifest")" = feat/7-cart ] && ok || ko 'unit defaults to the branch'
out=$(run clone); [ $? -eq 0 ] && ok || ko "clone again: $out"
has 'already cloned' "$out" 'clone is idempotent'
[ "$(jq length "$manifest")" = 2 ] && ok || ko 'no second copy'
out=$(run clone --unit fix/9-other); [ "$(jq length "$manifest")" = 4 ] && ok || ko "explicit unit: $out"

# --- list and destinations ----------------------------------------------------------------------------
out=$(run list)
has 'feat/7-cart' "$out" 'list shows the unit'
has 'C0FFEE00' "$out" 'list shows the udid'
out=$(run destinations); [ $? -eq 0 ] && ok || ko "destinations: $out"
[ "$(grep -c -- '-destination' <<<"$out")" = 2 ] && ok || ko "one -destination per device: $out"
has "-destination 'platform=iOS Simulator,id=C0FFEE00-0000-0000-0000-000000000003'" "$out" 'destination by id'
out=$(run destinations --unit nope/1-x); [ $? -eq 0 ] && ok || ko "no clones: $out"
has "-destination 'platform=iOS Simulator,name=iPhone 16,OS=26.0'" "$out" 'no clones: the base devices by name'
out=$(run udid 'iPad Pro 13-inch (M4)'); has 'C0FFEE00' "$out" 'udid of one clone by base name'
out=$(run udid 'Nope'); [ $? -eq 1 ] && ok || ko "unknown base name: $out"

# --- delete --------------------------------------------------------------------------------------------
out=$(run delete --unit fix/9-other); [ $? -eq 0 ] && ok || ko "delete: $out"
[ "$(jq length "$manifest")" = 2 ] && ok || ko 'that unit dropped'
[ "$(jq '[.[] | select(.name | startswith("tdd-team fix-9-other"))] | length' "$SIM_DB")" = 0 ] && ok || ko 'its simulators deleted'
[ "$(jq '[.[] | select(.udid | startswith("AAAA") or startswith("BBBB"))] | length' "$SIM_DB")" = 3 ] && ok || ko 'base devices untouched'
# a recorded udid that now names a device we did not clone is never deleted
jq '(.[0].udid) = "AAAA0000-0000-0000-0000-000000000182"' "$manifest" >"$tmp/m" && mv "$tmp/m" "$manifest"
out=$(run delete)
jq -e 'any(.[]; .udid == "AAAA0000-0000-0000-0000-000000000182")' "$SIM_DB" >/dev/null && ok || ko 'a base device is never deleted'
has 'skip' "$out" 'mismatched entry skipped'

# --- doctor --------------------------------------------------------------------------------------------
run clone >/dev/null
jq '. + [{"rt": "com.apple.CoreSimulator.SimRuntime.iOS-26-0", "name": "tdd-team old-unit iPhone 16", "udid": "DEAD0000-0000-0000-0000-000000000001", "state": "Shutdown", "isAvailable": true}]' "$SIM_DB" >"$tmp/s" && mv "$tmp/s" "$SIM_DB"
jq '. + [{"unit": "gone/1", "base": "iPhone 16", "name": "tdd-team gone-1 iPhone 16", "udid": "FFFF0000-0000-0000-0000-000000000009"}]' "$manifest" >"$tmp/m" && mv "$tmp/m" "$manifest"
out=$(run doctor); code=$?
[ "$code" -eq 1 ] && ok || ko "doctor finds problems: exit $code ($out)"
has 'old records: 1 simulators' "$out" 'the clone of a finished branch that no longer exists'; hasnt 'missing: gone/1' "$out" 'which nobody misses'; hasnt 'left over' "$out" 'nor is it left over'
has 'unrecorded: tdd-team old-unit iPhone 16' "$out" 'clone made elsewhere'
has 'devices: iPhone 16,OS=26.0 ok' "$out" 'base devices found'
out=$(run doctor --fix)
[ "$(jq '[.[] | select(.unit == "gone/1")] | length' "$manifest")" = 0 ] && ok || ko 'doctor --fix drops missing entries'
jq -e 'any(.[]; .udid == "DEAD0000-0000-0000-0000-000000000001")' "$SIM_DB" >/dev/null && ok || ko 'doctor never deletes unrecorded simulators'

# a simulator deleted by hand: clone makes it again instead of trusting the record
gone=$(jq -r '[.[] | select(.unit == "feat/7-cart")][0].udid' "$manifest")
jq --arg u "$gone" 'map(select(.udid != $u))' "$SIM_DB" >"$tmp/s" && mv "$tmp/s" "$SIM_DB"
run clone >/dev/null
[ "$(jq '[.[] | select(.unit == "feat/7-cart")] | length' "$manifest")" = 2 ] && ok || ko 'the unit has its two simulators again'
jq -e --arg u "$gone" 'any(.[]; .udid == $u)' "$manifest" >/dev/null && ko 'the stale record stayed' || ok
# simctl out of reach (the sandbox): nothing is concluded from an empty list
before=$(cat "$manifest")
for a in clone delete doctor 'doctor --fix'; do
  # shellcheck disable=SC2086  # two words
  out=$(SIM_FAIL_LIST=1 run $a); [ $? -eq 1 ] && ok || ko "simctl fails: $a exits 1 ($out)"
  has 'simctl' "$out" "$a says why"
done
[ "$(cat "$manifest")" = "$before" ] && ok || ko 'records dropped because simctl could not answer'
out=$(run destination); [ "$(grep -c -- '-destination' <<<"$out")" = 1 ] && ok || ko "destination: the first one only ($out)"
# units working at the same time never lose each other's records
for i in 1 2 3 4; do run clone --unit "par/$i" >/dev/null & done; wait
[ "$(jq '[.[] | select(.unit | startswith("par/"))] | length' "$manifest")" = 8 ] && ok || ko "parallel clones all recorded: $(jq -c 'map(.unit)' "$manifest")"

# --- the simulator for mutation testing (mutation_device) --------------------------------------------------
cp "$proj/.claude/paths.json" "$tmp/plain.json"
mdev() { jq --arg d "$1" '.mutation_device = $d' "$tmp/plain.json" >"$proj/.claude/paths.json"; }
set1=$(run destination)
out=$(run mutation); [ "$out" = "$set1" ] && ok || ko "no mutation_device: the first of the set ($out)"
mdev 'iPad Pro 13-inch (M4)'; n=$(jq length "$manifest")
out=$(run clone-mutation); [ $? -eq 0 ] && ok || ko "a listed device: $out"
[ "$(jq length "$manifest")" = "$n" ] && ok || ko 'a listed device gets no second simulator'
out=$(run mutation); has "id=$(run udid 'iPad Pro 13-inch (M4)')'" "$out" 'the simulator of the set it names'
mdev 'iPhone 16'; out=$(run mutation); has "id=$(run udid 'iPhone 16')'" "$out" 'the OS version may be left out'
mdev 'iPhone 16,OS=18.2'; before=$(run destinations)
out=$(run mutation); has "name=iPhone 16,OS=18.2'" "$out" 'not listed, no simulator yet: by name'
out=$(run clone-mutation); [ $? -eq 0 ] && [ "$(jq length "$manifest")" = $((n + 1)) ] && ok || ko "a device outside the list gets one of its own: $out"
u=$(jq -r '.[] | select(.for == "mutation") | .udid' "$manifest")
out=$(run mutation); has "id=$u'" "$out" 'and mutation testing uses it'
[ "$(run destinations)" = "$before" ] && ok || ko 'the tests never run on it'
run clone-mutation >/dev/null; [ "$(jq length "$manifest")" = $((n + 1)) ] && ok || ko 'made once'
jq '.devices += ["iPhone 16,OS=18.2"]' "$proj/.claude/paths.json" >"$tmp/p" && cp "$tmp/p" "$proj/.claude/paths.json"
run clone >/dev/null; has "id=$u'" "$(run destinations)" 'listed later: it joins the set'
mdev 'iPhone 99'; out=$(run clone-mutation); [ $? -eq 1 ] && ok || ko "not installed: $out"
has 'mutation_device' "$out" 'names the setting'
has 'devices: iPhone 99 missing' "$(run doctor)" 'doctor reports it'
run delete >/dev/null; [ "$(jq '[.[] | select(.unit == "feat/7-cart")] | length' "$manifest")" = 0 ] && ok || ko 'delete removes it with the set'
cp "$tmp/plain.json" "$proj/.claude/paths.json"

# --- after the merge -----------------------------------------------------------------------------------
gone() { jq -r --arg u "$1" 'if any(.[]; .unit == $u) then "kept" else "gone" end' "$manifest"; }
is() { [ "$2" = "$1" ] && ok || ko "$3: want '$1', got '$2'"; }
printf '#!/bin/sh\n[ -z "$MERGED" ] || echo "$MERGED"\n' >"$tmp/bin/gh"; chmod +x "$tmp/bin/gh"; export MERGED=""
git -C "$proj" stash -q 2>/dev/null; git -C "$proj" update-ref refs/remotes/origin/main main
for b in fix/20-squashed fix/21-open fix/23-gone fix/24-open-too; do
  git -C "$proj" switch -q -c "$b" main; git -C "$proj" commit -q --allow-empty -m "$b"; run clone >/dev/null
done
git -C "$proj" switch -q -c feat/30-new main; git -C "$proj" worktree add -q "$tmp/w24" fix/24-open-too; git -C "$proj" branch -q -D fix/23-gone
run clone --unit feat/99-planned >/dev/null; is kept "$(gone feat/99-planned)" 'made before its branch: that one is not gone'
is gone "$(gone fix/23-gone)" 'the next clone deletes those of a branch that is gone'
run clone >/dev/null; is kept "$(gone feat/99-planned)" 'not even by the next clone'; is kept "$(gone fix/20-squashed)" 'an open branch keeps them'
tip() { git -C "$proj" rev-parse "$1"; }
MERGED="fix/20-squashed $(tip fix/20-squashed)
fix/21-open $(tip main)
fix/24-open-too $(tip fix/24-open-too)"
out=$(run doctor); has 'left over: 2 of fix/20-squashed, its branch is merged' "$out" 'doctor names those of a merged branch'; has '" clean' "$out" 'and the command'
hasnt fix/21-open "$out" 'commits after the merge: not done with'; hasnt fix/24-open-too "$out" 'open in a worktree: neither'
is kept "$(gone fix/20-squashed)" 'doctor deletes nothing'
out=$(run clean); is 0 $? "clean: $out"; is gone "$(gone fix/20-squashed)" 'clean deletes them'
is 'kept kept' "$(gone fix/21-open) $(gone fix/24-open-too)" 'and only them'
[ "$(jq '[.[] | select(.name | startswith("tdd-team fix-20"))] | length' "$SIM_DB")" = 0 ] && ok || ko 'the simulators themselves'
run delete --unit feat/99-planned >/dev/null; has 'no clones of a branch' "$(run clean)" 'nothing left to do'
mkdir -p "$tmp/xhome/Library/Developer/XCTestDevices/A" "$tmp/xhome/Library/Developer/XCTestDevices/B"
pgrep -x xcodebuild >/dev/null || has 'left over: 2 simulators Xcode made' "$(HOME="$tmp/xhome" run doctor)" 'copies Xcode left'

# --- errors and usage ----------------------------------------------------------------------------------
jq '.devices = ["iPhone 99"]' "$proj/.claude/paths.json" >"$tmp/p" && cp "$tmp/p" "$proj/.claude/paths.json"
out=$(run clone --unit z/1); [ $? -eq 1 ] && ok || ko "missing base device: $out"
has 'iPhone 99' "$out" 'names the missing device'
jq 'del(.devices)' "$tmp/p" >"$proj/.claude/paths.json"
out=$(run clone --unit z/2); [ $? -eq 1 ] && ok || ko "no devices configured: $out"
has 'devices' "$out" 'says the key is missing'
for a in '' nope 'clone --unit' 'clone --unit -x' 'clone --unit "a b"' 'udid' 'list x'; do
  eval "set -- $a"
  out=$(run "$@"); [ $? -eq 2 ] && ok || ko "usage: '$a' ($out)"
done
out=$(CWD="$tmp" run list); [ $? -eq 1 ] && ok || ko "outside git: $out"

echo "devices tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
