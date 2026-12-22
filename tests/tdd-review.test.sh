#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/tdd-review, against a stub gh that records every call.
# Usage: tests/tdd-review.test.sh [bash-binary]   (default: bash on PATH; CI also runs macOS /bin/bash 3.2)
# shellcheck disable=SC2016  # jq programs in single quotes
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
bin="$repo/plugins/tdd-team/scripts/tdd-review"
shell=${1:-bash}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/tdd-review-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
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
[ -e "$STUB/fail" ] && { echo "stub gh: failing" >&2; exit 1; }
echo 'Tip: try gh event listen to follow this repository' >&2
case "$1 $2" in
  "repo view") echo '{"owner":{"login":"own"},"name":"rep"}' ;;
  "pr view") f="$STUB/pr-$3.json"; [ -f "$f" ] || { echo "no pull request found" >&2; exit 1; }; cat "$f" ;;
  "pr comment") for a in "$@"; do [ "${prev:-}" = --body ] && printf '%s' "$a" >"$STUB/comment"; prev=$a; done
                echo "https://github.com/own/rep/pull/12#issuecomment-9" ;;
  "api graphql")
    case "$*" in
      *addPullRequestReviewThreadReply*)
        for a in "$@"; do case "$a" in id=*) printf '%s' "${a#id=}" >"$STUB/reply-thread" ;; body=*) printf '%s' "${a#body=}" >"$STUB/reply-body" ;; esac; done
        echo '{"data":{"addPullRequestReviewThreadReply":{"comment":{"url":"https://github.com/own/rep/pull/12#discussion_r7"}}}}' ;;
      *reviewThreads*) cat "$STUB/threads.json" ;;
      *) exit 1 ;;
    esac ;;
  *) echo "stub gh: unexpected: $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH"
calls() { cat "$STUB/calls" 2>/dev/null; }
reset() { rm -f "$STUB/calls" "$STUB/fail" "$STUB/comment" "$STUB/reply-thread" "$STUB/reply-body"; }

proj="$tmp/proj"
git init -q "$proj"
gd="$proj/.git"
mkdir -p "$proj/.tdd-team"
mkdir -p "$gd/tdd-team"

# PR 12: round 1 review with a hidden block; R1-3 lives only in the body
mark='<!-- reviewer-team:v1 {"round":1,"sha":"68c42f8","items":[{"id":"R1-1","kind":"correction","layer":"domain","file":"src/a.ts","line":3},{"id":"R1-2","kind":"question","layer":"domain","file":"src/a.ts","line":5},{"id":"R1-3","kind":"correction","layer":"test","file":"test/a.test.ts","line":24},{"id":"R1-4","kind":"correction","layer":"domain","file":"src/b.ts","line":1}]} -->'
jq -n --arg b "Summary.

