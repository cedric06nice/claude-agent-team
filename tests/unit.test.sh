#!/usr/bin/env bash
# Tests for a campaign unit's reporting: scripts/unit (status, questions, answers), the evidence the hooks record
# for a commit, the strict check behind `campaign ready`, and what the guard lets a unit's session do.
# Usage: tests/unit.test.sh [bash-binary]
# shellcheck disable=SC2015,SC2016,SC2181  # ok||ko checks, literal $ in commands, exit codes read after $( )
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
T="$repo/plugins/tdd-team/scripts"
shell=${1:-bash}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/unit-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home"; mkdir -p "$HOME"

pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
has() { case "$2" in *"$1"*) ok ;; *) ko "$3: lacks '$1' in: $2" ;; esac; }
is() { [ "$2" = "$1" ] && ok || ko "$3: want '$1', got '$2'"; }

# --- fixture: a campaign with one running unit in an app-style worktree --------------------------------------
main="$tmp/app"
git init -q --bare -b main "$tmp/origin.git"; git clone -q "$tmp/origin.git" "$main" 2>/dev/null
mkdir -p "$main/.claude" "$main/src"
cat >"$main/.claude/paths.json" <<'J'
{"stack": "typescript", "src": ["src/*"], "test": ["test/*"], "docs": [], "version": [], "notes": [], "coverage_file": "coverage/lcov.info",
 "commands": {"test": "bun test", "coverage": "bun test --coverage", "lint": "biome check", "test_suites": {"e2e": "bun run e2e"}}}
J
printf 'coverage/\n' >"$main/.gitignore"
git -C "$main" add -A; git -C "$main" commit -qm init; git -C "$main" push -q origin HEAD:main 2>/dev/null
git -C "$main" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
wt="$main/.claude/worktrees/u1"; printf '.claude/worktrees/\n' >>"$main/.git/info/exclude"
git -C "$main" worktree add -q -b feat/12-cart "$wt"
c() { (cd "${CWD:-$wt}" && "$shell" "$T/campaign" "$@" 2>&1); }
u() { (cd "${CWD:-$wt}" && "$shell" "$T/unit" "$@" 2>&1); }
c new c1 >/dev/null; c unit c1 u1 --issue 12 --branch feat/12-cart >/dev/null; c unit c1 u2 --issue 13 --branch feat/13-x >/dev/null
c set c1 u1 worktree >/dev/null; c set c1 u1 running >/dev/null
d="$main/.git/tdd-team/campaigns/c1/u1"
st() { jq -r ".$1 // empty" "$d/status.json"; }

# --- status ---------------------------------------------------------------------------------------------------
out=$(u set c1 u1 running --step 'step 2: RED'); is 0 $? "set running: $out"
is running "$(st state)" 'state'; is 'step 2: RED' "$(st step)" 'step'
is "$(git -C "$wt" rev-parse HEAD)" "$(st commit)" 'the commit it speaks of'
out=$(u set c1 u1 blocked); is 2 $? 'blocked needs a reason'
u set c1 u1 blocked --reason 'coverage 70% after 3 rounds' >/dev/null; is blocked "$(st state)" 'blocked'
has 'coverage 70% after 3 rounds' "$(CWD=$main c status c1)" 'the campaign page shows why'
out=$(u set c1 u1 ready --step x); is 2 $? 'ready is never set by hand'
out=$(u set c1 nope running --step x); is 1 $? 'unknown unit'

# --- questions and answers ------------------------------------------------------------------------------------
ask() { u ask c1 u1 --kind behaviour --question "Can the counter go below zero?" --why 'The issue does not say.' "$@"; }
out=$(ask --option 'no=Stop at zero' --option 'yes=Allow negatives' --recommended no); is 0 $? "ask: $out"
has q1 "$out" 'prints its id'
q="$d/questions/q1.json"
is 'Stop at zero' "$(jq -r '.options[] | select(.key == "no") | .label' "$q")" 'options'
is no "$(jq -r .recommended "$q")" 'recommended'
is waiting "$(st state)" 'the unit waits'
has 'below zero' "$(CWD=$main c status c1)" 'the campaign page shows the question'
out=$(u answered c1 u1 q1); is 4 $? "no answer yet: $out"
out=$(u set c1 u1 running --step x); is 1 $? "an open question keeps it waiting: $out"
for bad in "--option a=x" "--option a=x --option a=y" "--option a=x --option b=y --recommended z" "--option A=x --option b=y"; do
  # shellcheck disable=SC2086  # words
  ask $bad >/dev/null; is 2 $? "bad options: $bad"
