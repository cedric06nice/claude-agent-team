#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/wait-result: waits for a file or bundle to appear and settle, needs a
# bundle's Info.plist, times out with exit 4, and rejects bad arguments. Fast polls via TDD_WAIT_POLL.
# Usage: tests/wait-result.test.sh [bash-binary]
# shellcheck disable=SC2015,SC2016,SC2181  # ok||ko checks, literal $ in -c, exit codes read after $( )
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
wr="$repo/plugins/tdd-team/scripts/wait-result"
shell=${1:-bash}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/wait-result-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
export TDD_WAIT_POLL=1

pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
has() { case "$2" in *"$1"*) ok ;; *) ko "$3: lacks '$1' in: $2" ;; esac; }

# an existing, settled file returns at once
echo finished >"$tmp/out.txt"
out=$("$shell" "$wr" "$tmp/out.txt" 1 2>&1); code=$?
[ "$code" -eq 0 ] && ok || ko "settled file: exit $code ($out)"
has 'is complete' "$out" 'settled file says complete'

# a file that appears later, while the script waits
( sleep 2; echo late >"$tmp/late.txt" ) &
out=$("$shell" "$wr" "$tmp/late.txt" 1 2>&1); code=$?
wait
[ "$code" -eq 0 ] && ok || ko "late file: exit $code ($out)"

# a bundle is complete only with its Info.plist, and only once it stops growing
mkdir -p "$tmp/R.xcresult/Data"
( for i in 1 2 3; do echo "$i" >>"$tmp/R.xcresult/Data/blob"; sleep 1; done; echo plist >"$tmp/R.xcresult/Info.plist" ) &
out=$("$shell" "$wr" "$tmp/R.xcresult" 1 2>&1); code=$?
wait
[ "$code" -eq 0 ] && ok || ko "bundle: exit $code ($out)"
[ -f "$tmp/R.xcresult/Info.plist" ] && ok || ko "bundle returned before its Info.plist"

# a background task's own output file is complete once it ends with how the task ended: a test run is silent for long
# while it compiles, and that is not the end
mkdir -p "$tmp/tasks"; o="$tmp/tasks/b1.output"; echo compiling >"$o"
( sleep 4; printf 'tests passed\n\n[exited with code 0]\n' >>"$o" ) &
"$shell" "$wr" "$o" 1 >/dev/null 2>&1; code=$?; got=$(tail -n 1 "$o"); wait
[ "$code" -eq 0 ] && [ "$got" = '[exited with code 0]' ] && ok || ko "background task: exit $code, returned at: $got"
printf 'x\n[killed]\n' >"$o"; "$shell" "$wr" "$o" 1 >/dev/null 2>&1; [ $? -eq 0 ] && ok || ko 'a killed task has ended too'

# timeout: exit 4 and says to call again; the minute line shows while waiting
mkdir -p "$tmp/never.xcresult"
start=$SECONDS
out=$("$shell" "$wr" "$tmp/never.xcresult" 1 2>&1); code=$?
[ "$code" -eq 4 ] && ok || ko "timeout exit 4, got $code"
has 'timed out after 1m' "$out" 'timeout message'
has 'bundle has no Info.plist yet' "$out" 'timeout says why'
has 'call again' "$out" 'timeout says to call again'
[ $((SECONDS - start)) -ge 59 ] && ok || ko "timed out too early ($((SECONDS - start))s)"
has 'waiting for' "$out" 'a progress line once a minute'

# usage
for a in '' 'x' "x 0" "x 61" "x abc" "x 1 2"; do
  # shellcheck disable=SC2086
  "$shell" "$wr" $a >/dev/null 2>&1; [ $? -eq 2 ] && ok || ko "usage: '$a'"
done

echo "wait-result tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
