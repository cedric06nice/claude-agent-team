#!/usr/bin/env bash
# Tests for the optional clean-up step ("boy_scout" in paths.json): plugins/tdd-team/scripts/tidy, and the guard
# rules that hold an open clean-up to its limits.
# Usage: tests/tidy.test.sh [bash-binary]
# shellcheck disable=SC2015,SC2181  # ok||ko checks, exit codes read after $( )
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
shell=${1:-bash}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/tidy-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home"
mkdir -p "$HOME" "$tmp/plugin"
cp -R "$repo/plugins/tdd-team/." "$tmp/plugin/"
T="$tmp/plugin/scripts"

pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
has() { case "$2" in *"$1"*) ok ;; *) ko "$3: lacks '$1' in: $2" ;; esac; }
hasnt() { case "$2" in *"$1"*) ko "$3: has '$1' in: $2" ;; *) ok ;; esac; }
is() { [ "$2" = "$1" ] && ok || ko "$3: want '$1', got '$2'"; }

# --- fixture: a branch with one feature commit over older code -------------------------------------------
p="$tmp/proj"
git init -q --bare -b main "$tmp/origin.git"
git clone -q "$tmp/origin.git" "$p" 2>/dev/null
git -C "$p" switch -q -c main 2>/dev/null
mkdir -p "$p/.claude" "$p/src" "$p/test"
settings() {   # settings BOY_SCOUT-JSON
  jq -n --argjson b "$1" '{stack: "typescript", src: ["src/*"], test: ["test/*"], docs: ["README.md"], version: ["src/version.ts"],
    commands: {test: "bun test"}} + (if $b == null then {} else {boy_scout: $b} end)'
}
settings true >"$p/.claude/paths.json"
seq 1 60 | sed 's/^/\/\/ line /' >"$p/src/cart.ts"
for f in other lonely version; do echo "// $f" >"$p/src/$f.ts"; done
echo doc >"$p/README.md"
echo "import '../src/cart'" >"$p/test/cart.test.ts"
echo "import '../src/version'" >"$p/test/version.test.ts"
git -C "$p" add -A && git -C "$p" commit -qm init && git -C "$p" push -q origin main 2>/dev/null
git -C "$p" remote set-head origin main
git -C "$p" switch -q -c feat/1-x
for f in cart lonely version; do echo '// feature' >>"$p/src/$f.ts"; done
echo '// new' >"$p/src/new.ts"; echo "import '../src/new'" >"$p/test/new.test.ts"; echo '// t' >>"$p/test/cart.test.ts"; echo more >>"$p/README.md"
git -C "$p" add -A && git -C "$p" commit -qm feature
base=$(git -C "$p" rev-parse HEAD)
marker="$(git -C "$p" rev-parse --absolute-git-dir)/tdd-team/tidy.json"

tidy() { (cd "${in:-$p}" && "$shell" "$T/tidy" "$@" 2>&1); }
reset() { git -C "$p" switch -q feat/1-x; git -C "$p" reset -q --hard "$base"; git -C "$p" clean -qfd; rm -f "$marker"; }
edit() { sed 's/line 5$/clearer/' "$p/src/cart.ts" >"$tmp/e" && cat "$tmp/e" >"$p/src/cart.ts"; }   # 1 line out, 1 in

# --- off by default --------------------------------------------------------------------------------------
for v in null false; do
  settings "$v" >"$p/.claude/paths.json"; git -C "$p" commit -qam "boy_scout $v"
  out=$(tidy start); is 1 $? "refused with boy_scout $v"; has 'boy_scout' "$out" 'names the setting'
  [ ! -e "$marker" ] && ok || ko "nothing is opened with boy_scout $v"
  reset
done
settings '"yes"' >"$p/.claude/paths.json"
out=$(cd "$p" && "$shell" "$T/settings" check 2>&1); is 1 $? 'only true or false'; has 'boy_scout must be true or false' "$out" 'says so'
reset
echo '{"boy_scout": true}' >"$p/.claude/paths.local.json"
out=$(cd "$p" && "$shell" "$T/settings" check 2>&1); is 1 $? 'one computer cannot turn it on'; has 'only be set in paths.json' "$out" 'it is shared'
reset

