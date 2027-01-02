#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/daily: the standing yes, which issue comes next, what may be pushed, what is parked
# or kept back, and when a run ends; with the guard and the Stop hook. git and campaign run for real; gh is a stub, and
# issue-ready and the gates' record are written by the test.
# Usage: tests/daily.test.sh [bash-binary]
# shellcheck disable=SC2015,SC2016  # ok||ko checks, literal $
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
shell=${1:-bash}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/daily-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "${tmp:?}"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home"
mkdir -p "$HOME" "$tmp/bin" "$tmp/gh"
cp -R "$repo/plugins/tdd-team" "$tmp/plugin"; S="$tmp/plugin/scripts"

pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
has() { case "$2" in *"$1"*) ok ;; *) ko "$3: lacks '$1' in: $2" ;; esac; }
hasnt() { case "$2" in *"$1"*) ko "$3: has '$1' in: $2" ;; *) ok ;; esac; }
is() { [ "$2" = "$1" ] && ok || ko "$3: want '$1', got '$2'"; }

# --- the stubs: GitHub's pull requests, and what issue-ready list says ------------------------------------------------------
export GH="$tmp/gh"; echo '[]' >"$GH/prs.json"; echo '{"note": null, "issues": []}' >"$GH/issues.json"
cat >"$tmp/bin/gh" <<'EOS'
#!/usr/bin/env bash
case "$1 $2" in
  "pr list") [ ! -e "$GH/down" ] || exit 1; jq '[.[] | select(.state == "OPEN")]' "$GH/prs.json" ;;
  "pr view") j=$(jq -ce --arg b "$3" '[.[] | select(.branch == $b)][-1] // empty' "$GH/prs.json") || exit 1
    case "$*" in *headRefOid*) echo "$j" ;; *) jq -r .state <<<"$j" ;; esac ;;
  *) exit 9 ;;
esac
EOS
printf '#!/usr/bin/env bash\ncat "$GH/issues.json"\n' >"$S/issue-ready"
chmod +x "$tmp/bin/gh" "$S/issue-ready"; export PATH="$tmp/bin:$PATH"
issue() {   # issue N TITLE FILES-JSON [STATE] [WHY]
  jq --argjson n "$1" --arg t "$2" --argjson f "$3" --arg s "${4:-ready}" --arg w "${5:-}" '.issues |= (map(select(.number != $n)) + [{number: $n, title: $t, files: $f, state: $s, why: $w, was: "ready", at: "2027-01-01T00:00:00Z", labels: ["bug"]}])' \
    "$GH/issues.json" >"$GH/x" && mv "$GH/x" "$GH/issues.json"; }
gone() { jq --argjson n "$1" '.issues |= map(select(.number != $n))' "$GH/issues.json" >"$GH/x" && mv "$GH/x" "$GH/issues.json"; }
pr() {   # pr N BRANCH : open, at that branch
  jq --argjson n "$1" --arg b "$2" --arg h "$(git -C "$proj" rev-parse "$2")" '. + [{number: $n, branch: $b, headRefOid: $h, state: "OPEN"}]' "$GH/prs.json" >"$GH/x" && mv "$GH/x" "$GH/prs.json"
  git -C "$proj" push -q origin "$2:refs/pull/$1/head"; }
state() { jq --argjson n "$1" --arg s "$2" 'map(if .number == $n then .state = $s else . end)' "$GH/prs.json" >"$GH/x" && mv "$GH/x" "$GH/prs.json"; }

git init -q --bare -b main "$tmp/origin.git"
proj="$tmp/app"; git clone -q "$tmp/origin.git" "$proj" 2>/dev/null; cd "$proj" || exit 1
mkdir -p .claude src; echo '{"stack": "typescript", "src": ["src/*"], "test": ["test/*"], "commands": {"test": "t"}}' >.claude/paths.json
for f in a b c d; do printf '1\n2\n3\n' >"src/$f.ts"; done
git add -A; git commit -qm init; git push -q origin HEAD:main 2>/dev/null; git fetch -q; git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
echo .tdd-team/ >>.git/info/exclude
wt="$tmp/wt"; git worktree add -q -b app/one "$wt"
store="$proj/.git/tdd-team/daily"
d() { (cd "$wt" && "$shell" "$S/daily" "$@" 2>&1); }
c() { (cd "$wt" && "$shell" "$S/campaign" "$@" 2>&1); }
r() { jq -r "$1" "$store/run.json"; }
merge() {   # merge PR BRANCH : as GitHub does
  git -C "$proj" fetch -q; git -C "$proj" checkout -q --detach origin/main; git -C "$proj" merge -q --no-ff -m m "$2" && git -C "$proj" push -q origin HEAD:main 2>/dev/null; git -C "$proj" checkout -q main; state "$1" MERGED; }
