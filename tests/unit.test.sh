#!/usr/bin/env bash
# Tests for a campaign unit's reporting: scripts/unit (status, questions, answers), the evidence the gate records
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
c new c1 >/dev/null; c unit c1 u1 --issue 12 --branch feat/12-cart --files src/a.ts >/dev/null; c unit c1 u2 --issue 13 --branch feat/13-x --files src/x.ts >/dev/null
u start c1 u1 >/dev/null
d="$main/.git/tdd-team/campaigns/c1/u1"
st() { jq -r ".$1 // empty" "$d/status.json"; }

# what the project lists in worktree_copy is brought along, and a folder that could not be is named
printf 'deps/\n' >>"$main/.git/info/exclude"; mkdir "$main/deps"; echo d >"$main/deps/d"
cp "$wt/.claude/paths.json" "$tmp/paths.json"; jq '.worktree_copy = ["deps", "gone"]' "$tmp/paths.json" >"$wt/.claude/paths.json"
out=$(u start c1 u1); is 0 $? "taken all the same: $out"; [ -f "$wt/deps/d" ] && ok || ko 'copied'
has 'NOT READY' "$out" 'says its tests may lack something'; has 'gone' "$out" 'and what'
cp "$tmp/paths.json" "$wt/.claude/paths.json"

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
out=$(u set c1 u1 running); is 1 $? "an open question keeps it waiting: $out"
out=$(u set c1 u1 running --step 'issue 12: GREEN'); is 0 $? "it may go on with the rest: $out"
is waiting "$(st state)" 'and still waits'; is 'issue 12: GREEN' "$(st step)" 'at this step'; has q1 "$(st reason)" 'for this answer'
for bad in "--option a=x" "--option a=x --option a=y" "--option a=x --option b=y --recommended z" "--option A=x --option b=y"; do
  # shellcheck disable=SC2086  # words
  ask $bad >/dev/null; is 2 $? "bad options: $bad"
done
L=https://claude.ai/project/x#m1
out=$(u answer c1 u1 q1 --choice maybe --words ok --source "$L"); is 1 $? "a choice not offered: $out"
out=$(u answer c1 u1 q1 --choice no --words ok --source ""); is 2 $? "the source is named: $out"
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
out=$(u answer c1 u1 q2 --words sure --source "app session 8f2c"); is 0 $? "a session without a link is a source too: $out"
for i in 3 4 5; do u answer c1 u1 q$i --words sure --source "$L" >/dev/null; done
is running "$(st state)" 'running again once every question has an answer'

# --- the campaign agent answers, only from a source that says so -------------------------------------------------------------
mkdir -p "$tmp/ghbin"; cat >"$tmp/ghbin/gh" <<'G'
#!/usr/bin/env bash
[ "$1 $2 $3" = "issue view 12" ] && { printf 'Cart\nThe counter  stops\nat zero, never below.\n'; exit 0; }
exit 1
G
chmod +x "$tmp/ghbin/gh"; oldpath=$PATH; PATH="$tmp/ghbin:$PATH"
printf '# Rules\n\nCounters never show a negative number.\n' >"$main/RULES.md"; git -C "$main" add RULES.md; git -C "$main" commit -qm rules; git -C "$main" push -q origin HEAD:main 2>/dev/null; git -C "$main" fetch -q
echo 'The unit says negative is fine.' >"$wt/OWN.md"
k() { find "$d/questions" -type f | wc -l | tr -d ' '; }
settle() { u settle c1 u1 "$Q" --choice "${CH:-no}" --words 'the issue says so' "$@"; }
ask --option 'no=Stop at zero' --option 'yes=Allow negatives' --recommended no >/dev/null; Q="q$(k)"; first=$Q
out=$(settle --source '#12' --quote 'counters may be negative'); is 1 $? "words that are not there: $out"; has 'does not say' "$out" 'says so'
out=$(settle --source '#13' --quote 'The counter stops at zero'); is 1 $? "an issue of another unit: $out"
out=$(settle --source '#12' --quote 'zero'); is 1 $? "a word settles nothing: $out"
out=$(settle --source OWN.md:1 --quote 'negative is fine'); is 1 $? "what the unit wrote itself: $out"
out=$(settle --source RULES.md:40 --quote 'never show a negative number'); is 1 $? "not at that line: $out"
out=$(settle --source 'common sense' --quote 'everybody does this'); is 1 $? "no source: $out"
out=$(settle --source rule:1); is 1 $? "no such rule: $out"
out=$(CH=maybe settle --source '#12' --quote 'stops at zero, never below'); is 1 $? "a choice not offered: $out"
u settle c1 u1 "$Q" --words x --source '#12' >/dev/null; is 2 $? 'a choice is needed'
is waiting "$(st state)" 'the question is still open'
out=$(settle --source '#12' --quote 'The counter stops at zero, never below'); is 0 $? "from the issue: $out"
is agent "$(jq -r .by "$d/answers/$Q.json")" 'recorded as the agent'"'"'s'; is running "$(st state)" 'and the unit goes on'
out=$(u answered c1 u1 "$Q"); has 'The campaign agent chose this, not the person' "$out" 'never as the person'; has '#12' "$out" 'with its source'
has 'of the campaign agent, not the person' "$(u status c1 u1)" 'in the status too'
has "$Q, answered by the campaign agent" "$(CWD=$main c status c1)" 'and on the campaign page'
out=$(settle --source '#12' --quote 'The counter stops at zero'); is 1 $? "once: $out"
ask --option 'no=a' --option 'yes=b' >/dev/null; Q="q$(k)"
out=$(settle --source RULES.md:3 --quote 'never show a negative number'); is 0 $? "from a file of the default branch: $out"
ask --option 'no=a' --option 'yes=b' >/dev/null; Q="q$(k)"
cp "$wt/.claude/paths.json" "$tmp/pj"; jq '.campaign = {answers: "person", rules: ["Round down, always"]}' "$tmp/pj" >"$wt/.claude/paths.json"
out=$(settle --source rule:1); is 1 $? "the project keeps every answer for the person: $out"
jq '.campaign.answers = "agent"' "$wt/.claude/paths.json" >"$tmp/pj2"; cp "$tmp/pj2" "$wt/.claude/paths.json"
out=$(settle --source rule:2); is 1 $? "one rule only: $out"; out=$(settle --source rule:1); is 0 $? "a rule of the person: $out"; is 'Round down, always' "$(jq -r .quote "$d/answers/$Q.json")" 'kept with its words'
cp "$tmp/pj" "$wt/.claude/paths.json"
u ask c1 u1 --kind image --question 'Is this image right?' --why x --option no=a --option yes=b >/dev/null; Q="q$(k)"
out=$(settle --source '#12' --quote 'The counter stops at zero'); is 1 $? "images are the person's: $out"; u answer c1 u1 "$Q" --words fine --source "$L" >/dev/null
# the person overrules it while the unit works, and never the other way round
out=$(u answer c1 u1 "$first" --choice yes --words 'no, allow them' --source "$L"); is 0 $? "overruled: $out"; has 'has another answer now' "$out" 'the unit hears of it'
has 'no, allow them' "$(u answered c1 u1 "$first")" 'the person'"'"'s words'; is no "$(jq -r .choice "$d/overruled/$first.json")" 'the old one is kept aside'
Q=$first; out=$(settle --source '#12' --quote 'The counter stops at zero'); is 1 $? "the person's answer stays: $out"
rm "$wt/OWN.md"; PATH=$oldpath
# the numbers below count on a unit with five questions
for i in $(seq 6 "$(k)"); do rm -f "$d/questions/q$i.json" "$d/answers/q$i.json"; done; rm -rf "$d/overruled"

