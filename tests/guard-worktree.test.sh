#!/usr/bin/env bash
# Tests for the guard in a linked worktree (campaign units), its corrected commands, the files it lets an agent
# read outside the project, drop-file, and the stop after a repeated refusal.
# Usage: tests/guard-worktree.test.sh [bash-binary]
# shellcheck disable=SC2015,SC2016,SC2181  # ok||ko checks, literal $ in commands, exit codes read after $( )
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
shell=${1:-bash}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/guard-wt-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home"
mkdir -p "$HOME"

pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
has() { case "$2" in *"$1"*) ok ;; *) ko "$3: lacks '$1' in: $2" ;; esac; }
hasnt() { case "$2" in *"$1"*) ko "$3: has '$1' in: $2" ;; *) ok ;; esac; }
is() { [ "$2" = "$1" ] && ok || ko "$3: want '$1', got '$2'"; }

# the plugin in a folder with a space, as the desktop app installs it
mkdir -p "$tmp/App Support/plugin"
cp -R "$repo/plugins/tdd-team/." "$tmp/App Support/plugin/"
T="$tmp/App Support/plugin/scripts"

# --- fixture: a main checkout and an app-style worktree inside it -----------------------------------------
main="$tmp/proj"
git init -q -b main "$main"
mkdir -p "$main/.claude" "$main/src" "$main/test"
cat >"$main/.claude/paths.json" <<'J'
{"stack": "swift", "src": ["src/*"], "test": ["test/*"], "docs": ["README.md"], "version": [], "notes": [],
 "commands": {"test": "swift test", "lint": "swiftlint lint"}}
J
echo a >"$main/src/a.swift"; echo t >"$main/test/old.swift"; echo k >"$main/test/kept.swift"
git -C "$main" add -A && git -C "$main" commit -qm init
wt="$main/.claude/worktrees/unit one"
git -C "$main" worktree add -q -b feat/1-x "$wt"
mkdir -p "$tmp/other/src"; git init -q -b feat/z "$tmp/other"

SID=sess-1 AID=agent-1
hook() {   # hook ROLE TOOL ARG [CWD] → stdout and stderr of the guard; its exit code
  local key=command
  [ "$2" = Bash ] || key=file_path
  jq -cn --arg a "tdd-team:$1" --arg t "$2" --arg k "$key" --arg v "$3" --arg d "${4:-$wt}" --arg s "$SID" --arg i "$AID" \
    --arg tr "$HOME/.claude/projects/p/$SID.jsonl" \
    '{session_id: $s, agent_id: $i, agent_type: $a, tool_name: $t, tool_input: {($k): $v}, cwd: $d, transcript_path: $tr}' \
    | (cd "${4:-$wt}" 2>/dev/null || :; CLAUDE_PROJECT_DIR="${PD:-$main}" "$shell" "$T/guard.sh" 2>&1)
}
n=0
fresh() { n=$((n + 1)); AID="agent-$n" SID="sess-$n"; }   # a new agent in a new session: no refusal carries over
allow() { fresh; local o; o=$(hook "$@"); is 0 $? "allow [$1] $2 $3 ($o)"; is '' "$o" "silent [$1] $3"; }
deny() { fresh; out=$(hook "$@"); is 2 $? "deny [$1] $2 $3 ($out)"; }