work() {   # work N FILE TEXT : a commit, and every gate's pass on it
  printf '%s\n' "$3" >"$wt/$2"; git -C "$wt" add -A; git -C "$wt" commit -qm "fix $1"; H=$(git -C "$wt" rev-parse HEAD)
  mkdir -p "$proj/.git/tdd-team/evidence"; echo '{"checks": {"test": {"result": "passed"}}}' >"$proj/.git/tdd-team/evidence/$H.json"
  out=$(c ready "daily-$1-${T:-1}" issue --head "$H" --found 1); has 'waits for approval' "$out" "ready $1"; }
checked() { (cd "$wt" && "$shell" "$S/unit" checked "daily-$1-${T:-1}" issue --head "$H" --result "${2:-passed}" --words "w" 2>&1); }

# --- the standing yes -------------------------------------------------------------------------------------------------------
YES='Run the daily campaign here: push each checked branch and open its pull request without asking me, for 30 days.'
has 'has not switched' "$(d begin)" 'no run without a yes'; has 'off: ' "$(d status)" 'and the status says so'
has 'propose the limits first' "$(d allow --words "$YES")" 'no yes before the limits'
out=$(d propose); has 'at most 5 issues in one run, at most 5 of its pull requests open at once, stop after 2 failures in a row, ends after 30 days' "$out" 'the limits'
has "  $YES" "$out" 'and the sentence'; has 'Never a merge' "$out" 'and what it never covers'
has 'has to hold "push"' "$(d allow --words yes)" 'a bare yes is not enough'
has 'on until' "$(d allow --words "$YES")" 'switched on'; has "$YES" "$(d valid)" 'its words'
d stop >/dev/null; has 'stopped the daily run' "$(d valid)" 'stopped'; d allow --words "$YES" >/dev/null
jq '.until = 1' "$store/yes.json" >"$tmp/x"; cp "$store/yes.json" "$tmp/yes"; cp "$tmp/x" "$store/yes.json"; has 'ended on 1970-01-01' "$(d begin)" 'an old yes ends'; cp "$tmp/yes" "$store/yes.json"
for a in 'propose --days 0' 'propose --issues 100' 'take' 'take x' 'next 3' 'park 3' 'approve 3 --head x --found 1' 'allow' 'nonsense'; do
  # shellcheck disable=SC2086  # words on purpose
  (cd "$wt" && "$shell" "$S/daily" $a >/dev/null 2>&1) && ko "refused: $a" || ok; done

# --- a run: one issue up to its pull request ----------------------------------------------------------------------------------
has 'turn on Worktree' "$(cd "$proj" && "$shell" "$S/daily" begin 2>&1)" 'never in the main checkout'
has 'no daily run is going on' "$(d next)" 'begin comes first'
echo x >"$wt/src/a.ts"; has 'uncommitted work' "$(d begin)" 'nor in a worktree with open work'; git -C "$wt" checkout -q -- .
has 'run started' "$(d begin)" 'begin'
has 'DONE: no ready issue is left' "$(d next)" 'nothing to do'; has 'no daily run' "$(d next)" 'and the run is over'
issue 7 'Crash: the "price" is wrong when empty, on the first page' '["src/a.ts"]'; issue 9 'Second' '["src/"]'; issue 11 'Not ready' '["src/c.ts"]' answer
d begin >/dev/null; has 'did not name #9' "$(d take 9)" 'only what next names'
out=$(d next); has 'WORK #7: Crash' "$out" 'the oldest ready issue'
out=$(d take 7); has 'issues: #7' "$out" 'taken'; is fix/7-crash-the-price-is-wrong-when-empty-on "$(git -C "$wt" branch --show-current)" 'on a branch of its own'
has 'GO ON #7: daily-7-1/issue is running' "$(d next)" 'next says what is at work, also to a session that forgot'
has 'going on with the run' "$(d begin)" 'and so does a second begin'; has 'not the issue at work' "$(d park 9 --reason x)" 'only the issue at work is parked'
git worktree add -q -b app/two "$tmp/wt2"; has 'another daily run is at work' "$(cd "$tmp/wt2" && "$shell" "$S/daily" begin 2>&1)" 'one run at a time'
work 7 src/a.ts A
has 'nobody has checked' "$(d approve 7 --head "$H" --found 1)" 'no push before the check'
has 'problems recorded' "$(checked 7 problems)" 'a check that found something'; has 'found problems' "$(d approve 7 --head "$H" --found 1)" 'is no approval'
has 'issue: running' "$(d redo 7)" 'back to work'; work 7 src/a.ts AA; checked 7 >/dev/null
case "$(c may-push)" in *'no approval on record'*) ok ;; *) ko 'nothing may be pushed yet' ;; esac
has 'has 1 found' "$(d approve 7 --head "$H" --found 2)" 'the found items are counted'
has 'PUSH #7' "$(d approve 7 --head "$H" --found 1)" 'the standing yes'
has "$YES" "$(jq -r .words "$proj/.git/tdd-team/campaigns/daily-7-1/issue/approval.json")" 'on record in the words of the person'
has 'may be pushed' "$(c may-push)" 'now it may be pushed'; has 'git-publisher' "$(d next)" 'and next says so'
d stop >/dev/null; has 'stopped the daily run' "$(c may-push)" 'not any more when the person stopped it'; cp "$tmp/yes" "$store/yes.json"
pr 70 "$(git -C "$wt" branch --show-current)"; c set daily-7-1 issue published --pr 70 >/dev/null; gone 7

