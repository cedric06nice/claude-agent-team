#!/usr/bin/env bash
# Tests for plugins/reviewer-team/scripts/guard.sh.
# Usage: tests/reviewer-guard.test.sh [bash-binary]   (default: bash on PATH; CI also runs macOS /bin/bash 3.2)
# Builds a throwaway repo, then feeds the guard one hook payload per case.
# A case passes only on the exact exit code: 0 = allowed, 2 = blocked. Anything else fails.
# shellcheck disable=SC2016  # the cases are literal shell text, never expanded here
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
guard="$repo/plugins/reviewer-team/scripts/guard.sh"
shell=${1:-bash}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/reviewer-guard-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT

pass=0 fail=0

# --- fixture -------------------------------------------------------------------
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home"
mkdir -p "$HOME"
proj="$tmp/proj"
git init -q "$proj"
mkdir -p "$proj/src" "$proj/.claude"
echo 'export const a = 1' >"$proj/src/a.ts"
cp "$repo/plugins/tdd-team/templates/project/typescript/.claude/paths.json" "$proj/.claude/paths.json"
git -C "$proj" add -A && git -C "$proj" commit -qm '🎉 chore: init (coverage: 0.00%)'
gitdir=$(git -C "$proj" rev-parse --absolute-git-dir)
mkdir -p "$gitdir/reviewer-team/pr-12" "$gitdir/reviewer-team/pr-7"
ln -s "$tmp" "$gitdir/reviewer-team/pr-99"
ln -s "$tmp/elsewhere.json" "$gitdir/reviewer-team/pr-7/review.json"
sha=0123456789abcdef0123456789abcdef01234567

# --- harness -------------------------------------------------------------------
run() {   # run AGENT TOOL ARG [CWD] → guard exit code
  local agent=$1 tool=$2 arg=$3 cwd=${4:-$proj} payload
  case "$tool" in
    Bash) payload=$(jq -cn --arg a "$agent" --arg c "$arg" --arg d "$cwd" '{agent_type:$a,tool_name:"Bash",tool_input:{command:$c},cwd:$d}') ;;
    *)    payload=$(jq -cn --arg a "$agent" --arg t "$tool" --arg p "$arg" --arg d "$cwd" '{agent_type:$a,tool_name:$t,tool_input:{file_path:$p},cwd:$d}') ;;
  esac
  (cd "$cwd" && CLAUDE_PROJECT_DIR="$cwd" "$shell" "$guard" <<<"$payload" 2>/dev/null)
}
check() {   # check allow|deny AGENT TOOL ARG [CWD]
  local want=$1 code expect; shift
  run "$@"; code=$?
  if [ "$want" = allow ]; then expect=0; else expect=2; fi
  if [ "$code" -eq "$expect" ]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL  want %-5s got %s  [%s] %s: %s\n' "$want" "$code" "$1" "$2" "$3"
  fi
}
allow() { local a=$1; shift; check allow "$a" Bash "$@"; }
deny()  { local a=$1; shift; check deny  "$a" Bash "$@"; }
allow_write() { check allow "$1" Write "$2"; }
deny_write()  { check deny  "$1" Write "$2"; }
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }

# --- the shared word splitter has not drifted from tdd-team's guard ---------------
fn() { sed -n '/^split() {$/,/^}$/p' "$1"; }
if [ -n "$(fn "$repo/plugins/tdd-team/scripts/guard.sh")" ] && \
   [ "$(fn "$repo/plugins/tdd-team/scripts/guard.sh")" = "$(fn "$repo/plugins/reviewer-team/lib/shell-words.sh")" ]; then ok
else ko "lib/shell-words.sh split() differs from tdd-team's guard"; fi