# --- what the person settled with the plan reaches the unit's session when it starts ------------------------------
out=$(CWD=$main u decide c1 u2 --question 'Should locked rows keep their badge?' --words 'keep it, but grey' --source "$L"); is 0 $? "decide: $out"
CWD=$main u decide c1 u2 --question 'Remove both old functions?' --recommended 'yes, both' --words 'Start it' --source "$L" >/dev/null
d2="$main/.git/tdd-team/campaigns/c1/u2"; [ ! -e "$d2/status.json" ] && ok || ko 'a unit that has not started has no status'
has 'keep it, but grey' "$(CWD=$main u answered c1 u2 q1)" 'an answer like any other'
out=$(u decide c1 u1 --question x --words y --source "$L"); is 1 $? "the unit is at work: $out"; has 'its session asks' "$out" 'and what to do instead'
u set c1 u1 blocked --reason 'the suite fails without any change' >/dev/null
out=$(u decide c1 u1 --question 'Go on without that suite?' --words 'yes, note it' --source "$L"); is 0 $? "a blocked unit may be told what to do: $out"
has 'yes, note it' "$(u answered c1 u1 q6)" 'and reads it'; is blocked "$(jq -r .kind "$d/questions/q6.json")" 'as what it is'
u set c1 u1 running --step 'step 6' >/dev/null; is running "$(st state)" 'then it goes on'
out=$(u decide c1 u2 --question x --words y); is 2 $? "the source is named: $out"
git -C "$main" worktree add -q --detach "$main/.claude/worktrees/u2"
out=$(CWD="$main/.claude/worktrees/u2" u start c1 u2); is 0 $? "u2 starts: $out"
for l in 'settled by the person (q1): Should locked rows keep their badge?' 'their words: keep it, but grey' 'recommended to them: yes, both' 'their words: Start it'; do has "$l" "$out" 'the unit reads it as it starts'; done
is running "$(jq -r .state "$d2/status.json")" 'and has nothing to wait for'
git -C "$main" worktree remove --force "$main/.claude/worktrees/u2"

# --- evidence: written by the gate, checked here ------------------------------------------------------------------
SESSION=""
pre() {   # pre ROLE COMMAND [CWD] : the guard's answer
  local n=$RANDOM$RANDOM   # a new session each time: no refusal carries over
  jq -cn --arg a "$1" --arg c "$2" --arg d "${3:-$wt}" --arg i "t$n" --arg s "${SESSION:-s$n}" --arg t "$tmp/transcript.jsonl" \
    '{session_id: $s, tool_use_id: $i, tool_name: "Bash", tool_input: {command: $c}, cwd: $d, transcript_path: $t} + (if $a == "" then {} else {agent_id: ("a" + $i), agent_type: ("tdd-team:" + $a)} end)' >"$tmp/p"
  (cd "${3:-$wt}" && CLAUDE_PROJECT_DIR="$main" "$shell" "$T/guard.sh" <"$tmp/p" 2>&1)
}
ready() { c ready c1 u1 --head "$(git -C "$wt" rev-parse HEAD)" --found 0; }
hasnt() { case "$2" in *"$1"*) ko "$3: has '$1'" ;; *) ok ;; esac; }
moved() { ev="$main/.git/tdd-team/evidence/$(git -C "$wt" rev-parse HEAD).json"; mkdir -p "${ev%/*}"; [ -s "$ev" ] || jq -n --arg c "$(git -C "$wt" rev-parse HEAD)" '{schema: 1, commit: $c, checks: {}}' >"$ev"; }
prove() {   # prove GATE RESULT [JSON] : as the gate writes it
  moved; jq --arg g "$1" --arg r "$2" --argjson x "${3:-null}" '.checks[$g] = {result: $r} + ($x // {})' "$ev" >"$tmp/ev" && cp "$tmp/ev" "$ev"
}
rest() { local g; for g in coverage lint test_suites:e2e diff_coverage; do prove $g passed; done; }

