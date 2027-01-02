#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/campaign: the plan (wait or stack), what may start, approvals and what may be
# pushed, and the clean-up after a merge. git runs for real; gh, devices and artifact work on stubs or temp data.
# Usage: tests/campaign.test.sh [bash-binary]
# shellcheck disable=SC2015,SC2016,SC2181  # ok||ko checks, literal $ in -c, exit codes read after $( )
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
S="$repo/plugins/tdd-team/scripts"
shell=${1:-bash}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/campaign-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home"
mkdir -p "$HOME" "$tmp/bin"

pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
has() { case "$2" in *"$1"*) ok ;; *) ko "$3: lacks '$1' in: $2" ;; esac; }
hasnt() { case "$2" in *"$1"*) ko "$3: has '$1' in: $2" ;; *) ok ;; esac; }
is() { [ "$2" = "$1" ] && ok || ko "$3: want '$1', got '$2'"; }

cat >"$tmp/bin/gh" <<'EOS'
#!/usr/bin/env bash
case "$1 $2" in
  "auth status") [ -n "${GH_OUT:-}" ] && exit 1; echo "Logged in"; exit 0 ;;
  # kept in the shared git folder, which the sandbox below lets a session write
  "issue view") cat "$GH_ISSUES/issue-$3" 2>/dev/null || echo OPEN ;;
  "issue close") echo CLOSED >"$GH_ISSUES/issue-$3" ;;
  "pr view") f="$GH_DIR/pr-${3//\//_}"; [ -f "$f" ] || exit 1
    case "$*" in *headRefOid*) cat "$f" ;; *) jq -r .state "$f" ;; esac ;;
  *) exit 9 ;;
esac
EOS
chmod +x "$tmp/bin/gh"; export PATH="$tmp/bin:$PATH" GH_DIR="$tmp" GH_ISSUES="$tmp/app/.git"

git init -q --bare -b main "$tmp/origin.git"
proj="$tmp/app"
git clone -q "$tmp/origin.git" "$proj" 2>/dev/null
mkdir -p "$proj/.claude" "$proj/src"; echo '{"stack": "typescript", "src": ["src/*"], "test": ["test/*"], "commands": {"test": "bun test"}, "campaign": {"max_parallel": 2}}' >"$proj/.claude/paths.json"
printf '1\n2\n3\n' >"$proj/src/shared.ts"
git -C "$proj" add -A && git -C "$proj" commit -qm init && git -C "$proj" push -q origin HEAD:main 2>/dev/null; git -C "$proj" fetch -q
git -C "$proj" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
printf '.claude/worktrees/\n' >>"$proj/.git/info/exclude"
# every session's commands run in its own sandbox: they write its worktree and the shared git folder, never another
# worktree, and neither git's settings nor its hooks (real on macOS, not enforced elsewhere)
gitp=$(cd "$proj/.git" && pwd -P)
box() {   # box DIR COMMAND...
  local d; d=$(cd "$1" && pwd -P); shift
  command -v sandbox-exec >/dev/null 2>&1 || { (cd "$d" && "$@" 2>&1); return; }
  # the main checkout holds the worktrees: a session there writes everything but them
  (cd "$d" && TMPDIR=$d sandbox-exec -p "(version 1)(allow default)(deny file-write*)(allow file-write* (subpath \"$d\") (subpath \"$gitp\") (subpath \"/dev\"))$([ "$d/.git" != "$gitp" ] || printf '(deny file-write* (subpath "%s/.claude/worktrees"))' "$d")(deny file-write* (literal \"$gitp/config\") (subpath \"$gitp/hooks\"))" "$@" 2>&1)
}
run() { box "${CWD:-$proj}" "$shell" "$S/campaign" "$@"; }
unit() { local d=$1; shift; box "$d" "$shell" "$S/unit" "$@"; }
cdir="$proj/.git/tdd-team/campaigns/c1"
f() { jq -r --arg u "$1" ".[] | select(.unit == \$u) | .$2 | tostring" "$cdir/units.json"; }

out=$(run check); is 0 $? "check: $out"; has 'gh: logged in' "$out" 'check names gh'
out=$(GH_OUT=1 run check); is 1 $? "gh logged out: $out"

