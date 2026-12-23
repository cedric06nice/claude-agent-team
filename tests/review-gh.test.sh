#!/usr/bin/env bash
# Tests for plugins/reviewer-team/scripts/review-gh, against a stub gh that records every call.
# Usage: tests/review-gh.test.sh [bash-binary]   (default: bash on PATH; CI also runs macOS /bin/bash 3.2)
# shellcheck disable=SC2016  # jq programs and GraphQL in single quotes
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
bin="$repo/plugins/reviewer-team/scripts/review-gh"
shell=${1:-bash}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/review-gh-test.XXXXXX")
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
for a in "$@"; do case "$a" in --input) in=1 ;; *) [ "${in:-}" = 1 ] && { cp "$a" "$STUB/posted.json"; in=; } ;; esac; done
[ -e "$STUB/fail" ] && { echo "stub gh: failing" >&2; exit 1; }
echo 'Tip: try gh event listen to follow this repository' >&2   # gh's hints come on stderr even on success
case "$1 $2" in
  "repo view") echo '{"owner":{"login":"own"},"name":"rep"}' ;;
  "pr list") cat "$STUB/prs.json" ;;
  "pr view") f="$STUB/pr-$3.json"; [ -f "$f" ] || { echo "no pull request found" >&2; exit 1; }
             if [ "$4 $5 $6" = "--json headRefOid -q" ] || [ "$4 $5 $6" = "--json headRefOid --jq" ]; then jq -r .headRefOid "$f"
             elif [ "$4 $5" = "--json labels" ]; then cat "$STUB/labels-$3" 2>/dev/null
             else cat "$f"; fi ;;
  "api graphql")
    case "$*" in
      *resolveReviewThread*) echo '{"data":{"resolveReviewThread":{"thread":{"isResolved":true}}}}' ;;
      *"node(id"*) cat "$STUB/node.json" ;;
      *reviewThreads*) cat "$STUB/threads.json" ;;
      *) exit 1 ;;
    esac ;;
  "api --method") echo '{"id":1,"html_url":"https://github.com/own/rep/pull/12#pullrequestreview-1"}' ;;
  "label create"|"pr edit") ;;
  *) echo "stub gh: unexpected: $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH"
calls() { cat "$STUB/calls" 2>/dev/null; }
reset() { rm -f "$STUB/calls" "$STUB/posted.json" "$STUB/fail"; }

# --- fixture: a project with a prepared workspace for PR 12 ----------------------------------
proj="$tmp/proj"
git init -q "$proj"
git -C "$proj" commit -q --allow-empty -m init
gitdir=$(git -C "$proj" rev-parse --absolute-git-dir)
ws="$gitdir/reviewer-team/pr-12"
mkdir -p "$ws"
sha=0123456789abcdef0123456789abcdef01234567
jq -n --arg s "$sha" '{number:12,title:"✨ feat(menu): add filter",headRefOid:$s,headRefName:"feat/3-filter",baseRefName:"main"}' >"$ws/pr.json"
cp "$ws/pr.json" "$STUB/pr-12.json"
echo '[{"number":12},{"number":13}]' >"$STUB/prs.json"
cat >"$ws/diff.patch" <<'EOF'
diff --git a/src/menu/filter.ts b/src/menu/filter.ts
index 1111111..2222222 100644
--- a/src/menu/filter.ts
+++ b/src/menu/filter.ts
@@ -10,4 +10,6 @@ export function filter() {
 const a = 1
-const b = 2
+const b = 3
+const c = 4
 return a
\ No newline at end of file
diff --git a/src/new file.ts b/src/new file.ts
new file mode 100644
--- /dev/null
+++ b/src/new file.ts
@@ -0,0 +1,2 @@
+export const x = 1
+export const y = 2
EOF

# the checkout at the reviewed sha: filter.ts has 20 lines, "new file.ts" 2
mkdir -p "$ws/wt/src/menu"
for i in $(seq 1 20); do echo "line $i"; done >"$ws/wt/src/menu/filter.ts"
printf 'export const x = 1\nexport const y = 2' >"$ws/wt/src/new file.ts"

rg() {   # rg ARGS... → exit code; stdout in $tmp/out, stderr in $tmp/err
  (cd "$proj" && "$shell" "$bin" "$@" >"$tmp/out" 2>"$tmp/err")
}
out() { cat "$tmp/out"; }
err() { cat "$tmp/err"; }
review() { printf '%s' "$1" >"$ws/review.json"; }

# --- usage and arguments ---------------------------------------------------------------
for a in '' 'bogus' 'pr' 'pr x' 'pr 12 13' 'threads' 'review' 'review 0x1' 'resolve' 'verdict 12 success' \
         'verdict 12 maybe ok' 'label 12 add hold' 'label 12 flip needs-owner' 'prs extra'; do
  reset
  # shellcheck disable=SC2086  # each case is a word list
  rg $a; code=$?
  if [ "$code" -eq 2 ] && [ -z "$(calls)" ]; then ok; else ko "bad usage '$a': exit $code, calls $(calls)"; fi
done

# --- reads -------------------------------------------------------------------------------
reset; rg prs; expect_eq 'prs: exit' 0 $?
expect_eq "prs: gh's hints on success are not passed on" '' "$(err)"
expect_eq 'prs: the stub list' '[{"number":12},{"number":13}]' "$(out | jq -c .)"
case "$(calls)" in "pr list --state open --limit 100 --json "*) ok ;; *) ko "prs: gh call $(calls)" ;; esac
reset; rg pr 12; expect_eq 'pr: exit' 0 $?
expect_eq 'pr: the PR json' 12 "$(out | jq .number)"
reset; rg pr 77; code=$?
if [ "$code" -eq 1 ]; then ok; else ko "pr of a missing PR fails: $code"; fi