out=$(ready); is 1 $? 'no commit yet: not ready'; has 'no commits' "$out" 'says so'
is blocked "$(st state)" 'and the unit is blocked, with the reason'
mkdir -p "$wt/src"; echo 1 >"$wt/src/a.ts"; git -C "$wt" add -A; git -C "$wt" commit -qm a
head=$(git -C "$wt" rev-parse HEAD)
out=$(ready); is 1 $? 'never verified: not ready'
for k in coverage lint 'suite e2e' 'diff coverage'; do has "$k" "$out" "lists what is missing: $k"; done
out=$(c ready c1 u1 --head 1234567890123456789012345678901234567890 --found 0); is 1 $? "a made-up commit: $out"
rest; prove lint empty; out=$(ready); is 1 $? 'not ready on an empty check'; has 'lint checked no files' "$out" 'says so'
prove lint passed; prove test_suites:e2e failed; out=$(ready); is 1 $? 'a failed suite'; has 'suite e2e failed' "$out" 'names it'; hasnt 'lint' "$out" 'and nothing that passed'
prove test_suites:e2e passed; echo 2 >"$wt/src/b.ts"; out=$(ready); is 1 $? 'uncommitted files'; has 'not committed' "$out" 'the tree must be clean'; rm "$wt/src/b.ts"
out=$(ready); is 0 $? "everything passed on this commit: $out"
is ready "$(st state)" 'ready'; is "$head" "$(st commit)" 'for this commit'
is approval "$(jq -r '.[0].state' "$main/.git/tdd-team/campaigns/c1/units.json")" 'and waits for approval'
# the person asks for a change instead of saying yes: their words are kept, and the unit works again
cp "$main/.git/tdd-team/campaigns/c1/units.json" "$tmp/units.waiting"; cp "$d/status.json" "$tmp/status.waiting"
out=$(CWD=$main u decide c1 u1 --question 'What should change before the push?' --words 'fix items 2 and 3 first' --source "$L"); is 0 $? "a change asked for: $out"
has 'campaign set c1 u1 running' "$out" 'and what comes next'; cq=$(printf '%s' "$out" | sed -n 's/^u1: \(q[0-9]*\) recorded.*/\1/p')
is change "$(jq -r .kind "$d/questions/$cq.json")" 'not mistaken for a plan answer'
has 'fix items 2 and 3 first' "$(u answered c1 u1 "$cq")" 'the unit reads their words'
out=$(CWD=$main c set c1 u1 running); is 0 $? "at work again: $out"
out=$(CWD=$main u decide c1 u1 --question x --words y --source "$L"); is 1 $? "only while it waits: $out"
cp "$tmp/units.waiting" "$main/.git/tdd-team/campaigns/c1/units.json"; cp "$tmp/status.waiting" "$d/status.json"; rm -f "$d/questions/$cq.json" "$d/answers/$cq.json"
[ -f "$d/evidence/$head.json" ] && ok || ko 'the evidence is kept with the unit'
# a function over the limit is measured by the check itself: no run has to be recorded for it
jq '.src = ["src/*"]' "$wt/.claude/paths.json" >"$tmp/p"; cp "$tmp/p" "$wt/.claude/paths.json"
{ echo 'function knot(a) {'; for i in 1 2 3 4 5 6 7 8; do echo "if (a > $i) go()"; done; echo '}'; } >"$wt/src/knot.ts"
git -C "$wt" add -A; git -C "$wt" commit -qm knot; out=$(ready); is 1 $? 'a function over the limit: not ready'
has 'function complexity: OVER src/knot.ts:1 knot 9' "$out" 'names it'; git -C "$wt" reset -q --hard "$head"
c set c1 u1 running >/dev/null; echo 3 >"$wt/src/c.ts"; git -C "$wt" add -A; git -C "$wt" commit -qm c
out=$(ready); is 1 $? "evidence for another commit: $out"
# the gate itself, with the project's tools as stubs: what it records is what the check asks for
mkdir "$tmp/bin"; printf '#!/bin/sh\nmkdir -p coverage; printf "SF:src/c.ts\\nDA:1,1\\nend_of_record\\n" >coverage/lcov.info\n' >"$tmp/bin/bun"; printf '#!/bin/sh\n' >"$tmp/bin/biome"; chmod +x "$tmp/bin/"*
jq '.coverage_min = 80' "$wt/.claude/paths.json" >"$tmp/p"; cp "$tmp/p" "$wt/.claude/paths.json"; git -C "$wt" commit -qam min
out=$(cd "$wt" && PATH="$tmp/bin:$PATH" "$shell" "$T/gate" full 2>&1); is 0 $? "gate full: $out"
out=$(ready); is 0 $? "and the unit is ready: $out"; c set c1 u1 running >/dev/null

