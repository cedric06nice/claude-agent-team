#!/usr/bin/env bash
# Tests for plugins/reviewer-team/scripts/review-loop, against stub claude, gh and launchctl that record
# every call.
# Usage: tests/review-loop.test.sh [bash-binary]   (default: bash on PATH; CI also runs macOS /bin/bash 3.2)
# shellcheck disable=SC2016  # jq programs in single quotes
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
bin="$repo/plugins/reviewer-team/scripts/review-loop"
shell=${1:-bash}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/review-loop-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home" REVIEW_LOOP_NOTIFY=0 REVIEW_LOOP_SETTLE=0
unset REVIEWER_TEAM_LOOP REVIEW_LOOP_PERMISSION_MODE
mkdir -p "$HOME"

pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
expect_eq() { if [ "$2" = "$3" ]; then ok; else ko "$1: got '$3', want '$2'"; fi; }
has() { if grep -Fq -- "$2" "$3"; then ok; else ko "$1: no '$2' in $3: $(cat "$3" 2>/dev/null)"; fi; }

# --- stubs ------------------------------------------------------------------------------------
export STUB="$tmp/stub"
mkdir -p "$STUB" "$tmp/bin"
cat >"$tmp/bin/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB/gh-calls"
case "$*" in
  "repo view --json defaultBranchRef --jq .defaultBranchRef.name") [ -e "$STUB/gh-down" ] && exit 1; echo main ;;
  *"contents/.claude/reviewer.json?ref=main") [ -f "$STUB/reviewer.json" ] || { echo "HTTP 404" >&2; exit 1; }; cat "$STUB/reviewer.json" ;;
  "pr list "*) cat "$STUB/prs.json" ;;
  "pr view "*" --json headRefOid --jq .headRefOid") cat "$STUB/head-$3" 2>/dev/null ;;
  "pr view "*" --json mergeStateStatus --jq .mergeStateStatus") cat "$STUB/state-$3" 2>/dev/null || echo CLEAN ;;
  "pr update-branch "*) [ -e "$STUB/update-fail" ] && { echo "merge conflict" >&2; exit 1; }
                        echo CLEAN >"$STUB/state-$3"; echo "$(cat "$STUB/head-$3")u" >"$STUB/head-$3" ;;
  *) echo "stub gh: unexpected: $*" >&2; exit 1 ;;
esac
EOF
# claude: logs "<agent>|<prompt>|<mode>|<REVIEWER_TEAM_LOOP>"; an orchestrator run on PR N
# moves its head when $STUB/push-N exists, leaves the tree dirty with $STUB/make-dirty, and always
# switches to the PR branch first, as branch-preparer does
cat >"$tmp/bin/claude" <<'EOF'
#!/usr/bin/env bash
agent="" mode="" prompt=""
while [ $# -gt 0 ]; do
  case "$1" in
    -p) ;;
    --agent) agent=$2; shift ;;
    --permission-mode) mode=$2; shift ;;
    *) prompt=$1 ;;
  esac
  shift
done
printf '%s|%s|%s|%s%s\n' "$agent" "$prompt" "$mode" "${REVIEWER_TEAM_LOOP:-}" "" >>"$STUB/claude-calls"
echo "session output for $prompt"
[ ! -e "$STUB/slow" ] || sleep 2
if [ "$agent" = reviewer-team:review-lead ] && [ -e "$STUB/merge-once" ]; then
  rm -f "$STUB/merge-once"
  echo '{"pr":22,"by":"loop"}' >>"$(git rev-parse --absolute-git-dir)/reviewer-team/merges.jsonl"
fi
case "$prompt" in
  *"PR #"*)
    n=${prompt##*#}
    git checkout -q -B "pr-$n" 2>/dev/null
    [ -e "$STUB/push-$n" ] && echo "$(cat "$STUB/head-$n")x" >"$STUB/head-$n"
    [ -e "$STUB/make-dirty" ] && echo dirty >>tracked
    ;;
esac
[ -e "$STUB/claude-fail" ] && exit 3
exit 0
EOF
cat >"$tmp/bin/launchctl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB/launchctl-calls"
case "$1" in print) [ -e "$STUB/loaded" ] ;; *) exit 0 ;; esac
EOF
chmod +x "$tmp/bin/gh" "$tmp/bin/claude" "$tmp/bin/launchctl"
export PATH="$tmp/bin:$PATH"