# --- scope: only reviewer-team agents ------------------------------------------------
allow ''                          'rm -rf /'
allow 'other-plugin:helper'       'rm -rf /'
allow 'tdd-team:verifier'         'rm -rf /'          # tdd-team's own guard handles its agents
allow 'tdd-team:pr-scout'         'rm -rf /'          # another plugin's agent with one of our names
allow 'reviewer-team:unknown'     'rm -rf /'          # no such role: not ours to judge
deny  'reviewer-team:pr-scout'    'rm -rf /'
deny  'pr-scout'                  'rm -rf /'          # bare name, as in a --agent main session
allow 'reviewer-team:pr-scout'    'review-gh prs'
allow 'pr-scout'                  'review-gh prs'
check allow reviewer-team:pr-scout Read "$proj/src/a.ts"
check allow reviewer-team:pr-scout Glob 'src/*'
check deny  reviewer-team:pr-scout Bash 'review-gh prs' "$tmp"   # no git repository there

# --- the Bash sandbox ------------------------------------------------------------------
sandbox() {   # sandbox allow|deny AGENT FLAG COMMAND
  local want=$1 agent=$2 flag=$3 c=$4 payload code expect=2
  payload=$(jq -cn --arg a "$agent" --arg c "$c" --arg d "$proj" --argjson f "$flag" \
    '{agent_type:$a,tool_name:"Bash",tool_input:{command:$c,dangerouslyDisableSandbox:$f},cwd:$d}')
  (cd "$proj" && CLAUDE_PROJECT_DIR="$proj" "$shell" "$guard" <<<"$payload" 2>/dev/null); code=$?
  [ "$want" = allow ] && expect=0
  if [ "$code" -eq "$expect" ]; then ok; else ko "sandbox=$flag [$agent] $c: got $code"; fi
}
sandbox deny  reviewer-team:validator true    'review-run 12 test'
sandbox deny  reviewer-team:validator '"yes"' 'review-run 12 test'
sandbox allow reviewer-team:validator false   'review-run 12 test'
sandbox allow reviewer-team:validator null    'review-run 12 test'

# --- shell syntax: anything the shell would interpret is refused ----------------------
s=reviewer-team:pr-scout
for c in 'review-gh prs; rm -rf x' 'review-gh prs && rm x' 'review-gh prs | head' 'review-gh prs > out' \
         'review-gh pr $(id)' 'review-gh pr `id`' 'review-gh pr $N' 'review-gh pr *' 'review-gh pr "a\b"' \
         'FOO=1 review-gh prs' 'review-gh prs &' '(review-gh prs)' "review-gh prs"$'\n'"rm x" '' '   ' \
         "review-gh pr 'unterminated"; do
  deny $s "$c"
done

# --- roles with no commands at all ---------------------------------------------------
for r in review-lead correctness-auditor test-auditor security-auditor conventions-auditor; do
  deny "reviewer-team:$r" 'review-gh prs'
  deny "reviewer-team:$r" 'git status'
  deny_write "reviewer-team:$r" "$gitdir/reviewer-team/pr-12/review.json"
done

# --- pr-scout: reads GitHub through review-gh only -------------------------------------
allow $s 'review-gh pr 12'
allow $s 'review-gh threads 12'
allow $s 'review-merge mode'
for c in 'review-gh' 'review-gh prs 12' 'review-gh pr' 'review-gh pr 12 13' 'review-gh pr -12' 'review-gh pr 1x' \
         'review-gh pr 0x1' 'review-gh threads' 'review-gh review 12' 'review-gh verdict 12 success ok' \
         'review-gh label 12 add ready-to-merge' 'review-gh resolve PRRT_abc' 'review-gh bogus' \
         'gh pr list' 'gh api repos/o/r/pulls' 'git status' 'git log' 'review-workspace list' 'review-run 12 test' \
         'cat .git/config' 'ls' 'find . -name x' '/usr/local/bin/review-gh prs' './review-gh prs' 'bash -c "review-gh prs"' \
         'env review-gh prs' 'review-merge 12' 'review-merge mode 12' 'review-merge'; do
  deny $s "$c"
