#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/tdd-report (the run report built from .git/tdd-team/runs).
# Usage: tests/tdd-report.test.sh [bash-binary]   (default: bash on PATH; CI also runs macOS /bin/bash 3.2)
# Builds run logs and subagent transcripts by hand, then compares the whole report.
# shellcheck disable=SC2016  # $names inside single quotes are jq variables
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
report="$repo/plugins/tdd-team/scripts/tdd-report"
shell=${1:-bash}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/tdd-report-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home"
mkdir -p "$HOME"

pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
expect_code() { if [ "$3" -eq "$2" ]; then ok; else ko "$1: exit $3, want $2 ($(cat "$tmp/out" "$tmp/err"))"; fi; }
expect_same() {   # expect_same NAME WANT GOT
  if [ "$2" = "$3" ]; then ok; else ko "$1"; diff <(printf '%s\n' "$2") <(printf '%s\n' "$3") | sed 's/^/      /'; fi
}
expect_err() { if grep -qF -- "$2" "$tmp/err"; then ok; else ko "$1: stderr lacks '$2' ($(cat "$tmp/err"))"; fi; }

proj="$tmp/proj"
git init -q -b main "$proj" 2>/dev/null || { git init -q "$proj"; git -C "$proj" symbolic-ref HEAD refs/heads/main; }
git -C "$proj" commit -q --allow-empty -m '🎉 chore: init (coverage: 0.00%)'
git -C "$proj" switch -q -c feat/9-filter
runs="$proj/.git/tdd-team/runs"
tx="$tmp/tx"; mkdir -p "$tx"
rep() { (cd "$proj" && "$shell" "$report" "$@" >"$tmp/out" 2>"$tmp/err"); }

ev() {   # ev SESSION JSON : append one event line
  mkdir -p "$runs/$1"; printf '%s\n' "$2" >>"$runs/$1/events.jsonl"
}
st() {   # st SESSION T ROLE ID BRANCH [BASE]
  ev "$1" "{\"v\":1,\"t\":$2,\"session\":\"$1\",\"event\":\"start\",\"role\":\"$3\",\"agent_id\":\"$4\",\"branch\":\"$5\",\"base\":${6:-false}}"
}
sp() {   # sp SESSION T ROLE ID BRANCH STATUS [BASE]
  ev "$1" "{\"v\":1,\"t\":$2,\"session\":\"$1\",\"event\":\"stop\",\"role\":\"$3\",\"agent_id\":\"$4\",\"branch\":\"$5\",\"base\":${7:-false},\"status\":\"$6\",\"transcript\":\"$tx/$4.jsonl\"}"
}
rf() {   # rf SESSION T ROLE BRANCH REASON
  ev "$1" "{\"v\":1,\"t\":$2,\"session\":\"$1\",\"event\":\"refusal\",\"role\":\"$3\",\"agent_id\":\"x\",\"branch\":\"$4\",\"base\":false,\"tool\":\"Bash\",\"reason\":\"$5\"}"
}
msg() {   # msg ID MODEL IN CACHE_WRITE CACHE_READ OUT : one streamed chunk of an assistant message
  jq -cn --arg id "$1" --arg m "$2" --argjson i "$3" --argjson w "$4" --argjson r "$5" --argjson o "$6" \
    '{type:"assistant",message:{id:$id,model:$m,usage:{input_tokens:$i,cache_creation_input_tokens:$w,cache_read_input_tokens:$r,output_tokens:$o}}}'
}

# --- arguments ---------------------------------------------------------------------
rep --bogus; expect_code 'unknown option is refused' 2 $?
rep --branch; expect_code '--branch needs a value' 2 $?
mkdir -p "$tmp/plain"
(cd "$tmp/plain" && "$shell" "$report" >"$tmp/out" 2>"$tmp/err"); expect_code 'outside a git repo: exit 1' 1 $?
expect_err 'outside a git repo: says so' 'not a git repository'
rep; expect_code 'no log yet: exit 0' 0 $?
expect_same 'no log yet: says so' '# Run report: feat/9-filter

No events logged for this branch yet.' "$(cat "$tmp/out")"

