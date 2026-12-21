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
[ "$1" = simctl ] || exit 9
shift
case "$1" in
  list) jq '{devices: (group_by(.rt) | map({key: .[0].rt, value: map(del(.rt))}) | from_entries)}' "$SIM_DB" ;;
  clone)
    [ -n "${SIM_FAIL_CLONE:-}" ] && { echo "clone failed" >&2; exit 3; }
    src=$(jq -c --arg u "$2" '.[] | select(.udid == $u)' "$SIM_DB")
    [ -n "$src" ] || { echo "Invalid device: $2" >&2; exit 2; }
    n=$(jq length "$SIM_DB"); new=$(printf 'C0FFEE00-0000-0000-0000-%012d' "$n")
    jq --argjson s "$src" --arg n "$3" --arg u "$new" '. + [$s + {name: $n, udid: $u, state: "Shutdown"}]' "$SIM_DB" >"$SIM_DB.t" && mv "$SIM_DB.t" "$SIM_DB"
    echo "$new" ;;
  delete) jq --arg u "$2" 'map(select(.udid != $u))' "$SIM_DB" >"$SIM_DB.t" && mv "$SIM_DB.t" "$SIM_DB" ;;
  shutdown) exit 0 ;;
  *) exit 9 ;;
esac
EOF
chmod +x "$tmp/bin/xcrun"
cat >"$tmp/sims.json" <<'EOF'
[
 {"rt": "com.apple.CoreSimulator.SimRuntime.iOS-18-2", "name": "iPhone 16", "udid": "AAAA0000-0000-0000-0000-000000000182", "state": "Shutdown", "isAvailable": true},
 {"rt": "com.apple.CoreSimulator.SimRuntime.iOS-26-0", "name": "iPhone 16", "udid": "AAAA0000-0000-0000-0000-000000000260", "state": "Shutdown", "isAvailable": true},
 {"rt": "com.apple.CoreSimulator.SimRuntime.iOS-26-0", "name": "iPad Pro 13-inch (M4)", "udid": "BBBB0000-0000-0000-0000-000000000260", "state": "Booted", "isAvailable": true}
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
grep -q 'clone AAAA0000-0000-0000-0000-000000000260 ' "$SIM_LOG" && ok || ko 'OS=26.0 picks the 26.0 runtime'
grep -q 'shutdown BBBB0000' "$SIM_LOG" && ok || ko 'a booted base is shut down before it is cloned'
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
has 'missing: gone/1' "$out" 'recorded clone that no longer exists'
has 'unrecorded: tdd-team old-unit iPhone 16' "$out" 'clone made elsewhere'
has 'devices: iPhone 16,OS=26.0 ok' "$out" 'base devices found'
out=$(run doctor --fix)
[ "$(jq '[.[] | select(.unit == "gone/1")] | length' "$manifest")" = 0 ] && ok || ko 'doctor --fix drops missing entries'
jq -e 'any(.[]; .udid == "DEAD0000-0000-0000-0000-000000000001")' "$SIM_DB" >/dev/null && ok || ko 'doctor never deletes unrecorded simulators'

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