proj="$tmp/proj"
git init -q -b main "$proj" 2>/dev/null || { git init -q "$proj"; git -C "$proj" checkout -q -b main; }
echo a >"$proj/tracked"; git -C "$proj" add tracked; git -C "$proj" commit -q -m init
work=$(git -C "$proj" rev-parse --absolute-git-dir)/reviewer-team

fresh() {
  rm -rf "${STUB:?}"/* "$work"
  git -C "$proj" checkout -q main; git -C "$proj" checkout -q -- tracked
  echo '[]' >"$STUB/prs.json"
}
pr_() {   # pr_ N BRANCH [LABEL...] : add an open PR to the list
  local n=$1 b=$2; shift 2
  local l; l=$(printf '%s\n' "$@" | jq -R 'select(length > 0) | {name: .}' | jq -s .)
  jq --argjson n "$n" --arg b "$b" --argjson l "$l" '. + [{number:$n,headRefName:$b,isDraft:false,isCrossRepository:false,labels:$l}]' \
    "$STUB/prs.json" >"$STUB/p" && mv "$STUB/p" "$STUB/prs.json"
  echo "sha$n" >"$STUB/head-$n"
}
loop() { "$shell" "$bin" "$@" >"$tmp/out" 2>"$tmp/err"; }
sessions() { cat "$STUB/claude-calls" 2>/dev/null; }
count() { sessions | grep -c -- "$1" | tr -d ' '; }
report="$work/loop/report.md"

# --- usage --------------------------------------------------------------------------------------
for a in '' 'x' 'run' 'run --dry-run' 'run --bogus d' 'uninstall x' 'status x' 'install' 'install --at'; do
  # shellcheck disable=SC2086  # each case is a word list
  loop $a; code=$?
  if [ "$code" -eq 2 ] && [ ! -e "$STUB/claude-calls" ]; then ok; else ko "bad usage '$a': exit $code"; fi
done

# --- review only (no reviewer.json, or "loop": "review") ------------------------------------------
fresh; pr_ 12 feat/1-x reviewer:changes
loop run "$proj"; expect_eq 'review only: exit' 0 $?
expect_eq 'review only: one lead session, headless, loop env set' \
  'reviewer-team:review-lead|Scheduled run: Review open PRs|acceptEdits|1' "$(sessions)"
has 'review only: mode in report' 'loop mode: review' "$report"
has 'review only: session output kept' 'session output for Scheduled run: Review open PRs' "$(ls "$work"/loop/*/r1-review.log)"
fresh; echo '{"merge":"auto","loop":"review"}' >"$STUB/reviewer.json"; pr_ 12 feat/1-x reviewer:changes
loop run "$proj"; expect_eq 'loop review: no orchestrator' 0 "$(count tdd-team:orchestrator)"
fresh; echo '{"loop":"sometimes"}' >"$STUB/reviewer.json"; loop run "$proj"
expect_eq 'unknown loop value: review only' 0 "$(count tdd-team:orchestrator)"
fresh; REVIEW_LOOP_PERMISSION_MODE=dontAsk loop run "$proj"
expect_eq 'permission mode from the environment' 1 "$(count '|dontAsk|')"