# --- mutation testing: a run that covers every changed source file is asked for, its score never judged -----------
F="mutation testing"
jq '.commands.mutation = "bunx stryker run --mutate" | .src = ["src/*"] | .test = ["test/*", "src/*.test.ts"]' "$wt/.claude/paths.json" >"$tmp/p" && cp "$tmp/p" "$wt/.claude/paths.json"
echo t >"$wt/src/a.test.ts"; echo '{}' >"$wt/src/strings.json"; echo d >"$wt/src/types.d.ts"; mkdir -p "$wt/src/[id]"; echo p >"$wt/src/[id]/page.tsx"
git -C "$wt" add -A; git -C "$wt" commit -qm m
files=$(cd "$wt" && "$shell" "$T/mutation-files" 2>"$tmp/err"); is 0 $? 'the changed source files'
is "src/a.ts src/c.ts" "$(tr '\n' ' ' <<<"$files" | sed 's/ $//')" 'code only: no test, no data, no declarations'
is "\"$T/device-run\" mutation src/a.ts src/c.ts" "$(cd "$wt" && "$shell" "$T/mutation-files" --runs 2>/dev/null | sed "s/'//g")" '--runs: one command for them all'
has '[id]/page.tsx' "$(cat "$tmp/err")" 'one whose name no command can take is named, not asked for'
echo n >"$wt/src/new.ts"; echo c >>"$wt/src/c.ts"; echo l >"$wt/src/a.log"; echo '*.log' >>"$main/.git/info/exclude"; mv "$wt/src/a.ts" "$tmp/a.ts"
is "src/c.ts src/new.ts" "$(cd "$wt" && "$shell" "$T/mutation-files" 2>/dev/null | paste -sd ' ' -)" 'before the commit: the files as they are, new ones too, not one that is gone'
mv "$tmp/a.ts" "$wt/src/a.ts"; rm "$wt/src/new.ts" "$wt/src/a.log"; git -C "$wt" checkout -q -- src/c.ts
rest; out=$(ready); is 1 $? "no mutation run: not ready: $out"; has "$F was not run" "$out" 'says so'; has 'src/a.ts, src/c.ts' "$out" 'and on which files'
hasnt 'lint' "$out" 'and nothing else is missing'
prove mutation ran '{"files": ["src/a.ts"]}'; out=$(ready); is 1 $? 'a run on some of them'; has "$F was not run on src/c.ts" "$out" 'names the others'
prove mutation failed '{"files": ["src/a.ts"], "reason": "bunx: command not found: \"stryker\""}'
out=$(ready); is 1 $? 'the tool is missing'; has 'bunx: command not found: "stryker"' "$out" 'the reason is its own error'
has 'verify again' "$out" 'and the fix'; has 'paths.json' "$(st reason)" 'the unit is blocked with both ways out'
prove mutation ran '{"files": ["src/a.ts", "src/c.ts"]}'; out=$(ready); is 0 $? "every file covered: $out"
c set c1 u1 running >/dev/null; git -C "$wt" commit -q --allow-empty -m n; rest; out=$(ready); is 1 $? "another commit, another run: $out"; has "$F" "$out" 'says which'
jq '.stack = "swift" | .src = ["src/*"] | .commands.mutation = "muter run --files-to-mutate"' "$wt/.claude/paths.json" >"$tmp/p" && cp "$tmp/p" "$wt/.claude/paths.json"
echo s >"$wt/src/A.swift"; echo s >"$wt/src/B.swift"; git -C "$wt" add -A; git -C "$wt" commit -qm s
# mutation_packages: --runs gives each package, and the rest, a command of its own; plain mutation-files stays as it was
cp "$wt/.claude/paths.json" "$tmp/keep.json"
mkdir -p "$wt/src/Core" "$wt/src/Core Kit"; for f in Core/x Core/y 'Core Kit/z'; do echo s >"$wt/src/$f.swift"; done; git -C "$wt" add -A; git -C "$wt" commit -qm pk
runs() { jq "$1" "$tmp/keep.json" >"$wt/.claude/paths.json"; (cd "$wt" && "$shell" "$T/mutation-files" --runs 2>/dev/null | sed "s/'//g"); }
P='.mutation_packages = ["src/Core", "src/Core Kit"]'
is "muter run --files-to-mutate src/A.swift,src/B.swift
\"$T/device-run\" mutation --changed src/Core/x.swift src/Core/y.swift
\"$T/device-run\" mutation --changed src/Core Kit/z.swift" "$(runs "$P")" '--runs without a devices list'
is "\"$T/device-run\" mutation --changed src/A.swift src/B.swift" "$(runs "$P | .devices = [\"iPhone 17\"]" | head -1)" 'and with one'
# mutation_mac: the files whose tests run on the Mac have a run of their own; a package goes before it
is "muter run --files-to-mutate src/B.swift,src/Core Kit/z.swift
\"$T/device-run\" mutation --changed src/A.swift src/Core/x.swift src/Core/y.swift" "$(runs '.mutation_mac = ["src/Core", "src/A.swift"]')" 'a folder and a file on the Mac'
is "\"$T/device-run\" mutation --changed src/A.swift src/B.swift src/Core Kit/z.swift
\"$T/device-run\" mutation --changed src/Core/x.swift src/Core/y.swift" "$(runs '.mutation_mac = ["src"] | .mutation_packages = ["src/Core"]')" 'a package inside a Mac folder'
is 5 "$(cd "$wt" && "$shell" "$T/mutation-files" 2>/dev/null | grep -c swift)" 'the plain list'
git -C "$wt" reset -q --hard HEAD~1
# only docs and tests changed, or no mutation command: nothing is asked
c set c1 u1 running >/dev/null; git -C "$wt" rm -q --cached -r src >/dev/null; rm -rf "${wt:?}/src"; echo x >"$wt/NOTES.md"; git -C "$wt" checkout -q "$head~1" -- .claude; jq '.commands.mutation = "bunx stryker run --mutate"' "$wt/.claude/paths.json" >"$tmp/p" && cp "$tmp/p" "$wt/.claude/paths.json"
git -C "$wt" add -A; git -C "$wt" commit -qm docs; rest; out=$(ready); is 0 $? "no source file changed: $out"
c set c1 u1 running >/dev/null; git -C "$wt" checkout -q "$head~1" -- .claude; mkdir "$wt/src"; echo 1 >"$wt/src/a.ts"; echo 3 >"$wt/src/c.ts"; git -C "$wt" add -A; git -C "$wt" commit -qm plain; rest; out=$(ready); is 0 $? "no mutation command: as before: $out"
c set c1 u1 running >/dev/null

