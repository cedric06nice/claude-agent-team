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
  "pr view") f="$GH_DIR/pr-${3//\//_}"; [ -f "$f" ] || exit 1
    case "$*" in *headRefOid*) cat "$f" ;; *) jq -r .state "$f" ;; esac ;;
  *) exit 9 ;;
esac
EOS
chmod +x "$tmp/bin/gh"; export PATH="$tmp/bin:$PATH" GH_DIR="$tmp"

git init -q --bare -b main "$tmp/origin.git"
proj="$tmp/app"
git clone -q "$tmp/origin.git" "$proj" 2>/dev/null
mkdir -p "$proj/.claude" "$proj/src"; echo '{"stack": "typescript", "src": ["src/*"], "test": ["test/*"], "commands": {"test": "bun test"}, "campaign": {"max_parallel": 2}}' >"$proj/.claude/paths.json"
printf '1\n2\n3\n' >"$proj/src/shared.ts"
git -C "$proj" add -A && git -C "$proj" commit -qm init && git -C "$proj" push -q origin HEAD:main 2>/dev/null; git -C "$proj" fetch -q
git -C "$proj" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
printf '.claude/worktrees/\n' >>"$proj/.git/info/exclude"
run() { (cd "${CWD:-$proj}" && "$shell" "$S/campaign" "$@" 2>&1); }
unit() { (cd "$1" && shift && "$shell" "$S/unit" "$@" 2>&1); }
cdir="$proj/.git/tdd-team/campaigns/c1"
f() { jq -r --arg u "$1" ".[] | select(.unit == \$u) | .$2 | tostring" "$cdir/units.json"; }

out=$(run check); is 0 $? "check: $out"; has 'gh: logged in' "$out" 'check names gh'
out=$(GH_OUT=1 run check); is 1 $? "gh logged out: $out"

# --- the plan: what waits, what stacks ---------------------------------------------------------------------------
out=$(run new c1); is 0 $? "new: $out"; run new c1 >/dev/null; is 1 $? 'new twice'
out=$(run unit c1 u1 --issue 12 --branch feat/12-cart --files src/cart/,test/cart/); is 0 $? "unit: $out"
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
# --- what may start -------------------------------------------------------------------------------------------------
out=$(run next c1); has 'START u1' "$out" 'next: u1'; has 'START u2' "$out" 'next: u2'; hasnt 'START sec1' "$out" 'two at once'
has 'WAIT u3: u1' "$out" 'u3 waits for the merge'; has 'WAIT u4: u1' "$out" 'u4 waits for commits to stack on'
has 'c1/u1' "$out" 'with what to tell the thread'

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
yes() { CWD=$1 run approve c1 "$2" --head "$(head "$1")" --found "$3" --words yes --source "$L"; }
commit "$w1" src/cart/a.ts 1
out=$(CWD=$w1 run ready c1 u1 --head "$(head "$w1")" --found 2); is 1 $? "not verified: $out"; is running "$(f u1 state)" 'still running'
verified "$w1"; out=$(CWD=$w1 run ready c1 u1 --head "$(head "$w1")" --found 2); is 0 $? "ready: $out"; is approval "$(f u1 state)" 'waits for approval'
out=$(CWD=$w1 run may-push); is 1 $? "no approval, no push: $out"
run set c1 u1 published --pr 1 >/dev/null; is 1 $? 'nor published'
out=$(yes "$w1" u1 3); is 1 $? "another found count: $out"
out=$(CWD=$w1 run approve c1 u1 --head "$(head "$w1")" --found 2); is 2 $? "an approval holds the words: $out"
out=$(yes "$w1" u1 2); is 0 $? "approve: $out"; is yes "$(jq -r .words "$cdir/u1/approval.json")" 'the words are kept'
out=$(CWD=$w1 run may-push); is 0 $? "approved: $out"
commit "$w1" src/cart/b.ts 1; out=$(CWD=$w1 run may-push); is 1 $? "a new commit voids it: $out"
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
out=$(run clean c1 u1); is 3 $? "the app removes its worktree: $out"; has 'archive' "$out" 'says how'
[ -d "$w1" ] && ok || ko 'the worktree is the app'"'"'s'
git -C "$proj" worktree remove --force "$w1"; out=$(run clean c1 u1); is 0 $? "clean: $out"
is cleaned "$(f u1 state)" 'cleaned'
git -C "$proj" rev-parse -q --verify refs/heads/feat/12-cart >/dev/null && ko 'the branch stayed' || ok
git -C "$proj" rev-parse -q --verify refs/heads/feat/15-badge >/dev/null && ok || ko 'another unit lost its branch'
out=$(run close c1); is 1 $? "units still open: $out"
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

echo "campaign tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