# --- a full run --------------------------------------------------------------------
# sess-a starts on main (analyst, branch-preparer), then works on feat/9-filter.
# An earlier run of the same session on another branch must not leak in.
st sess-a 900 implementer old1 feat/8-other
sp sess-a 950 implementer old1 feat/8-other 'done'
st sess-a 1000 requirements-analyst ra main true
st sess-a 1000 branch-preparer bp main true
sp sess-a 1030 branch-preparer bp feat/9-filter 'done'
sp sess-a 1090 requirements-analyst ra feat/9-filter 'done'
st sess-a 1100 verifier v1 feat/9-filter
sp sess-a 1160 verifier v1 feat/9-filter failed
rf sess-a 1170 implementer feat/9-filter 'tests belong to test-writer: test/a.test.ts'
rf sess-a 1171 implementer feat/9-filter 'tests belong to test-writer: test/a.test.ts'
rf sess-a 1172 verifier feat/9-filter 'option not allowed for verifier: --watch'
st sess-a 1200 verifier v2 feat/9-filter
echo 'garbage line' >>"$runs/sess-a/events.jsonl"
# the session expired; a resumed session carries on with the same branch
st sess-b 2000 verifier v3 feat/9-filter
sp sess-b 2125 verifier v3 feat/9-filter 'done'
st sess-b 2200 test-reviewer tr feat/9-filter
sp sess-b 2230 test-reviewer tr feat/9-filter 'done'
st sess-b 2300 refactorer rr feat/9-filter
# another session working on main only, never on this branch: excluded
st sess-c 1500 requirements-analyst zz main true
sp sess-c 1600 requirements-analyst zz main 'done' true

# transcripts: chunks of one message repeat its id; the last chunk carries the final usage
{ msg m1 claude-sonnet-5-5 10 1000 0 5; msg m1 claude-sonnet-5-5 10 1000 0 50; msg m2 claude-sonnet-5-5 2 0 1000 30; echo 'not json'; } >"$tx/ra.jsonl"
{ msg b1 claude-haiku-5-5 5 500 0 20; } >"$tx/bp.jsonl"
{ msg c1 claude-haiku-5-5 100 1500 2500 400; } >"$tx/v1.jsonl"
# no model in the messages: taken from the meta file beside the transcript
{ jq -cn '{type:"assistant",message:{id:"d1",usage:{input_tokens:1000,output_tokens:600}}}'; } >"$tx/v3.jsonl"
echo '{"agentType":"tdd-team:verifier","model":"claude-haiku-5-5"}' >"$tx/v3.meta.json"
# no model anywhere
{ jq -cn '{type:"assistant",message:{id:"e1",usage:{input_tokens:7,output_tokens:3}}}'; } >"$tx/tr.jsonl"
# v2 and rr never stopped; nothing exists for old1 or zz

rep; expect_code 'full run: exit 0' 0 $?
expect_same 'full run: whole report' '# Run report: feat/9-filter

- Agents: 7 runs over 21m 40s
- Tokens: 4.1k in, 3.5k cached, 1.1k out
- Cost at list price: $0.00 (main session not counted, agents $0.00)
- Loops: test-review 1, verify 3 (2 planned, 1 retry), refactor 1
- Guard refusals: 3

| Role | Runs | Model | Time | Tokens in | Cached | Tokens out | Cost | Status |
|---|---|---|---|---|---|---|---|---|
| requirements-analyst | 1 | claude-sonnet-5-5 | 1m 30s | 1.0k | 1.0k | 80 | $0.00 | done 1 |
| branch-preparer | 1 | claude-haiku-5-5 | 30s | 505 | 0 | 20 | $0.00 | done 1 |
| verifier | 3 | claude-haiku-5-5 | 3m 05s | 2.6k | 2.5k | 1.0k | $0.00 | done 1, failed 1, unfinished 1 |
| test-reviewer | 1 | unknown | 30s | 7 | 0 | 3 | $0.00 | done 1 |
| refactorer | 1 | unknown | unknown | 0 | 0 | 0 | $0.00 | unfinished 1 |