# --- who may say what ------------------------------------------------------------------------------------------
yes() { local o; o=$(pre "$@"); is 0 $? "allowed [$1] $2 ($o)"; }
no() { local o; o=$(pre "$@"); is 2 $? "refused [$1] $2 ($o)"; }
U="\"$T/unit\""
no  verifier "$U set c1 u1 running --step x"
no  committer "$U status c1 u1"
A="answer c1 u1 q1 --words \"no, zero is the floor\" --source \"$L\""
person() {   # person TEXT [ORIGIN] [TIME] : a message in the session's transcript, as Claude Code writes it
  jq -cn --arg x "$1" --arg o "${2:-human}" --arg t "${3:-2999-01-01T00:00:00.000Z}" '{type: "user", timestamp: $t, origin: {kind: $o}, message: {role: "user", content: $x}}' >"$tmp/transcript.jsonl"
}
# --- the unit's own session: no agent type, but it took a unit ---------------------------------------------------
plain() {   # plain TOOL KEY VALUE SESSION [CWD]
  jq -cn --arg t "$1" --arg k "$2" --arg v "$3" --arg s "$4" --arg d "${5:-$wt}" --arg tr "$tmp/transcript.jsonl" '{session_id: $s, tool_use_id: "x", tool_name: $t, tool_input: {($k): $v}, cwd: $d, transcript_path: $tr}' \
    | (cd "${5:-$wt}" && CLAUDE_PROJECT_DIR="$main" "$shell" "$T/guard.sh" 2>&1)
}
plain Write file_path "$wt/src/z.ts" me >/dev/null; is 0 $? 'a session that took no unit is left alone'
plain Bash command "$U start c1 u1" me >/dev/null; is 0 $? 'taking a unit'
out=$(u start c1 u1); is 0 $? "start: $out"
out=$(plain Write file_path "$wt/src/z.ts" me); is 2 $? 'then it writes no code itself'; has 'agent' "$out" 'says who does'
plain Bash command 'git commit -m x' me >/dev/null; is 2 $? 'nor commits'
plain Bash command "\"$T/campaign\" lead c1" me >/dev/null; is 2 $? 'nor takes the lead of its campaign'
[ ! -f "$(git -C "$wt" rev-parse --absolute-git-dir)/tdd-team/conductor" ] && ok || ko 'and is not marked as the lead after the refusal'
plain Bash command "$U status c1 u1" me >/dev/null; is 0 $? 'it reports'
out=$(plain Bash command 'git log --oneline -5' me); is 0 $? "and reads git: $out"
plain Bash command "$U $A" me >/dev/null; is 2 $? 'an answer nobody gave'
person 'no, zero is the floor'; out=$(plain Bash command "$U $A" me); is 0 $? "the answer the person wrote here: $out"
person 'no, zero is the floor' task-notification; plain Bash command "$U $A" me >/dev/null; is 2 $? 'a message another session passed on'
person 'no, zero is the floor' human 2020-01-01T00:00:00.000Z; plain Bash command "$U $A" me >/dev/null; is 2 $? 'words from before the question'
person '<wake><message from="human" trust="peer">no, zero is the floor</message><message trigger="true" from="human" trust="principal" id="m">wait</message></wake>'
plain Bash command "$U $A" me >/dev/null; is 2 $? 'only the message that arrived counts, not the thread around it'
person '<wake><message trigger="true" from="human" trust="principal" id="m">no, zero is the floor</message></wake>'
plain Bash command "$U $A" me >/dev/null; is 0 $? 'and it does'
# both kinds of quotes in one answer, as the shell takes them; curly ones are the same words
# shellcheck disable=SC1111,SC1112  # on purpose
{
B="answer c1 u1 q1 --source \"$L\" --words"
person 'use "zero", don’t round'
for x in "'use \"zero\", don'\\''t round'" "\"use \\\"zero\\\", don't round\"" "'use “zero”, don’t round'"; do out=$(plain Bash command "$U $B $x" me); is 0 $? "quotes: $x ($out)"; done
plain Bash command "$U $B 'use zero, don'\\''t round'" me >/dev/null; is 2 $? 'without them they are other words'
}
jq -cn '{type: "user", timestamp: "2999-01-01T00:00:00Z", message: {content: "Summary: no, zero is the floor"}}' >"$tmp/transcript.jsonl"
plain Bash command "$U $A" me >/dev/null; is 2 $? 'a summary of the conversation is not the person'
rm "$tmp/transcript.jsonl"; plain Bash command "$U $A" me >/dev/null; is 2 $? 'no transcript, no answer'
D="decide c1 u2 --question \"keep it?\" --recommended yes --words \"Start it\" --source \"$L\""
person 'Start it'; plain Bash command "$U $D" me >/dev/null; is 2 $? "the plan's decisions are not the unit's to record"
C="\"$T/campaign\""; hd=$(git -C "$wt" rev-parse HEAD)
plain Bash command "$C ready c1 u1 --head $hd --found 0" me >/dev/null; is 0 $? 'the unit says it is finished'
plain Bash command "$C set c1 u1 published --pr 4" me >/dev/null; is 0 $? 'and records its pull request'
for x in 'git worktree list' 'gh pr view 5 --json state' "$U clean c1 u1" "$U catch-up c1 u1" "ls -la \"$HOME/Library/Application Support/Claude/side-session-notes/local_803a0c6c-b24a\""; do out=$(plain Bash command "$x" me); is 0 $? "a unit's session may: $x ($out)"; done
for x in local_x/../../y local_803a/notes.md ../; do plain Bash command "ls \"$HOME/Library/Application Support/Claude/side-session-notes/$x\"" me >/dev/null; is 2 $? "and nothing around it: $x"; done
for x in 'set c1 u1 merged' 'set c1 u2 published --pr 4' 'unit c1 u9 --issue 1 --branch feat/x --files a' 'take c1 u1 --worktree /x' 'clean c1 u1'; do
  plain Bash command "$C $x" me >/dev/null; is 2 $? "a unit may not: campaign $x"
done