# --- the root is the unit's worktree ----------------------------------------------------------------------
allow test-writer Write "$wt/test/new.swift"
allow implementer Write "$wt/src/new.swift"
allow implementer Write "$wt/src/deep/new.swift" "$wt/src"
allow verifier Bash 'swift test'
allow verifier Bash "find \"$wt/src\" -name '*.swift'"
deny test-writer Write "$wt/src/a.swift";          has 'test files only' "$out" 'role rules still hold'
deny test-writer Write "$main/test/new.swift";     has 'outside the project' "$out" 'never the main checkout'
deny test-writer Write "$tmp/other/test/x.swift"
deny implementer Write "$wt/.claude/paths.json";   has 'protected path' "$out" 'the worktree settings are protected'
deny implementer Write "$wt/.git"
deny implementer Bash "find $main/src -name x"
deny test-writer Write "$main/test/new.swift" "$main"; has 'default branch' "$out" 'the main checkout keeps its own rules'
deny test-writer Write "$wt/test/new.swift" "$main";   has 'protected path' "$out" 'from the main checkout a worktree is protected'
deny implementer Write "$tmp/other/src/x.swift" "$tmp/other"   # another repository never becomes the root
git -C "$main" worktree add -q -b feat/2-y "$tmp/beside"
allow implementer Write "$tmp/beside/src/x.swift" "$tmp/beside"
deny implementer Write "$wt/src/x.swift" "$tmp/beside"         # one unit cannot write in another's
# the gate's logs are in the main checkout's git folder. One can be too large to read whole, so searching it is fine
gates="$main/.git/tdd-team/gates"; mkdir -p "$gates/feat-1-x/tests"; echo error: >"$gates/feat-1-x/tests/suite-core.log"
ln -s /etc/passwd "$gates/feat-1-x/link.log"; ln -s /etc "$gates/out"
allow test-writer Bash "grep -nE '✘|error:' $gates/feat-1-x/tests/suite-core.log"
allow test-reviewer Bash "grep -rn -e error $gates/feat-1-x/tests"
for f in feat-1-x/link.log out/passwd ../../config feat-1-x/../../../HEAD; do deny test-writer Bash "grep -n x $gates/$f"; done
deny test-writer Bash "grep -n x $main/.git/config"
# a session started above the repository
PD="$tmp" allow campaign-planner Bash 'git log --oneline' "$main"
PD="$tmp" deny campaign-planner Bash 'git log --oneline' "$tmp"
has "$tmp" "$out" 'names the folder'; has 'inside the repository' "$out" 'says where to start'
# settings that were never committed
git -C "$main" worktree add -q -b feat/3-z "$tmp/bare"; rm -rf "$tmp/bare/.claude"
deny implementer Write "$tmp/bare/src/x.swift" "$tmp/bare"; has 'commit .claude/paths.json' "$out" 'missing settings: the fix'
# the run log names the unit's branch
fresh; hook test-writer Write "$wt/src/a.swift" >/dev/null
ev="$(git -C "$wt" rev-parse --absolute-git-dir)/tdd-team/runs/$SID/events.jsonl"
is feat/1-x "$(jq -r .branch "$ev" 2>/dev/null)" 'refusals are logged on the unit branch'

# --- the corrected command --------------------------------------------------------------------------------
allow implementer Bash "\"$T/test-select\""
want="\"$T/test-select\" --base main"
allow implementer Bash "${T// /\\ }/test-select --base main"   # "\ " for a space is the same word to the shell
allow implementer Bash "${T// /\\ }/drop-file src/a.swift"
deny implementer Bash "${T// /\\ }/drop-file test/old.swift"; hasnt 'one quoted word' "$out" 'and meets every rule'
for c in "$T/test-select --base main" '"${CLAUDE_PLUGIN_ROOT}/scripts/test-select" --base main' '$CLAUDE_PLUGIN_ROOT/scripts/test-select --base main'; do
  deny implementer Bash "$c"
  has "$want" "$out" "prints the corrected command for $c"
done
deny implementer Bash "$T/nosuch x"
deny implementer Bash "$T/test-select; rm x"
case "$out" in *'"; rm'*|*'test-select"; '*) ko 'suggests a chained command' ;; *) ok ;; esac