Not counted: time for 2 unfinished runs; tokens for 2 runs without a transcript; the main session, which has no transcript here; the cost of a model with no known price.

## Guard refusals

| Role | Reason | Count |
|---|---|---|
| implementer | tests belong to test-writer: test/a.test.ts | 2 |
| verifier | option not allowed for verifier: --watch | 1 |' "$(cat "$tmp/out")"

rep --out "$tmp/r.md"; expect_code '--out: exit 0' 0 $?
expect_same '--out: nothing on stdout' '' "$(cat "$tmp/out")"
if grep -qF '| verifier | 3 |' "$tmp/r.md"; then ok; else ko '--out: report written to the file'; fi

rep --branch feat/8-other; expect_code '--branch: exit 0' 0 $?
if grep -qF '| implementer | 1 | unknown | 50s | 0 | 0 | 0 | $0.00 | done 1 |' "$tmp/out"; then ok; else ko "--branch: reports that branch ($(cat "$tmp/out"))"; fi
if grep -qF 'requirements-analyst' "$tmp/out"; then ko '--branch: later base events of the session stay out'; else ok; fi

# number and time formats
rm -rf "$runs"; git -C "$proj" switch -q -c feat/10-big
lead() {   # lead SESSION T ROLE ID BRANCH EVENT [BASE] : an event that names the main session's transcript
  ev "$1" "$(jq -cn --arg s "$1" --argjson t "$2" --arg r "$3" --arg i "$4" --arg b "$5" --arg e "$6" --argjson base "${7:-false}" --arg m "$tx/$1.main.jsonl" --arg x "$tx/$4.jsonl" \
    '{v: 1, t: $t, session: $s, event: $e, role: $r, agent_id: $i, branch: $b, base: $base, main: $m} + (if $e == "stop" then {status: "done", transcript: $x} else {} end)')"
}
at() { jq -c --arg t "$(jq -rn --argjson t "$1" '$t | todate | sub("Z$"; ".123Z")')" '. + {timestamp: $t}'; }   # at EPOCH : the message on stdin, sent then
lead s 0 implementer big feat/10-big start
lead s 3725 implementer big feat/10-big stop
msg k1 claude-opus-5-6 0 0 0 1 | at 5 >"$tx/s.main.jsonl"
msg g1 claude-opus-5-5 1234567 0 999 1000 >"$tx/big.jsonl"
rep; if grep -qF '| implementer | 1 | claude-opus-5-5 | 1h 02m | 1.23M | 999 | 1.0k | $4.96 | done 1 |' "$tmp/out"; then ok; else ko "formats: hours and millions ($(cat "$tmp/out"))"; fi
if grep -qF -- '- Agents: 1 runs over 1h 02m' "$tmp/out"; then ok; else ko 'formats: summary wall time'; fi
if grep -qF -- '- Guard refusals: 0' "$tmp/out"; then ok; else ko 'formats: zero refusals'; fi
if grep -qF '## Guard refusals' "$tmp/out"; then ko 'formats: no refusal section when there are none'; else ok; fi
if grep -qF 'Not counted' "$tmp/out"; then ko 'formats: no footnote when everything is counted'; else ok; fi

# two models in one role are both listed
st s 4000 implementer big2 feat/10-big
sp s 4010 implementer big2 feat/10-big 'done'
msg h1 claude-sonnet-5-5 1 0 0 1 >"$tx/big2.jsonl"
rep; if grep -qF '| implementer | 2 | claude-opus-5-5, claude-sonnet-5-5 |' "$tmp/out"; then ok; else ko "two models listed ($(cat "$tmp/out"))"; fi

# verify loops: planned runs (after GREEN, refactor, merge-guard, Full verify) are not retries;
# a run after a failed or blocked verifier run is
st s 5000 verifier pv1 feat/10-big; sp s 5010 verifier pv1 feat/10-big 'done'
st s 5100 verifier pv2 feat/10-big; sp s 5110 verifier pv2 feat/10-big 'blocked'
st s 5200 verifier pv3 feat/10-big; sp s 5210 verifier pv3 feat/10-big 'failed'
st s 5300 verifier pv4 feat/10-big; sp s 5310 verifier pv4 feat/10-big 'done'
st s 5400 verifier pv5 feat/10-big; sp s 5410 verifier pv5 feat/10-big 'done'
rep; if grep -qF -- '- Loops: test-review 0, verify 5 (3 planned, 2 retries), refactor 0' "$tmp/out"; then ok; else ko "verify loops: retries split from planned runs ($(grep Loops "$tmp/out"))"; fi

