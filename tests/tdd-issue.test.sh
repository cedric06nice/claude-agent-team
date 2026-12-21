#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/tdd-issue, against a stub gh that records every call.
# Usage: tests/tdd-issue.test.sh [bash-binary]   (default: bash on PATH; CI also runs macOS /bin/bash 3.2)
# shellcheck disable=SC2016  # jq programs in single quotes
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
bin="$repo/plugins/tdd-team/scripts/tdd-issue"
shell=${1:-bash}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/tdd-issue-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "${tmp:?}"' EXIT
export GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home"
mkdir -p "$HOME"

pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
expect_eq() { if [ "$2" = "$3" ]; then ok; else ko "$1: got '$3', want '$2'"; fi; }
expect_has() { case "$3" in *"$2"*) ok ;; *) ko "$1: '$3' lacks '$2'" ;; esac; }
expect_not() { case "$3" in *"$2"*) ko "$1: '$3' has '$2'" ;; *) ok ;; esac; }

# --- stub gh: answers from files in $STUB, records each call as one line in $STUB/calls -----
export STUB="$tmp/stub"
mkdir -p "$STUB" "$tmp/bin"
cat >"$tmp/bin/gh" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB/calls"
echo 'Tip: a hint on stderr' >&2
case "$1 $2" in
  "repo view") printf '{"owner":{"login":"own"},"name":"rep","visibility":"%s"}\n' "$(cat "$STUB/vis")" ;;
  "issue list") cat "$STUB/issues.json" ;;
  "label create") [ -e "$STUB/labels-exist" ] && { echo "label already exists" >&2; exit 1; }; exit 0 ;;
  "issue create")
    [ -e "$STUB/create-fail" ] && { echo "stub: create failed" >&2; exit 1; }
    prev=""; for a in "$@"; do
      case "$prev" in --title) printf '%s' "$a" >"$STUB/title" ;; --body-file) cp "$a" "$STUB/body" ;; --label) printf '%s\n' "$a" >>"$STUB/labels" ;; esac
      prev=$a; done
    echo "https://github.com/own/rep/issues/40" ;;
  "api -X")
    [ -e "$STUB/adv-fail" ] && { echo "HTTP 403" >&2; exit 1; }
    prev=""; for a in "$@"; do [ "$prev" = --input ] && cp "$a" "$STUB/adv-req"; prev=$a; done
    echo '{"ghsa_id":"GHSA-aaaa-bbbb-cccc","html_url":"https://github.com/own/rep/security/advisories/GHSA-aaaa-bbbb-cccc"}' ;;
  "api repos/own/rep/security-advisories?state=draft&per_page=100")
    [ -e "$STUB/adv-read-fail" ] && { echo "HTTP 404" >&2; exit 1; }; cat "$STUB/drafts.json" ;;
  "api repos/own/rep/security-advisories?state=triage&per_page=100")
    [ -e "$STUB/adv-read-fail" ] && { echo "HTTP 404" >&2; exit 1; }; echo '[]' ;;
  *) echo "stub gh: unexpected: $*" >&2; exit 1 ;;
esac
STUBEOF
chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH"
calls() { cat "$STUB/calls" 2>/dev/null; }
reset() {
  local f
  for f in calls title body labels adv-req create-fail adv-fail adv-read-fail labels-exist; do rm -f "${STUB:?}/$f"; done
  echo PRIVATE >"$STUB/vis"; echo '[]' >"$STUB/issues.json"; echo '[]' >"$STUB/drafts.json"
}

proj="$tmp/proj"
git init -q "$proj"
mkdir -p "$proj/.git/tdd-team" "$proj/.claude"
echo '{"stack":"typescript"}' >"$proj/.claude/paths.json"
issue="$proj/.git/tdd-team/issue.md"
run() { (cd "$proj" && "$shell" "$bin" "$@" 2>"$tmp/err"); }
err() { cat "$tmp/err"; }
exists() { if [ -e "$issue" ] || [ -L "$issue" ]; then echo yes; else echo no; fi; }
write_issue() {
  printf '# %s\nWhere: `src/a.ts:42`, `src/b.ts`\nFound while: issue #7, on branch feat/7-x, by code-reviewer\n\n%s\n' \
    "$1" "${2:-average divides by zero on an empty list}" >"$issue"
}
block() { sed -n 's/.*<!-- tdd-team:found v1 \(.*\) -->.*/\1/p' "$1"; }

