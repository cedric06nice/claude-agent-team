#!/usr/bin/env bash
# lock-lib.sh — sourced by scripts that share a file or a folder between sessions: a lock made of a folder,
# since mkdir either makes it or fails. A lock whose process is gone is taken over.
#   lock_take DIR [SECONDS]   wait up to SECONDS (default 30) for DIR; 1 when still held by a live process
#   lock_drop DIR
#   pid_gone PID
# Written for bash 3.2 (macOS /bin/bash).

# pid_gone PID : no such process. Inside the sandbox a live process of another session cannot be signalled
# either, and that must not read as gone.
pid_gone() { local e; [[ $1 =~ ^[0-9]+$ ]] || return 1; e=$(LC_ALL=C; kill -0 "$1" 2>&1) && return 1; [[ $e == *"No such process"* ]]; }

lock_try() {   # lock_try DIR : take it now, or 1
  local p
  if ! mkdir "$1" 2>/dev/null; then
    p=$(cat "$1/pid" 2>/dev/null)
    pid_gone "$p" || return 1
    # two sessions may see the same dead owner: only the one whose rename works removes it
    mv "$1" "$1.stale.$$" 2>/dev/null && rm -rf "$1.stale.$$"
    mkdir "$1" 2>/dev/null || return 1
  fi
  echo $$ >"$1/pid"
}
lock_take() {
  local end=$((SECONDS + ${2:-30}))
  until lock_try "$1"; do
    [ "$SECONDS" -lt "$end" ] || return 1
    sleep 0.2
  done
}
lock_drop() { rm -rf "$1"; }