# --- resume: where a stopped run stands ---------------------------------------------
git -C "$proj" switch -q -c feat/11-resume
rm -rf "$runs"
hb() {   # hb SESSION ID [FILES] : a saved hand-back
  mkdir -p "$runs/$1"; printf 'STATUS: done\nFILES_TOUCHED: %s\nNEXT_INPUT: from %s\n' "${3:-none}" "$2" >"$runs/$1/$2.handback"
}
sh() {   # sh SESSION T ROLE ID STATUS HEAD [BASE] : a stop with its HEAD sha
  ev "$1" "{\"v\":1,\"t\":$2,\"session\":\"$1\",\"event\":\"stop\",\"role\":\"$3\",\"agent_id\":\"$4\",\"branch\":\"feat/11-resume\",\"base\":${7:-false},\"status\":\"$5\",\"head\":\"$6\"}"
}
# nothing is committed before step 9, so HEAD stays where the branch started
c1=1111111111111111111111111111111111111111
st r1 10 requirements-analyst ra main true; sh r1 20 requirements-analyst ra 'done' "$c1"; hb r1 ra
st r1 10 branch-preparer bp main true; sh r1 15 branch-preparer bp 'done' "$c1"
st r1 30 architect ar feat/11-resume; sh r1 40 architect ar 'done' "$c1"; hb r1 ar
st r1 50 test-writer tw feat/11-resume; sh r1 60 test-writer tw 'done' "$c1"; hb r1 tw '[test/a.test.ts, `test/b.test.ts`]'
st r1 70 test-reviewer tv feat/11-resume; sh r1 80 test-reviewer tv 'done' "$c1"; hb r1 tv
st r1 90 implementer im feat/11-resume; sh r1 100 implementer im 'done' "$c1"; hb r1 im '[src/a.ts, test/a.test.ts]'
st r1 110 verifier v1 feat/11-resume; sh r1 120 verifier v1 failed "$c1"; hb r1 v1
st r1 130 implementer im2 feat/11-resume
rep --resume; expect_code 'resume: exit 0' 0 $?
expect_same 'resume: whole summary' "# Resume: feat/11-resume

- Last HEAD: $c1 (after verifier, failed)
- Sessions: 1
- Rounds so far: test review 1 of 2, verify 1 of 3, refactor 0 of 2
- Files touched so far: src/a.ts, test/a.test.ts, test/b.test.ts

| # | Step | Role | Status | HEAD | Hand-back |
|---|---|---|---|---|---|
| 1 | 1 | requirements-analyst | done | 1111111 | $runs/r1/ra.handback |
| 2 | 1 | branch-preparer | done | 1111111 | none |
| 3 | 1 | architect | done | 1111111 | $runs/r1/ar.handback |
| 4 | 2 | test-writer | done | 1111111 | $runs/r1/tw.handback |
| 5 | 3 | test-reviewer | done | 1111111 | $runs/r1/tv.handback |
| 6 | 4 | implementer | done | 1111111 | $runs/r1/im.handback |
| 7 | 5 | verifier | failed | 1111111 | $runs/r1/v1.handback |
| 8 | 5 | implementer | unfinished | - | none |" "$(cat "$tmp/out")"