done
deny_write $s "$gitdir/reviewer-team/pr-12/review.json"

# --- workspace-preparer ------------------------------------------------------------------
w=reviewer-team:workspace-preparer
allow $w "review-workspace prepare 12 $sha"
allow $w 'review-workspace remove 12'
allow $w 'review-workspace list'
for c in 'review-workspace' "review-workspace prepare 12" "review-workspace prepare 12 0123456" \
         "review-workspace prepare 12 ${sha}0" "review-workspace prepare 12 ${sha%?}g" "review-workspace prepare x $sha" \
         "review-workspace prepare 12 $sha extra" 'review-workspace remove' 'review-workspace remove 12 13' \
         'review-workspace remove ../12' 'review-workspace list 12' 'review-workspace bogus 12' \
         'git fetch origin pull/12/head' 'git worktree add x' 'review-gh prs' 'review-run 12 test' 'rm -rf .git/reviewer-team'; do
  deny $w "$c"
done
deny_write $w "$gitdir/reviewer-team/pr-12/review.json"

# --- validator: the project's gates through review-run --------------------------------------
v=reviewer-team:validator
for k in install test coverage lint format_check release-dry-run check-title mutation; do allow $v "review-run 12 $k"; done
allow $v 'review-run 12 mutation src/a.ts src/menu/b.ts'
allow $v 'review-run 12 mutation src/a.ts,src/b.ts'
for c in 'review-run' 'review-run 12' 'review-run x test' 'review-run 12 deps_add' 'review-run 12 format' \
         'review-run 12 test --watch' 'review-run 12 lint --fix' 'review-run 12 coverage src/a.ts' \
         'review-run 12 mutation /etc/passwd' 'review-run 12 mutation ../x.ts' 'review-run 12 mutation src/../../x' \
         'review-run 12 mutation --since' 'review-run 12 mutation -r' 'review-run 12 bogus' \
         'bun test' 'bunx tsc --noEmit' 'cd .git/reviewer-team/pr-12/wt && bun test' 'tdd-release --dry-run' \
         'review-gh prs' 'review-workspace list'; do
  deny $v "$c"
done
deny_write $v "$gitdir/reviewer-team/pr-12/review.json"
deny_write $v "$proj/src/a.ts"

# --- pr-commenter: the only writer, to GitHub and to its review file ------------------------
p=reviewer-team:pr-commenter
allow $p 'review-gh review 12'
allow $p 'review-gh pr 12'
allow $p 'review-gh threads 12'
allow $p 'review-gh resolve PRRT_kwDOabc-12_x'
for st in success failure pending; do allow $p "review-gh verdict 12 $st 'Validated: 3 corrections open'"; done
for l in ready-to-merge needs-cedric reviewer:changes reviewer:questions; do
  allow $p "review-gh label 12 add $l"
  allow $p "review-gh label 12 remove $l"
done
for c in 'review-gh review' 'review-gh review 12 file.json' 'review-gh resolve' 'review-gh resolve abc' \
         'review-gh resolve PRRT_a b' 'review-gh resolve PRRT_' 'review-gh verdict 12 error x' 'review-gh verdict 12 success' \
         'review-gh verdict x success ok' 'review-gh verdict 12 success a b' 'review-gh label 12 add hold' \
         'review-gh label 12 add' 'review-gh label 12 toggle needs-cedric' 'review-gh label 12 add ready-to-merge x' \
         'review-gh prs' 'gh pr merge 12 --squash' 'gh pr review 12 --approve' 'gh api -X POST repos/o/r/statuses/x' \
         'git push origin HEAD' 'review-run 12 test' 'review-workspace remove 12'; do
  deny $p "$c"
