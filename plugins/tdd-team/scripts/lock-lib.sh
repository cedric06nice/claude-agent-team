#!/usr/bin/env bash
# lock-lib.sh — sourced by scripts that share a file or a folder between sessions: a lock is a file that holds its
# owner's pid, made by the shell itself, since some systems' mkdir can succeed for two callers at once. A lock whose
# process is gone is taken over.
#   lock_take FILE [SECONDS]   wait up to SECONDS (default 30) for FILE; 1 when still held by a live process
#   lock_drop FILE
#   pid_gone PID
# Written for bash 3.2 (macOS /bin/bash).

# pid_gone PID : no such process. Inside the sandbox a live process of another session cannot be signalled
# either, and that must not read as gone.
pid_gone() { local e; [[ $1 =~ ^[0-9]+$ ]] || return 1; e=$(LC_ALL=C; kill -0 "$1" 2>&1) && return 1; [[ $e == *"No such process"* ]]; }

lock_make() { (set -C; echo $$ >"$1") 2>/dev/null; }   # lock_make FILE : make it, or 1 when it is there
lock_owner() { cat "$1" 2>/dev/null || cat "$1/pid" 2>/dev/null; }   # up to 2.x a lock was a folder
lock_old() { [ -n "$(find "$1" -prune -mmin +1 2>/dev/null)" ]; }
lock_dead() {   # lock_dead FILE PID : its owner is gone. No pid: it is about to write one, or died before it could
  if [ -n "$2" ]; then pid_gone "$2"; else lock_old "$1"; fi
}
lock_left() { lock_dead "$1" "$(lock_owner "$1")"; }   # lock_left FILE : its owner died and left it behind
lock_try() {   # lock_try FILE : take it now, or 1
  local p
  lock_make "$1" && return 0
  p=$(lock_owner "$1")
  lock_dead "$1" "$p" || return 1
  # only one session at a time removes a dead owner's lock, and only after reading the owner again: by then it may be
  # the lock of a session that took over first. A session that died doing so leaves .break behind, and clearing that
  # takes a turn too: two sessions could otherwise clear it one after the other, the second one a live session's.
  if lock_left "$1.break" && lock_make "$1.break2"; then
    ! lock_left "$1.break" || rm -f "$1.break"
    rm -f "$1.break2"
  fi
  lock_make "$1.break" || return 1
  if [ "$(lock_owner "$1")" = "$p" ] && lock_dead "$1" "$p"; then rm -rf "$1"; fi
  rm -f "$1.break"
  lock_make "$1"
}
lock_take() {
  local end=$((SECONDS + ${2:-30}))
  until lock_try "$1"; do
    [ "$SECONDS" -lt "$end" ] || return 1
    sleep 0.2
  done
}
lock_drop() { rm -rf "$1"; }