# --- reading outside the project: only this session's output and this project's results -------------------
mkdir -p "$tmp/claude-501/-p/sess-own/tasks" "$tmp/claude-501/-p/sess-else/tasks" "$HOME/.claude/projects/p/sess-own/tool-results"
for f in "$tmp/claude-501/-p/sess-own/tasks/b1.output" "$tmp/claude-501/-p/sess-else/tasks/b1.output" "$HOME/.claude/projects/p/sess-own/tool-results/b.txt"; do echo x >"$f"; done
as_own() { SID=sess-own; n=$((n + 1)); AID="agent-$n"; rm -rf "$(git -C "$wt" rev-parse --absolute-git-dir)/tdd-team/runs/sess-own"; out=$(hook "$@"); }
as_own verifier Bash "\"$T/wait-result\" $tmp/claude-501/-p/sess-own/tasks/b1.output 9"; is 0 $? "own output: wait-result ($out)"
as_own verifier Bash "grep -n x $tmp/claude-501/-p/sess-own/tasks/b1.output"; is 0 $? "own output: grep ($out)"
as_own verifier Bash "grep -n x $HOME/.claude/projects/p/sess-own/tool-results/b.txt"; is 0 $? "own saved result: grep ($out)"
as_own verifier Bash "grep -n x $tmp/claude-501/-p/sess-else/tasks/b1.output"; is 2 $? 'another session output'
as_own verifier Bash "grep -n x $tmp/claude-501/-p/sess-own/tasks/../../sess-else/tasks/b1.output"; is 2 $? 'no way round with ..'
as_own verifier Bash "grep -rn x $tmp/claude-501"; is 2 $? 'not the whole folder'
dd="$HOME/Library/Developer/Xcode/DerivedData"
derived() { mkdir -p "$dd/$1/Logs/Test/r.xcresult"; printf '<plist><dict>\n\t<key>WorkspacePath</key>\n\t<string>%s</string>\n</dict></plist>\n' "$2" >"$dd/$1/info.plist"; }
derived App-abc "$wt/App.xcodeproj"; derived App-main "$main/App.xcodeproj"; derived Else-abc "$tmp/other/E.xcodeproj"
allow verifier Bash "find $dd/App-abc/Logs/Test -name '*.xcresult'"
allow verifier Bash "ls -t $dd/App-abc/Logs/Test"
allow verifier Bash "xcrun xcresulttool get test-results summary --path $dd/App-abc/Logs/Test/r.xcresult"
allow verifier Bash "\"$T/diff-coverage\" --xcresult $dd/App-abc/Logs/Test/r.xcresult"
deny verifier Bash "ls $dd/Else-abc/Logs/Test"
deny verifier Bash "ls $dd/App-main/Logs/Test"
deny verifier Bash "ls $dd"
deny verifier Bash "\"$T/diff-coverage\" --xcresult $dd/Else-abc/Logs/Test/r.xcresult"
deny verifier Bash "xcrun xcresulttool get test-results summary --path $dd/App-abc/../Else-abc/Logs/Test/r.xcresult"

# --- drop-file: delete one replaced file ------------------------------------------------------------------
allow test-writer Bash "\"$T/drop-file\" test/old.swift"
allow implementer Bash "\"$T/drop-file\" src/a.swift"
deny implementer Bash "\"$T/drop-file\" test/old.swift"
deny test-writer Bash "\"$T/drop-file\" src/a.swift"
deny verifier Bash "\"$T/drop-file\" test/old.swift"
deny committer Bash "\"$T/drop-file\" test/old.swift"
deny test-writer Bash "\"$T/drop-file\" test/old.swift test/kept.swift"
deny test-writer Bash "\"$T/drop-file\" ../../../test/old.swift"
deny test-writer Bash "\"$T/drop-file\" $main/test/old.swift"
deny test-writer Bash "\"$T/drop-file\" -r"
deny test-writer Bash "\"$T/drop-file\" test"
deny test-writer Bash "\"$T/drop-file\" test/old.swift" "$main"          # the default branch
for c in 'rm test/old.swift' 'git rm test/old.swift' 'git clean -f'; do deny test-writer Bash "$c"; has 'drop-file' "$out" "names the way to delete ($c)"; done
drop() { (cd "${2:-$wt}" && "$shell" "$T/drop-file" "$1" 2>&1); }
out=$(drop test/old.swift); is 0 $? "drops an unchanged tracked file ($out)"; [ ! -e "$wt/test/old.swift" ] && ok || ko 'old.swift is still there'
[ -e "$main/test/old.swift" ] && ok || ko 'the main checkout lost its file'
echo changed >>"$wt/test/kept.swift"
out=$(drop test/kept.swift); is 1 $? 'keeps a file with uncommitted changes'; has 'uncommitted' "$out" 'says why'
echo mine >"$wt/test/mine.swift"
out=$(drop test/mine.swift); is 1 $? 'keeps an untracked file nobody recorded'; [ -e "$wt/test/mine.swift" ] && ok || ko 'mine.swift was deleted'
allow test-writer Write "$wt/test/draft.swift"; echo d >"$wt/test/draft.swift"
out=$(drop test/draft.swift); is 0 $? "drops a file an agent created ($out)"
echo again >"$wt/test/draft.swift"; drop test/draft.swift >/dev/null; is 1 $? 'a new file of the same name is not covered by the old record'
allow test-writer Write "$wt/test/mine.swift"   # an agent overwrites a file that was there: not created by it
out=$(drop test/mine.swift); is 1 $? 'an overwritten file was not created by the agent'
ln -s ../src/a.swift "$wt/test/link.swift"; drop test/link.swift >/dev/null; is 1 $? 'no symlinks'
drop test >/dev/null; is 1 $? 'no folders'
drop ../../../../src/a.swift >/dev/null; is 1 $? 'nothing outside'
drop /etc/hosts >/dev/null; is 1 $? 'nothing absolute outside'
(cd "$wt" && "$shell" "$T/drop-file" >/dev/null 2>&1); is 2 $? 'usage'