# --- the plan: what waits, what stacks ---------------------------------------------------------------------------
is 'no campaign on record' "$(run list)" 'nothing to list'
out=$(run new c1); is 0 $? "new: $out"; is 'c1: no unit yet' "$(run list)" 'a campaign without units'; run list c1 >/dev/null; is 2 $? 'list takes no id'; run new c1 >/dev/null; is 1 $? 'new twice'
out=$(run unit c1 u1 --issue 12 --branch feat/12-cart --files src/cart/,test/cart/); is 0 $? "unit: $out"
is 'c1/u1: planned, #12, feat/12-cart, files src/cart/, test/cart/' "$(run list)" 'its units with their files'
out=$(run unit c1 u2 --issue 13 --branch fix/13-total --files src/total.ts --needs-device); is 0 $? "independent unit: $out"
out=$(run unit c1 bad --issue 14 --branch feat/14-x --files src/cart/list.ts); is 1 $? "same files, no order: $out"; has 'u1' "$out" 'names the unit it collides with'
out=$(run unit c1 bad --issue 14 --branch feat/14-x --files src/cart/list.ts --stack u1); is 1 $? "same files never stack: $out"; has 'wait' "$out" 'says to wait'
out=$(run unit c1 u3 --issue 14 --branch feat/14-list --files src/cart/list.ts --after u1); is 0 $? "same files wait: $out"
out=$(run unit c1 u4 --issue 15 --branch feat/15-badge --files src/badge.ts --stack u1); is 0 $? "other files stack: $out"
out=$(run unit c1 u5 --issue 16 --branch feat/16-z --files src/cart/list.ts --after u3); is 0 $? "after a unit that is after the first: $out"
out=$(run unit c1 bad --issue 17 --branch feat/17-z); is 2 $? "the files are part of the plan: $out"
for x in 'u1 --issue 18 --branch feat/18-a --files a' 'u9 --issue 18 --branch feat/12-cart --files a' 'u9 --issue 18 --branch main --files a' 'u9 --issue 18 --branch feat/18-a --files a --after nope'; do
  # shellcheck disable=SC2086  # words
  run unit c1 $x >/dev/null; is 1 $? "refused: $x"
done
run unit c1 sec1 --advisory GHSA-xxxx-yyyy-zzzz --branch fix/sec-1 --security --files src/auth.ts >/dev/null; is 0 $? 'security unit'
hasnt 'GHSA-xxxx' "$(run status c1)" 'advisory id never in state.md'