# --- kill switch, lock, GitHub down -----------------------------------------------------------------
fresh; mkdir -p "$work"; touch "$work/STOP"; loop run "$proj"
expect_eq 'STOP: exit' 0 $?; expect_eq 'STOP: no session' '' "$(sessions)"; has 'STOP: reported' 'kill switch' "$report"
fresh; mkdir -p "$work/loop/lock"; echo $$ >"$work/loop/lock/pid"; loop run "$proj"
expect_eq 'live lock: no session' '' "$(sessions)"; has 'live lock: reported' 'another pass is running' "$report"
fresh; mkdir -p "$work/loop/lock"; echo 999999 >"$work/loop/lock/pid"; loop run "$proj"
expect_eq 'stale lock: runs' 1 "$(count review-lead)"
if [ -e "$work/loop/lock" ]; then ko 'lock released after the pass'; else ok; fi
fresh; mkdir -p "$work/loop"; echo $$ >"$work/loop/lock"; loop run "$proj"; expect_eq 'live lock file: no session' '' "$(sessions)"
fresh; mkdir -p "$work/loop"; : >"$work/loop/lock"; loop run "$proj"; expect_eq 'a pass about to write its pid: no session' '' "$(sessions)"
touch -t 202001010000 "$work/loop/lock"; loop run "$proj"; expect_eq 'a pass that died before it wrote its pid: runs' 1 "$(count review-lead)"
# two passes at the same moment, where mkdir can succeed for both
fresh; printf '#!/bin/sh\n/bin/mkdir "$@" 2>/dev/null\nexit 0\n' >"$tmp/bin/mkdir"; chmod +x "$tmp/bin/mkdir"; touch "$STUB/slow"
loop run "$proj" & loop run "$proj" & wait
expect_eq 'two passes at once: one runs' 1 "$(count review-lead)"; rm -f "$tmp/bin/mkdir" "$STUB/slow"
fresh; touch "$STUB/gh-down"; loop run "$proj"; expect_eq 'GitHub down: exit' 1 $?
expect_eq 'GitHub down: no session' '' "$(sessions)"

# --- address ------------------------------------------------------------------------------------------
addr() { fresh; echo '{"loop":"address"}' >"$STUB/reviewer.json"; }
addr
pr_ 15 fix/2-y reviewer:questions
pr_ 12 feat/1-x reviewer:changes
pr_ 13 feat/3-z reviewer:changes hold
pr_ 14 feat/4-w reviewer:changes needs-owner
pr_ 21 feat/8-s reviewer:changes needs-cedric
pr_ 16 release/next reviewer:changes
pr_ 17 cedric/try reviewer:changes
pr_ 18 feat/5-v ready-to-merge
pr_ 19 feat/6-u reviewer:changes; jq 'map(if .number == 19 then .isDraft = true else . end)' "$STUB/prs.json" >"$STUB/p" && mv "$STUB/p" "$STUB/prs.json"
pr_ 20 feat/7-t reviewer:changes; jq 'map(if .number == 20 then .isCrossRepository = true else . end)' "$STUB/prs.json" >"$STUB/p" && mv "$STUB/p" "$STUB/prs.json"
loop run "$proj"; expect_eq 'address: exit' 0 $?
expect_eq 'address: only due PRs, oldest first, loop env set, then stop (nothing pushed)' \
  'reviewer-team:review-lead|Scheduled run: Review open PRs|acceptEdits|1
tdd-team:orchestrator|Scheduled run: Address review on PR #12|acceptEdits|1
tdd-team:orchestrator|Scheduled run: Address review on PR #15|acceptEdits|1' "$(sessions)"
has 'address: no push reported' '#12: nothing pushed' "$report"
expect_eq 'address: back on the branch it found' main "$(git -C "$proj" symbolic-ref --short HEAD)"

addr; pr_ 12 feat/1-x reviewer:changes; touch "$STUB/push-12"
loop run "$proj"
expect_eq 'pushing every time: 3 rounds of review' 3 "$(count review-lead)"
expect_eq 'pushing every time: 3 addresses' 3 "$(count 'PR #12')"
has 'pushing every time: stop reported' 'stopped after 3 rounds' "$report"
has 'push reported' '#12: pushed' "$report"

addr; pr_ 12 feat/1-x reviewer:changes; touch "$STUB/push-12"
mkdir -p "$work/loop"; printf '12\n12\n' >"$work/loop/addressed-$(date +%Y-%m-%d)"
loop run "$proj"
expect_eq 'daily cap: one more address only' 1 "$(count 'PR #12')"
has 'daily cap: reported' 'addressed 3 times today' "$report"