# --- images: what a test run records may be dropped, and what a Mac test leaves in its own folder may be taken ----------------
png() { mkdir -p "${1%/*}"; printf '\211PNG\r\n\032\n%s' "${2:-x}" >"$1"; }
tdd="$(git -C "$wt" rev-parse --absolute-git-dir)/tdd-team" snaps="$HOME/Library/Containers/com.example.App/Data/tmp/Snap shots"
S=test/__Snapshots__/CardTests; png "$wt/$S/before.png"; png "$snaps/early.png"; png "$snaps/home.png" old
take() { (cd "$wt" && "$shell" "$T/take-reference" "$@" 2>&1); }
out=$(take); is 1 $? 'no test run yet'; has 'record first' "$out" 'says so'
touch -t 202001010000 "$snaps/early.png" "$snaps/home.png"
allow test-writer Bash "\"$T/gate\" tests"; [ -f "$tdd/test-run" ] && ok || ko 'the start of the run is noted'
touch -t 202101010000 "$tdd/test-run"
png "$wt/$S/recorded.png"
allow test-writer Bash "\"$T/drop-file\" $S/recorded.png"; out=$(drop "$S/recorded.png"); is 0 $? "an image the run recorded: $out"
allow test-writer Bash "\"$T/drop-file\" $S/before.png"; out=$(drop "$S/before.png"); is 1 $? "one that was there before: $out"
printf '*.failed.png\n' >>"$main/.git/info/exclude"; png "$wt/$S/home.failed.png"; png "$wt/test/other.failed.png"
allow test-writer Bash "\"$T/drop-file\" $S/home.failed.png"; out=$(drop "$S/home.failed.png"); is 0 $? "what a failed comparison left, which git ignores: $out"
drop test/other.failed.png >/dev/null; is 1 $? 'an ignored file anywhere else stays'
out=$(take); is 1 $? "no folder named: $out"; has snapshot_output "$out" 'names the setting'
cp "$wt/.claude/paths.json" "$tmp/paths.kept"
jq '.snapshot_output = ["~/Library/Containers/com.example.App/Data/tmp/Snap shots"]' "$tmp/paths.kept" >"$wt/.claude/paths.json"
png "$snaps/home.png" one; png "$snaps/home.failed.png"; echo text >"$snaps/text.png"; ln -s home.png "$snaps/link.png"
is "$snaps/home.png" "$(take)" 'lists what the last run left: no old one, no failed one, no link, nothing that is no image'
allow test-writer Bash "\"$T/take-reference\""
allow test-writer Bash "\"$T/take-reference\" $S/home.png"
allow test-writer Bash "${T// /\\ }/take-reference $S/home.png"
for a in implementer refactorer test-reviewer verifier committer orchestrator; do deny $a Bash "\"$T/take-reference\" $S/home.png"; done
for x in 'src/__Snapshots__/home.png' 'test/home.png' "$S/home.swift" "$S/../../../src/__Snapshots__/home.png" "$main/$S/home.png" "$S/home.png $S/b.png" -r; do deny test-writer Bash "\"$T/take-reference\" $x"; done
deny test-writer Bash "cp \"$snaps/home.png\" $S/home.png"
out=$(take "$S/home.png"); is 0 $? "takes it: $out"; has 'new ' "$out" 'says it is new'; cmp -s "$snaps/home.png" "$wt/$S/home.png" && ok || ko 'the same image'
out=$(take "$S/home.png"); is 1 $? "the script alone never writes over an untracked file: $out"
allow test-writer Bash "\"$T/take-reference\" $S/home.png"   # the guard records it as made here
png "$snaps/home.png" two; out=$(take "$S/home.png"); is 0 $? "again: $out"; has replaced "$out" 'a new version'
has 'same image' "$(take "$S/home.png")" 'the same one is said'
png "$snaps/before.png"; out=$(take "$S/before.png"); is 1 $? "over a file the person has: $out"
for x in early link text home.failed nope; do out=$(take "$S/$x.png"); is 1 $? "not $x.png: $out"; [ ! -e "$wt/$S/$x.png" ] && ok || ko "$x.png was copied"; done
mkdir -p "$wt/src/__Snapshots__"; ln -s ../../src/__Snapshots__ "$wt/test/__Snapshots__/away"; out=$(take test/__Snapshots__/away/home.png); is 1 $? "not through a link: $out"
for x in ../x/__Snapshots__/home.png test/none/__Snapshots__/home.png /etc/__Snapshots__/home.png; do take "$x" >/dev/null; is 1 $? "nowhere else: $x"; done
allow test-writer Bash "\"$T/drop-file\" $S/home.png"; out=$(drop "$S/home.png"); is 0 $? "and it can be dropped: $out"
rm "$wt/test/__Snapshots__/away" "$wt/$S/before.png"; cp "$tmp/paths.kept" "$wt/.claude/paths.json"