# --- start: which files -----------------------------------------------------------------------------------
out=$(tidy start); is 0 $? "start ($out)"
has 'FILE src/cart.ts' "$out" 'a source file the branch changed, with a test'
hasnt 'src/other.ts' "$out" 'not a file the branch left alone'
hasnt 'src/new.ts' "$out" 'not a file the branch added: nothing in it is old'
hasnt 'FILE src/lonely.ts' "$out" 'not a file no test covers'
hasnt 'version.ts' "$out" 'not a version file'
hasnt 'test/' "$out" 'not a test'
hasnt 'README' "$out" 'not a document'
is src/cart.ts "$(jq -r '.files | join(",")' "$marker")" 'recorded'
reset
echo x >>"$p/src/cart.ts"; out=$(tidy start); is 1 $? 'uncommitted work: refused'; has 'commit' "$out" 'says why'; reset
git -C "$p" switch -q main; tidy start >/dev/null; is 1 $? 'never on the default branch'; reset
git -C "$p" switch -q --detach; tidy start >/dev/null; is 1 $? 'never on a detached HEAD'; reset
git -C "$p" push -q origin feat/1-x 2>/dev/null
out=$(tidy start); is 1 $? 'never on a pushed branch'; has 'pushed' "$out" 'says why'
git -C "$p" push -q origin :feat/1-x 2>/dev/null
mv "$tmp/origin.git" "$tmp/away"; tidy start >/dev/null; is 1 $? 'origin out of reach: refused, not guessed'; mv "$tmp/away" "$tmp/origin.git"
git -C "$p" switch -q -c feat/2-none origin/main 2>/dev/null
out=$(tidy start); is 0 $? 'no file to tidy is not an error'; has 'FILES: none' "$out" 'says none'; [ ! -e "$marker" ] && ok || ko 'and opens nothing'
reset

# --- a campaign unit: security units never, a stacked one only its own files --------------------------------
c="$p/.git/tdd-team/campaigns/k"; mkdir -p "$c"
unit() { jq -n --argjson s "$1" --arg o "$2" '[{unit: "u", branch: "feat/1-x", state: "running", security: $s, stacked_on: (if $o == "" then null else $o end)}]' >"$c/units.json"; }
unit true ''; out=$(tidy start); is 1 $? 'a security unit is refused'; has 'security' "$out" 'says why'
echo '// mine' >>"$p/src/other.ts"; echo "import '../src/other'" >"$p/test/other.test.ts"; git -C "$p" add -A; git -C "$p" commit -qm own
unit false "$base"; out=$(tidy start)
has 'FILE src/other.ts' "$out" 'stacked: its own file'; hasnt 'src/cart.ts' "$out" 'stacked: not a file of the unit under it'
rm -rf "$p/.git/tdd-team/campaigns"; reset

# --- check ------------------------------------------------------------------------------------------------
tidy check >/dev/null; is 1 $? 'check without start'
tidy start >/dev/null; tidy check >/dev/null; is 1 $? 'nothing changed yet'
edit; out=$(tidy check); is 0 $? "a small change passes ($out)"; has '2 of 40' "$out" 'counts the lines'
echo x >>"$p/src/other.ts"; out=$(tidy check); is 1 $? 'another file'; has 'src/other.ts' "$out" 'names it'; git -C "$p" checkout -q src/other.ts
echo x >"$p/src/extra.ts"; out=$(tidy check); is 1 $? 'a new file'; has 'src/extra.ts' "$out" 'names the new one'; rm "$p/src/extra.ts"
echo x >>"$p/test/cart.test.ts"; tidy check >/dev/null; is 1 $? 'a test'; git -C "$p" checkout -q test
rm "$p/src/cart.ts"; tidy check >/dev/null; is 1 $? 'a deleted file'; git -C "$p" checkout -q src
sed '1,20s/line/row/' "$p/src/cart.ts" >"$tmp/e"; cat "$tmp/e" >"$p/src/cart.ts"; tidy check >/dev/null; is 0 $? '40 changed lines are the most'
echo more >>"$p/src/cart.ts"; out=$(tidy check); is 1 $? '41 are too many'; has '41' "$out" 'says how many'
reset

