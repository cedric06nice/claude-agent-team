#!/usr/bin/env bash
# Tests for plugins/reviewer-team/scripts/review-merge, against a stub gh that records every call.
# Usage: tests/review-merge.test.sh [bash-binary]   (default: bash on PATH; CI also runs macOS /bin/bash 3.2)
# shellcheck disable=SC2016  # jq programs in single quotes
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
bin="$repo/plugins/reviewer-team/scripts/review-merge"
shell=${1:-bash}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/review-merge-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home"
mkdir -p "$HOME"

pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
expect_eq() { if [ "$2" = "$3" ]; then ok; else ko "$1: got '$3', want '$2'"; fi; }

# --- stub gh: answers from files in $STUB, records each call as one line in $STUB/calls -----
export STUB="$tmp/stub"
mkdir -p "$STUB" "$tmp/bin"
cat >"$tmp/bin/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB/calls"
echo 'Tip: try gh event listen' >&2
serve() { if [ -f "$1" ]; then cat "$1"; else echo "gh: Not Found (HTTP 404)" >&2; exit 1; fi; }
case "$*" in
  "repo view --json defaultBranchRef --jq .defaultBranchRef.name") echo main ;;
  "repo view --json owner,name") echo '{"owner":{"login":"own"},"name":"rep"}' ;;
  *"contents/.claude/reviewer.json?ref=main") [ -e "$STUB/contents-fail" ] && { echo "HTTP 500" >&2; exit 1; }; serve "$STUB/reviewer.json" ;;
  *"contents/.claude/paths.json?ref=main") serve "$STUB/paths.json" ;;
  "api repos/{owner}/{repo}/rules/branches/main") cat "$STUB/rules.json" ;;
  "pr view 12 --json "*) if [ -f "$STUB/pr.next" ]; then cat "$STUB/pr.json"; mv "$STUB/pr.next" "$STUB/pr.json"; else cat "$STUB/pr.json"; fi ;;
  "api graphql "*) jq -n --slurpfile t "$STUB/threads.json" '{data:{repository:{pullRequest:{reviewThreads:{nodes:$t[0]}}}}}' ;;
  "pr merge "*) [ -e "$STUB/merge-fail" ] && { echo "Head branch was modified" >&2; exit 1; }; echo merged ;;
  *) echo "stub gh: unexpected: $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH" REVIEW_MERGE_WAIT=0
calls() { cat "$STUB/calls" 2>/dev/null; }

# --- fixture: a project with a prepared, validated workspace for PR 12 --------------------------
proj="$tmp/proj"
git init -q "$proj"
git -C "$proj" commit -q --allow-empty -m init
work=$(git -C "$proj" rev-parse --absolute-git-dir)/reviewer-team
ws="$work/pr-12"
mkdir -p "$ws"
sha=0123456789abcdef0123456789abcdef01234567
jq -n --arg s "$sha" '{number:12,headRefOid:$s}' >"$ws/pr.json"

good() {   # every rail holds
  rm -f "$STUB/calls" "$STUB/pr.next" "$STUB/merge-fail" "$STUB/contents-fail" "$work/STOP" "$work/merges.jsonl"
  echo '{"merge":"auto"}' >"$STUB/reviewer.json"
  echo '{"stack":"typescript","release":"ci"}' >"$STUB/paths.json"
  echo '[{"type":"deletion"},{"type":"non_fast_forward"},{"type":"pull_request","parameters":{"required_approving_review_count":0}},
         {"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"ci / test"},{"context":"reviewer-team/verdict"}]}}]' \
    >"$STUB/rules.json"
  jq -cn --arg s "$sha" '{v:1,ts:"2026-12-13T10:00:00Z",pr:12,sha:$s,state:"failure"},{v:1,ts:"2026-12-13T12:00:00Z",pr:12,sha:$s,state:"success"}' \
    >"$work/verdicts.jsonl"
  jq -n --arg s "$sha" '{number:12,title:"✨ feat(menu): add filter",state:"OPEN",isDraft:false,isCrossRepository:false,
    baseRefName:"main",headRefName:"feat/3-filter",headRefOid:$s,labels:[{name:"ready-to-merge"}],
    mergeable:"MERGEABLE",mergeStateStatus:"CLEAN",
    reviews:[{state:"COMMENTED",submittedAt:"2026-12-13T11:59:00Z",body:"round 2"}],
    comments:[{createdAt:"2026-12-13T11:00:00Z",body:"**[reply R1-1]** fixed"}],
    statusCheckRollup:[{__typename:"CheckRun",name:"test",status:"COMPLETED",conclusion:"SUCCESS"},
                       {__typename:"CheckRun",name:"lint",status:"COMPLETED",conclusion:"SKIPPED"},
                       {__typename:"StatusContext",context:"reviewer-team/verdict",state:"SUCCESS"}],
    files:[{path:"src/menu/filter.ts"},{path:"test/menu/filter.test.ts"}],additions:120,deletions:30}' >"$STUB/pr.json"
  echo '[{"id":"PRRT_1","isResolved":true}]' >"$STUB/threads.json"
}
pr() { jq "$1" "$STUB/pr.json" >"$STUB/pr.tmp" && mv "$STUB/pr.tmp" "$STUB/pr.json"; }
rm_() { (cd "$proj" && "$shell" "$bin" "$@" >"$tmp/out" 2>"$tmp/err"); }
out() { cat "$tmp/out"; }
err() { cat "$tmp/err"; }
merged() { calls | grep -c '^pr merge' | tr -d ' '; }
refused() {   # refused NAME SNIPPET : review-merge 12 exits 1, says SNIPPET, never merges
  rm_ 12; code=$?
  if [ "$code" -eq 1 ] && [ "$(merged)" = 0 ] && grep -Fq -- "$2" "$tmp/err"; then ok
  else ko "$1: exit $code, merges $(merged), stderr: $(err)"; fi
}