done
allow_write $p "$gitdir/reviewer-team/pr-12/review.json"
check allow $p Edit "$gitdir/reviewer-team/pr-12/review.json"
for f in "$gitdir/reviewer-team/pr-12/review.md" "$gitdir/reviewer-team/pr-12/pr.json" "$gitdir/reviewer-team/review.json" \
         "$gitdir/reviewer-team/pr-x/review.json" "$gitdir/reviewer-team/pr-12/wt/review.json" \
         "$gitdir/reviewer-team/pr-12/../pr-12/review.json" "$gitdir/reviewer-team/pr-99/review.json" \
         "$gitdir/reviewer-team/pr-7/review.json" "$gitdir/reviewer-team/pr-13/review.json" \
         "$proj/src/a.ts" "$proj/.claude/paths.json" "$gitdir/config" '/tmp/review.json' \
         'review.json' ".git/reviewer-team/pr-12/review.json"; do
  deny_write $p "$f"
done

# --- merger: review-merge N, and nothing else ----------------------------------------------------
m=reviewer-team:merger
allow $m 'review-merge 12'
allow merger 'review-merge 7'
for c in 'review-merge' 'review-merge mode' 'review-merge 12 13' 'review-merge x' 'review-merge 0' 'review-merge -1' \
         'review-merge 12 --admin' "review-merge '12'x" 'gh pr merge 12 --squash' 'gh pr merge 12 --admin' \
         "gh pr merge 12 --squash --match-head-commit $sha" 'gh pr merge 12 --auto' 'gh api -X PUT repos/o/r/pulls/12/merge' \
         'git push origin HEAD:main' 'git merge feat/x' 'review-gh pr 12' 'review-gh label 12 add ready-to-merge' \
         'review-workspace remove 12' 'review-run 12 test' 'touch .git/reviewer-team/STOP' 'rm .git/reviewer-team/STOP'; do
  deny $m "$c"
done
deny_write $m "$gitdir/reviewer-team/pr-12/review.json"
deny_write $m "$gitdir/reviewer-team/merges.jsonl"
deny_write $m "$gitdir/reviewer-team/STOP"
# no other role may merge
for r in review-lead pr-scout workspace-preparer validator correctness-auditor test-auditor security-auditor \
         conventions-auditor pr-commenter; do
  deny "reviewer-team:$r" 'review-merge 12'
done
# the loop's opt-in lives in the environment: no role may change it, or start or install the loop
deny $m 'REVIEWER_TEAM_LOOP= review-merge 12'
deny $m 'env -u REVIEWER_TEAM_LOOP review-merge 12'
deny $m 'unset REVIEWER_TEAM_LOOP; review-merge 12'
for r in review-lead pr-scout workspace-preparer validator correctness-auditor test-auditor security-auditor \
         conventions-auditor pr-commenter merger; do
  for c in 'review-loop run .' 'review-loop install .' 'review-loop uninstall' 'launchctl bootout gui/501/local.reviewer-team.loop'; do
    deny "reviewer-team:$r" "$c"
  done
done

# --- every refusal lands in the run log; logging never changes the decision ------------------
payload=$(jq -cn --arg d "$proj" '{session_id:"g-1",agent_id:"a1",agent_type:"reviewer-team:validator",hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:"rm -rf src"},cwd:$d}')
(cd "$proj" && CLAUDE_PROJECT_DIR="$proj" "$shell" "$guard" <<<"$payload" >/dev/null 2>"$tmp/err"); code=$?
if [ "$code" -eq 2 ]; then ok; else ko "refusal exit $code"; fi
logged=$(cat "$gitdir/reviewer-team/runs/g-1/events.jsonl" 2>/dev/null)
if [ "$(jq -r '[.event, .role, .tool] | join(" ")' <<<"$logged")" = 'refusal validator Bash' ]; then ok; else ko "refusal not logged: $logged"; fi
if [ "$(jq -r .reason <<<"$logged")" = "$(sed 's/^reviewer-team guard (validator): //' "$tmp/err")" ]; then ok; else ko "logged reason differs: $logged / $(cat "$tmp/err")"; fi

echo "reviewer guard tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
