#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/worktree-copy: the ignored folders a project lists, brought from the main checkout
# into a new worktree, by the guard before the sandboxed call that needs them.
# Usage: tests/worktree-copy.test.sh [bash-binary]
# shellcheck disable=SC2015,SC2181  # ok||ko checks, exit codes read after $( )
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
T="$(cd "$here/.." && pwd -P)/plugins/tdd-team/scripts"
shell=${1:-bash}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/worktree-copy-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home"
mkdir -p "$HOME"
pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
has() { case "$2" in *"$1"*) ok ;; *) ko "$3: lacks '$1' in: $2" ;; esac; }
is() { [ "$2" = "$1" ] && ok || ko "$3: want '$1', got '$2'"; }

main="$tmp/app"; git init -q -b main "$main"
mkdir -p "$main/.claude" "$main/src" "$main/pkg/a" "$main/pkg/b" "$main/tool"
printf '%s\n' '.build/' 'node_modules' '.claude/worktrees/' '.claude/settings.local.json' 'src/kept.log' >"$main/.gitignore"
echo a >"$main/pkg/a/f"; echo b >"$main/pkg/b/f"; echo s >"$main/src/s"; echo t >"$main/tool/t"
echo '{"stack": "swift", "src": ["src/*"], "test": ["test/*"], "commands": {"test": "true"}}' >"$main/.claude/paths.json"
git -C "$main" add -A; git -C "$main" commit -qm init
for p in a b; do git init -q "$main/pkg/$p/.build/checkouts/dep"; echo x >"$main/pkg/$p/.build/checkouts/dep/x"; done
echo big >"$main/pkg/a/.build/object"
mkdir -p "$main/tool/node_modules/.bin" "$main/tool/node_modules/m"; echo m >"$main/tool/node_modules/m/i"; ln -s ../m/i "$main/tool/node_modules/.bin/m"
echo '{}' >"$main/.claude/settings.local.json"; echo n >"$main/notes.txt"; mkdir "$main/new"; echo n >"$main/new/n"

n=0
new() {   # new LIST : a fresh worktree whose paths.json lists LIST
  n=$((n + 1)); wt="$main/.claude/worktrees/w$n"; git -C "$main" worktree add -q --detach "$wt" HEAD
  jq --argjson l "$1" '.worktree_copy = $l' "$main/.claude/paths.json" >"$wt/.claude/paths.json"
}
copy() { (cd "${CWD:-$wt}" && "$shell" "$T/worktree-copy" 2>&1); }

new '["pkg/*/.build/checkouts", "tool/node_modules"]'
out=$(copy); is 0 $? "copies: $out"
[ -f "$wt/pkg/a/.build/checkouts/dep/.git/config" ] && [ -f "$wt/pkg/b/.build/checkouts/dep/x" ] && ok || ko 'a folder that is a git repository too, for each match'
is m "$(cat "$wt/tool/node_modules/.bin/m")" 'links inside stay links'; [ -L "$wt/tool/node_modules/.bin/m" ] && ok || ko 'a link is not followed'
[ ! -e "$wt/pkg/a/.build/object" ] && ok || ko 'nothing that is not listed'
has 'tool/node_modules' "$out" 'names what it copied'
is ' M .claude/paths.json' "$(git -C "$wt" status --porcelain)" 'the worktree stays clean'
[ -z "$(find "$main/.git" -name 'tdd-copy*')" ] && ok || ko 'nothing half-made is left'
echo mine >"$wt/tool/node_modules/m/i"; out=$(copy); is 0 $? 'again: fine'
is mine "$(cat "$wt/tool/node_modules/m/i")" 'what is there is never replaced'; [ ! -e "$wt/tool/node_modules/node_modules" ] && ok || ko 'nor copied into'

new '["pkg/*/.build/none", "tool/node_modules"]'
out=$(copy); is 3 $? 'missing in the main checkout: exit 3'; has 'pkg/*/.build/none' "$out" 'and named'
[ -d "$wt/tool/node_modules" ] && ok || ko 'the others are still copied'

# only ignored files, only inside the worktree, and never settings
mkdir "$tmp/elsewhere"
for bad in '../../../tool/node_modules' "$main/tool/node_modules" 'notes.txt' 'new' '.claude/settings.local.json' '.claude' './.claude/settings.local.json' '.git/hooks' '-R' '.'; do
  new "$(jq -nc --arg b "$bad" '[$b]')"
  out=$(copy); is 3 $? "refused: $bad"; has "$bad" "$out" 'and named'
  [ ! -e "$wt/.claude/settings.local.json" ] && ok || ko "no settings through $bad"
done
new '["pkg/a/.build/checkouts"]'; ln -s "$tmp/elsewhere" "$wt/pkg/a/.build"
out=$(copy); is 3 $? 'a link on the way: refused'; is '' "$(ls "$tmp/elsewhere")" 'nothing written through it'
new '"tool/node_modules"'; out=$(copy); is 3 $? 'not a list'; has 'list' "$out" 'says so'

out=$(CWD=$main copy); is 0 $? 'the main checkout: nothing to do'; is '' "$out" 'and silent'
new '[]'; out=$(copy); is 0 $? 'no list: nothing to do'; is '' "$out" 'and silent'

# the guard copies before the calls that need it, since the sandbox lets no command write a repository's hooks or config
guard() {   # guard SESSION COMMAND
  jq -n --arg c "$2" --arg d "$wt" --arg s "$1" '{session_id: $s, tool_name: "Bash", cwd: $d, tool_input: {command: $c}}' \
    | CLAUDE_PROJECT_DIR="$wt" CLAUDE_PLUGIN_ROOT="${T%/scripts}" "$shell" "$T/guard.sh" >/dev/null 2>&1
}
new '["tool/node_modules"]'
guard s "\"$T/unit\" start c u"
[ -d "$wt/tool/node_modules" ] && ok || ko 'unit start: the folders are there before it runs'
new '["tool/node_modules"]'
guard s "\"$T/unit\" status c u"
[ ! -e "$wt/tool/node_modules" ] && ok || ko 'another call copies nothing'

echo "worktree-copy tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ $fail -eq 0 ]