# --- usage -----------------------------------------------------------------------------------
for a in '' 'x' '0' '12 13' 'mode 12' '-1'; do
  rm -f "$STUB/calls"
  # shellcheck disable=SC2086  # each case is a word list
  rm_ $a; code=$?
  if [ "$code" -eq 2 ] && [ -z "$(calls)" ]; then ok; else ko "bad usage '$a': exit $code, calls $(calls)"; fi
done

# --- mode ----------------------------------------------------------------------------------------
good; rm_ mode; expect_eq 'mode: exit' 0 $?; expect_eq 'mode: auto' auto "$(out)"
expect_eq "mode: gh's hints not passed on" '' "$(err)"
good; rm -f "$STUB/reviewer.json"; rm_ mode; expect_eq 'mode: no reviewer.json is ready' ready "$(out)"
good; echo '{"other":1}' >"$STUB/reviewer.json"; rm_ mode; expect_eq 'mode: no merge key is ready' ready "$(out)"
good; echo '{"merge":"yes"}' >"$STUB/reviewer.json"; rm_ mode; expect_eq 'mode: bad value refused' 1 $?
good; echo '[1]' >"$STUB/reviewer.json"; rm_ mode; expect_eq 'mode: not an object refused' 1 $?
good; touch "$STUB/contents-fail"; rm_ mode; expect_eq 'mode: a GitHub error is not "absent"' 1 $?

# --- the happy path ----------------------------------------------------------------------------
good; rm_ 12; expect_eq 'merge: exit' 0 $?
expect_eq 'merge: one merge call' 1 "$(merged)"
expect_eq 'merge: squash, delete branch, pinned to the validated sha, title as subject' \
  "pr merge 12 --squash --delete-branch --match-head-commit $sha --subject ✨ feat(menu): add filter (#12)" \
  "$(calls | grep '^pr merge')"
case "$(out)" in "merged PR #12 at 0123456 (squash): ✨ feat(menu): add filter") ok ;; *) ko "merge: message $(out)" ;; esac
expect_eq 'merge: logged' "12 $sha" "$(jq -r '"\(.pr) \(.sha)"' "$work/merges.jsonl")"
good; touch "$STUB/merge-fail"; rm_ 12; expect_eq 'GitHub refusal: exit' 1 $?
if grep -Fq 'GitHub refused to merge PR #12' "$tmp/err"; then ok; else ko "GitHub refusal: says so: $(err)"; fi
if [ -f "$work/merges.jsonl" ]; then ko 'GitHub refusal: logged as a merge'; else ok; fi
good; echo '{"merge":"auto","protected":["docs/legal"]}' >"$STUB/reviewer.json"; rm_ 12
expect_eq 'merge: an unrelated protected prefix does not block' 0 $?

# --- opt-in and release mode -------------------------------------------------------------------
good; rm -f "$STUB/reviewer.json"; refused 'no reviewer.json: off' 'merge is off for this repository'
good; echo '{"merge":"ready"}' >"$STUB/reviewer.json"; refused 'merge ready: off' 'merge is off'
good; echo '{"stack":"typescript"}' >"$STUB/paths.json"; refused 'release not ci' '"release" is not "ci"'
good; echo '{"release":"branch"}' >"$STUB/paths.json"; refused 'release branch' '"release" is not "ci"'
good; rm -f "$STUB/paths.json"; refused 'no paths.json' '"release" is not "ci"'

# --- the ruleset ---------------------------------------------------------------------------------
for t in deletion non_fast_forward pull_request required_status_checks; do
  good; jq --arg t "$t" 'map(select(.type != $t))' "$STUB/rules.json" >"$STUB/r" && mv "$STUB/r" "$STUB/rules.json"
  refused "ruleset without $t" "with the $t rule"
