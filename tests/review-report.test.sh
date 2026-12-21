#!/usr/bin/env bash
# Tests for plugins/reviewer-team/scripts/review-report.
# Usage: tests/review-report.test.sh [bash-binary]   (default: bash on PATH; CI also runs macOS /bin/bash 3.2)
# shellcheck disable=SC2016  # jq programs in single quotes
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
bin="$repo/plugins/reviewer-team/scripts/review-report"
shell=${1:-bash}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/review-report-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
export GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home"
mkdir -p "$HOME"

pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
has() { if grep -qF -- "$2" "$tmp/out"; then ok; else ko "$1: no '$2' in: $(cat "$tmp/out")"; fi; }
hasnt() { if grep -qF -- "$2" "$tmp/out"; then ko "$1: unexpected '$2'"; else ok; fi; }

proj="$tmp/proj"
git init -q "$proj"
runs="$proj/.git/reviewer-team/runs"
ev() {   # ev SESSION T EVENT ROLE ID [STATUS|REASON]
  local extra='{}'
  case "$3" in
    stop) extra=$(jq -cn --arg s "$6" '{status:$s}') ;;
    refusal) extra=$(jq -cn --arg r "$6" '{tool:"Bash",reason:$r}') ;;
  esac
  mkdir -p "$runs/$1"
  jq -cn --arg s "$1" --argjson t "$2" --arg e "$3" --arg r "$4" --arg i "$5" --argjson x "$extra" \
    '{v:1,ts:("2026-12-13T10:00:\($t % 60 | tostring | if length == 1 then "0" + . else . end)Z"),t:$t,session:$s,event:$e,role:$r,agent_id:$i,branch:"main",base:true,head:""} + $x' \
    >>"$runs/$1/events.jsonl"
}
verdict() {   # verdict T PR STATE TEXT
  jq -cn --argjson t "$1" --argjson pr "$2" --arg st "$3" --arg d "$4" \
    '{v:1,ts:"2026-12-13T10:00:00Z",t:$t,pr:$pr,sha:"0123456789abcdef0123456789abcdef01234567",state:$st,description:$d}' \
    >>"$proj/.git/reviewer-team/verdicts.jsonl"
}

ev old 100 start pr-scout o1
ev old 101 stop pr-scout o1 "done"
verdict 102 5 success 'old run'
ev new 200 start pr-scout a1
ev new 201 stop pr-scout a1 "done"
ev new 201 stop pr-scout a1 "done"
ev new 202 start validator a2
ev new 203 refusal validator a2 'not a gate: deploy'
ev new 204 stop validator a2 failed
ev new 205 start validator a3
ev new 210 start pr-commenter a4
ev new 211 stop pr-commenter a4 unknown
ev new 212 stop pr-commenter a4 "done"
verdict 206 12 failure '2 corrections open'
verdict 207 13 success 'Validated: nothing open'

rr() { (cd "$proj" && "$shell" "$bin" "$@" >"$tmp/out" 2>"$tmp/err"); }

rr --session new; code=$?
if [ "$code" -eq 0 ]; then ok; else ko "report: exit $code $(cat "$tmp/err")"; fi
has 'title names the session' '# Review run new'
has 'verdict row for PR 12' '| #12 | 0123456 | failure | 2 corrections open |'
has 'verdict row for PR 13' '| #13 | 0123456 | success | Validated: nothing open |'
hasnt 'no verdicts from before the run' 'old run'
has 'role row: validator ran twice, one failed, one unfinished, one refusal' '| validator | 2 | 0 | 1 | 1 | 1 |'
has 'role row: scout, a stop logged twice counts once' '| pr-scout | 1 | 1 | 0 | 0 | 0 |'
has 'role row: the last stop of an agent wins' '| pr-commenter | 1 | 1 | 0 | 0 | 0 |'
has 'refusal listed' '- validator: not a gate: deploy'

rr; code=$?
if [ "$code" -eq 0 ]; then ok; else ko "default session: exit $code"; fi
has 'default: the newest session' '# Review run new'

rr --session old --out "$tmp/r.md"; code=$?
if [ "$code" -eq 0 ] && grep -qF '| #5 |' "$tmp/r.md" && grep -qF 'No refusals.' "$tmp/r.md"; then ok; else ko "--out writes the file: $code"; fi

rr --session missing; code=$?
if [ "$code" -eq 1 ]; then ok; else ko "unknown session: exit $code"; fi
rr --session '../x'; code=$?
if [ "$code" -eq 2 ]; then ok; else ko "odd session name: exit $code"; fi
rr --bogus; code=$?
if [ "$code" -eq 2 ]; then ok; else ko "bad option: exit $code"; fi

rm -rf "$runs"
rr; code=$?
if [ "$code" -eq 1 ]; then ok; else ko "no runs at all: exit $code"; fi

echo "review-report tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
