#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/lock-lib.sh: one holder at a time, a dead holder's lock taken over by one session
# only, and nobody locked out for good.
# Usage: tests/lock.test.sh [bash-binary]
# shellcheck disable=SC2015  # ok||ko checks
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
shell=${1:-bash}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/lock-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
is() { [ "$2" = "$1" ] && ok || ko "$3: want '$1', got '$2'"; }

# a mkdir that also succeeds when the folder is there, as some systems' does when two callers are close together; and
# an mv and rm that are slow to start, so that what they were called for may have changed by then
mkdir -p "$tmp/bin"
real() { PATH=/usr/bin:/bin type -P "$1"; }
printf '#!/bin/sh\n%s "$@" 2>/dev/null\nexit 0\n' "$(real mkdir)" >"$tmp/bin/mkdir"
for x in mv rm; do printf '#!/bin/sh\nsleep "0.$((($$ %% 3) + 1))"\nexec %s "$@"\n' "$(real $x)" >"$tmp/bin/$x"; done
chmod +x "$tmp/bin/"*

# a session: takes the lock ROUNDS times, and says so when it was not alone or a count was lost
cat >"$tmp/session" <<'E2'
. "$LIB"
i=0
while [ $i -lt "$ROUNDS" ]; do
  lock_take "$DIR/lock" 60 || { echo "gave up" >>"$DIR/wrong"; exit 1; }
  (set -C; echo $$ >"$DIR/busy") 2>/dev/null || echo "two at once" >>"$DIR/wrong"
  n=$(cat "$DIR/count"); sleep 0.01; echo $((n + 1)) >"$DIR/count"
  /bin/rm -f "$DIR/busy"
  lock_drop "$DIR/lock"
  i=$((i + 1))
done
E2
export LIB="$repo/plugins/tdd-team/scripts/lock-lib.sh"
dead=$("$shell" -c 'echo $$')
contest() {   # contest NAME SESSIONS ROUNDS [PATH-PREFIX] : all at once on $tmp/NAME/lock, which may exist already
  local i; export DIR="$tmp/$1" ROUNDS=$3
  mkdir -p "$DIR"; echo 0 >"$DIR/count"; : >"$DIR/wrong"
  for ((i = 0; i < $2; i++)); do PATH="${4:+$4:}$PATH" "$shell" "$tmp/session" & done; wait
  is '' "$(sort -u "$DIR/wrong")" "$1: one at a time"; is $(($2 * $3)) "$(cat "$DIR/count")" "$1: nothing lost"
}
contest plain 6 10
contest mkdir 6 5 "$tmp/bin"
for r in 1 2 3; do mkdir -p "$tmp/dead$r"; echo "$dead" >"$tmp/dead$r/lock"; contest "dead$r" 6 1 "$tmp/bin"; done
# a lock of an earlier version is a folder
mkdir -p "$tmp/folder/lock"; echo "$dead" >"$tmp/folder/lock/pid"; contest folder 4 1 "$tmp/bin"

try() { "$shell" -c '. "$LIB"; lock_try "$1"' _ "$1"; }   # the shell ends at once: what it takes is a dead owner's
L="$tmp/one"
echo $$ >"$L"; try "$L" && ko 'took the lock of a live session' || ok; is $$ "$(cat "$L")" 'and left it as it was'
rm -f "$L"; mkdir "$L"; echo $$ >"$L/pid"; try "$L" && ko 'took a live lock of an earlier version' || ok; rm -rf "$L"
: >"$L"; try "$L" && ko 'took a lock whose owner is still writing its name' || ok
touch -t 202001010000 "$L"; try "$L" && ok || ko 'an owner that died before writing its name locks everybody out'
echo "$dead" >"$L"; : >"$L.break"; try "$L" && ko 'took over while another session does' || ok
touch -t 202001010000 "$L.break"; try "$L" && ok || ko 'a takeover that died half way locks everybody out'
[ ! -e "$L.break" ] && ok || ko 'the takeover is over'
"$shell" -c '. "$LIB"; lock_drop "$1"' _ "$L"; [ ! -e "$L" ] && ok || ko 'dropped'

echo "lock tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