On lines outside the diff:
- \`test/a.test.ts:24\` **[correction R1-3]** add a case for []

$mark" '{number:12,state:"OPEN",headRefName:"feat/12-x",headRefOid:"68c42f84373cdede8d0ad24508e32224e799d61d",baseRefName:"main",isCrossRepository:false,
  reviews:[{body:"an older human review"},{body:$b},{body:"LGTM from someone"}]}' >"$STUB/pr-12.json"
jq -n '{data:{repository:{pullRequest:{reviewThreads:{nodes:[
  {id:"PRRT_a",isResolved:false,isOutdated:false,path:"src/a.ts",line:3,comments:{nodes:[
    {author:{login:"cedric06nice"},body:"**[correction R1-1]** NaN on an empty array",createdAt:"t"},
    {author:{login:"cedric06nice"},body:"Rerunning the review",createdAt:"t2"}]}},
  {id:"PRRT_b",isResolved:false,isOutdated:true,path:"src/a.ts",line:5,comments:{nodes:[
    {author:{login:"cedric06nice"},body:"**[question R1-2]** why round?",createdAt:"t"}]}},
  {id:"PRRT_c",isResolved:true,isOutdated:false,path:"src/b.ts",line:1,comments:{nodes:[
    {author:{login:"cedric06nice"},body:"**[correction R1-4]** fixed already",createdAt:"t"}]}},
  {id:"PRRT_d",isResolved:false,isOutdated:false,path:"src/c.ts",line:9,comments:{nodes:[
    {author:{login:"someone"},body:"a human comment",createdAt:"t"}]}}
]}}}}}' >"$STUB/threads.json"

tr() { (cd "$proj" && "$shell" "$bin" "$@" >"$tmp/out" 2>"$tmp/err"); }
out() { cat "$tmp/out"; }
err() { cat "$tmp/err"; }

# --- usage ---------------------------------------------------------------------------------
for a in "" "read" "read 0" "read x" "read 12 13" "reply 12" "reply 12 R1" "reply 12 r1-1" "reply 12 R1-1 x" "resolve PRRT_a" "merge 12"; do
  reset
  # shellcheck disable=SC2086
  (cd "$proj" && "$shell" "$bin" $a >/dev/null 2>&1); code=$?
  expect_eq "usage '$a': exit 2" 2 "$code"
done
expect_eq 'usage: no gh call' '' "$(calls)"

# --- read ----------------------------------------------------------------------------------
reset; tr read 12; expect_eq 'read: exit' 0 $?
expect_eq "read: gh hints are not passed on" '' "$(err)"
expect_eq 'read: PR fields' '12 feat/12-x main 68c42f84373cdede8d0ad24508e32224e799d61d' "$(jq -r '"\(.number) \(.branch) \(.base) \(.head)"' "$tmp/out")"
expect_eq 'read: round and reviewed sha' '1 68c42f8' "$(jq -r '"\(.round) \(.sha)"' "$tmp/out")"
expect_eq 'read: open items, threads first, then body-only' 'R1-1 R1-2 R1-3' "$(jq -r '[.items[].id] | join(" ")' "$tmp/out")"
expect_eq 'read: resolved thread left out' '' "$(jq -r '.items[] | select(.id == "R1-4") | .id' "$tmp/out")"
expect_eq "read: other people's threads left out" '' "$(jq -r '.items[] | select(.thread == "PRRT_d") | .id' "$tmp/out")"
expect_eq 'read: thread item' 'correction PRRT_a src/a.ts 3 false' "$(jq -r '.items[0] | "\(.kind) \(.thread) \(.path) \(.line) \(.outdated)"' "$tmp/out")"
expect_eq 'read: question kind and outdated flag' 'question true' "$(jq -r '.items[1] | "\(.kind) \(.outdated)"' "$tmp/out")"
expect_eq 'read: replies after the first comment' 'cedric06nice: Rerunning the review' "$(jq -r '.items[0].replies[] | "\(.author): \(.body)"' "$tmp/out")"
expect_eq 'read: body-only item has no thread' 'null test/a.test.ts 24' "$(jq -r '.items[2] | "\(.thread) \(.path) \(.line)"' "$tmp/out")"
expect_eq 'read: body-only item text from the review body' '- `test/a.test.ts:24` **[correction R1-3]** add a case for []' "$(jq -r '.items[2].text' "$tmp/out")"

# no reviewer-team review yet
jq '.reviews = [{body:"plain"}]' "$STUB/pr-12.json" >"$STUB/pr-13.json"
reset; tr read 13; expect_eq 'read, no reviewer review: exit' 0 $?
expect_eq 'read, no reviewer review: round 0, threads only' '0 R1-1 R1-2' "$(jq -r '"\(.round) \([.items[].id] | join(" "))"' "$tmp/out")"
# a broken hidden block is ignored, not fatal
jq '.reviews = [{body:"<!-- reviewer-team:v1 {not json -->"}]' "$STUB/pr-12.json" >"$STUB/pr-14.json"
reset; tr read 14; expect_eq 'read, broken block: exit' 0 $?
expect_eq 'read, broken block: round 0' '0' "$(jq -r .round "$tmp/out")"

# round 2 written before the reviewer carried items over: an empty items list, R1-3 named in its summary
r2='3 corrections still open (R1-1, R1-2, R1-3). No new findings this round.

<!-- reviewer-team:v1 {"round":2,"sha":"68c42f8","items":[]} -->'
jq --arg b "$r2" '.reviews += [{body:$b}]' "$STUB/pr-12.json" >"$STUB/pr-17.json"
reset; tr read 17; expect_eq 'read, round 2 with empty items: exit' 0 $?
expect_eq 'read, round 2 with empty items: body-only item still open' '2 R1-1 R1-2 R1-3' "$(jq -r '"\(.round) \([.items[].id] | join(" "))"' "$tmp/out")"
expect_eq 'read, round 2 with empty items: text from the review that has it' '- `test/a.test.ts:24` **[correction R1-3]** add a case for []' "$(jq -r '.items[2].text' "$tmp/out")"
# a later round that names nothing settles it
jq --arg b 'Validated: nothing open.

<!-- reviewer-team:v1 {"round":3,"sha":"e93e066","items":[]} -->' '.reviews += [{body:$b}]' "$STUB/pr-17.json" >"$STUB/pr-18.json"
reset; tr read 18; expect_eq 'read, later round names nothing: body-only item gone' '3 R1-1 R1-2' "$(jq -r '"\(.round) \([.items[].id] | join(" "))"' "$tmp/out")"
# a later round that carries it in its items keeps it, with that round's data
jq --arg b 'Still open.

<!-- reviewer-team:v1 {"round":2,"sha":"e93e066","items":[{"id":"R1-3","kind":"correction","layer":"test","file":"test/a.test.ts","line":30}]} -->' '.reviews += [{body:$b}]' "$STUB/pr-12.json" >"$STUB/pr-19.json"
reset; tr read 19; expect_eq 'read, carried item: latest line' 'R1-3 30' "$(jq -r '.items[2] | "\(.id) \(.line)"' "$tmp/out")"

jq '.state = "MERGED"' "$STUB/pr-12.json" >"$STUB/pr-15.json"
reset; tr read 15; expect_eq 'read, merged PR: refused' 1 $?
expect_eq 'read, merged PR: says why' 'tdd-review: PR #15 is not open' "$(err)"
jq '.isCrossRepository = true' "$STUB/pr-12.json" >"$STUB/pr-16.json"
reset; tr read 16; expect_eq 'read, fork: refused' 1 $?
reset; tr read 99; code=$?
if [ "$code" -eq 1 ] && err | grep -q 'no pull request found'; then ok; else ko "read, unknown PR: gh's error shown: $code $(err)"; fi
reset; touch "$STUB/fail"; tr read 12; expect_eq 'read, gh down: exit 1' 1 $?

# --- reply ---------------------------------------------------------------------------------
reset; rm -f "$proj/.tdd-team/reply.md"; tr reply 12 R1-1; expect_eq 'reply, no file: refused' 1 $?
expect_eq 'reply, no file: no gh call' '' "$(calls)"
printf '   \n' >"$proj/.tdd-team/reply.md"
reset; tr reply 12 R1-1; expect_eq 'reply, empty: refused' 1 $?
printf 'Fixed in abc1234 with help from Claude.\n' >"$proj/.tdd-team/reply.md"
reset; tr reply 12 R1-1; expect_eq 'reply, AI reference: refused' 1 $?
expect_eq 'reply, AI reference: says why' 'tdd-review: the reply mentions an AI tool (Claude): rephrase it' "$(err)"
printf 'The AI module handles it.\n' >"$proj/.tdd-team/reply.md"
reset; tr reply 12 R1-1; expect_eq 'reply, "AI" as a word: refused' 1 $?
printf 'Maintain the domain rule.\n' >"$proj/.tdd-team/reply.md"
reset; tr reply 12 R1-1; expect_eq 'reply, "ai" inside a word: fine' 0 $?
head -c 4001 /dev/zero | tr '\0' x >"$proj/.tdd-team/reply.md"
reset; tr reply 12 R1-1; expect_eq 'reply, too long: refused' 1 $?
ln -s "$tmp/elsewhere" "$proj/.tdd-team/reply.md.link"; rm -f "$proj/.tdd-team/reply.md"
echo text >"$tmp/elsewhere"; ln -s "$tmp/elsewhere" "$proj/.tdd-team/reply.md"
reset; tr reply 12 R1-1; expect_eq 'reply, symlink: refused' 1 $?
rm -f "$proj/.tdd-team/reply.md" "$proj/.tdd-team/reply.md.link"

printf 'Fixed in abc1234: average returns 0 for an empty list, test added.\n' >"$proj/.tdd-team/reply.md"
reset; tr reply 12 R1-1; expect_eq 'reply in a thread: exit' 0 $?
expect_eq 'reply in a thread: says where, with the link' 'PR #12: replied to R1-1 in its thread: https://github.com/own/rep/pull/12#discussion_r7' "$(out)"
expect_eq 'reply in a thread: the right thread' 'PRRT_a' "$(cat "$STUB/reply-thread")"
expect_eq 'reply in a thread: tagged body' '**[reply R1-1]** Fixed in abc1234: average returns 0 for an empty list, test added.' "$(cat "$STUB/reply-body")"
if [ -e "$proj/.tdd-team/reply.md" ]; then ko 'reply: file removed once posted'; else ok; fi
if calls | grep -q resolveReviewThread; then ko 'reply: never resolves'; else ok; fi

printf 'Added the [] case in def5678.\n' >"$proj/.tdd-team/reply.md"
reset; tr reply 12 R1-3; expect_eq 'reply, body-only item: exit' 0 $?
expect_eq 'reply, body-only item: a PR comment' '**[reply R1-3]** Added the [] case in def5678.' "$(cat "$STUB/comment")"
expect_eq 'reply, body-only item: says where, with the link' 'PR #12: replied to R1-3 as a PR comment: https://github.com/own/rep/pull/12#issuecomment-9' "$(out)"

printf 'x\n' >"$proj/.tdd-team/reply.md"
reset; tr reply 12 R1-4; expect_eq 'reply, resolved item: refused' 1 $?
expect_eq 'reply, resolved item: says why' 'tdd-review: no open reviewer-team item R1-4 on PR #12' "$(err)"
if [ -e "$proj/.tdd-team/reply.md" ]; then ok; else ko 'reply, refused: file kept'; fi
reset; tr reply 12 R9-9; expect_eq 'reply, unknown item: refused' 1 $?

echo "tdd-review tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