done
L=https://claude.ai/project/x#m1
out=$(u answer c1 u1 q1 --choice maybe --words ok --source "$L"); is 1 $? "a choice not offered: $out"
out=$(u answer c1 u1 q1 --choice no --words ok --source here); is 2 $? "the source is a link: $out"
out=$(u answer c1 u1 q1 --choice no --words 'no, but show "0" in grey' --source "$L"); is 0 $? "answer: $out"
is running "$(st state)" 'and the unit goes on'
out=$(u answered c1 u1 q1); is 0 $? 'answered'
has 'no, but show "0" in grey' "$out" 'the exact words'
out=$(u answer c1 u1 q1 --choice yes --words yes --source "$L"); is 1 $? "never overwritten: $out"
is no "$(jq -r .choice "$d/answers/q1.json")" 'the first answer stays'
cp "$q" "$tmp/q1"; jq '.question = "Delete everything?"' "$tmp/q1" >"$q"
out=$(u answered c1 u1 q1); is 1 $? "the question changed after its answer: $out"; cp "$tmp/q1" "$q"
for i in 1 2 3 4; do ask --option a=x --option b=y >/dev/null & done; wait
is 5 "$(find "$d/questions" -name 'q*.json' | wc -l | tr -d ' ')" 'questions asked at once each get a file'
for i in 2 3 4 5; do u answer c1 u1 q$i --words sure --source "$L" >/dev/null; done
is running "$(st state)" 'running again once every question has an answer'

# --- evidence: written by the hooks around the verifier's own commands ------------------------------------------
NONE='{}'
SESSION=""
pre() {   # pre ROLE COMMAND [CWD] : the guard's answer
  local n=$RANDOM$RANDOM   # a new session each time: no refusal carries over
  jq -cn --arg a "$1" --arg c "$2" --arg d "${3:-$wt}" --arg i "t$n" --arg s "${SESSION:-s$n}" --arg t "$tmp/transcript.jsonl" \
    '{session_id: $s, tool_use_id: $i, tool_name: "Bash", tool_input: {command: $c}, cwd: $d, transcript_path: $t} + (if $a == "" then {} else {agent_id: ("a" + $i), agent_type: ("tdd-team:" + $a)} end)' >"$tmp/p"
  (cd "${3:-$wt}" && CLAUDE_PROJECT_DIR="$main" "$shell" "$T/guard.sh" <"$tmp/p" 2>&1)
}
post() {   # post EVENT [RESPONSE-JSON]
  jq -c --arg e "$1" --argjson r "${2:-$NONE}" '. + {hook_event_name: $e, tool_response: $r}' "$tmp/p" \
    | (cd "$wt" && CLAUDE_PROJECT_DIR="$main" "$shell" "$T/evidence.sh" 2>&1)
}
gate() { local o; o=$(pre verifier "$1") || ko "the guard refused $1: $o"; post "${2:-PostToolUse}" "${3:-$NONE}"; }
ready() { c ready c1 u1 --head "$(git -C "$wt" rev-parse HEAD)" --found 0; }
D="\"$T/diff-coverage\" --lcov coverage/lcov.info"