# --- the second refusal of the same rule stops the agent --------------------------------------------------
# calls sent together are one try: the agent had not read the first refusal yet. later() makes the first ones old.
later() { local f; for f in "$(git -C "$wt" rev-parse --absolute-git-dir)"/tdd-team/runs/*/events.jsonl; do jq -c '.t -= 60' "$f" >"$tmp/ev" && cp "$tmp/ev" "$f"; done; }
fresh
hook verifier Bash 'npm install a' >/dev/null; out=$(hook verifier Bash 'npm install b'); is 2 $? 'sent together: refused, not stopped'
later; out=$(hook verifier Bash 'npm install c'); is false "$(jq -r .continue <<<"$out" 2>/dev/null)" 'after it read them: stopped'
# git told to work in the folder it is in already
fresh
for x in 'rev-parse HEAD' 'status --porcelain'; do hook verifier Bash "git -C '$wt' $x" >/dev/null; is 0 $? "git -C this worktree $x"; done
for x in "git -C $main status" "git -C '$wt/src' status" "git -C .. status" "git -C '$wt' -c a.b=c status" "git -C '$wt' push origin main" "git -C '$wt'" "git --git-dir='$wt' status"; do fresh; hook verifier Bash "$x" >/dev/null; is 2 $? "still refused: $x"; done
fresh
out=$(hook test-writer Bash 'rm a.swift'); is 2 $? 'first refusal: the agent may correct itself'; later
out=$(hook test-writer Bash 'rm b.swift'); is 0 $? 'second: answered in JSON'
is deny "$(jq -r .hookSpecificOutput.permissionDecision <<<"$out")" 'still refused'
is false "$(jq -r .continue <<<"$out")" 'and the agent ends'
r=$(jq -r .stopReason <<<"$out"); has 'rm b.swift' "$r" 'names the command'; has 'Rule:' "$r" 'the rule'; has 'Fix:' "$r" 'the fix'
is "$r" "$(jq -r .hookSpecificOutput.permissionDecisionReason <<<"$out")" 'the agent reads the same text'
fresh
hook test-writer Bash 'rm a.swift' >/dev/null; later
out=$(hook test-writer Write "$wt/src/a.swift"); is 2 $? 'another rule counts apart'
AID=other-agent
out=$(hook test-writer Bash 'rm c.swift'); is 2 $? 'another agent starts afresh'
later; out=$(AID=third-agent; hook test-writer Bash 'rm a.swift'); is false "$(jq -r .continue <<<"$out" 2>/dev/null)" 'the exact command refused before stops the next agent too'
fresh
hook verifier Bash 'git status | head' >/dev/null; later; out=$(hook verifier Bash 'git log | tail')
is false "$(jq -r .continue <<<"$out" 2>/dev/null)" 'shell syntax twice'

# lint asked of test-writer by mistake: refused each time, but the verifier lints next, so nothing is blocked
state() { jq -r .state "$common/tdd-team/campaigns/lint/u1/status.json" 2>/dev/null; }
common=$(git -C "$main" rev-parse --absolute-git-dir)
mkdir -p "$common/tdd-team/campaigns/lint"
echo '[{"unit": "u1", "branch": "feat/1-x", "state": "running", "issues": [1]}]' >"$common/tdd-team/campaigns/lint/units.json"
fresh
for x in 'swiftlint lint' 'swiftlint --strict' 'swiftlint --strict' 'bunx eslint .'; do
  out=$(hook test-writer Bash "$x"); is 2 $? "test-writer never lints: $x"
  has 'verifier' "$out" "says who lints: $x"; has 'not a blocker' "$out" "and to carry on: $x"
  case "$out" in *'report BLOCKED'*|*continue*) ko "a lint refusal stopped the agent: $x" ;; *) ok ;; esac
  later
done
AID=next-agent; out=$(hook test-writer Bash 'swiftlint --strict'); is 2 $? 'nor does it stop the next test-writer'
is '' "$(state)" 'the unit is not marked blocked'
is 5 "$(cat "$(git -C "$wt" rev-parse --absolute-git-dir)/tdd-team/runs/$SID/events.jsonl" | jq -s 'map(select(.event == "refusal")) | length')" 'every lint refusal is still in the run report'
# a plugin script whose path is only misspelled: the refusal gives the right call, so repeating the slip blocks nothing
fresh
for x in "$T/settings show" "$T/settings show" '${CLAUDE_PLUGIN_ROOT}/scripts/settings show' 'settings show' 'settings show'; do
  out=$(hook verifier Bash "$x"); is 2 $? "refused, never stopped: $x"
  has "\"$T/settings\"" "$out" "gives the path to use: $x"
  later
done
AID=next-agent; out=$(hook verifier Bash "$T/settings show"); is 2 $? 'nor does it stop the next verifier'; later
is '' "$(state)" 'a misspelled path leaves the unit running'
hook verifier Bash "\"$T/settings\" show" >/dev/null; is 0 $? 'the call it gave runs'
hook verifier Bash "$T/drop-file test/old.swift" >/dev/null; later
hook verifier Bash "\"$T/drop-file\" test/old.swift" >/dev/null; is 2 $? 'the right spelling still meets every rule'; later
out=$(hook verifier Bash "\"$T/drop-file\" test/old.swift"); is false "$(jq -r .continue <<<"$out" 2>/dev/null)" 'and breaking that rule twice stops the agent'
is blocked "$(state)" 'and blocks the unit'; rm "$common/tdd-team/campaigns/lint/u1/status.json"
fresh
hook verifier Bash "$tmp/other/settings show" >/dev/null; later; out=$(hook verifier Bash "$tmp/other/settings show")
is false "$(jq -r .continue <<<"$out" 2>/dev/null)" 'a script of the same name from another folder is not a spelling slip'
rm -f "$common/tdd-team/campaigns/lint/u1/status.json"
fresh
hook test-writer Bash 'npm install a' >/dev/null; later; out=$(hook test-writer Bash 'npm install b')
is false "$(jq -r .continue <<<"$out" 2>/dev/null)" 'any other repeated refusal still stops test-writer'
is blocked "$(state)" 'and marks the unit blocked'
allow implementer Bash 'swiftlint lint'
allow verifier Bash 'swiftlint lint'

# --- commands that only read: refused with the tool to use instead, and nothing is blocked ------------------
rm -f "$common/tdd-team/campaigns/lint/u1/status.json"
stopped() { [ "$(jq -r .continue <<<"$out" 2>/dev/null)" = false ]; }
bg="/private/tmp/claude-501/-p/SID/tasks/b1.output"
fresh; bg=${bg/SID/$SID}
for x in "tail -n 12 $bg" "tail -n 12 $bg" "head -5 src/a.swift" "cat src/a.swift" "cat '$wt/src/a.swift'" 'wc -l src/a.swift' 'stat src/a.swift' \
  "sed -n '1,20p' src/a.swift"; do
  out=$(hook verifier Bash "$x"); is 2 $? "refused, never stopped: $x"
  has 'Read tool' "$out" "names the tool to use: $x"; has 'not a blocker' "$out" "and to carry on: $x"
  later
done
is '' "$(state)" 'a harmless read leaves the unit running'
AID=next-agent; out=$(hook verifier Bash "tail -n 12 $bg"); is 2 $? 'nor does it stop the next verifier'
for x in 'ls --sort=time src' 'grep -P a src/a.swift' 'grep -rahoE a src' 'git grep -n a' 'git ls-files src' 'grep -rn a src --include=*.swift' 'grep "a$" src/a.swift' \
  "find src -name *.swift" 'find src -ls' "find src -name '*.swift' -printf %p"; do
  fresh; hook verifier Bash "$x" >/dev/null; later; out=$(hook verifier Bash "$x"); is 2 $? "an option it may not use, on a search: $x"
  has 'not a blocker' "$out" "and to carry on: $x"
done
# a run's output outside the project: grep may read it, and only the quotes were wrong. The refusal gives the call to run
printf 'Suite "Spec" passed\n' >"$tmp/out"; saved="$HOME/.claude/projects/p"
fresh; mkdir -p "$saved/$SID/tool-results"; cp "$tmp/out" "$saved/$SID/tool-results/b1.txt"; o="$saved/$SID/tool-results/b1.txt"
for i in 1 2 3; do out=$(hook verifier Bash "grep -n -E \"Suite .Spec. passed$\" \"$o\""); is 2 $? "a \$ inside double quotes, time $i"; later; done
fixed=${out#*Run instead: }; fixed=${fixed%. This is not a blocker*}
is "'grep' '-n' '-E' 'Suite .Spec. passed\$' '$o'" "$fixed" 'the corrected call'
hook verifier Bash "$fixed" >/dev/null; is 0 $? 'which runs'; is '1:Suite "Spec" passed' "$(eval "$fixed")" 'and finds the line'
is '' "$(state)" 'a quoting slip leaves the unit running'
fresh; hook simulator-runner Bash 'cat src/a.swift' >/dev/null; later; out=$(hook simulator-runner Bash 'cat src/a.swift'); is 2 $? 'simulator-runner too'
is '' "$(state)" 'none of them blocks the unit'

# what protects something is as strict as before: the second time ends the agent and blocks the unit
for x in 'cat /etc/hosts' 'cat ../../../../src/a.swift' "tail $main/src/a.swift" 'tail /private/tmp/claude-501/-p/another/tasks/b1.output' \
  'wc --files0-from=/etc/hosts' 'cat test/out.swift' 'cat src/a.swift | head' 'cat src/a.swift 2>&1' 'cat src/a.swift > src/b.swift' \
  'tail -n 5 src/a.swift; git push' "sed -i 's/a/b/' src/a.swift" "sed -n 'w src/b.swift' src/a.swift" "sed -n -i '1,2p' src/a.swift" \
  'tee src/a.swift' 'ls --sort=time /etc' 'grep -f /etc/hosts src' 'grep -rf src/a.swift src' 'grep --pager=sh a src' 'grep -P a /etc/hosts' \
  'find src -ls -delete' 'find src -ls -exec rm a' 'find src -delete' 'find src -fprint a' 'find -L src -ls' 'find src -ls -newer /etc/hosts' \
  'git grep -Oless a' 'git grep --open-files-in-pager=sh a' 'grep -R a src' 'cat "$HOME"' 'grep "$(id)" src' 'grep "a\"b" /etc/hosts' 'cat ../*' 'grep "a\"b" src | sh' \
  'git push origin feat/1-x' 'swift test --filter a --package-path /x; ls' '/tmp/cat src/a.swift'; do
  ln -sf /etc/hosts "$wt/test/out.swift"; rm -f "$common/tdd-team/campaigns/lint/u1/status.json"
  fresh; out=$(hook verifier Bash "$x"); is 2 $? "refused: $x"
  case "$out" in *'not a blocker'*) ko "called harmless: $x" ;; *) ok ;; esac
  later; out=$(hook verifier Bash "$x"); stopped && ok || ko "still stops the agent: $x"
  is blocked "$(state)" "and blocks the unit: $x"
done
rm -f "$wt/test/out.swift" "$common/tdd-team/campaigns/lint/u1/status.json"
# a slip does not count toward a real refusal, nor hides one
fresh
hook verifier Bash 'cat src/a.swift' >/dev/null; later; hook verifier Bash 'cat /etc/hosts' >/dev/null; is 2 $? 'a slip before it is not a first refusal'; later
hook verifier Bash 'cat src/a.swift' >/dev/null; later; out=$(hook verifier Bash 'cat /etc/hosts'); stopped && ok || ko 'a slip in between does not reset it'
rm -f "$common/tdd-team/campaigns/lint/u1/status.json"

# a slip repeated without end is a loop: the tenth try ends the agent, whichever slips they were
for kind in 'cat src/a.swift' 'settings show'; do
  fresh
  for i in 1 2 3 4 5 6 7 8 9; do
    out=$(hook verifier Bash "$kind"); is 2 $? "slip $i goes on: $kind"
    later
  done
  is '' "$(state)" "nine slips block nothing: $kind"
  out=$(hook verifier Bash 'wc -l src/a.swift'); stopped && ok || ko "the tenth ends the agent: $kind"
  has '10 harmless slips' "$(jq -r .stopReason <<<"$out")" 'and says why'
  is blocked "$(state)" 'and the unit says so, rather than loop'
  rm -f "$common/tdd-team/campaigns/lint/u1/status.json"
  AID=after-loop; hook verifier Bash "$kind" >/dev/null; is 2 $? 'a new agent starts from none'
done
fresh   # sent together, they are one try
for i in 1 2 3 4 5 6 7 8 9 10 11 12; do hook verifier Bash "cat src/a.swift" >/dev/null; done
log="$(git -C "$wt" rev-parse --absolute-git-dir)/tdd-team/runs/$SID/events.jsonl"
jq -c '.t = 1000000000' "$log" >"$tmp/ev" && cp "$tmp/ev" "$log"
hook verifier Bash 'cat src/a.swift' >/dev/null; is 2 $? 'twelve reads sent together are one slip'
is '' "$(state)" 'and block nothing'

# --- a conflict with the default branch: the rebase waits, the owners solve it, merge-guard goes on ---------
git init -q --bare "$tmp/conf.git"; c="$tmp/conf"
git init -q -b main "$c"; git -C "$c" remote add origin "$tmp/conf.git"
mkdir -p "$c/.claude" "$c/src" "$c/test"; cp "$main/.claude/paths.json" "$c/.claude/"
printf 'one\ntwo\n' >"$c/src/a.swift"; echo t >"$c/test/t.swift"; echo k >"$c/src/kept.swift"
git -C "$c" add -A; git -C "$c" commit -qm init; git -C "$c" push -q origin main
git -C "$c" worktree add -q -b feat/9-c "$tmp/conf-wt"; cw="$tmp/conf-wt"
printf 'one\nmine\n' >"$cw/src/a.swift"; echo mine >"$cw/test/t.swift"; git -C "$cw" commit -qam one
printf 'one\nmine\nmore\n' >"$cw/src/a.swift"; git -C "$cw" commit -qam two
printf 'one\ntheirs\n' >"$c/src/a.swift"; echo theirs >"$c/test/t.swift"; git -C "$c" commit -qam main; git -C "$c" push -q origin main
git -C "$c" fetch -q origin; git -C "$c" remote set-head origin main
PD="$c"
git -C "$cw" rebase origin/main >/dev/null 2>&1; is 1 $? 'the rebase stops on the conflict'
allow implementer Edit "$cw/src/a.swift" "$cw"
allow test-writer Edit "$cw/test/t.swift" "$cw"
deny test-writer Edit "$cw/src/a.swift" "$cw";     has 'only the files in conflict' "$out$(hook implementer Edit "$cw/src/kept.swift" "$cw")" 'another file stays closed'
deny implementer Write "$cw/src/new.swift" "$cw";  has 'src/new.swift' "$out" 'and no new one'
deny merge-guard Bash 'git add src/a.swift' "$cw"; has 'still in conflict: src/a.swift, test/t.swift' "$out" 'nothing is staged with a marker in it'
deny merge-guard Bash 'git -c core.editor=true rebase --continue' "$cw"
printf 'one\nboth\n' >"$cw/src/a.swift"; echo both >"$cw/test/t.swift"
allow merge-guard Bash 'git add src/a.swift test/t.swift' "$cw"; git -C "$cw" add src/a.swift test/t.swift
allow merge-guard Bash 'git -c core.editor=true rebase --continue' "$cw"
deny merge-guard Bash 'git -c core.editor=vi rebase --continue' "$cw"
deny merge-guard Bash 'git -c core.editor=true rebase origin/main' "$cw"
deny implementer Edit "$cw/src/a.swift" "$cw"     # staged, so no longer in conflict
git -C "$cw" -c core.editor=true rebase --continue >/dev/null 2>&1; is 1 $? 'the next commit conflicts too'
allow implementer Edit "$cw/src/a.swift" "$cw"; deny test-writer Edit "$cw/test/t.swift" "$cw"
printf 'one\nboth\nmore\n' >"$cw/src/a.swift"; git -C "$cw" add src/a.swift
git -C "$cw" -c core.editor=true rebase --continue >/dev/null 2>&1; is feat/9-c "$(git -C "$cw" branch --show-current)" 'the branch is whole again'
allow implementer Write "$cw/src/new.swift" "$cw"
git -C "$cw" switch -q --detach; deny implementer Write "$cw/src/new.swift" "$cw"; has 'HEAD is detached' "$out" 'any other detached HEAD stays closed'
git -C "$cw" switch -q feat/9-c
# a pushed branch is merged instead: the same rule
printf 'one\nagain\n' >"$c/src/a.swift"; git -C "$c" commit -qam again; git -C "$c" push -q origin main; git -C "$c" fetch -q origin
git -C "$cw" merge --no-ff origin/main >/dev/null 2>&1; is 1 $? 'the merge stops on the conflict'
allow implementer Edit "$cw/src/a.swift" "$cw"; deny implementer Edit "$cw/src/kept.swift" "$cw"
deny merge-guard Bash 'git commit -a --no-edit' "$cw"
printf 'one\nend\n' >"$cw/src/a.swift"; allow merge-guard Bash 'git commit -a --no-edit' "$cw"
PD=""

echo "guard-worktree tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