echo '{"data":{"repository":{"pullRequest":{"reviewThreads":{"nodes":[{"id":"PRRT_1","isResolved":false}]}}}}}' >"$STUB/threads.json"
reset; rg threads 12; expect_eq 'threads: exit' 0 $?
expect_eq 'threads: the nodes only' '[{"id":"PRRT_1","isResolved":false}]' "$(out | jq -c .)"
case "$(calls)" in *"-F owner=own -F name=rep -F number=12"*) ok ;; *) ko "threads: owner, name and number passed: $(calls)" ;; esac
reset; touch "$STUB/fail"; rg threads 12; code=$?
if [ "$code" -eq 1 ]; then ok; else ko "threads: gh failure is a failure: $code"; fi

# --- review: posts review.json as a COMMENT review on the reviewed sha --------------------------
review '{"body":"Round 1: 2 findings\n\n<!-- reviewer-team:v1 {\"round\":1} -->","comments":[
  {"path":"src/menu/filter.ts","line":12,"body":"**[correction R1-1]** use c"},
  {"path":"src/menu/filter.ts","line":18,"body":"**[question R1-2]** why?"},
  {"path":"src/new file.ts","line":2,"body":"**[correction R1-3]** name"}]}'
reset; rg review 12; expect_eq 'review: exit' 0 $?
expect_eq "review: gh's hints on success are not passed on" '' "$(err)"
expect_eq 'review: event COMMENT added' COMMENT "$(jq -r .event "$STUB/posted.json")"
expect_eq 'review: on the reviewed sha' "$sha" "$(jq -r .commit_id "$STUB/posted.json")"
expect_eq 'review: lines in the diff stay inline' 'src/menu/filter.ts:12 src/new file.ts:2' \
  "$(jq -r '[.comments[] | "\(.path):\(.line)"] | join(" ")' "$STUB/posted.json")"
expect_eq 'review: inline comments on the new side' RIGHT "$(jq -r '[.comments[].side] | unique | join(",")' "$STUB/posted.json")"
case "$(jq -r .body "$STUB/posted.json")" in
  *'`src/menu/filter.ts:18`'*'**[question R1-2]** why?'*) ok ;;
  *) ko "review: a line outside the diff moves into the body: $(jq -r .body "$STUB/posted.json")" ;;
esac
case "$(jq -r .body "$STUB/posted.json")" in *'<!-- reviewer-team:v1 {"round":1} -->'*) ok ;; *) ko 'review: hidden block kept' ;; esac
case "$(calls)" in *"api --method POST repos/{owner}/{repo}/pulls/12/reviews --input "*) ok ;; *) ko "review: POST call $(calls)" ;; esac
expect_eq 'review: says what it posted' 'posted review on PR #12: 2 inline, 1 in the body' "$(out | head -1)"

# lines past the end of the file, or files missing from the checkout, are refused before any post
review '{"body":"b","comments":[{"path":"src/menu/filter.ts","line":21,"body":"**[correction R1-1]** x"},
  {"path":"src/new file.ts","line":3,"body":"**[correction R1-2]** y"},{"path":"src/gone.ts","line":1,"body":"**[correction R1-3]** z"},
  {"path":"src/menu/filter.ts","line":20,"body":"**[correction R1-4]** last line is fine"}]}'