# --- usage -----------------------------------------------------------------------
reset
for args in "" "lists" "list x" "file" "file nope" "file bug extra" "file security" "file security urgent" "file bug high"; do
  # shellcheck disable=SC2086
  run $args >/dev/null; expect_eq "usage: '$args'" 2 $?
done
expect_eq "usage calls no gh" "" "$(calls)"

# --- list ------------------------------------------------------------------------
reset
cat >"$STUB/issues.json" <<'J'
[{"number":31,"title":"Average of empty list","url":"https://github.com/own/rep/issues/31","state":"OPEN","stateReason":null,
  "body":"Where: src/a.ts\n\n<!-- tdd-team:found v1 {\"kind\":\"bug\",\"fp\":\"abc\",\"files\":[\"src/a.ts\"]} -->"},
 {"number":32,"title":"Hand-made","url":"https://github.com/own/rep/issues/32","state":"OPEN","stateReason":null,"body":"no block"}]
J
out=$(run list); expect_eq "list exits 0" 0 $?
expect_eq "list kind read back" bug "$(jq -r '.issues[0].kind' <<<"$out")"
expect_eq "list files read back" src/a.ts "$(jq -r '.issues[0].files[0]' <<<"$out")"
expect_eq "list keeps an issue without a block" null "$(jq -r '.issues[1].kind' <<<"$out")"
expect_eq "private repo: no advisories" null "$(jq -r '.advisories' <<<"$out")"
expect_has "list asks open found issues" "issue list --label tdd-team:found --state open" "$(calls)"
expect_not "list on a private repo reads no advisories" "security-advisories" "$(calls)"
expect_not "list hides gh hints" "Tip:" "$(err)"
reset; echo PUBLIC >"$STUB/vis"
printf '%s\n' '[{"ghsa_id":"GHSA-1","summary":"Token in logs","html_url":"https://x/GHSA-1","state":"draft","severity":"high","description":"x\n<!-- tdd-team:found v1 {\"kind\":\"security\",\"fp\":\"f1\",\"files\":[]} -->"}]' >"$STUB/drafts.json"
out=$(run list)
expect_eq "public repo lists drafts" GHSA-1 "$(jq -r '.advisories[0].ghsa_id' <<<"$out")"
expect_eq "draft fingerprint read back" f1 "$(jq -r '.advisories[0].fp' <<<"$out")"
reset; echo PUBLIC >"$STUB/vis"; touch "$STUB/adv-read-fail"
out=$(run list); expect_eq "unreadable advisories still list" 0 $?
expect_eq "unreadable advisories are null" null "$(jq -r '.advisories' <<<"$out")"
reset; echo WEIRD >"$STUB/vis"
run list >/dev/null; expect_eq "unknown visibility refused" 1 $?

# --- file: an issue ---------------------------------------------------------------
reset; write_issue "Average divides by zero on an empty list"
out=$(run file bug); expect_eq "file bug exits 0" 0 $?
expect_eq "prints the link" "filed: https://github.com/own/rep/issues/40" "$out"
expect_eq "title is the first line" "Average divides by zero on an empty list" "$(cat "$STUB/title")"
expect_has "body kept" "average divides by zero" "$(cat "$STUB/body")"
expect_not "title line not in body" "# Average" "$(cat "$STUB/body")"
blk=$(block "$STUB/body")
expect_eq "block kind" bug "$(jq -r .kind <<<"$blk")"
expect_eq "block files" "src/a.ts src/b.ts" "$(jq -r '.files | join(" ")' <<<"$blk")"
expect_eq "block fingerprint is 12 hex" true "$(jq -r '.fp | test("^[0-9a-f]{12}$")' <<<"$blk")"
expect_eq "labels" "tdd-team:found tdd-team:bug" "$(tr '\n' ' ' <"$STUB/labels" | sed 's/ $//')"
expect_eq "issue file removed" no "$(exists)"
fp=$(jq -r .fp <<<"$blk")