# --- approval: the person's own yes, given after the unit was ready, for that commit ---------------------------------
rec="$main/.git/tdd-team/campaigns/c1/units.json"
record() { jq "map(if .unit == \"u1\" then $1 else . end)" "$rec" >"$tmp/r" && cp "$tmp/r" "$rec"; }
record ".state = \"approval\" | .head = \"$hd\" | .found = 0 | .ready_at = \"2026-01-01T00:00:00Z\""
Y="$C approve c1 u1 --head $hd --found 0 --words yes --source \"$L\""
person yes; out=$(plain Bash command "$Y" me); is 0 $? "yes: $out"
person 'not yesterday'; plain Bash command "$Y" me >/dev/null; is 2 $? 'part of a word is not a yes'
person yes human 2025-12-31T00:00:00.000Z; plain Bash command "$Y" me >/dev/null; is 2 $? 'a yes to something earlier'
person yes task-notification; plain Bash command "$Y" me >/dev/null; is 2 $? 'a relayed yes'
person yes; pre verifier "$Y" >/dev/null; is 2 $? 'never an agent'
P='git push -u origin feat/12-cart'
pre git-publisher "$P" >/dev/null; is 2 $? 'not approved: no push'
record '.approved = true'; out=$(pre git-publisher "$P"); is 0 $? "approved: $out"
record ".head = \"$head\""; out=$(pre git-publisher "$P"); is 2 $? 'approved for another commit'; has 'ask again' "$out" 'says so'
record ".approved = false | .state = \"approval\" | .head = \"$hd\""
# the check before the approval: one result for each commit, and what is wrong goes back to the unit
chk() { u checked c1 u1 --head "${H:-$hd}" --result "$1" --words "$2"; }
out=$(H=$head chk passed x); is 1 $? "another commit: $out"; chk fine x >/dev/null; is 2 $? 'passed or problems'
out=$(chk problems 'src/a.ts:1 does nothing'); is 0 $? "problems: $out"; Q=$(grep -o 'q[0-9]*' <<<"$out" | head -1); has 'Changes asked on' "$out" 'says what to do'
out=$(u answered c1 u1 "$Q"); is 0 $? "the unit reads it: $out"; has 'src/a.ts:1 does nothing' "$out" 'whole'; has "Not the person's words" "$out" 'and whose it is'
out=$(chk passed x); is 1 $? "once: $out"; has 'check of' "$(CWD=$main c status c1)" 'on the campaign page'
out=$(u answer c1 u1 "$Q" --words x --source "$L"); is 1 $? "a finding has no answer: $out"
for i in 1 2; do git -C "$wt" commit -q --allow-empty -m "again $i"; H=$(git -C "$wt" rev-parse HEAD); record ".head = \"$H\""; out=$(chk problems 'still'); done
has 'third time' "$out" 'then it is the person'"'"'s'; git -C "$wt" reset -q --hard "$hd"; unset H
record ".approved = false | .state = \"running\" | .head = \"$hd\""
# who records what
S="settle c1 u1 q1 --choice no --words \"it says so\" --source \"#12\" --quote \"stops at zero\"" K="checked c1 u1 --head $hd --result passed --words fine"
yes campaign-decider "$U $S"; yes campaign-decider "$U status c1 u1"; yes campaign-decider 'gh issue view 12 --json title,body'; yes campaign-decider 'git show origin/main:src/a.ts'; yes campaign-decider "$C status c1"
yes unit-checker "$U $K"; yes unit-checker "git diff --stat origin/main...$hd"; yes unit-checker 'grep -rn x src'
no unit-checker "$U $S"; no campaign-decider "$U $K"; no verifier "$U $S"; no committer "$U $K"
for r in campaign-decider unit-checker; do for x in 'git push origin feat/12-cart' 'git commit -m x' "$C approve c1 u1 --head $hd --found 0 --words yes --source x" "$U $A" 'gh issue close 12' "$C set c1 u1 running" 'gh pr merge 4' "$C close-issue c1 12 --words yes --source x"; do no "$r" "$x"; done; done
plain Bash command "$U $S" me >/dev/null; is 2 $? 'nor the unit itself'; plain Bash command "$U $K" me >/dev/null; is 2 $? 'which does not check itself'

out=$(plain Bash command 'git ls-files' nobody-yet); hasnt 'No such file' "$out" 'a refusal says its reason and nothing else'
out=$(plain Bash command 'python3 x.py' s1); hasnt 'No such file' "$out" 'nor a unit session one'
# --- the conductor: it leads, and writes no code, pushes nothing, answers nothing itself --------------------------------
lead() { plain "$1" "$2" "$3" boss "$main"; }
out=$(lead Bash command "git status"); is 0 $? "before that, any session: $out"
lead Bash command "$C lead c1" >/dev/null; is 0 $? 'leading a campaign'
for x in "$C next c1" "$C status c1" "$C unit c1 u9 --issue 1 --branch feat/x --files a" "$C set c1 u1 stopped" "$C clean c1 u1" "$C close c1" "\"$T/preflight\"" "$U status c1 u1" 'git log --oneline -3' 'git worktree list' 'gh pr view 5 --json state' 'gh pr list --state all' 'gh issue view 12 --json title' "\"$T/settings\" show"; do
  out=$(lead Bash command "$x"); is 0 $? "the conductor may: $x ($out)"