addr; pr_ 12 feat/1-x reviewer:changes; echo dirty >>"$proj/tracked"
loop run "$proj"; expect_eq 'dirty before: exit' 0 $?
expect_eq 'dirty before: no address' 0 "$(count orchestrator)"; has 'dirty before: reported' 'uncommitted changes' "$report"
git -C "$proj" checkout -q -- tracked

addr; pr_ 12 feat/1-x reviewer:changes; pr_ 13 feat/2-x reviewer:changes; touch "$STUB/make-dirty"
loop run "$proj"; expect_eq 'dirty after: exit 1' 1 $?
expect_eq 'dirty after: stops before the next PR' 0 "$(count 'PR #13')"
expect_eq 'dirty after: left on the PR branch for the owner' pr-12 "$(git -C "$proj" symbolic-ref --short HEAD)"
if [ -e "$work/loop/lock" ]; then ko 'dirty after: lock released'; else ok; fi
git -C "$proj" checkout -q -- tracked; git -C "$proj" checkout -q main

addr; pr_ 12 feat/1-x reviewer:changes; touch "$STUB/claude-fail"
loop run "$proj"; expect_eq 'a failed session: exit 1' 1 $?
expect_eq 'a failed session: the pass goes on' 1 "$(count 'PR #12')"
has 'a failed session: exit code reported' 'exit 3' "$report"

# --- a clean PR left behind its base is brought up to date -------------------------------------------
addr; pr_ 22 fix/19-x ready-to-merge; echo BEHIND >"$STUB/state-22"
pr_ 23 feat/2-x ready-to-merge                                  # clean: left alone
pr_ 24 feat/3-x ready-to-merge hold; echo BEHIND >"$STUB/state-24"
pr_ 27 feat/5-x ready-to-merge needs-cedric; echo BEHIND >"$STUB/state-27"
pr_ 25 release/next ready-to-merge; echo BEHIND >"$STUB/state-25"
pr_ 26 feat/4-x reviewer:changes; echo BEHIND >"$STUB/state-26"  # not ready: the orchestrator's
loop run "$proj"; expect_eq 'behind: exit' 0 $?
expect_eq 'behind: only the ready, eligible, behind PR is updated' 'pr update-branch 22' "$(grep '^pr update-branch' "$STUB/gh-calls")"
has 'behind: reported' '#22: behind its base, branch updated' "$report"
expect_eq 'behind: reviewed again after the update' 2 "$(count review-lead)"
expect_eq 'behind: counted for the day' 1 "$(grep -c '^22$' "$work/loop/addressed-$(date +%Y-%m-%d)")"
addr; pr_ 22 fix/19-x ready-to-merge; echo BEHIND >"$STUB/state-22"; touch "$STUB/update-fail"
loop run "$proj"; expect_eq 'update refused: exit 1' 1 $?
has 'update refused: reported' 'update refused: merge conflict' "$report"
expect_eq 'update refused: no second review' 1 "$(count review-lead)"
addr; pr_ 22 fix/19-x ready-to-merge; echo BEHIND >"$STUB/state-22"
mkdir -p "$work/loop"; printf '22\n22\n22\n' >"$work/loop/addressed-$(date +%Y-%m-%d)"
loop run "$proj"; expect_eq 'update cap: none' '' "$(grep '^pr update-branch' "$STUB/gh-calls")"
has 'update cap: reported' 'updated 3 times today' "$report"
fresh; pr_ 22 fix/19-x ready-to-merge; echo BEHIND >"$STUB/state-22"
loop run "$proj"; expect_eq 'review mode: no update' '' "$(grep '^pr update-branch' "$STUB/gh-calls")"
addr; pr_ 22 fix/19-x ready-to-merge; echo BEHIND >"$STUB/state-22"
loop run --dry-run "$proj"; has 'dry run: says it would update' 'would run: gh pr update-branch 22' "$tmp/out"
expect_eq 'dry run: no update' '' "$(grep '^pr update-branch' "$STUB/gh-calls")"