# --- related to an open pull request ---------------------------------------------------------------------------------------------
issue 12 'Names no file' '[]'
out=$(d next); has 'DONE: all 2 ready issues wait for an open pull request' "$out" 'nothing unrelated'; has '#9 Second: waits for #70' "$out" 'named with its pull request'
has '#12 Names no file: waits for #70' "$out" 'an issue without files is related to all'; has 'pull request #70' "$out" 'and what the run did'
has 'waits for your merge: pull request #70 for #7' "$(d status)" 'the status shows it too'
issue 15 'Unrelated' '["src/b.ts"]'; gone 9; gone 12
touch "$GH/down"; d begin >/dev/null; has 'cannot list the open pull requests' "$(d next)" 'GitHub away: no guess'; rm "$GH/down"
has 'WORK #15' "$(d next)" 'an unrelated one goes on'; d take 15 >/dev/null

# --- kept back: it conflicts with a pull request that nobody foresaw ----------------------------------------------------------------
echo C >"$wt/src/a.ts"; work 15 src/b.ts B; checked 15 >/dev/null
out=$(d approve 15 --head "$H" --found 1); has 'HOLD #15' "$out" 'not pushed'; has '#70 (src/a.ts)' "$out" 'with the file'; case "$(git -C "$wt" symbolic-ref -q HEAD)" in '') ok ;; *) ko 'the worktree is free again' ;; esac
issue 16 'Beside the kept one' '["src/b.ts"]'
has 'waits for #15 (finished, not pushed yet)' "$(d next)" 'what it changes counts as an open pull request'
merge 70 fix/7-crash-the-price-is-wrong-when-empty-on
d begin >/dev/null; out=$(d next); has 'FINISH #15' "$out" 'the merge is noticed, and the kept one comes first'
[ ! -d "$proj/.git/tdd-team/campaigns/daily-7-1" ] && ok || ko 'the merged one is cleaned up'
has 'step 10' "$(d take 15)" 'taken up again'; has 'fix/15' "$(git -C "$wt" branch --show-current)" 'on its branch'
checked 15 >/dev/null; c ready daily-15-1 issue --head "$H" --found 0 >/dev/null
has 'REDO #15: it conflicts with what was merged meanwhile (src/a.ts)' "$(d approve 15 --head "$H" --found 0)" 'not before it holds the merged work'
has 'issue: running' "$(d redo 15)" 'redo'; git -C "$wt" merge -q -X ours --no-edit origin/main 2>/dev/null; work 15 src/b.ts BB; checked 15 >/dev/null
has 'PUSH #15' "$(d approve 15 --head "$H" --found 1)" 'then pushed'; pr 71 "$(git -C "$wt" branch --show-current)"; c set daily-15-1 issue published --pr 71 >/dev/null; gone 15; gone 16