reset; rg review 12; expect_eq 'review, lines past the end: refused' 1 $?
expect_eq 'review, lines past the end: each one named' 'review-gh: comments on lines that do not exist at 0123456: src/menu/filter.ts:21 (20 lines), src/new file.ts:3 (2 lines), src/gone.ts:1 (no such file): fix their lines' "$(err)"
if calls | grep -q 'pulls/12/reviews'; then ko 'review, lines past the end: nothing posted'; else ok; fi
review '{"body":"b","comments":[{"path":"../../../../etc/passwd","line":1,"body":"**[correction R1-1]** x"}]}'
reset; rg review 12; expect_eq 'review, path outside the checkout: refused' 1 $?
mv "$ws/wt" "$ws/wt.away"
review '{"body":"b","comments":[{"path":"src/menu/filter.ts","line":12,"body":"**[correction R1-1]** x"}]}'
reset; rg review 12; expect_eq 'review, no checkout: refused' 1 $?
expect_eq 'review, no checkout: says why' "review-gh: no checkout of PR #12 to check the lines against: post before removing it" "$(err)"
mv "$ws/wt.away" "$ws/wt"

review '{"body":"no findings"}'
reset; rg review 12; expect_eq 'review: body only' 0 $?
expect_eq 'review: no comments array needed' 0 "$(jq '.comments | length' "$STUB/posted.json")"

refuse_review() {   # refuse_review NAME JSON
  review "$2"; reset; rg review 12; local code=$?
  if [ "$code" -eq 1 ] && ! calls | grep -q 'api --method'; then ok; else ko "review refused ($1): exit $code, calls $(calls)"; fi
}
refuse_review 'APPROVE'          '{"event":"APPROVE","body":"ok"}'
refuse_review 'REQUEST_CHANGES'  '{"event":"REQUEST_CHANGES","body":"no"}'
refuse_review 'empty body'       '{"body":""}'
refuse_review 'not json'         'nope'
refuse_review 'array'            '[1]'
refuse_review 'bad comment'      '{"body":"x","comments":[{"path":"a","line":"3","body":"y"}]}'
refuse_review 'comment no body'  '{"body":"x","comments":[{"path":"a","line":3}]}'
refuse_review 'unknown key'      '{"body":"x","commit_id":"deadbeef"}'
refuse_review 'AI in body'       '{"body":"Reviewed by Claude"}'
refuse_review 'AI word'          '{"body":"An AI found this"}'
refuse_review 'LLM in comment'   '{"body":"x","comments":[{"path":"src/menu/filter.ts","line":12,"body":"llm says"}]}'
refuse_review 'generated with'   '{"body":"Generated with some tool"}'
# more text than a pipe holds after the word: the check must still see it
long=$(printf 'x%.0s' $(seq 1 60) | tr -d '\n'); long=$(for _ in $(seq 1 3000); do echo "$long"; done)
refuse_review 'AI early in a long review' "$(jq -nc --arg l "$long" '{body: ("Reviewed by Claude\n" + $l)}')"
refuse_review 'AI word early in a long review' "$(jq -nc --arg l "$long" '{body: ("An AI found this\n" + $l)}')"
review '{"body":"Said: maintain, paid, AIM fine"}'
reset; rg review 12; expect_eq 'review: words that merely contain ai pass' 0 $?
rm -f "$ws/review.json"; reset; rg review 12; code=$?
if [ "$code" -eq 1 ] && [ -z "$(calls)" ]; then ok; else ko "review: missing review.json: $code"; fi

# the PR moved after the workspace was prepared: the review would land on the wrong code
review '{"body":"x"}'
jq '.headRefOid = "ffffffffffffffffffffffffffffffffffffffff"' "$ws/pr.json" >"$STUB/pr-12.json"
reset; rg review 12; code=$?
if [ "$code" -eq 1 ] && ! calls | grep -q 'api --method' && err | grep -q moved; then ok; else ko "review: PR moved: $code $(err)"; fi
cp "$ws/pr.json" "$STUB/pr-12.json"
mv "$ws/diff.patch" "$tmp/diff.patch"; reset; rg review 12; code=$?
if [ "$code" -eq 1 ]; then ok; else ko "review: no workspace diff: $code"; fi
mv "$tmp/diff.patch" "$ws/diff.patch"
reset; rg review 13; code=$?
if [ "$code" -eq 1 ] && [ -z "$(calls)" ]; then ok; else ko "review: PR with no workspace: $code"; fi