# --- a merge brings one more review round, for the release PR CI opens --------------------------------
fresh; touch "$STUB/merge-once"; loop run "$proj"; expect_eq 'merge, review mode: exit' 0 $?
expect_eq 'merge, review mode: reviewed again' 2 "$(count review-lead)"
has 'merge: reported' 'merged this round: reviewing again for the release PR' "$report"
addr; touch "$STUB/merge-once"; loop run "$proj"
expect_eq 'merge, address mode: reviewed again' 2 "$(count review-lead)"
fresh; mkdir -p "$work"; echo '{"pr":1}' >"$work/merges.jsonl"; loop run "$proj"
expect_eq 'an old merge does not count' 1 "$(count review-lead)"

# --- dry run, several repositories ------------------------------------------------------------------
addr; pr_ 12 feat/1-x reviewer:changes
loop run --dry-run "$proj"; expect_eq 'dry run: exit' 0 $?
expect_eq 'dry run: no session' '' "$(sessions)"
has 'dry run: says what it would run' 'would run: claude -p --agent tdd-team:orchestrator "Scheduled run: Address review on PR #12"' "$tmp/out"

fresh; mkdir -p "$tmp/notgit"
loop run "$tmp/nowhere" "$tmp/notgit" "$proj"; expect_eq 'bad directories: exit 1' 1 $?
expect_eq 'bad directories: the good one still runs' 1 "$(count review-lead)"
has 'bad directories: counted' '2 of 3 with problems' "$tmp/out"

# --- install, status, uninstall ------------------------------------------------------------------------
plist="$HOME/Library/LaunchAgents/local.reviewer-team.loop.plist"
fresh; loop install "$proj"; expect_eq 'install: exit' 0 $?
has 'install: default 02:00' '<key>Hour</key><integer>2</integer><key>Minute</key><integer>0</integer>' "$plist"
has 'install: runs the copy' "<string>$HOME/Library/Application Support/reviewer-team/review-loop</string>" "$plist"
has 'install: the repository' "<string>$proj</string>" "$plist"
has 'install: PATH kept' "<key>PATH</key><string>$tmp/bin:" "$plist"
if cmp -s "$bin" "$HOME/Library/Application Support/reviewer-team/review-loop"; then ok; else ko 'install: copy is the script'; fi
expect_eq 'install: reloaded' "bootout gui/$(id -u)/local.reviewer-team.loop
bootstrap gui/$(id -u) $plist" "$(cat "$STUB/launchctl-calls")"
fresh; loop install --at 01:30 --at 23:05 "$proj" "$proj"; expect_eq 'install two times: exit' 0 $?
has 'install: first time' '<integer>1</integer><key>Minute</key><integer>30</integer>' "$plist"
has 'install: second time' '<integer>23</integer><key>Minute</key><integer>5</integer>' "$plist"
has 'install: says so' 'runs at 01:30 23:05 over 2 repositories' "$tmp/out"
fresh; loop install --at 24:00 "$proj"; expect_eq 'install: bad time' 1 $?
fresh; loop install "$tmp/notgit"; expect_eq 'install: not a repository' 1 $?
fresh; mkdir -p "$tmp/a&b"; git init -q "$tmp/a&b"; loop install "$tmp/a&b"
has 'install: XML escaped' "<string>$tmp/a&amp;b</string>" "$plist"

fresh; touch "$STUB/loaded"; loop install "$proj"; loop status; expect_eq 'status: exit' 0 $?
has 'status: schedule' 'runs at: 2:0' "$tmp/out"; has 'status: repository' "repository: $proj" "$tmp/out"
has 'status: loaded' 'loaded: yes' "$tmp/out"
rm -f "$STUB/loaded"; loop status; has 'status: not loaded' 'loaded: no' "$tmp/out"
loop uninstall; expect_eq 'uninstall: exit' 0 $?
if [ -f "$plist" ]; then ko 'uninstall: plist removed'; else ok; fi
loop status; has 'status after uninstall' 'is not installed' "$tmp/out"
loop uninstall; has 'uninstall twice' 'is not installed' "$tmp/out"

echo "review-loop tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
