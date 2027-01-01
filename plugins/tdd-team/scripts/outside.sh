#!/usr/bin/env bash
# outside.sh — runs the plugin's simulator scripts outside the Bash sandbox, for a call the guard has just allowed.
#
# The simulator service is out of reach inside the sandbox, and Claude Code cannot exclude a plugin's script by its
# path. Hooks run outside, so the guard starts the script itself and the call the agent then makes only follows it:
#   outside_start COMMON ROOT SCRIPT ARGS…   the guard, once every rule has passed
#   outside_join SCRIPT ARGS…                first thing in the script itself: follow that run, when there is one
#   outside_keep COMMON ROOT SCRIPT ARGS…     gate, which makes several such calls: this one waits as long as gate runs
#   outside.sh run DIR ID ROOT SCRIPT ARGS…  the run, detached from the hook
#
# What may run is fixed: device-run, which on a Swift project runs only xcodebuild test, xcodebuild build and muter
# run as paths.json has them, devices, which makes, lists and deletes the campaign's own simulators, gate step, which
# runs one command of paths.json that the person's own settings already let out (sandbox.excludedCommands), and campaign
# clean, which after a merge removes what the unit recorded in its own worktree, and campaign pull, which moves the main
# checkout forward to origin when nothing in it is uncommitted. The words come
# from the guard, never from a file a sandboxed command could write. Nothing runs until the allowed call itself does,
# each allowed call is one run, and a call that is stopped takes its run with it.
# DIR is <git common dir>/tdd-team/outside/<checksum of the checkout and the words>. Only macOS has simulators.
# Written for bash 3.2 (macOS /bin/bash).

outside_dir() {   # outside_dir COMMON ROOT WORDS…
  local common=$1; shift
  printf '%s/tdd-team/outside/%s\n' "$common" "$(printf '%s\n' "$@" | cksum | tr ' ' -)"
}
outside_start() {
  local common=$1 root dir here id="$$-$RANDOM$RANDOM"
  root=$(cd "$2" && pwd -P) || return 1; shift 2
  [ "$(uname)" = Darwin ] || [ -n "${TDD_OUTSIDE:-}" ] || return 0
  here=$(cd "${BASH_SOURCE[0]%/*}" && pwd -P)
  dir=$(outside_dir "$common" "$root" "$@")
  mkdir -p "${dir%/*}" || return 1
  # the same words again: the earlier run was never followed, and its waiting ends when its folder goes
  [ ! -d "$dir" ] || [ -e "$dir/claim" ] || rm -rf "${dir:?}"
  # id and claim are made by the shell, which lets one caller through: some systems' mkdir can succeed for two at once
  mkdir "$dir" 2>/dev/null && (set -C; echo "$id" >"$dir/id") 2>/dev/null || return 0
  (nohup "$BASH" "$here/outside.sh" run "$dir" "$id" "$root" "$@" >/dev/null 2>&1 </dev/null &)
}
outside_keep() {
  local dir common=$1 root=$2; shift 2
  dir=$(outside_dir "$common" "$root" "$@")
  [ ! -d "$dir" ] || [ -e "$dir/claim" ] || echo $$ >"$dir/keeper"
}
outside_join() {
  local common root dir off=0 size code
  [ -z "${TDD_OUTSIDE_RUN:-}" ] || return 0
  common=$(cd "$(git rev-parse --git-common-dir 2>/dev/null || echo /nonexistent)" 2>/dev/null && pwd -P) || return 0
  root=$(cd "$(git rev-parse --show-toplevel)" && pwd -P) || return 0
  dir=$(outside_dir "$common" "$root" "$@")
  (set -C; echo $$ >"$dir/claim") 2>/dev/null || return 0
  while :; do
    code=$(cat "$dir/exit" 2>/dev/null)
    size=0; [ ! -f "$dir/log" ] || size=$(wc -c <"$dir/log" | tr -d ' ')
    if [ "$size" -gt "$off" ]; then tail -c "+$((off + 1))" "$dir/log" | head -c "$((size - off))"; off=$size; fi
    [ -z "$code" ] || break
    [ -d "$dir" ] || { echo "$1: its run ended without a result" >&2; exit 1; }
    sleep 0.3
  done
  rm -rf "${dir:?}"
  exit "$code"
}

[ "${BASH_SOURCE[0]}" = "$0" ] || return 0
set -u
[ $# -ge 5 ] && [ "$1" = run ] || exit 2
dir=$2 id=$3 root=$4 script=$5; shift 5
case "$script ${1:-}" in "device-run "*|"devices "*|"gate step"|"campaign clean"|"campaign pull") ;; *) exit 2 ;; esac
here=$(cd "${BASH_SOURCE[0]%/*}" && pwd -P)
# shellcheck source=plugins/tdd-team/scripts/lock-lib.sh
. "$here/lock-lib.sh"
# shellcheck source=plugins/tdd-team/scripts/run-lib.sh
. "$here/run-lib.sh"
# the same words may be allowed again while this run is ending: the folder is then the next run's
mine() { [ "$(cat "$dir/id" 2>/dev/null)" = "$id" ]; }
drop() { ! mine || rm -rf "${dir:?}"; }
until [ -s "$dir/claim" ]; do   # refused by the person, or never made: gone after an hour, or with the gate that kept it
  mine || exit 0
  if [ -s "$dir/keeper" ]; then ! pid_gone "$(cat "$dir/keeper")" || { drop; exit 0; }
  elif [ "$SECONDS" -ge 3600 ]; then drop; exit 0; fi
  sleep 0.3
done
mine || exit 0
client=$(cat "$dir/claim")
cd "$root" || exit 1
set -C   # a new file, never one somebody put there
TDD_OUTSIDE_RUN=1 PATH="$PATH:/opt/homebrew/bin:/usr/local/bin" "$BASH" "$here/$script" "$@" >"$dir/log" 2>&1 </dev/null &
run=$!
set +C
stop() { run_stop "$run"; }   # the script's own trap gives back its turn; the programs it runs do not hear of it
trap stop INT TERM
while kill -0 "$run" 2>/dev/null; do
  if pid_gone "$client"; then stop; wait "$run" 2>/dev/null; drop; exit 0; fi
  sleep 0.3
done
wait "$run"; echo $? >"$dir/exit.tmp" && mv "$dir/exit.tmp" "$dir/exit"
while mine; do ! pid_gone "$client" || drop; sleep 0.3; done