# --- resolve: only threads reviewer-team opened -------------------------------------------------
node() { jq -n --arg b "$1" --argjson r "${2:-false}" '{data:{node:{isResolved:$r,comments:{nodes:[{body:$b}]}}}}' >"$STUB/node.json"; }
node '**[correction R2-3]** fix it'
reset; rg resolve PRRT_abc; expect_eq 'resolve: own thread' 0 $?
case "$(calls)" in *resolveReviewThread*"-f id=PRRT_abc"*) ok ;; *) ko "resolve: mutation called: $(calls)" ;; esac
node '**[question R1-1]** why'
reset; rg resolve PRRT_abc; expect_eq 'resolve: own question thread' 0 $?
node 'please rename this'
reset; rg resolve PRRT_abc; code=$?
if [ "$code" -eq 1 ] && ! calls | grep -q resolveReviewThread; then ok; else ko "resolve: someone else's thread refused: $code"; fi
node 'x **[correction R1-1]** quoted'
reset; rg resolve PRRT_abc; code=$?
if [ "$code" -eq 1 ]; then ok; else ko "resolve: tag must open the comment: $code"; fi
node '**[correction R2-3]** fix it' true
reset; rg resolve PRRT_abc; expect_eq 'resolve: already resolved is fine' 0 $?
if calls | grep -q resolveReviewThread; then ko 'resolve: no mutation when already resolved'; else ok; fi
echo '{"data":{"node":null}}' >"$STUB/node.json"
reset; rg resolve PRRT_abc; code=$?
if [ "$code" -eq 1 ]; then ok; else ko "resolve: unknown thread: $code"; fi
reset; rg resolve abc; expect_eq 'resolve: not a thread id' 2 $?

# --- verdict: commit status on the reviewed sha, logged ------------------------------------------
reset; rg verdict 12 success 'Validated: nothing open'; expect_eq 'verdict: exit' 0 $?
expect_eq 'verdict: status call' "api --method POST repos/{owner}/{repo}/statuses/$sha -f state=success -f context=reviewer-team/verdict -f description=Validated: nothing open" "$(calls)"
line=$(tail -1 "$gitdir/reviewer-team/verdicts.jsonl")
expect_eq 'verdict: logged' "12 $sha success Validated: nothing open" "$(jq -r '"\(.pr) \(.sha) \(.state) \(.description)"' <<<"$line")"
expect_eq 'verdict: epoch time' number "$(jq -r '.t | type' <<<"$line")"
reset; rg verdict 12 failure "$(head -c 141 </dev/zero | tr '\0' x)"; code=$?
if [ "$code" -eq 1 ] && [ -z "$(calls)" ]; then ok; else ko "verdict: description over 140 characters: $code"; fi
reset; rg verdict 12 failure 'Claude says no'; code=$?
if [ "$code" -eq 1 ] && [ -z "$(calls)" ]; then ok; else ko "verdict: AI reference refused: $code"; fi
reset; rg verdict 13 success ok; code=$?
if [ "$code" -eq 1 ] && [ -z "$(calls)" ]; then ok; else ko "verdict: no workspace: $code"; fi
n=$(wc -l <"$gitdir/reviewer-team/verdicts.jsonl")
reset; touch "$STUB/fail"; rg verdict 12 pending 'Validating'; code=$?
if [ "$code" -eq 1 ] && [ "$(wc -l <"$gitdir/reviewer-team/verdicts.jsonl")" -eq "$n" ]; then ok; else ko "verdict: not logged when gh fails: $code"; fi

# --- labels ----------------------------------------------------------------------------------------
reset; rg label 12 add needs-owner; expect_eq 'label add: exit' 0 $?
expect_eq 'label add: creates then adds' "label create needs-owner --force --color d93f0b --description Needs the owner's decision
pr edit 12 --add-label needs-owner" "$(calls)"
for l in ready-to-merge reviewer:changes reviewer:questions; do
  reset; rg label 12 add "$l"; code=$?
  if [ "$code" -eq 0 ] && calls | grep -q "^label create $l --force --color [0-9a-f]\{6\} --description ."; then ok; else ko "label add $l: $code $(calls)"; fi
done
reset; touch "$STUB/fail"; rg label 12 add needs-owner; expect_eq 'label: gh failure is a failure' 1 $?
printf 'needs-owner\nready-to-merge\n' >"$STUB/labels-12"
reset; rg label 12 remove ready-to-merge; expect_eq 'label remove: exit' 0 $?
expect_eq 'label remove: reads the labels, then removes' 'pr view 12 --json labels --jq .labels[].name
pr edit 12 --remove-label ready-to-merge' "$(calls)"
printf 'needs-owner\n' >"$STUB/labels-12"
reset; rg label 12 remove ready-to-merge; expect_eq 'label remove, not on the PR: fine' 0 $?
if calls | grep -q 'pr edit'; then ko 'label remove: no edit for a label the PR does not have'; else ok; fi
expect_eq 'label remove, not on the PR: says so' 'PR #12: label ready-to-merge not set' "$(out)"
reset; touch "$STUB/fail"; rg label 12 remove ready-to-merge; code=$?
if [ "$code" -eq 1 ] && err | grep -q 'stub gh: failing'; then ok; else ko "label remove: gh failure shows gh's error: $code $(err)"; fi

echo "review-gh tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