reset; touch "$STUB/labels-exist"; write_issue "Average divides by zero on an empty list"
run file bug >/dev/null; expect_eq "existing labels are fine" 0 $?

# dedupe: same kind and title (case and spacing ignored) → not filed again
reset; write_issue "average  DIVIDES by zero on an empty list"
jq -n --arg fp "$fp" '[{number:40,title:"t",url:"https://github.com/own/rep/issues/40",state:"OPEN",stateReason:null,
  body:("x\n<!-- tdd-team:found v1 " + ({kind:"bug",fp:$fp,files:[]}|tojson) + " -->")}]' >"$STUB/issues.json"
out=$(run file bug); expect_eq "duplicate exits 0" 0 $?
expect_eq "duplicate names the issue" "already filed: https://github.com/own/rep/issues/40" "$out"
expect_not "duplicate creates nothing" "issue create" "$(calls)"
expect_has "dedupe looks at closed issues too" "--state all" "$(calls)"
expect_eq "duplicate removes the file" no "$(exists)"
# another kind with the same title is another item
write_issue "Average divides by zero on an empty list"
out=$(run file test); expect_eq "other kind is filed" "filed: https://github.com/own/rep/issues/40" "$out"
# closed as completed → filed again (a regression); closed as not planned → not
reset; write_issue "Average divides by zero on an empty list"
jq -n --arg fp "$fp" '[{number:40,title:"t",url:"u40",state:"CLOSED",stateReason:"COMPLETED",
  body:("<!-- tdd-team:found v1 " + ({kind:"bug",fp:$fp,files:[]}|tojson) + " -->")}]' >"$STUB/issues.json"
out=$(run file bug); expect_eq "closed completed: filed again" "filed: https://github.com/own/rep/issues/40" "$out"
reset; write_issue "Average divides by zero on an empty list"
jq -n --arg fp "$fp" '[{number:40,title:"t",url:"u40",state:"CLOSED",stateReason:"NOT_PLANNED",
  body:("<!-- tdd-team:found v1 " + ({kind:"bug",fp:$fp,files:[]}|tojson) + " -->")}]' >"$STUB/issues.json"
out=$(run file bug); expect_eq "not planned: not filed again" "closed as not planned, not filed again: u40" "$out"
expect_not "not planned creates nothing" "issue create" "$(calls)"

# refusals keep the file and create nothing
reset; rm -f "$issue"
run file bug >/dev/null; expect_eq "no file refused" 1 $?
reset; printf '# \nbody\n' >"$issue"
run file bug >/dev/null; expect_eq "empty title refused" 1 $?
reset; printf '# Title\n\n  \n' >"$issue"
run file bug >/dev/null; expect_eq "empty body refused" 1 $?
reset; write_issue "$(printf '%0101d' 0)"
run file bug >/dev/null; expect_eq "long title refused" 1 $?
reset; write_issue "Found by Claude"
run file bug >/dev/null; expect_eq "AI name in title refused" 1 $?
reset; write_issue "Average bug" "the AI suggested this"
run file bug >/dev/null; expect_eq "AI in body refused" 1 $?
expect_eq "refusal keeps the file" yes "$(exists)"
expect_not "refusal creates nothing" "create" "$(calls)"
reset; write_issue "Maintain the cache" "Domain logic, AIM, maintain"
run file debt >/dev/null; expect_eq "ai inside words is fine" 0 $?
reset; write_issue "Average bug"; touch "$STUB/create-fail"
run file bug >/dev/null; expect_eq "create failure is a failure" 1 $?
expect_eq "failed create keeps the file" yes "$(exists)"
reset; rm -f "$issue"; ln -s "$proj/.claude/paths.json" "$issue"
run file bug >/dev/null; expect_eq "symlinked issue file refused" 1 $?
rm -f "$issue"