out=$(run unit c1 two --issue 20,21 --branch feat/20-two --files src/two.ts); is 0 $? "two issues in one unit: $out"; has '#20, #21' "$(run status c1)" 'both shown'
# --- issues that need no work: named in the plan, closed after the yes ---------------------------------------------------
Y2=(--words 'yes, go' --source https://claude.ai/x)
out=$(run already-done c1 30 --why 'src/shared.ts:2 has it'); is 0 $? "already done: $out"; has 'Issue #30 needs no work: src/shared.ts:2 has it' "$(run status c1)" 'shown with the plan'
run already-done c1 12 --why x >/dev/null; is 1 $? 'not one a unit works on'; run already-done c1 31 >/dev/null; is 2 $? 'why is asked'
out=$(run close-issue c1 31 "${Y2[@]}"); is 1 $? "one the plan does not name: $out"; [ ! -e "$GH_ISSUES/issue-31" ] && ok || ko 'stays open'
run close-issue c1 30 >/dev/null; is 2 $? 'the yes is recorded'
out=$(run close-issue c1 30 "${Y2[@]}"); is 0 $? "closed: $out"; is CLOSED "$(cat "$GH_ISSUES/issue-30")" 'on GitHub'; has '(closed)' "$(run status c1)" 'and in the record'
# --- what may start -------------------------------------------------------------------------------------------------
out=$(run next c1); has 'START u1' "$out" 'next: u1'; has 'START u2' "$out" 'next: u2'; hasnt 'START sec1' "$out" 'two at once'
has 'WAIT u3: u1' "$out" 'u3 waits for the merge'; has 'WAIT u4: u1' "$out" 'u4 waits for commits to stack on'
has 'c1/u1' "$out" 'with what to tell the thread'

# --- the main checkout is brought up to date, forward only -----------------------------------------------------------------
git clone -q "$tmp/origin.git" "$tmp/else" 2>/dev/null; echo n >"$tmp/else/src/n.ts"; git -C "$tmp/else" add -A; git -C "$tmp/else" commit -qm n; git -C "$tmp/else" push -q origin main
was=$(git -C "$proj" rev-parse HEAD)
echo x >>"$proj/src/shared.ts"; out=$(run pull); is 1 $? "over uncommitted work: $out"; is "$was" "$(git -C "$proj" rev-parse HEAD)" 'nothing moves'; git -C "$proj" checkout -q -- src
mkdir -p "$proj/.git/hooks"; printf '#!/bin/sh\ntouch "%s/hooked"\n' "$tmp" >"$proj/.git/hooks/post-merge"; chmod +x "$proj/.git/hooks/post-merge"
out=$(run pull); is 0 $? "pull: $out"; has '1 new commits' "$out" 'says how many'; [ -f "$proj/src/n.ts" ] && ok || ko 'the files are there'; [ ! -e "$tmp/hooked" ] && ok || ko 'no hook ran'; rm "$proj/.git/hooks/post-merge"
out=$(run pull); is 0 $? "again: $out"; has '0 new' "$out" 'nothing new'
run pull now >/dev/null; is 2 $? 'pull takes no words'
git -C "$proj" switch -q -c aside; out=$(run pull); is 1 $? "another branch: $out"; git -C "$proj" switch -q main; git -C "$proj" branch -q -D aside
git -C "$proj" commit -q --allow-empty -m own; echo m >"$tmp/else/src/m.ts"; git -C "$tmp/else" add -A; git -C "$tmp/else" commit -qm m; git -C "$tmp/else" push -q origin main
out=$(run pull); is 1 $? "a commit of its own: never a merge: $out"; git -C "$proj" reset -q --hard origin/main

wt() { git -C "$proj" worktree add -q --detach "$proj/.claude/worktrees/$1" origin/main; echo "$proj/.claude/worktrees/$1"; }
w1=$(wt a); w2=$(wt b)
out=$(unit "$w1" start c1 u1); is 0 $? "start: $out"; has "#12" "$out" "names the issue"
is feat/12-cart "$(git -C "$w1" branch --show-current)" 'on its own branch'
is running "$(f u1 state)" 'recorded as running'; is "$w1" "$(f u1 worktree)" 'and where'
out=$(unit "$w1" start c1 u1); is 0 $? "taken again after a restart: $out"
out=$(unit "$w1" start c1 u2); is 1 $? "one worktree, one unit: $out"
echo x >"$w2/src/x"; out=$(unit "$w2" start c1 u2); is 1 $? "never over uncommitted work: $out"; rm "$w2/src/x"
out=$(unit "$proj" start c1 u2); is 1 $? "never in the main checkout: $out"
out=$(unit "$w2" start c1 u3); is 1 $? "u3 waits: $out"; has 'u1' "$out" 'for u1'
out=$(unit "$w2" start c1 u4); is 1 $? "u4 has nothing to stack on yet: $out"
unit "$w2" start c1 u2 >/dev/null; has 'FULL' "$(run next c1)" 'as many as allowed are running'

# --- finished, approved, pushed ----------------------------------------------------------------------------------------
commit() { mkdir -p "$1/$(dirname "$2")"; echo "$3" >"$1/$2"; git -C "$1" add -A; git -C "$1" commit -qm "$2"; }
verified() { mkdir -p "$proj/.git/tdd-team/evidence"; echo '{"checks": {"test": {"result": "passed"}}}' >"$proj/.git/tdd-team/evidence/$(git -C "$1" rev-parse HEAD).json"; }
head() { git -C "$1" rev-parse HEAD; }
L=https://claude.ai/x
checked() { unit "$1" checked c1 "$2" --head "$(head "$1")" --result passed --words fine; }   # unit-checker's record
yes() { checked "$1" "$2" >/dev/null; CWD=$1 run approve c1 "$2" --head "$(head "$1")" --found "$3" --words yes --source "$L"; }
commit "$w1" src/cart/a.ts 1
out=$(CWD=$w1 run ready c1 u1 --head "$(head "$w1")" --found 2); is 1 $? "not verified: $out"; is running "$(f u1 state)" 'still running'
verified "$w1"; out=$(CWD=$w1 run ready c1 u1 --head "$(head "$w1")" --found 2); is 0 $? "ready: $out"; is approval "$(f u1 state)" 'waits for approval'
out=$(CWD=$w1 run may-push); is 1 $? "no approval, no push: $out"
run set c1 u1 published --pr 1 >/dev/null; is 1 $? 'nor published'
out=$(CWD=$w1 run approve c1 u1 --head "$(head "$w1")" --found 2 --words yes --source "$L"); is 1 $? "nobody checked it: $out"; has 'tdd-team:unit-checker' "$out" 'says who does'
out=$(yes "$w1" u1 3); is 1 $? "another found count: $out"
out=$(CWD=$w1 run ready c1 u1 --head "$(head "$w1" | cut -c1-7)" --found 2); is 1 $? "a short hash: $out"; has '40 characters' "$out" 'says what it takes'
out=$(CWD=$w1 run approve c1 u1 --head "$(head "$w1")" --found 2); is 2 $? "an approval holds the words: $out"
out=$(yes "$w1" u1 2); is 0 $? "approve: $out"; is yes "$(jq -r .words "$cdir/u1/approval.json")" 'the words are kept'
out=$(CWD=$w1 run may-push); is 0 $? "approved: $out"
out=$(run may-push c1 u1); is 0 $? "from the conductor's worktree: $out"; has 'feat/12-cart' "$out" 'names the branch'
out=$(run may-push c1 u2); is 1 $? "not a unit nobody approved: $out"; run may-push c1 >/dev/null; is 2 $? 'campaign and unit, or neither'
commit "$w1" src/cart/b.ts 1; out=$(CWD=$w1 run may-push); is 1 $? "a new commit voids it: $out"
out=$(run may-push c1 u1); is 1 $? "seen from the conductor too: $out"
out=$(CWD=$proj run may-push); is 0 $? "a branch of no unit is not its business: $out"
run set c1 u1 running >/dev/null; verified "$w1"; CWD=$w1 run ready c1 u1 --head "$(head "$w1")" --found 0 >/dev/null; yes "$w1" u1 0 >/dev/null

# --- stacking: from the first unit's commit, pushed only once that one is merged --------------------------------------------
has 'START u4' "$(run next c1)" 'u1 has verified commits: u4 may stack'
w4=$(wt d); out=$(unit "$w4" start c1 u4); is 0 $? "stack: $out"
[ -f "$w4/src/cart/b.ts" ] && ok || ko 'it starts from the first unit'"'"'s commit'
commit "$w4" src/badge.ts 1; echo 9 >"$w4/version"; git -C "$w4" add -A; git -C "$w4" commit -qm "🔖 chore: release 1.3.0"; verified "$w4"
out=$(CWD=$w4 run ready c1 u4 --head "$(head "$w4")" --found 0); is 1 $? "not before u1 is merged: $out"; has 'u1' "$out" 'says so'
out=$(unit "$w4" restack c1 u4); is 1 $? "nothing to move onto yet: $out"
# u1 is squash-merged on GitHub
git -C "$w1" push -q origin feat/12-cart 2>/dev/null; run set c1 u1 published --pr 41 >/dev/null; is 0 $? 'published'
git clone -q "$tmp/origin.git" "$tmp/gh" 2>/dev/null
(cd "$tmp/gh" && git merge -q --squash origin/feat/12-cart && git commit -qm 'cart (#41)' && git push -q origin main) >/dev/null 2>&1
jq -n --arg h "$(head "$w1")" '{state: "MERGED", headRefOid: $h}' >"$tmp/pr-feat_12-cart"
has 'RESTACK u4' "$(run next c1)" 'next says to move u4'
before=$(head "$w4"); out=$(unit "$w4" restack c1 u4); is 0 $? "restack: $out"
is 1 "$(git -C "$w4" rev-list --count origin/main..HEAD)" 'only its own commit on top of main'
[ ! -e "$w4/version" ] && ok || ko 'its release commit is dropped, to be made again from the new default branch'
[ "$before" != "$(head "$w4")" ] && ok || ko 'moved'
out=$(CWD=$w4 run ready c1 u4 --head "$(head "$w4")" --found 0); is 1 $? "and it is verified again: $out"; has 'not run' "$out" 'the old evidence does not count'
verified "$w4"; CWD=$w4 run ready c1 u4 --head "$(head "$w4")" --found 0 >/dev/null; is approval "$(f u4 state)" 'then it is ready'
out=$(unit "$w4" restack c1 u4); is 1 $? "only once: $out"

# --- clean-up: what the unit made, once merged, and nothing uncommitted --------------------------------------------------------
out=$(run clean c1 u2); is 1 $? "u2 is not merged: $out"
echo wip >"$w1/src/wip.ts"; out=$(run clean c1 u1); is 1 $? "uncommitted work: $out"; [ -f "$w1/src/wip.ts" ] && ok || ko 'and it is still there'; rm "$w1/src/wip.ts"
commit "$w1" src/cart/late.ts 1; out=$(run clean c1 u1); is 1 $? "a commit that was not merged: $out"; git -C "$w1" reset -q --hard HEAD~1
cw="$proj/.claude/worktrees/lead"; git -C "$proj" worktree add -q --detach "$cw" origin/main   # the conductor's
printf 'build/\n.tdd-team/\n' >>"$proj/.git/info/exclude"
mkdir -p "$w1/build/run" "$w1/.tdd-team"; echo x >"$w1/build/run/log"; echo x >"$w1/.tdd-team/pr-body.md"
(cd "$w1" && "$shell" "$S/artifact" add build/run >/dev/null)
out=$(CWD=$cw run clean c1 u1); is 3 $? "its own session cleans its worktree: $out"; has 'Clean up campaign unit c1/u1' "$out" 'says what to tell it'
[ -f "$w1/build/run/log" ] && ok || ko 'nothing touched from outside'
out=$(unit "$w4" clean c1 u1); is 1 $? "not from another worktree: $out"
echo wip >"$w1/src/wip.ts"; out=$(unit "$w1" clean c1 u1); is 1 $? "uncommitted work stays: $out"; rm "$w1/src/wip.ts"
out=$(unit "$w1" clean c1 u1); is 0 $? "unit clean: $out"
[ ! -e "$w1/build/run" ] && [ ! -e "$w1/.tdd-team" ] && ok || ko 'its recorded files are gone'
is '' "$(git -C "$w1" branch --show-current)" 'and its branch is free'
# from outside the sandbox the campaign does the same itself, only in the app's own folders of this repository
git -C "$w1" switch -q feat/12-cart; mkdir -p "$w1/build/run"; echo x >"$w1/build/run/log"; (cd "$w1" && "$shell" "$S/artifact" add build/run >/dev/null)
cp "$cdir/units.json" "$tmp/u.json"; jq --arg t "$tmp/far" 'map(if .unit == "u1" then .worktree = $t else . end)' "$tmp/u.json" >"$cdir/units.json"
git clone -q "$proj" "$tmp/far" 2>/dev/null; git -C "$tmp/far" switch -q -c feat/12-cart 2>/dev/null; mkdir -p "$tmp/far/.tdd-team"; printf '.tdd-team/\n' >>"$tmp/far/.git/info/exclude"
out=$(cd "$cw" && TDD_OUTSIDE_RUN=1 "$shell" "$S/campaign" clean c1 u1 2>&1); is 3 $? "a folder elsewhere: $out"; [ -d "$tmp/far/.tdd-team" ] && ok || ko 'is never touched'
cp "$tmp/u.json" "$cdir/units.json"; af="$proj/.git/tdd-team/artifacts.json"; cp "$af" "$tmp/a.json"
jq --arg r "$tmp/far" '. + [{path: ($r + "/.tdd-team"), root: $r, branch: "feat/12-cart", added: "x"}]' "$tmp/a.json" >"$af"
out=$(cd "$cw" && TDD_OUTSIDE_RUN=1 "$shell" "$S/campaign" clean c1 u1 2>&1); is 3 $? "a record of files elsewhere: $out"; has 'another folder' "$out" 'says why'
[ -d "$tmp/far/.tdd-team" ] && [ -f "$w1/build/run/log" ] && ok || ko 'removes nothing'
cp "$tmp/a.json" "$af"; cp -R "$proj/.git/tdd-team" "$tmp/before"
out=$(cd "$cw" && TDD_OUTSIDE_RUN=1 "$shell" "$S/campaign" clean c1 u1 2>&1); is 0 $? "outside, in one go: $out"
[ ! -e "$w1/build/run" ] && ok || ko 'its recorded files are gone'; is '' "$(git -C "$w1" branch --show-current)" 'and it left its branch'
is cleaned "$(f u1 state)" 'cleaned in one go'; rm -rf "$proj/.git/tdd-team"; mv "$tmp/before" "$proj/.git/tdd-team"; git -C "$proj" branch -q feat/12-cart "$(f u1 merged_head)"
(cd "$w1" && rm -rf build .tdd-team); jq 'map(select(.branch != "feat/12-cart"))' "$af" >"$tmp/x" && cp "$tmp/x" "$af"
# the app keeps the folder and gives it to its next session
git -C "$w1" switch -q -c claude/next; mkdir -p "$w1/build/run"; echo theirs >"$w1/build/run/log"; echo theirs >"$w1/src/theirs.ts"
jq --arg p "$(cd "$w1" && pwd -P)" '. + [{path: ($p + "/build/run"), root: $p, branch: "feat/12-cart", added: "x"}]' "$proj/.git/tdd-team/artifacts.json" >"$tmp/x" && cp "$tmp/x" "$proj/.git/tdd-team/artifacts.json"
git -C "$proj" worktree add -q "$tmp/mine" feat/12-cart; out=$(CWD=$cw run clean c1 u1); is 1 $? "its branch is open in another worktree: $out"
git -C "$proj" rev-parse -q --verify refs/heads/feat/12-cart >/dev/null && ok || ko 'and stays'; git -C "$proj" worktree remove --force "$tmp/mine"
out=$(CWD=$cw run clean c1 u1); is 0 $? "clean: $out"
hasnt 'config' "$out" 'no complaint about the settings its sandbox keeps from it'
[ -f "$w1/build/run/log" ] && [ -f "$w1/src/theirs.ts" ] && ok || ko 'the next session keeps its files'
is 0 "$(jq '[.[] | select(.branch == "feat/12-cart")] | length' "$proj/.git/tdd-team/artifacts.json")" 'no record of its files left'
is cleaned "$(f u1 state)" 'cleaned'
git -C "$proj" rev-parse -q --verify refs/heads/feat/12-cart >/dev/null && ko 'the branch stayed' || ok
git -C "$proj" rev-parse -q --verify refs/heads/feat/15-badge >/dev/null && ok || ko 'another unit lost its branch'
out=$(run close c1); is 1 $? "units still open: $out"; has 'set c1 <unit> stopped' "$out" 'and the way out'
# given up: a stopped unit does not keep the others' issues, and its work stays
run new g1 >/dev/null; run unit g1 u1 --issue 95 --branch feat/95-g --files src/g1.ts >/dev/null; run unit g1 u2 --issue 96,97 --branch feat/96-g --files src/g2.ts >/dev/null
git -C "$proj" branch feat/95-g; git -C "$proj" branch feat/96-g; gs="$proj/.git/tdd-team/campaigns/g1/units.json"; jq 'map(if .unit == "u1" then .state = "running" | .worktree = "/gone" else . end)' "$gs" >"$tmp/x"; cp "$tmp/x" "$gs"
out=$(run close g1); is 1 $? "running: $out"; run set g1 u1 stopped >/dev/null; out=$(run close g1); is 0 $? "stopped: $out"
has 'No longer in work: #95, #96, #97' "$out" 'its issues are free'; has 'u1: its branch feat/95-g stays' "$out" 'and what is left of it'; hasnt '/gone' "$out" 'no worktree that is gone'; hasnt 'feat/96-g' "$out" 'a unit that never started has nothing'
git -C "$proj" rev-parse -q --verify refs/heads/feat/95-g >/dev/null && ok || ko 'the branch of a stopped unit went'; [ ! -e "$proj/.git/tdd-team/campaigns/g1" ] && ok || ko 'the record stayed'; git -C "$proj" branch -qD feat/95-g feat/96-g
# a plan that changed before any unit started: the new record is as old as the first, so the same message still answers it
camps="$proj/.git/tdd-team/campaigns"
run new p1 >/dev/null; run unit p1 u1 --issue 90 --branch feat/90-x --files src/p.ts >/dev/null; echo 2026-01-02T03:04:05Z >"$camps/p1/created"
out=$(run new p1 --replaces p1); is 1 $? "an id of its own: $out"; [ -f "$camps/p1/units.json" ] && ok || ko 'and the record stays'
out=$(run new c1 --replaces p1); is 1 $? "an id in use: $out"; [ -f "$camps/p1/units.json" ] && ok || ko 'nothing lost'; [ ! -e "$camps/p1/.lock" ] && ok || ko 'nor left locked'
out=$(run new p2 --replaces gone); is 1 $? "no such campaign: $out"; [ ! -e "$camps/p2" ] && ok || ko 'nothing made'
out=$(run new p2 --replaces p1); is 0 $? "replaced: $out"; has 'every decision again' "$out" 'says what to record'
is 2026-01-02T03:04:05Z "$(cat "$camps/p2/created")" 'as old as the first'; [ ! -e "$camps/p1" ] && ok || ko 'the first is gone'
is '[]' "$(cat "$camps/p2/units.json")" 'its units are recorded again'
run unit p2 u1 --issue 90 --branch feat/90-x --files src/p.ts >/dev/null; jq '.[0].state = "running"' "$camps/p2/units.json" >"$tmp/x" && cp "$tmp/x" "$camps/p2/units.json"
out=$(run new p3 --replaces p2); is 1 $? "a unit is at work: $out"; has 'u1 (running)' "$out" 'names it'; [ ! -e "$camps/p3" ] && [ -f "$camps/p2/units.json" ] && ok || ko 'both as they were'
run new p4 --with p2 >/dev/null; is 2 $? 'no other option'; rm -rf "$camps/p2"
jq 'map(.state = "cleaned")' "$cdir/units.json" >"$tmp/x" && cp "$tmp/x" "$cdir/units.json"
out=$(run close c1); is 0 $? "close: $out"; [ ! -e "$cdir" ] && ok || ko 'the record is gone'

# --- two sessions write at once ----------------------------------------------------------------------------------------------------
run new c2 >/dev/null; for i in 1 2 3 4 5; do run unit c2 "p$i" --issue "$i" --branch "feat/$i-p" --files "src/p$i" >/dev/null & done; wait
is 5 "$(jq length "$proj/.git/tdd-team/campaigns/c2/units.json")" 'no unit lost'
for i in 1 2; do
  out=$(run doctor c2); is 0 $? "doctor: $out"
done

for a in '' 'nope' 'new' 'new "a b"' 'new ../x' 'unit c1' 'unit c1 U9 --issue 1 --branch x --files a' 'unit c1 u9 --issue x --branch feat/x --files a' 'unit c1 u9 --issue 1 --branch feat/x --files ../a' 'set c1' 'set c2 p1 bogus' 'status' 'approve c1 u1' 'clean c1'; do
  eval "set -- $a"
  out=$(run "$@"); is 2 $? "usage: '$a' ($out)"
done
run status nope >/dev/null; is 1 $? 'unknown campaign'

# --- catch-up: before the full check, onto a default branch that moved, changes and all ---------------------------------
run new cu >/dev/null; run unit cu a1 --issue 40 --branch feat/40-a --files src/a40.ts >/dev/null
wa="$proj/.claude/worktrees/a40"; git -C "$proj" worktree add -q --detach "$wa" origin/main; unit "$wa" start cu a1 >/dev/null
is feat/40-a "$(git -C "$wa" branch --show-current)" 'the unit is at work'
git clone -q "$tmp/origin.git" "$tmp/other" 2>/dev/null
move() { mkdir -p "$tmp/other/${1%/*}"; echo "$2" >>"$tmp/other/$1"; git -C "$tmp/other" add -A; git -C "$tmp/other" commit -qm "$1"; git -C "$tmp/other" push -q origin HEAD:main 2>/dev/null; }
tip() { git -C "$tmp/other" rev-parse HEAD; }
out=$(unit "$wa" catch-up cu a1); is 0 $? "nothing new: $out"; has 'up to date' "$out" 'says so'
move src/b41.ts new; echo mine >"$wa/src/a40.ts"; echo edit >>"$wa/src/shared.ts"
out=$(unit "$wa" catch-up cu a1); is 0 $? "the default branch moved: $out"; has 'moved onto' "$out" 'and the unit with it'
is "$(tip)" "$(git -C "$wa" rev-parse HEAD)" 'on the new commit'; [ -f "$wa/src/b41.ts" ] && ok || ko 'with its files'
is 'mine edit' "$(cat "$wa/src/a40.ts") $(tail -1 "$wa/src/shared.ts")" 'its own changes stay'
at=$(tip); move src/shared.ts theirs; before=$(git -C "$wa" status --porcelain)
out=$(unit "$wa" catch-up cu a1); is 0 $? "a file both changed: $out"; has 'after the commit' "$out" 'is left for later'
is "$at $before" "$(git -C "$wa" rev-parse HEAD) $(git -C "$wa" status --porcelain)" 'nothing moved'; hasnt theirs "$(cat "$wa/src/shared.ts")" 'nor mixed'
git -C "$wa" checkout -q -- src/shared.ts; move src/a40.ts theirs
out=$(unit "$wa" catch-up cu a1); is 0 $? "a new file both made: $out"; is mine "$(cat "$wa/src/a40.ts")" 'ours stays as it was'
# git stops halfway at a file it may not write: what it wrote is taken back, and the unit's own work is not touched
printf '1\n' >"$tmp/other/gone.txt"; move src/b42.ts one; rm "$tmp/other/gone.txt"; rm "$wa/src/a40.ts"; unit "$wa" catch-up cu a1 >/dev/null
git -C "$tmp/other" rm -q --cached src/a40.ts; rm "$tmp/other/src/a40.ts"; move src/b43.ts one; unit "$wa" catch-up cu a1 >/dev/null; is "$(tip)" "$(git -C "$wa" rev-parse HEAD)" 'level again'
echo mine >"$wa/src/a40.ts"; echo edit >>"$wa/src/shared.ts"; echo staged >"$wa/src/st.ts"; git -C "$wa" add src/st.ts
printf 'x\n' >"$tmp/other/top.txt"; move src/b42.ts two; before=$(git -C "$wa" status --porcelain; cat "$wa/src/shared.ts" "$wa/src/b42.ts"); at=$(git -C "$wa" rev-parse HEAD)
real=$(command -v git); mkdir "$tmp/half"
printf '#!/bin/sh\ncase "$1" in merge) for f in src/b42.ts top.txt; do %s show "origin/main:$f" >"$f"; done; exit 128 ;; esac\nexec %s "$@"\n' "$real" "$real" >"$tmp/half/git"; chmod +x "$tmp/half/git"
out=$(PATH="$tmp/half:$PATH" unit "$wa" catch-up cu a1); is 0 $? "stopped halfway: $out"; has 'could not write every file' "$out" 'says so'
is "$before" "$(git -C "$wa" status --porcelain; cat "$wa/src/shared.ts" "$wa/src/b42.ts")" 'as before'; is "$at" "$(git -C "$wa" rev-parse HEAD)" 'on the old commit'; [ ! -e "$wa/top.txt" ] && ok || ko 'nothing of the others is left'
echo '*.log' >>"$proj/.git/info/exclude"; echo kept >"$wa/run.log"; echo theirs >"$tmp/other/run.log"; move src/b44.ts one; [ -n "$(git -C "$tmp/other" ls-files run.log)" ] && ok || ko 'the default branch has the file'
out=$(unit "$wa" catch-up cu a1); is kept "$(cat "$wa/run.log")" "an ignored file is never written over: $out"; rm "$wa/run.log"
git -C "$wa" add -A; git -C "$wa" commit -qm own; at=$(git -C "$wa" rev-parse HEAD)
out=$(unit "$wa" catch-up cu a1); is 0 $? "commits of its own: $out"; has 'commits of its own' "$out" 'are for merge-guard'; is "$at" "$(git -C "$wa" rev-parse HEAD)" 'and stay'
out=$(CWD=$proj; unit "$proj" catch-up cu a1); is 1 $? "only in its own worktree: $out"
mv "$tmp/origin.git" "$tmp/gone.git"; out=$(unit "$wa" catch-up cu a1); is 0 $? "no network never stops a unit: $out"; mv "$tmp/gone.git" "$tmp/origin.git"

echo "campaign tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