done
lead Bash command "$U $S" >/dev/null; is 2 $? 'its own opinion is no answer'; lead Bash command "$U $K" >/dev/null; is 2 $? 'nor a check'
for x in "$C pull" "\"$T/devices\" clean" "$C already-done c1 30 --why x"; do out=$(lead Bash command "$x"); is 0 $? "a fixed command: $x ($out)"; done
for x in "$C pull origin" "\"$T/devices\" clean --all" "\"$T/devices\" delete --unit feat/1" 'git pull --ff-only' 'gh issue close 30' 'xcrun simctl delete all'; do lead Bash command "$x" >/dev/null; is 2 $? "not one: $x"; done
echo '[{"issue": 30, "why": "x", "at": "2026-01-01T00:00:00Z"}]' >"$main/.git/tdd-team/campaigns/c1/done.json"
X="$C close-issue c1 30 --words \"Start it\" --source \"$L\""
person 'Start it' human 2025-12-31T00:00:00Z; lead Bash command "$X" >/dev/null; is 2 $? 'a yes from before the plan closes nothing'
person 'Start it'; out=$(lead Bash command "$X"); is 0 $? "the yes to the plan does: $out"; lead Bash command "${X/30/31}" >/dev/null; is 2 $? 'only an issue the plan names'
rm "$main/.git/tdd-team/campaigns/c1/done.json"; plain Bash command "$X" me >/dev/null; is 2 $? 'never a unit'
D="$U decide c1 u9 --question \"Keep the badge?\" --words \"Start it\" --source \"$L\""
echo 2026-01-01T00:00:00Z >"$main/.git/tdd-team/campaigns/c1/created"
person 'Start it' human 2025-12-31T00:00:00Z; lead Bash command "$D" >/dev/null; is 2 $? 'words from before the plan settle nothing'
person 'Start it'; out=$(lead Bash command "$D"); is 0 $? "the conductor records what the person settled with the plan: $out"
lead Bash command "${D/Start it/Drop it}" >/dev/null; is 2 $? 'only in their words'
# the plan changed after they answered: the replaced record still takes the words of that message
ld() { plain Bash command "$1" "$2" "$main"; }
cp "$main/.git/tdd-team/conductor" "$tmp/conductor.boss"; camps="$main/.git/tdd-team/campaigns"
ld "$C new r1" lead9 >/dev/null; CWD=$main c new r1 >/dev/null; echo 2026-01-01T00:00:00Z >"$camps/r1/created"
person 'Start it, and add 14'
ld "$C new r2 --replaces c1" lead9 >/dev/null; is 2 $? 'only the campaign it leads'
ld "$C new r2 --replaces r1" other9 >/dev/null; is 2 $? 'and never another session'
out=$(ld "$C new r2 --replaces r1" lead9); is 0 $? "its own: $out"
ld "git commit -m x" lead9 >/dev/null; is 2 $? 'still the conductor when the script refuses'
CWD=$main c new r2 --replaces r1 >/dev/null
RD="$U decide r2 u1 --question \"Keep it?\" --words \"Start it, and add 14\" --source \"$L\""
out=$(ld "$RD" lead9); is 0 $? "one answer is enough: $out"
person 'Start it, and add 14' human 2025-12-31T00:00:00Z; ld "$RD" lead9 >/dev/null; is 2 $? 'but none from before the first plan'
out=$(ld "$C new r3 --replaces r2" lead9); is 0 $? "a second change: $out"
cp "$main/.git/tdd-team/conductor" "$tmp/conductor.swapped"
rm -rf "$camps/r2"; cp "$tmp/conductor.boss" "$main/.git/tdd-team/conductor"; person 'Start it'
rm "$main/.git/tdd-team/campaigns/c1/created" "$tmp/transcript.jsonl"
bw="$main/.claude/worktrees/boss"; git -C "$main" worktree add -q --detach "$bw"   # where the app has it
jq '.worktree_copy = ["deps"]' "$main/.claude/paths.json" >"$bw/.claude/paths.json"
plain Bash command "$C new c9" boss2 "$bw" >/dev/null; CWD=$bw c new c9 >/dev/null; plain Bash command "\"$T/preflight\"" boss2 "$bw" >/dev/null
[ -f "$bw/deps/d" ] && ok || ko 'its preflight finds the ignored folders copied'
git -C "$main" worktree remove --force "$bw"
for x in 'git commit -m x' 'git push origin main' 'gh pr merge 4' 'gh pr edit 4 --title x' 'git worktree remove x' "$U clean c1 u1" "$C take c1 u1 --worktree /x" "$U set c1 u1 running" 'rm -rf src' "\"$T/device-run\" test"; do
  lead Bash command "$x" >/dev/null; is 2 $? "the conductor may not: $x"
done
lead Write file_path "$main/src/a.ts" >/dev/null; is 2 $? 'it writes no code'
lead Write file_path "$wt/src/a.ts" >/dev/null; is 2 $? 'in no worktree either'
lead Write file_path "$tmp/notes.md" >/dev/null; is 0 $? 'its own notes outside the repository are its business'
rm -f "$tmp/transcript.jsonl"; lead Bash command "$U $A" >/dev/null; is 2 $? 'never an answer of its own'
person 'no, zero is the floor'; lead Bash command "$U $A" >/dev/null; is 0 $? 'it passes on what the person wrote to it'
record ".state = \"approval\" | .head = \"$hd\""; person yes; lead Bash command "$Y" >/dev/null; is 0 $? 'and a yes'
# it publishes too, where the person said yes: its agents push an approved unit's branch, and nothing else
boss() { rm -rf "${main:?}/.git/tdd-team/runs"; SESSION=boss pre "$1" "$2" "$main"; }   # each refusal the first of its kind
R="\"$T/tdd-review\" reply" I="\"$T/tdd-issue\" file"
record '.approved = false | .pr = null | .found = 1'
for x in 'git push origin feat/12-cart' 'gh pr create --base main --head feat/12-cart --title x --body y'; do boss git-publisher "$x" >/dev/null; is 2 $? "not approved: $x"; done
boss issue-filer "$I bug" >/dev/null; is 2 $? 'nor a found item'
boss issue-filer "\"$T/tdd-issue\" list" >/dev/null; is 0 $? 'reading them needs no yes'
record '.approved = true'
out=$(boss git-publisher 'git push origin feat/12-cart'); is 0 $? "approved: $out"
out=$(boss git-publisher 'gh pr create --base main --head feat/12-cart --title x --body y'); is 0 $? "its pull request: $out"
out=$(boss issue-filer "$I bug"); is 0 $? "its found item: $out"
# the same from a campaign recorded again with --replaces, with the mark that the guard itself left for it
cp "$main/.git/tdd-team/conductor" "$tmp/conductor.boss"; cp "$tmp/conductor.swapped" "$main/.git/tdd-team/conductor"; cp -R "$camps/c1" "$camps/r3"
for x in 'git-publisher git push origin feat/12-cart' 'git-publisher gh pr create --base main --head feat/12-cart --title x --body y' "issue-filer $I bug"; do
  out=$(SESSION=lead9 pre "${x%% *}" "${x#* }" "$main"); is 0 $? "recorded again: $x: $out"