# --- parked ---------------------------------------------------------------------------------------------------------------------------
issue 20 'Asks' '["src/c.ts"]'; d next >/dev/null; d take 20 >/dev/null; echo half >"$wt/src/c.ts"; echo new >"$wt/src/n.ts"
(cd "$wt" && "$shell" "$S/unit" ask daily-20-1 issue --kind behaviour --question Q --why W --option a=A --option b=B >/dev/null)
has '#20 parked' "$(d park 20 --reason 'needs an answer: Q')" 'parked'; is '' "$(git -C "$wt" status --porcelain)" 'the worktree is clean again'
has 'src/n.ts' "$(git -C "$wt" stash show --include-untracked --name-only "stash@{0}")" 'its open work is kept'
is question "$(r '.taken[-1].kind')" 'as a question'; has 'parked #20' "$(d status)" 'shown in the status'
has 'no ready issue is left' "$(d next)" 'not taken again'; d begin >/dev/null; has 'no ready issue is left' "$(d next)" 'nor by the next run'
jq '(.issues[] | select(.number == 20)).at = "2999-01-01T00:00:00Z"' "$GH/issues.json" >"$GH/x"; mv "$GH/x" "$GH/issues.json"
d begin >/dev/null; has 'WORK #20' "$(d next)" 'but after a new check'; d take 20 >/dev/null; is daily-20-2 "$(r '.taken[-1].record')" 'as a second try'
d park 20 --reason bad >/dev/null; gone 20
issue 21 'Fails' '["src/d.ts"]'; issue 22 'Later' '["src/c.ts"]'; d next >/dev/null; d take 21 >/dev/null; d park 21 --reason 'red' >/dev/null
has 'DONE: 2 issues in a row failed' "$(d next)" 'two failures in a row end the run'; d begin >/dev/null; has 'WORK #22' "$(d next)" 'the next run starts afresh'

# --- a run that was cut off, the caps, a closed pull request, a second look ---------------------------------------------------------------
d take 22 >/dev/null; jq '.updated = 1' "$store/run.json" >"$tmp/x"; cp "$tmp/x" "$store/run.json"
sj="$proj/.git/tdd-team/campaigns/daily-22-1/issue/status.json"
has 'another daily run' "$(cd "$tmp/wt2" && "$shell" "$S/daily" begin 2>&1)" 'its unit said something lately'
jq '.updated_at = "2020-01-01T00:00:00Z"' "$sj" >"$tmp/x"; cp "$tmp/x" "$sj"
has 'run started' "$(cd "$tmp/wt2" && "$shell" "$S/daily" begin 2>&1)" 'silent for hours: a new run takes over'; has 'cut off' "$(d status)" 'and says what was left'
wt="$tmp/wt2"; has 'WORK #22' "$(d next)" 'once more'; d take 22 >/dev/null; is daily-22-2 "$(r '.taken[-1].record')" 'in a second try'
work2() { T=2 work 22 src/c.ts C2; T=2 checked 22 >/dev/null; }; work2; d approve 22 --head "$H" --found 1 >/dev/null; pr 72 "$(git -C "$wt" branch --show-current)"; c set daily-22-2 issue published --pr 72 >/dev/null; gone 22
jq '.terms.prs = 2' "$tmp/yes" >"$store/yes.json"; has 'DONE: 2 of its pull requests wait' "$(d next)" 'the most pull requests at once'
jq '.terms.issues = 1' "$tmp/yes" >"$store/yes.json"; issue 30 'One' '["src/d.ts"]'; issue 31 'Two' '["src/e.ts"]'
d begin >/dev/null; d next >/dev/null; d take 30 >/dev/null; d park 30 --reason x >/dev/null; out=$(d next); has 'DONE: 1 issue taken, the most for one run' "$out" 'the most issues in a run'; has 'not a failure. 1 more issue is ready and free. The next run goes on' "$out" 'what is left'; has 'type the sentence' "$out" 'and how to raise it'; has 'the most for one run' "$(d status)" 'the status too'; cp "$tmp/yes" "$store/yes.json"
state 72 CLOSED; d begin >/dev/null; d next >/dev/null; has 'closed pull request #72 without a merge' "$(d status)" 'closed by the person: not tried again'
gone 31; issue 40 'Moved' '["src/a.ts"]' check 'the code changed since: src/a.ts'; d begin >/dev/null
has 'CHECK 40' "$(d next)" 'ready before: read it again'; has 'no ready issue is left' "$(d next)" 'once in a run'
gone 40; issue 41 'After' '["src/a.ts"]' check 'what it waited for is closed: #7'; issue 42 'Waits' '[]' waits 'for #203'; issue 43 'Rules' '[]' by-hand 'changes CLAUDE.md'
jq '(.issues[] | select(.number == 41)).was = "waits"' "$GH/issues.json" >"$GH/x"; mv "$GH/x" "$GH/issues.json"; d begin >/dev/null; has 'CHECK 41' "$(d next)" 'its turn came: read it again'
out=$(d next); has 'no ready issue is left' "$out" 'the others are not taken'; has '#42 Waits: waits for #203' "$out" 'but named'; has '#43 Rules: by hand, changes CLAUDE.md' "$out" 'with the reason'
jq '.issues = [] | .note = "the code here is not origin/main"' "$GH/issues.json" >"$GH/x"; mv "$GH/x" "$GH/issues.json"; d begin >/dev/null; has 'not origin/main' "$(d next)" 'a note stops it'