# stubs are written in RED, so a run that stopped after them has not reached GREEN
git -C "$proj" switch -q -c feat/13-stubs
sb() { ev r3 "{\"v\":1,\"t\":$1,\"session\":\"r3\",\"event\":\"$2\",\"role\":\"$3\",\"agent_id\":\"$4\",\"branch\":\"feat/13-stubs\",\"base\":false,\"status\":\"done\",\"head\":\"$c1\"}"; }
stubbed() { printf 'STATUS: done\nFILES_TOUCHED: [src/a.ts]\nNEXT_INPUT: STUBS:\nsrc/a.ts total → -1\n' >"$runs/r3/$1.handback"; }
sb 10 start implementer s1; sb 20 start test-writer t1; sb 30 stop implementer s1; stubbed s1
rep --resume; if grep -qF '| 1 | 2 | implementer | done |' "$tmp/out"; then ok; else ko "resume: stubs belong to RED ($(cat "$tmp/out"))"; fi
sb 40 stop test-writer t1; sb 50 start test-reviewer v1; sb 60 stop test-reviewer v1; sb 70 start implementer s2; sb 80 stop implementer s2; stubbed s2
sb 90 start implementer g1; sb 95 stop implementer g1; hb r3 g1
rep --resume; if grep -qF '| 4 | 2 | implementer |' "$tmp/out" && grep -qF '| 5 | 4 | implementer |' "$tmp/out"; then ok; else ko "resume: a stub sent back is still RED, the code is GREEN ($(cat "$tmp/out"))"; fi
git -C "$proj" switch -q feat/11-resume; rm -rf "$runs/r3"

rep --resume --out "$tmp/resume.md"; expect_code 'resume --out: exit 0' 0 $?
if grep -qF '# Resume: feat/11-resume' "$tmp/resume.md"; then ok; else ko 'resume --out: written to the file'; fi
for role in code-reviewer architecture-guard security-reviewer comment-cleaner refactorer verifier doc-writer committer merge-guard version-manager git-publisher orchestrator; do
  st r2 200 "$role" "x-$role" feat/11-resume
done
rep --resume
if grep -qF '| 6 | code-reviewer |' "$tmp/out" && grep -qF '| 6 | comment-cleaner |' "$tmp/out" && grep -qF '| 7 | refactorer |' "$tmp/out" \
  && grep -qF '| 8 | doc-writer |' "$tmp/out" && grep -qF '| 9 | committer |' "$tmp/out" && grep -qF '| 10 | merge-guard |' "$tmp/out" \
  && grep -qF '| 10 | version-manager |' "$tmp/out" && grep -qF '| 12 | git-publisher |' "$tmp/out" && grep -qF '| ? | orchestrator |' "$tmp/out"; then ok
else ko "resume: pipeline step per role ($(cat "$tmp/out"))"; fi
if grep -qF -- '- Sessions: 2' "$tmp/out"; then ok; else ko 'resume: counts sessions'; fi
# a verifier after the refactorer or the integrate step belongs to that step, not to the verify loop
st r2 300 verifier v2 feat/11-resume; sh r2 310 verifier v2 'done' "$c1"
rep --resume
if grep -qF '| 7 | verifier | unfinished |' "$tmp/out" && grep -qF '| 10 | verifier | done |' "$tmp/out" && grep -qF -- '- Rounds so far: test review 1 of 2, verify 1 of 3, refactor 1 of 2' "$tmp/out"; then ok
else ko "resume: verifier after refactor or integrate is not a verify round ($(cat "$tmp/out"))"; fi

git -C "$proj" switch -q -c feat/12-empty
rep --resume; expect_same 'resume: nothing logged' '# Resume: feat/12-empty

No events logged for this branch: start the run from step 1.' "$(cat "$tmp/out")"

# detached HEAD with no --branch: says which branch is needed
git -C "$proj" checkout -q --detach
rep; expect_code 'detached without --branch: exit 1' 1 $?
expect_err 'detached: says so' '--branch'