# --- drop ------------------------------------------------------------------------------------------------
tidy start >/dev/null; edit; echo keep >"$p/mine.txt"
out=$(tidy drop); is 0 $? 'drop'; [ ! -e "$marker" ] && ok || ko 'drop closes it'
git -C "$p" diff --quiet HEAD && ok || ko 'drop puts the files back'
[ -f "$p/mine.txt" ] && ok || ko 'drop leaves other files alone'
has clearer "$(cat "${marker%.json}-dropped.patch")" 'what was dropped is kept as a patch'
reset
tidy start >/dev/null; git -C "$p" commit -q --allow-empty -m next; edit
tidy drop >/dev/null; is 0 $? 'drop after HEAD moved'; git -C "$p" diff --quiet HEAD && ko 'work of a later step was undone' || ok
reset
for a in '' 'start x' 'other'; do
  # shellcheck disable=SC2086
  tidy $a >/dev/null; is 2 $? "usage: '$a'"
done

# --- the guard -------------------------------------------------------------------------------------------
n=0
hook() {   # hook ROLE TOOL ARG
  local key=command; [ "$2" = Bash ] || key=file_path
  jq -cn --arg a "tdd-team:$1" --arg t "$2" --arg k "$key" --arg v "$3" --arg d "$p" --arg i "a$n" \
    '{session_id: $i, agent_id: $i, agent_type: $a, tool_name: $t, tool_input: {($k): $v}, cwd: $d}' \
    | (cd "$p" && CLAUDE_PROJECT_DIR="$p" "$shell" "$T/guard.sh" 2>&1)
}
allow() { local o; n=$((n + 1)); o=$(hook "$@"); is 0 $? "allow [$1] $3 ($o)"; }
deny() { n=$((n + 1)); out=$(hook "$@"); is 2 $? "deny [$1] $3 ($out)"; }
good='♻️ refactor(cart): tidy an old name (coverage: 90.00%)'
feat='✨ feat(cart): add a total (coverage: 90.00%)'

for s in start check drop; do allow refactorer Bash "$T/tidy $s"; done
for r in verifier committer; do allow $r Bash "$T/tidy check"; deny $r Bash "$T/tidy start"; deny $r Bash "$T/tidy drop"; done
for r in implementer test-writer merge-guard; do deny $r Bash "$T/tidy start"; done
deny refactorer Bash "$T/tidy start now"
deny refactorer Bash "$T/tidy"

# nothing open: writes and commits as without the setting
allow refactorer Write "$p/src/other.ts"
edit; allow committer Bash "git commit -am '$feat'"; reset

tidy start >/dev/null
allow refactorer Edit "$p/src/cart.ts"
deny refactorer Edit "$p/src/other.ts"; has 'src/cart.ts' "$out" 'names the files it may tidy'
deny refactorer Write "$p/src/fresh.ts"
allow implementer Edit "$p/src/other.ts"
edit
deny committer Bash "git commit -am '$feat'"; has 'refactor' "$out" 'says how the message starts'
deny committer Bash "git commit -am '♻️ refactor(cart): rename a thing (coverage: 90.00%)'"
deny committer Bash "git commit -am '♻️ refactor(cart)!: tidy an old name (coverage: 90.00%)'"
deny committer Bash "git commit --amend -am '$good'"
deny committer Bash "git commit --no-edit"; has 'no message' "$out" 'nor a commit without a message'
deny committer Bash "git commit -m '$good'"; has 'stage' "$out" 'all of it in one commit'
allow committer Bash "git commit -am '$good'"
git -C "$p" add src/cart.ts; allow committer Bash "git commit -m '$good'"
echo x >>"$p/src/other.ts"; deny committer Bash "git commit -am '$good'"; has 'src/other.ts' "$out" 'another file stops the commit'
hook committer Bash "git commit -am '$good'" >/dev/null; is 2 $? 'refused again, but an optional step ends no agent'
git -C "$p" checkout -q src/other.ts
git -C "$p" commit -qam "$good"
allow refactorer Edit "$p/src/other.ts"                     # committed: the step is over by itself
edit; echo x >>"$p/src/other.ts"; allow committer Bash "git commit -am '$feat'"
reset

echo "tidy: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
