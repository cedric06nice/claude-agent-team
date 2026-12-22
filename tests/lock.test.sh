#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/lock-lib.sh: one holder at a time, a dead holder's lock taken over by one session
# only, and nobody locked out for good.
# Usage: tests/lock.test.sh [bash-binary]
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
is() { if [ "$2" = "$1" ]; then ok; else ko "$3: want '$1', got '$2'"; fi; }

# a mkdir that also succeeds when the folder is there, as some systems' does when two callers are close together; and
# an mv and rm that are slow to start, so that what they were called for may have changed by then
mkdir -p "$tmp/bin"
real() { PATH=/usr/bin:/bin type -P "$1"; }
cat >"$tmp/bin/mkdir" <<'E2'
#!/bin/sh
"$MKDIR" "$@" 2>/dev/null
exit 0
E2
cat >"$tmp/bin/mv" <<'E2'
#!/bin/sh
sleep "0.$((($$ % 3) + 1))"
case "$0" in */mv) exec "$MV" "$@" ;; *) exec "$RM" "$@" ;; esac
E2
cp "$tmp/bin/mv" "$tmp/bin/rm"
MKDIR=$(real mkdir) MV=$(real mv) RM=$(real rm); export MKDIR MV RM
chmod +x "$tmp/bin/"*

# a session: takes the lock ROUNDS times, and says so when it was not alone or a count was lost
cat >"$tmp/session" <<'E2'
. "$LIB"
i=0
while [ $i -lt "$ROUNDS" ]; do
  lock_take "$DIR/lock" 60 || { echo "gave up" >>"$DIR/wrong"; exit 1; }
  (set -C; echo $$ >"$DIR/busy") 2>/dev/null || echo "two at once" >>"$DIR/wrong"
  n=$(cat "$DIR/count"); sleep 0.01; echo $((n + 1)) >"$DIR/count"
  "$RM" -f "$DIR/busy"
  lock_drop "$DIR/lock"
  i=$((i + 1))
done
E2
export LIB="$repo/plugins/tdd-team/scripts/lock-lib.sh"
sleep 0 & dead=$!; wait "$dead"
contest() {   # contest NAME SESSIONS ROUNDS [PATH-PREFIX] : all at once on $tmp/NAME/lock, which may exist already
  local i; export DIR="$tmp/$1" ROUNDS=$3
  mkdir -p "$DIR"; echo 0 >"$DIR/count"; : >"$DIR/wrong"
  for ((i = 0; i < $2; i++)); do PATH="${4:+$4:}$PATH" "$shell" "$tmp/session" & done; wait
  is '' "$(sort -u "$DIR/wrong")" "$1: one at a time"; is $(($2 * $3)) "$(cat "$DIR/count")" "$1: nothing lost"
}
contest plain 6 10
contest mkdir 6 5 "$tmp/bin"
for r in 1 2 3; do mkdir -p "$tmp/dead$r"; echo "$dead" >"$tmp/dead$r/lock"; contest "dead$r" 6 1 "$tmp/bin"; done
# a session died during its takeover: the others clear what it left, still one at a time
for r in 1 2 3; do mkdir -p "$tmp/left$r"; echo "$dead" >"$tmp/left$r/lock"; echo "$dead" >"$tmp/left$r/lock.break"; touch -t 202001010000 "$tmp/left$r/lock.break"; contest "left$r" 6 1 "$tmp/bin"; done
# a lock of an earlier version is a folder
mkdir -p "$tmp/folder/lock"; echo "$dead" >"$tmp/folder/lock/pid"; contest folder 4 1 "$tmp/bin"

cat >"$tmp/call" <<'E2'
. "$LIB"
"$@"
E2
call() { "$shell" "$tmp/call" "$@"; }   # the shell ends at once: what it takes is a dead owner's
takes() { if call lock_try "$L"; then ok; else ko "$1"; fi; }
leaves() { if call lock_try "$L"; then ko "$1"; else ok; fi; }
gone() { if [ -e "$1" ]; then ko "$2"; else ok; fi; }
L="$tmp/one"
echo $$ >"$L"; leaves 'took the lock of a live session'; is $$ "$(cat "$L")" 'and left it as it was'
rm -f "$L"; mkdir "$L"; echo $$ >"$L/pid"; leaves 'took a live lock of an earlier version'; rm -rf "$L"
: >"$L"; leaves 'took a lock whose owner is still writing its name'
touch -t 202001010000 "$L"; takes 'an owner that died before writing its name locks everybody out'
echo "$dead" >"$L"; : >"$L.break"; leaves 'took over while another session does'
touch -t 202001010000 "$L.break"; takes 'a takeover that died half way locks everybody out'
gone "$L.break" 'the takeover is over'
echo "$dead" >"$L"; echo "$dead" >"$L.break"; takes 'a takeover known to be dead is waited for'
echo "$dead" >"$L"; echo $$ >"$L.break"; touch -t 202001010000 "$L.break"; leaves 'cleared the takeover of a live session, however slow'; rm -f "$L.break"
call lock_drop "$L"; gone "$L" 'dropped'

# on Linux a sandbox can have processes of its own: a pid from another one says nothing here, dead or alive
mkdir -p "$tmp/linux"
cat >"$tmp/linux/readlink" <<'E2'
#!/bin/sh
echo "$SPACE"
E2
chmod +x "$tmp/linux/readlink"; PATH="$tmp/linux:$PATH"; export SPACE='pid:[1]'
takes 'a free lock'; case "$(cat "$L")" in *' pid:[1]') ok ;; *) ko "the lock does not say where its owner runs: $(cat "$L")" ;; esac
takes 'a dead owner of the same sandbox'
export SPACE='pid:[2]'; leaves 'took the lock of a session it cannot see'
echo "$$ pid:[1]" >"$L"; touch -t 202001010000 "$L"; takes 'a pid that is in use here keeps the lock of a dead session of another sandbox'
echo "$dead" >"$L"; takes 'a lock of 3.0.0 does not say where: its pid counts'
rm -f "$L"

version=$("$shell" --version | head -1)
echo "lock tests: $pass passed, $fail failed ($version)"
[ "$fail" -eq 0 ]