# --- the main session, and what each branch cost ----------------------------------------
git -C "$proj" switch -q -c feat/13-cost
# sess-m plans on main, works feat/13-cost, then feat/14-next: each request counts for the branch of the next event
lead sess-m 1000 requirements-analyst m1 main start true
lead sess-m 1100 requirements-analyst m1 main stop true
lead sess-m 1200 implementer m2 feat/13-cost start
lead sess-m 1300 implementer m2 feat/13-cost stop
lead sess-m 1400 implementer m3 feat/14-next start
lead sess-m 1500 implementer m3 feat/14-next stop
{ msg p1 claude-opus-5-6 1000000 0 0 0 | at 990; msg p1 claude-opus-5-6 1000000 0 0 100000 | at 991   # one request, two chunks: $4 + $2
  msg p2 claude-opus-5-6 0 1000000 5000000 0 | at 1250 | jq -c '.message.usage.cache_creation = {ephemeral_1h_input_tokens: 500000, ephemeral_5m_input_tokens: 500000}'   # $2.50 + $4 + $1
  msg p3 claude-sonnet-5-6 1000000 0 0 0 | at 1350   # before the first event of feat/14-next: $2 there
  msg p4 claude-sonnet-5-6 1000000 0 0 0 | at 9000   # after the last event: $2 there
  msg p5 claude-opus-5-6 9000000 0 0 0 | at 1250 | jq -c '.isSidechain = true'   # an agent's own, counted from its transcript
  msg p1 claude-opus-5-6 1000000 0 0 100000 | at 992 | jq -c '.message.content = [{type: "tool_use", name: "Agent"}]'   # its last chunk calls a tool
  msg p6 '<synthetic>' 0 0 0 0 | at 1250
} >"$tx/sess-m.main.jsonl"
msg q1 claude-haiku-5-5 1000 0 0 0 >"$tx/m1.jsonl"                 # 1,000 x $0.10
msg q2 claude-haiku-5-5 1000000 0 0 1000000 >"$tx/m2.jsonl"        # over 100k tokens in, so five times: $0.50 + $2.50
msg q3 claude-sonnet-5-6 500000 0 0 0 >"$tx/m3.jsonl"              # $1
rep; grep -E '^- Cost|main session' "$tmp/out" >"$tmp/cost"
expect_same 'main session: counted for its branch, cost by kind of token' '- Cost at list price: $16.50 (main session $13.50, agents $3.00)
| main session | - | claude-opus-5-6 | - | 2.00M | 5.00M | 100.0k | $13.50 | - |' "$(cat "$tmp/cost")"
if grep -qxF -- '- Main session: 2 requests, 1 of them without a tool call ($7.50)' "$tmp/out"; then ok; else ko "main session: requests that only end a turn ($(grep 'Main session' "$tmp/out"))"; fi
rep --json; expect_same '--json: idle requests' '{"requests":2,"idle":1}' "$(jq -c '.main | {requests, idle}' "$tmp/out")"
rep --branch feat/14-next --json; expect_same '--json: the later branch has the later requests' '{"main":4,"agents":1,"n":1,"unknown":false}' "$(jq -c '{main: .main.cost, agents: .agents.cost, n: .agents.n, unknown}' "$tmp/out")"

rep --save; expect_code '--save: exit 0' 0 $?
expect_same '--save: nothing on stdout' '' "$(cat "$tmp/out")"
if grep -qF '# Run report: feat/13-cost' "$proj/.git/tdd-team/report.md" && grep -qF '# Resume: feat/13-cost' "$proj/.git/tdd-team/resume.md"; then ok; else ko '--save: report and resume summary'; fi
rep --branch feat/14-next --save
rep --all; expect_code '--all: exit 0' 0 $?
expect_same '--all: one line per branch, the dearest first, with the sum' '# Cost per branch

Tokens at list price, to compare runs with: not a bill.

| Branch | Last run | Agents | Main session | Its agents | Total |
|---|---|---|---|---|---|
| feat/13-cost | 1970-01-01 | 2 | $13.50 | $3.00 | $16.50 |
| feat/14-next | 1970-01-01 | 1 | $4.00 | $1.00 | $5.00 |
| **All** | | 3 | $17.50 | $4.00 | $21.50 |' "$(cat "$tmp/out")"
(cd "$proj" && git worktree add -q "$tmp/wt" -b feat/15-tree 2>/dev/null; cd "$tmp/wt" && "$shell" "$report" --all >"$tmp/out" 2>"$tmp/err")
if grep -qF '| feat/13-cost |' "$tmp/out"; then ok; else ko '--all: the same list in every worktree'; fi
rep --all --branch x; expect_code '--all takes no branch' 2 $?
rep --all --json; expect_code 'one mode at a time' 2 $?