done
SESSION=lead9 pre git-publisher 'git push origin feat/13-x' "$main" >/dev/null; is 2 $? 'recorded again: still only an approved unit'
rm -rf "$camps/r3"; cp "$tmp/conductor.boss" "$main/.git/tdd-team/conductor"
for x in 'git push origin main' 'git push origin feat/13-x' 'git push origin feat/99-none' 'git push --force origin feat/12-cart' 'git push origin feat/12-cart:main' 'gh pr create --base main --title x --body y' \
         'gh pr create --base main --head feat/13-x --title x --body y' 'gh pr create --base main --head=main --title x --body y' 'gh pr create --base main --head feat/12-cart --head feat/13-x --title x --body y' 'gh pr edit 4 --title x' 'gh pr edit --title x' 'gh pr merge 4'; do
  boss git-publisher "$x" >/dev/null; is 2 $? "never: $x"
done
boss review-replier "$R 4 R1-1" >/dev/null; is 2 $? 'a reply on a pull request of no unit'
record '.pr = 4 | .state = "published"'
out=$(boss git-publisher 'gh pr edit 4 --title x'); is 0 $? "its own pull request: $out"; out=$(boss review-replier "$R 4 R1-1"); is 0 $? "its reply: $out"
boss git-publisher 'gh pr edit 5 --title x' >/dev/null; is 2 $? 'not another one'
boss issue-filer "$I bug" >/dev/null; is 2 $? 'once published, its items are filed'
record ".head = \"$head\""; out=$(boss git-publisher 'git push origin feat/12-cart'); is 2 $? 'the branch moved after the yes'; has 'ask again' "$out" 'says so'
record ".head = \"$hd\" | .advisory = \"GHSA-aaaa-bbbb-cccc\""; boss git-publisher 'git push origin feat/12-cart' >/dev/null; is 2 $? 'an advisory is never pushed'
record '.advisory = null | .state = "approval"'
SESSION=other pre git-publisher 'git push origin feat/12-cart' "$main" >/dev/null; is 2 $? 'only the session that leads it'
plain Write file_path "$main/src/a.ts" other "$main" >/dev/null; is 0 $? 'another session in the checkout is left alone'
lead Bash command "$C close c1" >/dev/null; mv "$rec" "$rec.off"; lead Write file_path "$main/src/a.ts" >/dev/null; is 0 $? 'once the campaign is closed, the session is an ordinary one'; mv "$rec.off" "$rec"

# --- a session that stops while its unit is still running ----------------------------------------------------------------
stop_() { jq -cn --arg d "$wt" --arg s "${2:-me}" --argjson x "$1" '{session_id: $s, cwd: $d, hook_event_name: "Stop"} + $x' | (cd "$wt" && CLAUDE_PROJECT_DIR="$main" "$shell" "$T/unit-stop.sh" 2>&1); }
# the pull request's text is shown for the yes, so what publishing refuses is said before it
sum() { jq -cn --arg m "$1" '{last_assistant_message: $m}'; }
out=$(stop_ "$(sum $'Ready.\nPR title: x\nBody: uses .claude/paths.json')"); is block "$(jq -r .decision <<<"$out")" "a path that names one: $out"; has 'the settings file' "$out" 'and what to write'
hasnt 'the settings file' "$(stop_ "$(sum $'read .claude/paths.json\nPR title: x\nBody: the settings file')")" 'before that text it does not matter'
is '' "$(stop_ "$(sum $'PR title: .claude' | jq -c '. + {stop_hook_active: true}')")" 'said once'
record '.state = "running"'; u set c1 u1 running --step GREEN >/dev/null
out=$(stop_ '{"background_tasks": [{"id": "x"}]}'); is '' "$out" 'its agents are still at work'
out=$(stop_ '{}' someone); is '' "$out" "another session's stop says nothing about the unit"
out=$(stop_ '{}'); is block "$(jq -r .decision <<<"$out")" 'told once to report'; has 'blocked' "$out" 'and how'
is running "$(st state)" 'not yet'
out=$(stop_ '{"stop_hook_active": true}'); is '' "$out" 'the second time it may go'; is blocked "$(st state)" 'and the unit is blocked'
has 'stopped without a result' "$(st reason)" 'with the reason'
u set c1 u1 waiting --reason 'u2 to merge' >/dev/null; out=$(stop_ '{}'); is '' "$out" 'a unit that said what it waits for may stop'
u set c1 u1 running --step GREEN >/dev/null; stop_ '{"hook_event_name": "SessionEnd"}' >/dev/null; is blocked "$(st state)" 'a session that is closed'

plain Write file_path "$wt/src/z.ts" someone >/dev/null; is 0 $? 'a person opening the worktree in another session is left alone'
out=$(CWD=$main u start c1 u1); is 1 $? "only in the unit's worktree: $out"
out=$(u start c1 u2); is 1 $? "only the unit of this branch: $out"

# --- the guard stops an agent: the unit says so ------------------------------------------------------------------
u set c1 u1 running --step GREEN >/dev/null
stop() { jq -cn --arg d "$wt" '{session_id: "sx", agent_id: "ax", agent_type: "tdd-team:implementer", tool_name: "Bash", tool_input: {command: "npm install left-pad"}, cwd: $d}' \
  | (cd "$wt" && CLAUDE_PROJECT_DIR="$main" "$shell" "$T/guard.sh" 2>&1); }
stop >/dev/null; is running "$(st state)" 'one refusal is not the end'
stop >/dev/null; is running "$(st state)" 'nor two sent together'
for f in "$main"/.git/worktrees/*/tdd-team/runs/sx/events.jsonl; do jq -c '.t -= 60' "$f" >"$tmp/e" && cp "$tmp/e" "$f"; done
stop >/dev/null; is blocked "$(st state)" 'the same one again, after it was told, blocks the unit'
has 'npm install left-pad' "$(st reason)" 'with the command'; [ -n "$(st rule)" ] && [ -n "$(st fix)" ] && ok || ko 'the rule and the fix'

echo "unit tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