# --- the guard: whose yes, and what the run may do ------------------------------------------------------------------------------------------
t="$tmp/t.jsonl"; d propose >/dev/null
say() { jq -nc --arg k "$1" --arg w "$2" '{type: "user", timestamp: "2999-01-01T00:00:00Z", origin: {kind: $k}, message: {content: $w}}' >"$t"; }
g() {   # g DIR SESSION COMMAND → exit code
  jq -nc --arg d "$1" --arg s "$2" --arg c "$3" --arg t "$t" '{tool_name: "Bash", cwd: $d, session_id: $s, transcript_path: $t, tool_input: {command: $c}}' | CLAUDE_PROJECT_DIR="$1" "$shell" "$S/guard.sh" >/dev/null 2>"$tmp/why"; echo $?; }
say human "$YES"; is 0 "$(g "$proj" s1 "\"$S/daily\" allow --words \"$YES\"")" 'the sentence the person typed'
is 2 "$(g "$proj" s1 "\"$S/daily\" allow --words \"Push without asking, all of it\"")" 'other words'
say task-notification "$YES"; is 2 "$(g "$proj" s1 "\"$S/daily\" allow --words \"$YES\"")" 'a scheduled prompt is not the person'
is 0 "$(g "$proj" s1 'ls /')" 'any other session is left alone'
git worktree add -q -b app/three "$tmp/wt3"; G="$tmp/wt3"
is 0 "$(g "$G" s2 "\"$S/daily\" begin")" 'a run begins'; is s2 "$(cat "$(git -C "$G" rev-parse --absolute-git-dir)/tdd-team/unit-session")" 'and is held to its part from then on'
for a in 'daily" next' 'daily" take 3' 'daily" park 3 --reason "x y"' "daily\" approve 3 --head $H --found 0" 'daily" redo 3' 'daily" stop' 'issue-ready" list --json' 'issue-ready" save 3'; do is 0 "$(g "$G" s2 "\"$S/$a")" "the run: $a"; done
for a in 'daily" propose --issues 0' 'daily" valid' "daily\" allow --words \"$YES\"" "campaign\" approve daily-1-1 issue --head $H --found 0 --standing" 'campaign" leave daily-1-1 issue' 'campaign" set daily-1-1 issue running'; do is 2 "$(g "$G" s2 "\"$S/$a")" "never the run: $a"; done
is 2 "$(g "$G" s2 'git push origin main')" 'nor a push of its own'
is 2 "$(jq -nc --arg d "$G" '{tool_name: "Write", cwd: $d, session_id: "s2", tool_input: {file_path: "\($d)/src/a.ts"}}' | CLAUDE_PROJECT_DIR="$G" "$shell" "$S/guard.sh" >/dev/null 2>&1; echo $?)" 'nor a file'

# --- the Stop hook ----------------------------------------------------------------------------------------------------------------------------
wt="$G"; jq '.note = null' "$GH/issues.json" >"$GH/x"; mv "$GH/x" "$GH/issues.json"; d status >/dev/null
jq '.ended = "x"' "$store/run.json" >"$tmp/x"; cp "$tmp/x" "$store/run.json"
stop() { jq -nc --arg d "$G" --arg e "$1" --argjson a "$2" '{hook_event_name: $e, cwd: $d, session_id: "s2", stop_hook_active: $a}' | "$shell" "$S/unit-stop.sh"; }
is '' "$(stop Stop false)" 'no run: it may stop'; d begin >/dev/null
has 'until it prints DONE' "$(stop Stop false)" 'a run that is not done is sent back'; is '' "$(stop Stop true)" 'once'
stop SessionEnd false; is true "$(r .left)" 'a session that ended leaves the run to the next one'
has 'run started' "$(cd "$tmp/wt2" && "$shell" "$S/daily" begin 2>&1)" 'which starts at once'

echo "daily tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
