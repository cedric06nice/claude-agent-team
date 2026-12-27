#!/usr/bin/env bash
# run-lib.sh — sourced by gate, device-run and outside.sh: how long a check may take, and how it is ended with all it
# started. A check can hang for good (macOS asks whether a test app may open a folder, and nobody is there to answer),
# and a session that waits for it pays for its whole context again after an hour.
#   run_limit GATE            minutes a check may take, from cfg_json and COMMON's gate log ($common)
#   run_wait PID MINUTES GATE wait for PID, a child of this shell: its exit code, or 124 when it was ended for its time
#   run_stop PID [SECONDS]    end PID and every process below it; those still there after SECONDS are killed
# Written for bash 3.2 (macOS /bin/bash). Needs lock-lib.sh.
# shellcheck disable=SC2016,SC2154  # jq programs use $names bound with --arg; cfg_json and common are the caller's

# paths.json "check_limit", else twice the longest run that passed here and never under 30: a check that suddenly takes
# that long is stuck. A check that never passed here gets two hours.
run_limit() {
  local gate=$1 set longest
  case "$gate" in suite:*) gate="test_suites:${gate#suite:}" ;; test_targeted) gate=targeted ;; mutation:*) gate=mutation ;; esac
  set=$(jq -r '.check_limit // empty' <<<"$cfg_json")
  [ -z "$set" ] || { echo "$set"; return; }
  longest=$(jq -Rn --arg g "$gate" '[inputs | fromjson? | select(.gate == $g and .result == "passed") | .seconds] | max // empty' "$common/tdd-team/gate-log.jsonl" 2>/dev/null)
  [[ $longest =~ ^[0-9]+$ ]] || { echo 120; return; }
  longest=$(((longest * 2 + 59) / 60)); [ "$longest" -ge 30 ] || longest=30
  echo "$longest"
}
run_tree() { local c; echo "$1"; for c in $(pgrep -P "$1" 2>/dev/null); do run_tree "$c"; done; }   # PID and all below it
run_stop() {
  local all p left i=0
  all=$(run_tree "$1")   # first the whole list: a child of a process that ended is no longer below it
  for p in $all; do kill -TERM "$p" 2>/dev/null; done
  while [ $i -lt "${2:-0}" ]; do
    left=""; for p in $all; do pid_gone "$p" || left="$left $p"; done
    [ -n "$left" ] || return 0
    sleep 1; i=$((i + 1))
  done
  [ "${2:-0}" = 0 ] || for p in $left; do kill -KILL "$p" 2>/dev/null; done
}
run_wait() {
  local pid=$1 rc dog mark tick=${TDD_LIMIT_TICK:-60}
  mark=$(mktemp "${TMPDIR:-/tmp}/run-wait.XXXXXX") || { wait "$pid"; return; }
  # minutes it was awake, not the clock: a computer that slept through the night has not worked on it
  (
    trap - EXIT TERM; n=0
    while [ "$n" -lt $(($2 * tick)) ]; do sleep 1; n=$((n + 1)); ! pid_gone "$pid" || exit 0; done
    echo over >"$mark"; run_stop "$pid" 10
  ) >/dev/null 2>&1 </dev/null &
  dog=$!
  wait "$pid"; rc=$?
  if [ -s "$mark" ]; then
    wait "$dog" 2>/dev/null; rc=124
    echo "$3 was stopped: still running after $2 minutes. Is a question open on the computer's screen? If it needs longer, raise check_limit (minutes) in paths.json"
  else   # KILL: one that has only just been forked could still run the caller's own trap on another signal
    kill -KILL "$dog" 2>/dev/null; wait "$dog" 2>/dev/null; fi
  rm -f "$mark"
  return "$rc"
}
