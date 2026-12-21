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

mkdir -p "$tmp/bin"
cat >"$tmp/bin/xcrun" <<'EOF'
#!/usr/bin/env bash
[ "$1 $2" = "simctl list" ] || exit 9
cat <<'J'
{"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-26-0": [
  {"name": "iPhone 16", "udid": "AAAA0000-0000-0000-0000-000000000001", "state": "Shutdown", "isAvailable": true}]}}
J
EOF
chmod +x "$tmp/bin/xcrun"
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
   "test": "printf '<%s>' run {destinations} -quiet",
   "test_targeted": "printf '<%s>' run {destinations} -only-testing:{tests}",
   "coverage": "printf '<%s>' cov '{device:iPhone 16}'",
   "test_suites": {"ui": {"command": "printf '<%s>' ui {destinations}", "paths": ["MyAppUITests/*"]}, "fails": "sh -c 'exit 7'"}}}
EOF
git -C "$proj" add -A && git -C "$proj" commit -qm init
git -C "$proj" switch -q -c feat/7-cart
mkdir -p "$proj/.git/tdd-team"
echo '[{"unit": "feat/7-cart", "base": "iPhone 16", "name": "tdd-team feat-7-cart iPhone 16", "udid": "C0FFEE00-0000-0000-0000-000000000001"}]' >"$proj/.git/tdd-team/devices.json"
run() { (cd "$proj" && "$shell" "$dr" "$@" 2>&1); }

# --- placeholders ----------------------------------------------------------------------------------------
out=$(run test); code=$?
[ "$code" -eq 0 ] && ok || ko "test: exit $code ($out)"
has '<run><-destination><platform=iOS Simulator,id=C0FFEE00-0000-0000-0000-000000000001><-quiet>' "$out" '{destinations} → the unit clone, as separate words'
has 'slot 1 of 1' "$out" 'says which slot it holds'
out=$(run test_targeted AppTests/CartTests AppTests/PriceTests/testA)
has '<-only-testing:AppTests/CartTests><-only-testing:AppTests/PriceTests/testA>' "$out" '{tests} repeated per test'
out=$(run coverage)
has '<cov><C0FFEE00-0000-0000-0000-000000000001>' "$out" '{device:Name} → that clone udid'
out=$(run suite:ui)
has '<ui><-destination>' "$out" 'object-form suite'
out=$(run suite:fails); [ $? -eq 7 ] && ok || ko "the command's exit code comes back: $out"
[ -z "$(ls -A "$TDD_DEVICE_SLOTS" 2>/dev/null)" ] && ok || ko "slot left behind: $(ls "$TDD_DEVICE_SLOTS")"

# without clones, the base devices by name
git -C "$proj" switch -q -c feat/8-other
out=$(run test)
has '<platform=iOS Simulator,name=iPhone 16>' "$out" 'no clones: base device by name'
git -C "$proj" switch -q feat/7-cart

# --- refusals ----------------------------------------------------------------------------------------------
for a in 'test_targeted' 'test_targeted -x' 'test_targeted ../a' 'test_targeted "a;b"' 'lint' 'suite:nope' 'suite:../x' 'test extra' '--timeout' '--timeout x test' '--timeout 999 test' ''; do
  eval "set -- $a"
  out=$(run "$@"); code=$?
  [ "$code" -eq 2 ] || [ "$code" -eq 1 ] && ok || ko "refused '$a': exit $code ($out)"
  hasnt '<run>' "$out" "nothing ran for '$a'"
done

# --- capacity -----------------------------------------------------------------------------------------------
# a live holder: no slot within --timeout 0 → exit 5, nothing runs
mkdir -p "$TDD_DEVICE_SLOTS/slot-1"; sleep 30 & holder=$!; echo "$holder" >"$TDD_DEVICE_SLOTS/slot-1/pid"
out=$(run --timeout 0 test); code=$?
[ "$code" -eq 5 ] && ok || ko "busy: exit 5, got $code ($out)"
has 'all 1 simulator slots are busy' "$out" 'busy message'
hasnt '<run>' "$out" 'nothing ran while busy'
# the holder ends while we wait: the run goes ahead
( sleep 2; kill "$holder" 2>/dev/null; rm -rf "$TDD_DEVICE_SLOTS/slot-1" ) &
out=$(run --timeout 1 test); code=$?
[ "$code" -eq 0 ] && ok || ko "waited for a slot: exit $code ($out)"
has 'waiting for a simulator slot' "$out" 'says it waits'
wait 2>/dev/null
# a stale slot (its process is gone) is taken over
mkdir -p "$TDD_DEVICE_SLOTS/slot-1"; echo 999999 >"$TDD_DEVICE_SLOTS/slot-1/pid"
out=$(run --timeout 0 test); [ $? -eq 0 ] && ok || ko "stale slot reclaimed: $out"
# max from RAM when not configured: 8 GiB per running simulator, at least 1
jq 'del(.campaign)' "$proj/.claude/paths.json" >"$tmp/p" && cp "$tmp/p" "$proj/.claude/paths.json"
out=$(TDD_MEM_BYTES=34359738368 run test); has 'of 4' "$out" '32 GiB → 4 slots'
out=$(TDD_MEM_BYTES=4294967296 run test); has 'of 1' "$out" '4 GiB → 1 slot'

echo "device-run tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