# the totals of a transcript are read again only when it grew
kept="$proj/.git/tdd-team/runs/sess-m/usage/m2.json"
jq -c '.cost = 7' "$kept" >"$tmp/kept" && cp "$tmp/kept" "$kept"
rep; if grep -qF 'agents $7.00)' "$tmp/out"; then ok; else ko "kept totals: used while the transcript is the same ($(grep Cost "$tmp/out"))"; fi
msg q4 claude-haiku-5-5 0 0 0 0 >>"$tx/m2.jsonl"
rep; if grep -qF 'agents $3.00)' "$tmp/out"; then ok; else ko "kept totals: read again once it grew ($(grep Cost "$tmp/out"))"; fi

# a model with no known price: said, never guessed
msg r1 some-new-model 1000000 0 0 0 | at 1250 >>"$tx/sess-m.main.jsonl"
rep; if grep -qF 'Not counted: the cost of a model with no known price.' "$tmp/out"; then ok; else ko "unknown price: said ($(tail -3 "$tmp/out"))"; fi

# how long the gate's checks took, on this branch only
printf '%s\n' '{"t":1,"branch":"feat/13-cost","gate":"coverage","result":"passed","seconds":100}' '{"t":2,"branch":"feat/13-cost","gate":"coverage","result":"failed","seconds":30}' \
  '{"t":3,"branch":"feat/13-cost","gate":"test_suites:e2e","result":"passed","seconds":5}' '{"t":4,"branch":"feat/x","gate":"lint","result":"passed","seconds":5}' 'junk' >"$proj/.git/tdd-team/gate-log.jsonl"
rep; expect_same 'time per gate' '| Gate | Runs | Not passed | Time |
|---|---|---|---|
| coverage | 2 | 1 | 2m 10s |
| suite e2e | 1 | 0 | 5s |' "$(sed -n '/^## Time per gate/,$p' "$tmp/out" | sed '1,2d')"

# a run that never left the default branch has a report too
git -C "$proj" switch -q main
rep; if grep -qF '# Run report: main' "$tmp/out" && ! grep -qF 'No events' "$tmp/out"; then ko 'on main: a run that went on to a branch is not its own'; else ok; fi
lead sess-n 100 issue-filer n1 main start true; lead sess-n 160 issue-filer n1 main stop true
rep; if grep -qF '| issue-filer | 1 |' "$tmp/out"; then ok; else ko "on main: work that stayed there is reported ($(cat "$tmp/out"))"; fi

# a worktree that starts on a branch of its own: what was prepared there belongs to the branch the session worked on
git -C "$proj" switch -q -c refactor/15-shelf
lead sess-w 5000 branch-preparer w1 wt/quiet-name start; lead sess-w 5050 branch-preparer w1 refactor/15-shelf stop
lead sess-w 5100 refactorer w2 refactor/15-shelf start; lead sess-w 5200 refactorer w2 refactor/15-shelf stop
lead sess-x 6000 campaign-planner w3 wt/planning start; lead sess-x 6050 campaign-planner w3 wt/planning stop
{ msg w1 claude-opus-5-6 1000000 0 0 0 | at 4900; msg w2 claude-opus-5-6 1000000 0 0 0 | at 5150; msg w3 claude-opus-5-6 1000000 0 0 0 | at 5900; } >"$tx/sess-w.main.jsonl"
{ msg x1 claude-opus-5-6 1000000 0 0 0 | at 5900; } >"$tx/sess-x.main.jsonl"
rep --json; expect_same 'a worktree branch: the requests before the work branch count, and the later ones' '{"n":3,"agents":2}' "$(jq -c '{n: .main.requests, agents: .agents.n}' "$tmp/out")"
if ! rep || grep -qF 'Written when the last agent stopped' "$tmp/out"; then ko 'a report made by hand is up to now'; else ok; fi
rep --save; if grep -qF 'Written when the last agent stopped' "$proj/.git/tdd-team/report.md"; then ok; else ko '--save: says what it cannot count yet'; fi
rep --branch wt/planning --json; expect_same 'a session that only planned: its own branch' '1' "$(jq -c '.main.requests' "$tmp/out")"

echo "tdd-report: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