done
good; echo '[]' >"$STUB/rules.json"; refused 'no ruleset' 'no active ruleset'
good; jq 'map(if .type == "required_status_checks" then .parameters.required_status_checks = [{"context":"ci / test"}] else . end)' \
  "$STUB/rules.json" >"$STUB/r" && mv "$STUB/r" "$STUB/rules.json"
refused 'verdict not required' 'does not require the reviewer-team/verdict status'

# --- kill switch, workspace, verdict ---------------------------------------------------------------
good; touch "$work/STOP"; refused 'kill switch' 'kill switch'
good; echo '{"v":1,"ts":"2026-12-13T13:00:00Z","pr":12,"sha":"'"$sha"'","state":"failure"}' >>"$work/verdicts.jsonl"
refused 'last verdict failure' 'is not success'
good; jq -c '.sha = "ffffffffffffffffffffffffffffffffffffffff"' "$work/verdicts.jsonl" >"$work/v" && mv "$work/v" "$work/verdicts.jsonl"
refused 'verdict on another sha' 'is not success'
good; jq -c '.pr = 13' "$work/verdicts.jsonl" >"$work/v" && mv "$work/v" "$work/verdicts.jsonl"
refused 'verdict on another PR' 'is not success'
good; rm -f "$work/verdicts.jsonl"; refused 'no verdicts' 'is not success'
good; mv "$ws/pr.json" "$ws/pr.keep"; refused 'no workspace' 'no workspace for PR #12'; mv "$ws/pr.keep" "$ws/pr.json"

# --- the PR ------------------------------------------------------------------------------------
good; pr '.state = "CLOSED"'; refused 'closed' 'is not open'
good; pr '.isDraft = true'; refused 'draft' 'is a draft'
good; pr '.isCrossRepository = true'; refused 'fork' 'comes from a fork'
good; pr '.baseRefName = "develop"'; refused 'other base' 'targets develop'
good; pr '.headRefName = "release/next"'; refused 'release PR' 'is the release PR'
good; pr '.headRefName = "cedric/experiment"'; refused 'not a tdd-team branch' 'not a tdd-team branch'
for b in fix/1-x perf/2 refactor/x docs/x test/x chore/x; do
  good; pr ".headRefName = \"$b\""; rm_ 12; expect_eq "branch $b merges" 0 $?
done
good; pr '.headRefOid = "ffffffffffffffffffffffffffffffffffffffff"'; refused 'moved' 'moved to fffffff'
good; pr '.labels += [{name:"hold"}]'; refused 'hold' 'labelled hold'
good; pr '.labels += [{name:"needs-owner"}]'; refused 'needs-owner' 'labelled needs-owner'
good; pr '.labels += [{name:"needs-cedric"}]'; refused 'legacy needs-cedric' 'labelled needs-cedric'
good; pr '.labels = []'; refused 'not ready-to-merge' 'not labelled ready-to-merge'
good; pr '.reviews += [{state:"CHANGES_REQUESTED",submittedAt:"2026-12-13T09:00:00Z"}]'; refused 'changes requested' 'requests changes'
good; pr '.comments += [{createdAt:"2026-12-13T12:30:00Z",body:"wait, not this one"}]'; refused 'comment after verdict' 'after the verdict'
good; pr '.reviews += [{state:"COMMENTED",submittedAt:"2026-12-13T12:30:00Z",body:"hmm"}]'; refused 'review after verdict' 'after the verdict'
good; pr '.mergeable = "CONFLICTING"'; refused 'conflicts' 'not mergeable (CONFLICTING)'
good; pr '.mergeStateStatus = "BEHIND"'; refused 'behind' 'not clean to merge (BEHIND'
expect_eq 'behind: read once' 1 "$(calls | grep -c '^pr view 12')"
good; pr '.mergeStateStatus = "BLOCKED"'; refused 'blocked' 'not clean to merge (BLOCKED'
expect_eq 'blocked: read 4 times before giving up' 4 "$(calls | grep -c '^pr view 12')"
good; pr '.mergeable = "UNKNOWN"'; refused 'unknown' 'not mergeable (UNKNOWN)'
good; cp "$STUB/pr.json" "$STUB/pr.next"; pr '.mergeable = "UNKNOWN" | .mergeStateStatus = "UNKNOWN"'
rm_ 12; expect_eq 'unknown, then clean: merges' 0 $?
expect_eq 'unknown, then clean: read twice' 2 "$(calls | grep -c '^pr view 12')"
good; pr '.statusCheckRollup[0].conclusion = "FAILURE"'; refused 'red check' 'checks not green on PR #12: test'
good; pr '.statusCheckRollup[0].status = "IN_PROGRESS" | .statusCheckRollup[0].conclusion = ""'; refused 'pending check' 'checks not green'
good; pr '.statusCheckRollup[2].state = "PENDING"'; refused 'pending verdict status' 'reviewer-team/verdict'
good; pr '.statusCheckRollup |= map(select(.__typename == "CheckRun"))'; refused 'no verdict status' 'no reviewer-team/verdict status'
good; pr '.statusCheckRollup |= map(select(.__typename == "StatusContext"))'; refused 'no CI' 'no CI check'
good; echo '[{"id":"PRRT_1","isResolved":true},{"id":"PRRT_2","isResolved":false}]' >"$STUB/threads.json"; refused 'open thread' '1 open review thread'