out=$(ready); is 1 $? 'no commit yet: not ready'; has 'no commits' "$out" 'says so'
is blocked "$(st state)" 'and the unit is blocked, with the reason'
mkdir -p "$wt/src"; echo 1 >"$wt/src/a.ts"; git -C "$wt" add -A; git -C "$wt" commit -qm a
head=$(git -C "$wt" rev-parse HEAD); ev="$main/.git/tdd-team/evidence/$head.json"
out=$(ready); is 1 $? 'never verified: not ready'
for k in coverage lint 'suite e2e' 'diff coverage'; do has "$k" "$out" "lists what is missing: $k"; done
out=$(c ready c1 u1 --head 1234567890123456789012345678901234567890 --found 0); is 1 $? "a made-up commit: $out"
gate 'bun test --coverage'; is passed "$(jq -r .checks.coverage.result "$ev")" 'a pass is recorded for the commit'
gate 'bun test test/a.test.ts'; is null "$(jq -r .checks.test "$ev")" 'part of a gate is not the gate'
gate 'biome check'; gate 'bun run e2e' PostToolUseFailure; gate "$D"
out=$(ready); is 1 $? 'a failed suite'; has 'suite e2e' "$out" 'names it'
hasnt() { case "$2" in *"$1"*) ko "$3: has '$1'" ;; *) ok ;; esac; }
hasnt 'lint' "$out" 'and nothing that passed'
echo 2 >"$wt/src/b.ts"; gate 'bun run e2e'; out=$(ready); is 1 $? 'verified with uncommitted files: does not count'
has 'not committed' "$out" 'and the tree must be clean'; rm "$wt/src/b.ts"
pre verifier 'bun run e2e' >/dev/null; git -C "$wt" commit -q --allow-empty -m b; post PostToolUse
is null "$(jq -r '.checks["test_suites:e2e"].result' "$main/.git/tdd-team/evidence/$(git -C "$wt" rev-parse HEAD).json" 2>/dev/null || echo null)" 'a commit made during the run: does not count'
git -C "$wt" reset -q --hard "$head"
# a run that moved to the background counts when it has ended, by its own exit code
gate 'bun run e2e' PostToolUse '{"backgroundTaskId": "bg7"}'; is failed "$(jq -r '.checks["test_suites:e2e"].result' "$ev")" 'still running: the old result stands'
SESSION=sbg; o="$tmp/claude-501/-p/sbg/tasks/bg7.output"; mkdir -p "${o%/*}" "$wt/coverage"
printf 'x\n[exited with code 0]\n' >"$wt/coverage/bg7.output"; gate "\"$T/wait-result\" coverage/bg7.output 9"; is failed "$(jq -r '.checks["test_suites:e2e"].result' "$ev")" 'a file inside the project proves nothing'
echo 'ok' >"$o"; gate "\"$T/wait-result\" $o 9"; is failed "$(jq -r '.checks["test_suites:e2e"].result' "$ev")" 'no exit line: not a pass'
printf 'ok\n\n[exited with code 0]\n' >"$o"; gate "\"$T/wait-result\" $o 9"; is passed "$(jq -r '.checks["test_suites:e2e"].result' "$ev")" 'ended with 0: a pass'; SESSION=''
out=$(ready); is 0 $? "everything passed on this commit: $out"
is ready "$(st state)" 'ready'; is "$head" "$(st commit)" 'for this commit'
is approval "$(jq -r '.[0].state' "$main/.git/tdd-team/campaigns/c1/units.json")" 'and waits for approval'
[ -f "$d/evidence/$head.json" ] && ok || ko 'the evidence is kept with the unit'
c set c1 u1 running >/dev/null; echo 3 >"$wt/src/c.ts"; git -C "$wt" add -A; git -C "$wt" commit -qm c
out=$(ready); is 1 $? "evidence for another commit: $out"
pre implementer 'bun test --coverage' >/dev/null; post PostToolUse
[ ! -e "$main/.git/tdd-team/evidence/$(git -C "$wt" rev-parse HEAD).json" ] && ok || ko 'only the verifier makes evidence'