# --- file: security --------------------------------------------------------------
reset; write_issue "Session token written to the log" "An attacker with log access can reuse sessions."
out=$(run file security high); expect_eq "private repo security exits 0" 0 $?
expect_eq "private repo: an issue" "filed: https://github.com/own/rep/issues/40" "$out"
expect_eq "private repo: severity in title" "[high] Session token written to the log" "$(cat "$STUB/title")"
expect_eq "private repo: security label" "tdd-team:found tdd-team:security security" "$(tr '\n' ' ' <"$STUB/labels" | sed 's/ $//')"
expect_not "private repo: no advisory" "security-advisories" "$(calls)"

reset; echo INTERNAL >"$STUB/vis"; write_issue "Session token written to the log"
out=$(run file security high)
expect_eq "internal repo: an issue" "filed: https://github.com/own/rep/issues/40" "$out"

reset; echo PUBLIC >"$STUB/vis"; write_issue "Session token written to the log" "An attacker with log access can reuse sessions."
out=$(run file security critical); expect_eq "public repo security exits 0" 0 $?
expect_eq "public repo: a draft advisory" "drafted private security advisory: https://github.com/own/rep/security/advisories/GHSA-aaaa-bbbb-cccc" "$out"
expect_not "public repo: never an issue" "issue create" "$(calls)"
expect_eq "advisory summary" "Session token written to the log" "$(jq -r .summary "$STUB/adv-req")"
expect_eq "advisory severity" critical "$(jq -r .severity "$STUB/adv-req")"
expect_eq "advisory ecosystem from the stack" npm "$(jq -r '.vulnerabilities[0].package.ecosystem' "$STUB/adv-req")"
expect_has "advisory carries the block" "tdd-team:found v1" "$(jq -r .description "$STUB/adv-req")"
expect_eq "advisory removes the file" no "$(exists)"
jq -r .description "$STUB/adv-req" >"$tmp/desc"
afp=$(block "$tmp/desc" | jq -r .fp)

reset; echo PUBLIC >"$STUB/vis"; write_issue "Session token written to the log"
jq -n --arg fp "$afp" '[{ghsa_id:"GHSA-1",summary:"s",html_url:"https://x/GHSA-1",state:"draft",severity:"high",
  description:("<!-- tdd-team:found v1 " + ({kind:"security",fp:$fp,files:[]}|tojson) + " -->")}]' >"$STUB/drafts.json"
out=$(run file security high)
expect_eq "advisory dedupe" "already filed: https://x/GHSA-1" "$out"
expect_not "advisory dedupe posts nothing" "api -X" "$(calls)"

reset; echo PUBLIC >"$STUB/vis"; write_issue "Session token written to the log"; touch "$STUB/adv-fail"
run file security high >/dev/null; expect_eq "advisory failure is a failure" 1 $?
expect_has "advisory failure says nothing public" "Nothing was filed publicly" "$(err)"
expect_not "advisory failure never falls back to an issue" "issue create" "$(calls)"
expect_eq "advisory failure keeps the file" yes "$(exists)"

reset; echo PUBLIC >"$STUB/vis"; write_issue "Session token written to the log"; touch "$STUB/adv-read-fail"
run file security high >/dev/null; expect_eq "unreadable advisories: refused" 1 $?
expect_not "unreadable advisories: no issue" "issue create" "$(calls)"
expect_not "unreadable advisories: no advisory" "api -X" "$(calls)"

# a public repository's non-security item is still an issue
reset; echo PUBLIC >"$STUB/vis"; write_issue "Rename the helper"
out=$(run file debt); expect_eq "public repo: debt is an issue" "filed: https://github.com/own/rep/issues/40" "$out"

# ecosystem per stack
for pair in flutter:pub swift:swift kotlin:other; do
  reset; echo PUBLIC >"$STUB/vis"; echo "{\"stack\":\"${pair%%:*}\"}" >"$proj/.claude/paths.json"
  write_issue "Key in source $pair"; run file security low >/dev/null
  expect_eq "ecosystem for ${pair%%:*}" "${pair#*:}" "$(jq -r '.vulnerabilities[0].package.ecosystem' "$STUB/adv-req")"
done

echo "tdd-issue tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