# --- what it changes ---------------------------------------------------------------------------------
good; pr '.additions = 380 | .deletions = 21'; refused 'too big' 'changes 401 lines'
good; pr '.additions = 380 | .deletions = 20'; rm_ 12; expect_eq '400 lines merge' 0 $?
for p in .github/workflows/ci.yml .claude/paths.json CODEOWNERS docs/CODEOWNERS scripts/guard.sh plugins/x/scripts/guard.sh; do
  good; pr ".files += [{path:\"$p\"}]"; refused "protected $p" "protected paths, left to its owner: $p"
done
good; pr '.files += [{path:"src/guard.shx"},{path:"my.github/x"}]'; rm_ 12; expect_eq 'near-miss paths merge' 0 $?
good; echo '{"merge":"auto","protected":["src/billing/","LICENSE"]}' >"$STUB/reviewer.json"
pr '.files += [{path:"src/billing/pay.ts"}]'; refused 'listed protected prefix' 'src/billing/pay.ts'
good; echo '{"merge":"auto","protected":["src/billing"]}' >"$STUB/reviewer.json"
pr '.files += [{path:"src/billing-ui/x.ts"}]'; rm_ 12; expect_eq 'a prefix is a folder, not a string prefix' 0 $?
good; echo '{"merge":"auto","protected":["LICENSE"]}' >"$STUB/reviewer.json"
pr '.files += [{path:"LICENSE"}]'; refused 'listed protected file' 'LICENSE'

# --- a scheduled run (review-loop) needs the second opt-in ----------------------------------------
export REVIEWER_TEAM_LOOP=1
good; rm_ mode; expect_eq 'loop mode: merge auto alone is ready' ready "$(out)"
good; refused 'loop: merge auto alone refuses' 'no "loop_merge": "auto"'
good; echo '{"merge":"auto","loop_merge":"off"}' >"$STUB/reviewer.json"; refused 'loop: loop_merge off refuses' 'no "loop_merge": "auto"'
good; echo '{"merge":"ready","loop_merge":"auto"}' >"$STUB/reviewer.json"; rm_ mode; expect_eq 'loop mode: loop_merge without merge is ready' ready "$(out)"
refused 'loop: loop_merge without merge refuses' 'merge is off'
good; echo '{"merge":"auto","loop_merge":"yes"}' >"$STUB/reviewer.json"; rm_ mode; expect_eq 'loop mode: bad loop_merge refused' 1 $?
good; echo '{"merge":"auto","loop_merge":"auto"}' >"$STUB/reviewer.json"; rm_ mode; expect_eq 'loop mode: both keys is auto' auto "$(out)"
rm_ 12; expect_eq 'loop: both keys merges' 0 $?
expect_eq 'loop: merge logged as the loop' loop "$(jq -r '.by' "$work/merges.jsonl")"
good; echo '{"merge":"auto","loop_merge":"auto"}' >"$STUB/reviewer.json"; touch "$work/STOP"; refused 'loop: kill switch still holds' 'kill switch'
good; echo '{"merge":"auto","loop_merge":"auto"}' >"$STUB/reviewer.json"; pr '.labels += [{name:"hold"}]'; refused 'loop: other rails still hold' 'labelled hold'
unset REVIEWER_TEAM_LOOP
good; echo '{"merge":"auto","loop_merge":"auto"}' >"$STUB/reviewer.json"; rm_ 12; expect_eq 'interactive: merge logged without by' null "$(jq -r '.by' "$work/merges.jsonl")"

# --- at most 3 a day ---------------------------------------------------------------------------------
good; d=$(date -u +%Y-%m-%d)
for i in 1 2 3; do echo "{\"ts\":\"${d}T0$i:00:00Z\",\"pr\":$i}" >>"$work/merges.jsonl"; done
refused 'fourth merge today' 'already 3 merges today'
good; for i in 1 2 3; do echo "{\"ts\":\"2000-01-0${i}T01:00:00Z\",\"pr\":$i}" >>"$work/merges.jsonl"; done
rm_ 12; expect_eq 'merges on other days do not count' 0 $?

echo "review-merge tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