# --- who may say what ------------------------------------------------------------------------------------------
yes() { local o; o=$(pre "$@"); is 0 $? "allowed [$1] $2 ($o)"; }
no() { local o; o=$(pre "$@"); is 2 $? "refused [$1] $2 ($o)"; }
U="\"$T/unit\""
yes worktree-manager "$U ask c1 u1 --kind behaviour --question \"Which one?\" --why \"Not said.\" --option \"a=One\" --option \"b=Two\""
yes worktree-manager "$U set c1 u1 blocked --reason \"loop limit\""
yes worktree-manager "$U answered c1 u1 q1"
yes worktree-manager "$U status c1 u1"
no  verifier "$U set c1 u1 running --step x"
no  worktree-manager "$U stopped-here --command x --rule y --fix z"
A="answer c1 u1 q1 --words \"no, zero is the floor\" --source \"$L\""
printf '%s\n' '{"type":"user","message":{"role":"user","content":"<message>no, zero is the floor</message>"}}' >"$tmp/transcript.jsonl"
no  worktree-manager "$U $A"                    # an agent in the unit answering itself
no  worktree-manager "\"$T/campaign\" approve c1 u1 --head $head --found 0"   # or approving itself
yes worktree-manager "$U $A" "$main"            # the conductor, in the main checkout, passing on the person's words
printf '%s\n' '{"type":"assistant","message":{"content":"no, zero is the floor"}}' '{"type":"user","message":{"content":[{"type":"tool_result","content":"no, zero is the floor"}]}}' >"$tmp/transcript.jsonl"
no  worktree-manager "$U $A" "$main"            # words the person never wrote
rm "$tmp/transcript.jsonl"; no worktree-manager "$U $A" "$main"

# --- the unit's own session: no agent type, but it took a unit ---------------------------------------------------
plain() {   # plain TOOL KEY VALUE SESSION
  jq -cn --arg t "$1" --arg k "$2" --arg v "$3" --arg s "$4" --arg d "$wt" --arg tr "$tmp/transcript.jsonl" '{session_id: $s, tool_use_id: "x", tool_name: $t, tool_input: {($k): $v}, cwd: $d, transcript_path: $tr}' \
    | (cd "$wt" && CLAUDE_PROJECT_DIR="$main" "$shell" "$T/guard.sh" 2>&1)
}
plain Write file_path "$wt/src/z.ts" me >/dev/null; is 0 $? 'a session that took no unit is left alone'
plain Bash command "$U start c1 u1" me >/dev/null; is 0 $? 'taking a unit'
out=$(u start c1 u1); is 0 $? "start: $out"
out=$(plain Write file_path "$wt/src/z.ts" me); is 2 $? 'then it writes no code itself'; has 'agent' "$out" 'says who does'
plain Bash command 'git commit -m x' me >/dev/null; is 2 $? 'nor commits'
plain Bash command "$U status c1 u1" me >/dev/null; is 0 $? 'it reports'
out=$(plain Bash command 'git log --oneline -5' me); is 0 $? "and reads git: $out"
plain Bash command "$U $A" me >/dev/null; is 2 $? 'an answer nobody gave'
printf '%s\n' '{"type":"user","message":{"content":[{"type":"text","text":"no, zero is the floor"}]}}' >"$tmp/transcript.jsonl"
plain Bash command "$U $A" me >/dev/null; is 0 $? 'the answer the person wrote here'
plain Write file_path "$wt/src/z.ts" someone >/dev/null; is 0 $? 'a person opening the worktree in another session is left alone'
out=$(CWD=$main u start c1 u1); is 1 $? "only in the unit's worktree: $out"
out=$(u start c1 u2); is 1 $? "only the unit of this branch: $out"

# --- the guard stops an agent: the unit says so ------------------------------------------------------------------
u set c1 u1 running --step GREEN >/dev/null
stop() { jq -cn --arg d "$wt" '{session_id: "sx", agent_id: "ax", agent_type: "tdd-team:implementer", tool_name: "Bash", tool_input: {command: "npm install left-pad"}, cwd: $d}' \
  | (cd "$wt" && CLAUDE_PROJECT_DIR="$main" "$shell" "$T/guard.sh" 2>&1); }
stop >/dev/null; is running "$(st state)" 'one refusal is not the end'
stop >/dev/null; is blocked "$(st state)" 'the same one twice blocks the unit'
has 'npm install left-pad' "$(st reason)" 'with the command'; [ -n "$(st rule)" ] && [ -n "$(st fix)" ] && ok || ko 'the rule and the fix'

echo "unit tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
