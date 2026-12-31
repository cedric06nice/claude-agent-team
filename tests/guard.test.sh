#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/guard.sh.
# Usage: tests/guard.test.sh [bash-binary]   (default: bash on PATH; CI also runs macOS /bin/bash 3.2)
# Builds a throwaway repo with an origin, then feeds the guard one hook payload per case.
# A case passes only on the exact exit code: 0 = allowed, 2 = blocked. Anything else fails.
# shellcheck disable=SC2016  # the cases are literal shell text, never expanded here
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
guard="$repo/plugins/tdd-team/scripts/guard.sh"
T="$repo/plugins/tdd-team/scripts"   # the plugin scripts, called by full path
shell=${1:-bash}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/guard-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT

pass=0 fail=0

# --- fixture -------------------------------------------------------------------
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home"
mkdir -p "$HOME"
git init -q --bare -b main "$tmp/origin.git" 2>/dev/null || { git init -q --bare "$tmp/origin.git"; git -C "$tmp/origin.git" symbolic-ref HEAD refs/heads/main; }
git clone -q "$tmp/origin.git" "$tmp/seed" 2>/dev/null
git -C "$tmp/seed" checkout -q -b main 2>/dev/null
mkdir -p "$tmp/seed/src" "$tmp/seed/test"
echo 'export const a = 1' >"$tmp/seed/src/a.ts"
echo '{}' >"$tmp/seed/package.json"
git -C "$tmp/seed" add -A && git -C "$tmp/seed" commit -qm '🎉 chore: init (coverage: 0.00%)'
git -C "$tmp/seed" tag v1.0.0
git -C "$tmp/seed" push -q origin main --tags 2>/dev/null

proj="$tmp/proj"
git clone -q "$tmp/origin.git" "$proj" 2>/dev/null
mkdir -p "$proj/.claude"
cp "$repo/plugins/tdd-team/templates/project/typescript/.claude/paths.json" "$proj/.claude/paths.json"
git -C "$proj" switch -q -c feat/1-thing
echo 'export const b = 2' >"$proj/src/b.ts"
git -C "$proj" add src/b.ts && git -C "$proj" commit -qm '✨ feat: b (coverage: 100.00%)'
git -C "$proj" commit -q --allow-empty -m '🔖 chore(release): 1.1.0 (build 2) (coverage: 100.00%)'
mkdir -p "$proj/test"
ln -s ../src "$proj/test/link"
ln -s ../src/a.ts "$proj/test/evil.test.ts"
gitdir=$(git -C "$proj" rev-parse --absolute-git-dir)
body="$proj/.tdd-team/pr-body.md"

# --- harness -------------------------------------------------------------------
quoted() {   # quoted COMMAND : a plugin script's path as one quoted word, where the path has a space
  local p rest
  case "$1" in
    "$repo/plugins/"*" "*|"$repo/plugins/"*) [[ $repo == *' '* ]] || { printf '%s' "$1"; return; }
      p=${1#"$repo"}; rest=${p#"${p%%[ ]*}"}; printf '"%s%s"%s' "$repo" "${p%%[ ]*}" "$rest" ;;
    *) printf '%s' "$1" ;;
  esac
}
run() {   # run AGENT TOOL ARG [CWD] → guard exit code
  local agent=$1 tool=$2 arg=$3 cwd=${4:-$proj} payload
  arg=$(quoted "$arg")
  case "$tool" in
    Bash) payload=$(jq -cn --arg a "$agent" --arg c "$arg" --arg d "$cwd" '{agent_type:$a,tool_name:"Bash",tool_input:{command:$c},cwd:$d}') ;;
    Read) payload=$(jq -cn --arg a "$agent" --arg p "$arg" --arg d "$cwd" '{agent_type:$a,tool_name:"Read",tool_input:{file_path:$p},cwd:$d}') ;;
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

# --- scope -----------------------------------------------------------------------
allow ''                    'rm -rf /'
allow 'other-plugin:helper' 'rm -rf /'
allow 'tdd-team:committer'  'git status'
deny  'tdd-team:committer'  'rm -rf src'
check allow committer Read "$proj/src/a.ts"
check deny  committer Bash 'git status' "$tmp"            # no .claude/paths.json there
deny  orchestrator          'git status'
deny  architect             'git status'
mkdir -p "$tmp/badcfg/.claude" && echo 'not json' >"$tmp/badcfg/.claude/paths.json"
check deny  committer Bash 'git status' "$tmp/badcfg"     # unreadable paths.json
deny  code-reviewer         'git log'
deny_write orchestrator     src/a.ts
deny_write code-reviewer    src/a.ts

# --- the Bash sandbox: tdd-team agents never ask to leave it ------------------------
sandbox() {   # sandbox allow|deny AGENT FLAG COMMAND : FLAG is the JSON value of dangerouslyDisableSandbox
  local want=$1 agent=$2 flag=$3 c=$4 payload code expect=2
  c=$(quoted "$c")
  payload=$(jq -cn --arg a "$agent" --arg c "$c" --arg d "$proj" --argjson f "$flag" \
    '{agent_type:$a,tool_name:"Bash",tool_input:{command:$c,dangerouslyDisableSandbox:$f},cwd:$d}')
  (cd "$proj" && CLAUDE_PROJECT_DIR="$proj" "$shell" "$guard" <<<"$payload" 2>/dev/null); code=$?
  [ "$want" = allow ] && expect=0
  if [ "$code" -eq "$expect" ]; then pass=$((pass + 1)); else
    fail=$((fail + 1)); printf 'FAIL  want %-5s got %s  [%s] sandbox=%s: %s\n' "$want" "$code" "$agent" "$flag" "$c"; fi
}
sandbox deny  verifier            true    'git status'
sandbox deny  tdd-team:verifier   true    'bun test'
sandbox deny  git-publisher       true    'git push -u origin feat/1-thing'
sandbox deny  verifier            '"true"' 'git status'
sandbox deny  verifier            1       'git status'
sandbox allow verifier            false   'git status'
sandbox allow verifier            null    'git status'
sandbox allow ''                  true    'git status'
sandbox allow other-plugin:helper true    'rm -rf /tmp/x'

# --- shell syntax: anything the shell would interpret is refused ------------------
r=requirements-analyst
for c in 'git status; rm -rf x' 'git status && rm x' 'git status || rm x' 'git log | head' \
         'git log > out' 'git log >> out' 'git log < in' 'git log $(id)' 'git log `id`' \
         'git log $HOME' 'git log ${IFS}x' 'git log *' 'git log src/?.ts' 'git log [ab]' \
         'git log ~' 'git log {a,b}' 'git status #x' 'git log "$(id)"' 'git log "`id`"' \
         'git log "a\\b"' 'git log a\ b' 'git log "unterminated' "git log 'unterminated" \
         'FOO=1 git status' 'git status &' '(git status)' 'git log =x' \
         'git -c core.pager=touch status' 'git -C /tmp status' 'git --git-dir=/tmp/x status' \
         'git --exec-path=/tmp status' 'git -p log' 'git --work-tree=/ status' ''; do
  deny $r "$c"
done
deny $r "git status$(printf '\n')rm x"
deny $r "git status$(printf '\r')"
for c in 'git log ~/x' 'git log --since=~' 'git log a:~/x' 'git log --author --output=x' 'git log -n --output=x'; do
  deny $r "$c"
done
allow $r 'git status'
allow $r 'git log HEAD~1..HEAD'
allow $r 'git log --grep=✨'
allow $r "git log --format='%h %s' -n 3"
allow $r 'git log --grep="feat(menu): add"'

# --- git read commands (every role that has Bash) --------------------------------
for c in 'git status --porcelain' 'git status -sb' 'git log --oneline -n 5' 'git log -1 --format=%s' \
         'git log v1.0.0..HEAD --format=%H' 'git log --oneline origin/main..HEAD -- src' \
         'git diff' 'git diff --stat origin/main...HEAD' 'git diff --cached --name-only' \
         'git diff HEAD~1 -- src/a.ts' 'git show --stat HEAD' 'git show HEAD:src/a.ts' \
         'git rev-parse --abbrev-ref HEAD' 'git rev-parse --show-toplevel' 'git rev-parse --absolute-git-dir' \
         'git describe --tags --abbrev=0' "git describe --tags --match 'v*' --abbrev=0" \
         'git rev-list --count HEAD' 'git rev-list --count v1.0.0..HEAD' \
         'git merge-base HEAD origin/main' 'git merge-base --is-ancestor HEAD origin/main' \
         'git symbolic-ref --short refs/remotes/origin/HEAD' 'git symbolic-ref --short HEAD' \
         'git ls-remote --heads origin feat/1-thing' 'git ls-remote --exit-code --heads origin main' \
         'git fetch' 'git fetch origin' 'git fetch origin --tags' 'git fetch --prune origin' 'git fetch origin main' \
         'git branch' 'git branch --show-current' 'git branch -a' 'git branch -r' 'git branch -vv' \
         "git branch --list 'feat/*'" 'git branch --contains=HEAD' 'git branch --merged=origin/main' \
         'git tag' 'git tag --list' 'git tag -l' "git tag --list 'v*'" 'git tag --list --sort=-v:refname' \
         'git tag -l --sort=-creatordate' 'git tag --points-at=HEAD' 'git tag --list --contains=HEAD' \
         'git tag --merged=origin/main' 'git tag --merged origin/main --sort=-v:refname' \
         'git tag --contains HEAD' 'git tag --points-at HEAD' 'git tag --sort refname'; do
  allow $r "$c"
done
for c in 'git tag --contains -d' 'git tag --sort -v:refname' 'git tag --points-at HEAD v2.0.0'; do
  deny $r "$c"
done
for c in 'git tag -d v1.0.0' 'git tag --delete v1.0.0' 'git tag -a v2.0.0 -m x' 'git tag -f v1.0.0' \
         'git tag v2.0.0 HEAD' 'git tag -s v2.0.0' 'git tag --list --file=x' 'git tag -m x v2'; do
  deny $r "$c"
done

# known bypasses of the 1.1.0 guard
for c in 'git fetch --upload-pack=touch origin' "git fetch '--upload-pack=touch /tmp/x' origin" \
         'git fetch --upload-pack touch origin' 'git fetch --upl=touch origin' \
         'git diff --output=src/x.ts' 'git diff --output src/x.ts' 'git diff --out=src/x.ts' \
         'git log --output=x' 'git show --output=x' 'git log -p --output=x' \
         'git diff --ext-diff' 'git diff --no-index /etc/passwd src/a.ts' 'git log --textconv -p' \
         'git branch -f main HEAD~1' 'git branch --force main HEAD~1' 'git branch new-branch' \
         'git branch -c feat/1-thing copy' 'git branch -C feat/1-thing main' 'git branch -m x' \
         'git branch -d feat/1-thing' 'git branch -D feat/1-thing' 'git branch --delete x' \
         'git branch -u origin/main' 'git branch --set-upstream-to=origin/main' 'git branch --unset-upstream' \
         'git branch --edit-description' 'git branch -a newbranch' 'git branch --contains HEAD newbranch' \
         'git symbolic-ref HEAD refs/heads/main' 'git symbolic-ref -d HEAD' 'git symbolic-ref --delete HEAD' \
         'git fetch origin main:main' 'git fetch origin +main:x' 'git fetch origin refs/heads/main:refs/heads/x' \
         'git fetch /tmp/other' 'git fetch ext::sh' 'git fetch --all' 'git fetch --recurse-submodules origin' \
         'git ls-remote --upload-pack=touch origin' 'git ls-remote /tmp/x' \
         'git log --exec=x' \
         'git switch main' 'git checkout main' 'git add .' 'git commit -m x' 'git push origin feat/1-thing' \
         'git reset --hard HEAD~1' 'git stash' 'git clean -fdx' 'git config core.hooksPath x' 'git apply x' \
         'git am x' 'git worktree add /tmp/x' 'git submodule update' 'git filter-branch' 'git update-ref refs/heads/main HEAD' \
         'git tag v9.9.9' 'git notes add -m x' 'git gc' 'git remote add x /tmp' 'git bisect start' 'git help log'; do
  deny $r "$c"
done

# --- requirements-analyst --------------------------------------------------------
allow $r 'gh issue view 42'
allow $r 'gh issue view 42 --json title,body,labels'
allow $r 'gh issue view 42 --comments'
allow $r 'gh issue list --state open --limit 20'
deny  $r 'gh issue view 42 --web'
deny  $r 'gh issue view 42 -R other/repo'
deny  $r 'gh issue view 42 --repo other/repo'
# naming the project's own repository changes nothing; reads only
git -C "$proj" remote set-url origin https://github.com/acme/app.git
for c in 'gh issue view 42 --repo acme/app' 'gh issue view 42 -R acme/app --comments' 'gh issue view --repo=github.com/acme/app 42' 'gh issue view 42 --repo https://github.com/Acme/App'; do allow $r "$c"; done
for c in 'gh issue view 42 --repo acme/other' 'gh issue view 42 -R acme/app -R other/repo' 'gh issue view 42 --repo' 'gh issue view 42 --repo acme/app --web' 'gh issue view 42 --repo evil.com/acme/app' 'gh issue close 42 --repo acme/app'; do deny $r "$c"; done
git -C "$proj" remote set-url origin git@github.com:acme/app.git; allow $r 'gh issue view 42 --repo acme/app'
git -C "$proj" remote set-url origin "$tmp/origin.git"
deny  $r 'gh issue close 42'
deny  $r 'gh issue comment 42 --body x'
deny  $r 'gh api repos/x/y'
deny  $r 'gh pr create --title x --body y'
deny_write $r docs/x.md
# jq on the project's own files, to count what is in data; never the environment, a module or a file elsewhere
echo '{"lessons": []}' >"$proj/src/pack.json"; ln -s /etc/passwd "$proj/src/out.json"
for c in "jq '.lessons | length' src/pack.json" "jq -n '[inputs | {f: input_filename, l: .lessons[]}] | length' src/pack.json $proj/src/pack.json" "jq -rs --arg a b 'map(.x == \$a)' src/pack.json"; do allow $r "$c"; done
for c in "jq -n 'env'" "jq -n '\$ENV.HOME'" "jq -n '\"\\(env)\"'" "jq 'import \"a\" as \$a {search: \"/etc\"}; .' src/pack.json" "jq . /etc/hosts" 'jq . ../seed/package.json' 'jq . src/out.json' 'jq -f src/pack.json src/pack.json' 'jq --slurpfile a /etc/hosts . src/pack.json' 'jq --rawfile a src/a.ts . src/pack.json' 'jq -L /etc . src/pack.json' 'jq -nf src/a.ts' 'jq . src/pack.json --args /etc/hosts' 'jq . --arg a' 'jq'; do deny $r "$c"; done
deny implementer 'jq . src/pack.json'
rm "$proj/src/pack.json" "$proj/src/out.json"
# the map
for c in "$T/project-map" "$T/project-map src"; do allow $r "$c"; deny implementer "$c"; done
for c in "$T/project-map /etc" "$T/project-map ../x" "$T/project-map src test" "$T/project-map --x"; do deny $r "$c"; done
# how git prints, and where its folder is
for c in 'git -c core.quotepath=false status --short' 'git -c core.pager=cat -c color.ui=never diff --stat' 'git rev-parse --path-format=absolute --git-dir --git-common-dir HEAD' "git log --format='%h %s' -G'VERSION' v1.0.0..HEAD -- package.json"; do allow $r "$c"; done
for c in 'git -c core.pager=less status' 'git -c core.pager=cat push' 'git -c core.fsmonitor=x status' 'git -c core.quotepath=false -c alias.x=y status' 'git -c core.quotepath=false'; do deny $r "$c"; done

# --- branch-preparer -------------------------------------------------------------
b=branch-preparer
for c in 'git switch main' 'git switch -c feat/42-add-filter' 'git switch -c fix/43-crash origin/main' \
         'git switch --create feat/42-x' 'git switch feat/1-thing' 'git pull --ff-only' 'git pull --ff-only origin main' \
         'git checkout main' 'git checkout -b feat/42-x' 'git checkout feat/1-thing' 'git fetch origin --tags' \
         'gh issue view 42' 'gh issue view 42 --json title' "gh issue view 42 --json title -q .title" \
         'git switch --no-track -c refactor/dead-code-cart origin/main' 'git tag --list --sort=-v:refname'; do
  allow $b "$c"
done
# resume check: read-only, changes nothing
for c in 'git status --porcelain' 'git symbolic-ref --short HEAD' 'git rev-parse HEAD' 'git fetch origin' \
         'git rev-list --count HEAD..origin/main'; do
  allow $b "$c"
done
for c in 'gh issue close 42' 'gh issue edit 42 --title x' 'gh issue comment 42 --body x' 'gh issue view 42 --web' \
         'gh issue view 42 -R other/repo' 'gh issue list' 'gh api repos/x/y'; do
  deny $b "$c"
done
for c in 'git switch -C main HEAD~1' 'git switch --force-create main' 'git switch --discard-changes main' \
         'git switch -f main' 'git switch --force main' 'git switch --orphan x' 'git switch -c a b c' \
         'git switch --detach HEAD~1' 'git checkout -B main HEAD~1' 'git checkout -f main' \
         'git checkout -- src/a.ts' 'git checkout .' 'git checkout HEAD src/a.ts' 'git checkout src/a.ts' \
         'git checkout --orphan x' 'git checkout --theirs -- src/a.ts' 'git pull' 'git pull --rebase' \
         'git pull --ff-only --upload-pack=touch' 'git pull --ff-only origin main:main' \
         'git pull --ff-only --no-verify' 'git pull --ff-only /tmp/x main' 'git pull --ff-only -s ours' \
         'git push origin feat/1-thing' 'git reset --hard origin/main'; do
  deny $b "$c"
done

# --- test-writer / test-reviewer -------------------------------------------------
t=test-writer
allow $t 'bun test'
allow $t 'bun test test/a.test.ts'
allow $t 'bun test --coverage'
deny  $t 'bun install'
deny  $t 'bun add zod'
deny  $t 'bunx biome format --write src test'
allow $t 'bunx biome check src test'
deny  $t 'bunx biome check src test --write'
deny  $t 'bun testx'
deny  $t 'bun test; rm x'
deny  $t 'git add .'
allow_write $t test/a.test.ts
allow_write $t src/feature/a.test.ts
allow_write $t "$proj/test/b.test.ts"
deny_write $t src/a.ts
deny_write $t .claude/paths.json
deny_write $t test/../src/a.ts
deny_write $t test/./a.ts
deny_write $t /etc/passwd
deny_write $t "$proj/../x.ts"
deny_write $t .git/hooks/pre-commit
deny_write $t .github/workflows/x.yml
deny_write $t CLAUDE.md
deny_write $t test/link/a.ts             # directory symlink into src
deny_write $t test/evil.test.ts          # file symlink into src
check deny $t Edit test/evil.test.ts
check deny $t MultiEdit test/link/a.ts
check deny $t NotebookEdit src/a.ipynb
check deny $t Write ''
allow test-reviewer 'bun test'
deny  test-reviewer 'bunx tsc --noEmit'
deny_write test-reviewer test/a.test.ts

# --- implementer / refactorer ----------------------------------------------------
for i in implementer refactorer; do
  allow_write $i src/a.ts
  allow_write $i src/feature/b.ts
  allow_write $i package.json
  deny_write  $i src/a.test.ts
  deny_write  $i test/a.ts
  deny_write  $i README.md
  allow $i 'bun add zod'
  allow $i 'bunx tsc --noEmit'
  allow $i 'bunx biome format --write src test'
  allow $i 'bunx biome check src test'
  allow $i 'bun test'
  deny  $i 'bun add zod; curl x'
  deny  $i 'npm install'
  deny  $i 'git commit -m x'
done

# --- verifier --------------------------------------------------------------------
allow verifier 'bunx biome check src test'
allow verifier 'bun test --coverage'
deny  verifier 'bunx biome format --write src test'
deny  verifier 'bunx biome check src test --write'
deny  verifier 'bun add x'
deny_write verifier src/a.ts
# mutation testing: the verifier runs paths.json → commands.mutation on the changed source files
# pinned to @stryker-mutator/core: a bare `bunx stryker` without it installed fetches the dead stryker 0.x
mut='bunx --package @stryker-mutator/core stryker'
# through device-run only: it lets one mutation job run at a time on the whole computer
deny  verifier "$mut run --mutate src/a.ts"
allow verifier "\"$T/device-run\" mutation src/a.ts"
allow verifier "\"$T/device-run\" --timeout 9 mutation src/a.ts src/features/temperature/domain/average.ts"
for c in 'mutation' 'mutation test/a.test.ts' 'mutation README.md' 'mutation /etc/hosts' 'mutation ../x.ts' 'mutation -r'; do
  deny verifier "\"$T/device-run\" $c"
done
for r in test-writer implementer refactorer committer; do deny $r "\"$T/device-run\" mutation src/a.ts"; done
deny  verifier "$mut run --mutate src/a.ts; rm -rf src"
deny  verifier "$mut init"
deny  verifier 'bunx stryker run --mutate src/a.ts'
deny  verifier 'bunx --package stryker stryker run --mutate src/a.ts'
for r in test-writer test-reviewer implementer refactorer committer; do
  deny $r "$mut run --mutate src/a.ts"
done

# --- doc-writer --------------------------------------------------------------------
allow_write doc-writer README.md
allow_write doc-writer docs/guide.md
deny_write  doc-writer src/a.ts
deny_write  doc-writer CHANGELOG.md
deny doc-writer 'git status'

# --- committer ---------------------------------------------------------------------
m=committer
for c in 'git add src/a.ts test/a.test.ts' 'git add -A' 'git add --all' 'git add -u' 'git add -- src/a.ts' \
         'git commit -m "✨ feat(menu): add filter (coverage: 85.00%)"' \
         "git commit -m '✨ feat(menu)!: drop v1 api (coverage: 85.00%)'" \
         'git commit -m "♻️ refactor: mention --no-verify in a message (coverage: 85.00%)"' \
         'git commit -m "🐛 fix: closes #42 (coverage: 85.00%)"' \
         'git commit --message="✅ test(menu): cover filter (coverage: 85.00%)"' \
         'git commit -q -m "📝 docs: add usage (coverage: 85.00%)"' 'git commit -m"📝 docs: add usage (coverage: 85.00%)"' \
         'git commit -m "✨ feat(temperature): add °F to °C conversion (coverage: 100.00%)"' \
         'git restore --staged src/a.ts' 'git restore --staged -- src/a.ts' 'git restore -S src/a.ts' 'bun test'; do
  allow $m "$c"
done
for c in 'git commit --no-verify -m x' 'git commit -n -m x' 'git commit -nm x' 'git commit -m x -n' \
         'git commit --no-ver -m x' 'git commit --amend -m x' 'git commit --amend --no-edit' \
         'git commit -m x --author=x' 'git commit -c HEAD' 'git commit -C HEAD' 'git commit -F /etc/passwd' \
         'git commit --allow-empty -m x' 'git commit -m' 'git commit' 'git commit --fixup=HEAD' \
         'git add -f secret.env' 'git add --force x' 'git add -p' 'git add --chmod=+x x' \
         'git restore src/a.ts' 'git restore --staged --worktree src/a.ts' 'git restore --staged -W src/a.ts' \
         'git restore --source=HEAD~3 --staged src/a.ts' 'git push origin feat/1-thing' 'git reset HEAD~1' \
         'git commit --message=x' 'git commit -q -m x' 'git commit -m "✨ feat: add filter"' \
         'git commit -m "feat: add filter (coverage: 85.00%)"' 'git commit -m "✨ Feat: add filter (coverage: 85.00%)"' \
         'git commit -m "✨ feat add filter (coverage: 85.00%)"' 'git commit -m "✨ feat: add filter (coverage: 85%)"' \
         'git commit -m "✨ feat: add filter (coverage: 85.00%)."' \
         'git commit -m "✨ feat(temperature): add Fahrenheit to Celsius conversion (coverage: 100.00%)"' \
         'git commit -m "✨ feat: add filter (coverage: 85.00%)" -m "Co-Authored-By: x"'; do
  deny $m "$c"
done

# --- version-manager -------------------------------------------------------------
v=version-manager
allow $v 'git add package.json CHANGELOG.md'
allow $v 'git commit -m "🔖 chore(release): 1.2.0 (build 5) (coverage: 85.00%)"'
allow_write $v package.json
allow_write $v CHANGELOG.md
deny_write  $v src/a.ts
deny $v 'git reset --hard HEAD~1'
deny $v 'git commit --amend -m x'
deny $v 'git commit -m "release 1.2.0"'
allow $v "$T/tdd-changelog"
allow $v "$T/tdd-changelog --check"
deny  $v "$T/tdd-changelog --backfill"
deny  $v "$T/tdd-changelog --file x.md"
deny  $v "$T/tdd-changelog --check --file x.md"
deny  $v "$T/tdd-changelog x"
deny  committer "$T/tdd-changelog"
allow $v "$T/tdd-release --dry-run"
deny  $v "$T/tdd-release"
deny  $v "$T/tdd-release --pending-tag"
deny  $v "$T/tdd-release --dry-run --check-title x"
deny  committer "$T/tdd-release --dry-run"
deny  doc-writer "$T/tdd-changelog"
allow $m 'git commit -m "♻️ refactor: xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx (coverage: 85.00%)"'   # exactly 72 characters, 76 bytes
deny  $m 'git commit -m "♻️ refactor: xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx (coverage: 85.00%)"'   # 73 characters

# --- release "ci": no 🔖 commit on branches, CI makes the release after the merge -------
cp "$proj/.claude/paths.json" "$tmp/paths.branch.json"
jq '. + {release: "ci"}' "$tmp/paths.branch.json" >"$proj/.claude/paths.json"
deny_write  $v package.json
deny_write  $v CHANGELOG.md
deny  $v 'git add package.json CHANGELOG.md'
deny  $v 'git commit -m "🔖 chore(release): 1.2.0 (build 5) (coverage: 85.00%)"'
deny  $v "$T/tdd-changelog"
allow $v "$T/tdd-changelog --check"
allow $v "$T/tdd-release --dry-run"
allow $v 'git describe --tags --abbrev=0'
allow $v 'bun test'
allow committer 'git add -A'
allow committer 'git commit -m "✨ feat: add filter (coverage: 85.00%)"'
jq '. + {release: "branch"}' "$tmp/paths.branch.json" >"$proj/.claude/paths.json"
allow_write $v package.json
allow $v "$T/tdd-changelog"
cp "$tmp/paths.branch.json" "$proj/.claude/paths.json"

# --- merge-guard (branch not pushed yet, HEAD is a 🔖 commit) --------------------
g=merge-guard
for c in 'git reset --hard HEAD~1' 'git rebase origin/main' 'git rebase --continue' 'git rebase --abort' \
         'git merge --no-ff origin/main' 'git merge --no-ff --no-edit origin/main' 'git merge --abort' \
         'git merge --continue' 'git checkout --theirs -- CHANGELOG.md package.json' 'git checkout --ours -- CHANGELOG.md' \
         'git add CHANGELOG.md' 'git commit --no-edit' 'git fetch origin --tags' 'bun test'; do
  allow $g "$c"
done
for c in 'git reset --hard HEAD~2' 'git reset --hard origin/main' 'git reset HEAD~1' 'git reset --hard HEAD~1 -- x' \
         'git rebase origin/main --exec=touch' 'git rebase origin/main -x touch' 'git rebase --exec touch origin/main' \
         'git rebase -i origin/main' 'git rebase --onto main x' 'git rebase main' 'git rebase origin/main extra' \
         'git rebase --root' 'git merge origin/main' 'git merge --no-ff origin/main -s ours' \
         'git merge --no-ff origin/main --no-verify' 'git merge --no-ff origin/main -X theirs' 'git merge --no-ff main' \
         'git checkout --mine -- CHANGELOG.md' 'git checkout --theirs CHANGELOG.md' 'git checkout -- src/a.ts' 'git checkout --theirs -- ' \
         'git push origin feat/1-thing' 'git checkout --theirs -- src/a.ts' 'git checkout --ours -- CHANGELOG.md src/a.ts' \
         'git checkout --theirs -- test/a.test.ts'; do
  deny $g "$c"
done
git -C "$proj" commit -q --allow-empty -m '✨ feat: not a release (coverage: 100.00%)'
deny $g 'git reset --hard HEAD~1'                   # HEAD is not a 🔖 commit
allow $m 'git commit --amend -m "✨ feat: shorter (coverage: 100.00%)"'
allow $m 'git commit -q --amend -m "✨ feat: shorter (coverage: 100.00%)"'
deny  $m 'git commit --amend -m x'
deny  $m 'git commit --amend --no-edit'
deny  $m 'git commit --amend -m "✨ feat: shorter (coverage: 100.00%)" --no-verify'
deny  $v 'git commit --amend -m "✨ feat: shorter (coverage: 100.00%)"'
git -C "$proj" reset -q --hard HEAD~1

# --- git-publisher (on feat/1-thing) ---------------------------------------------
p=git-publisher
for c in 'git push -u origin feat/1-thing' 'git push origin feat/1-thing' 'git push --set-upstream origin feat/1-thing' \
         "gh pr create --base main --head feat/1-thing --title '✨ feat(x): y' --body-file $body" \
         "gh pr create --base main --head feat/1-thing --title '✨ feat(x): y' --body 'one line, closes #1'" \
         "gh pr create -B main -H feat/1-thing -t x -F $body" \
         "gh pr create --base=main --head=feat/1-thing --title=x --body-file=$body" \
         'gh pr view' 'gh pr view --json url,number' 'gh pr view 12' 'gh pr list --head feat/1-thing' \
         "gh pr edit 12 --body-file $body" "gh pr edit 12 --title 'x'" 'gh repo view --json defaultBranchRef'; do
  allow $p "$c"
done
for c in 'git push origin HEAD:refs/heads/main' 'git push origin HEAD:main' 'git push origin feat/1-thing:main' \
         'git push origin feat/1-thing:refs/heads/main' 'git push origin refs/heads/feat/1-thing:refs/heads/main' \
         'git push origin main' 'git push origin refs/heads/main' 'git push origin +feat/1-thing' \
         'git push --force origin feat/1-thing' 'git push -f origin feat/1-thing' 'git push --force-with-lease origin feat/1-thing' \
         'git push --force-if-includes origin feat/1-thing' 'git push --forc origin feat/1-thing' \
         'git push origin :feat/x' 'git push --delete origin feat/x' 'git push -d origin feat/x' 'git push --mirror origin' \
         'git push --all origin' 'git push --tags origin' 'git push --follow-tags origin feat/1-thing' 'git push' 'git push origin' \
         'git push --receive-pack=touch origin feat/1-thing' 'git push --exec=touch origin feat/1-thing' \
         'git push --no-verify origin feat/1-thing' 'git push other feat/1-thing' "git push $tmp/origin.git feat/1-thing" \
         'git push origin feat/1-thing other' 'git push origin HEAD' 'git push -o ci.skip origin feat/1-thing' \
         'git push --repo=origin feat/1-thing' 'git push origin feat/other' 'git push origin v1.0.0' \
         'gh pr merge 12' 'gh pr merge 12 --squash' 'gh pr close 12' 'gh pr review 12 --approve' \
         "gh pr create --body-file /etc/passwd --title x" 'gh pr create --body-file src/a.ts --title x' \
         "gh pr create --body-file $gitdir/hooks/pre-push --title x" 'gh pr create -R x/y --title x --body y' \
         'gh pr create --base=other --title x --body y' 'gh pr create --base other --title x --body y' \
         'gh pr create --title x --body-file=/etc/passwd' 'gh pr create --title x --body-file' \
         'gh pr create --web' 'gh pr create --editor' 'gh pr create --fill' 'gh pr view --web' 'gh pr edit 12 --base other' \
         'gh api repos/x/y/pulls/1/merge' 'gh repo delete' 'gh repo view --web'; do
  deny $p "$c"
done
deny_write $p "$gitdir/tdd-team/pr-body.md"   # in a linked worktree the app refuses it: it is in the main checkout
allow_write $p "$body"
if [ -d "$proj/.tdd-team" ] && [ -z "$(: >"$body"; git -C "$proj" status --porcelain -- .tdd-team)" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo 'FAIL  the folder for its file is there, and git ignores it'; fi
rm -f "$body"
deny_write implementer "$body"
mv "$proj/.tdd-team" "$proj/.kept"; ln -s "$proj/src" "$proj/.tdd-team"; deny_write $p "$body"; rm "$proj/.tdd-team"; mv "$proj/.kept" "$proj/.tdd-team"
deny_write  $p "$gitdir/tdd-team/other.md"
deny_write  $p "$gitdir/hooks/pre-push"
deny_write  $p "$gitdir/config"
deny_write  $p src/a.ts
deny_write  committer "$body"

# --- after the branch is pushed: history is never rewritten ----------------------
git -C "$proj" push -q origin feat/1-thing 2>/dev/null
deny  $g 'git reset --hard HEAD~1'
deny  $g 'git rebase origin/main'
allow $g 'git merge --no-ff origin/main'
git -C "$proj" commit -q --allow-empty -m '✨ feat: pushed (coverage: 100.00%)'
git -C "$proj" push -q origin feat/1-thing 2>/dev/null
deny  $m 'git commit --amend -m "✨ feat: shorter (coverage: 100.00%)"'   # already pushed

# --- publishing from the default branch is refused -------------------------------
git -C "$proj" switch -q main
deny $p 'git push origin main'
deny $p 'git push -u origin main'
deny $m 'git commit --amend -m "🎉 chore: init again (coverage: 0.00%)"'   # default branch
# --- work never lands on the default branch -----------------------------------------------------
deny $m 'git commit -m "✨ feat: on main (coverage: 100.00%)"'
deny_write test-writer test/a.test.ts
deny_write implementer src/a.ts
deny_write refactorer src/a.ts
deny_write doc-writer README.md
git -C "$proj" switch -q --detach feat/1-thing
deny $m 'git commit -m "✨ feat: detached (coverage: 100.00%)"'
deny_write test-writer test/a.test.ts
deny_write implementer src/a.ts
git -C "$proj" switch -q main

# --- search: on native builds an agent that has Bash gets no Glob or Grep tool, so it searches with
# find, grep and ls; agents without Bash keep Glob and Grep and get no shell -----------------------
ln -s "$tmp" "$proj/test/out"
for r in requirements-analyst branch-preparer test-writer test-reviewer implementer verifier refactorer \
         committer merge-guard version-manager git-publisher; do
  allow $r 'find src'
  allow $r "grep -rn 'export const' src"
  allow $r 'ls -la'
  deny  $r 'find src -delete'
done
for r in orchestrator architect code-reviewer architecture-guard security-reviewer comment-cleaner doc-writer; do
  deny $r 'find src'
  deny $r 'grep -rn foo src'
  deny $r 'ls'
done
q=test-reviewer
for c in 'find' 'find .' "find src test -name '*.ts'" "find . -type f -name '*.test.ts' -not -path './node_modules/*'" \
         'find src -maxdepth 2 -type d' "find . -iname 'readme*' -print" 'find src -mindepth 1 -empty' \
         "find . -path './.git' -prune -o -type f -print" "find src -newer package.json" "find $proj/src" \
         "find . '(' -name '*.ts' -o -name '*.tsx' ')'" 'find test/link'; do
  allow $q "$c"
done
for c in 'find src -exec rm {} +' 'find src -execdir cat x' 'find src -ok rm' 'find src -okdir rm' 'find src -delete' \
         'find src -fprint /tmp/x' 'find src -fprint0 x' 'find src -fprintf x %p' 'find src -fls x' \
         'find -L src' 'find -H src' 'find src -follow' 'find /etc' 'find ..' 'find ../other' 'find src/../..' \
         "find $tmp" 'find test/out' 'find ~' 'find src -name' 'find src -bogus' 'find src -newer ../x'; do
  deny $q "$c"
done
for c in 'grep -rn foo src' 'grep -rniw foo .' "grep -rl 'a = 1' src test" 'grep -c foo src/a.ts' 'grep -E "a|b" src/a.ts' \
         "grep -rn --include='*.ts' foo src" "grep -rn --exclude-dir=node_modules foo ." 'grep -rn -e foo -e bar src' \
         'grep -rn -A 3 foo src' 'grep -rn -m 5 foo src' 'grep -rnF foo src' 'grep -rLv foo src' 'grep -rn foo' \
         'grep -rn -- -foo src' "grep -rn foo $proj/src"; do
  allow $q "$c"
done
for c in 'grep -R foo src' 'grep -rn foo /etc' 'grep -rn foo ..' "grep -rn foo $tmp" 'grep -rn foo test/out' \
         'grep -f /etc/passwd src' 'grep --file=x src' 'grep -rn --bogus foo src' 'grep -rnz foo src' 'grep -rn foo ~' \
         'grep -rn -e foo ../x' 'grep'; do
  deny $q "$c"
done
# file symlinks are followed: inside the project they are fine, out of it (or in a loop) they are not
ln -s "$tmp/outside.txt" "$proj/test/escape.ts"
ln -s loop1.ts "$proj/test/loop2.ts"; ln -s loop2.ts "$proj/test/loop1.ts"
allow $q 'grep -n a test/evil.test.ts'
deny  $q 'grep -n a test/escape.ts'
deny  $q 'grep -n a test/loop1.ts'
deny  $q 'find src -maxdepth'
deny  $q 'grep -rn -e'
allow $q 'grep -rn -- foo src'
deny  $q 'grep -rn -- foo ../x'
deny  $q 'grep -rn --'
for c in 'ls' 'ls src' 'ls -la src test' 'ls -1' 'ls -R src' "ls $proj"; do allow $q "$c"; done
for c in 'ls /' 'ls ..' "ls $tmp" 'ls test/out' 'ls -la ~' 'ls --bogus' 'ls src/../..'; do deny $q "$c"; done

# --- refusals land in the run log; logging never changes a decision ------------------
git -C "$proj" switch -q feat/1-thing
refusal_payload() {   # refusal_payload SESSION COMMAND
  jq -cn --arg s "$1" --arg c "$2" --arg d "$proj" \
    '{session_id:$s,agent_id:"ag1",agent_type:"tdd-team:verifier",hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c},cwd:$d}'
}
logged() { cat "$gitdir/tdd-team/runs/$1/events.jsonl" 2>/dev/null; }
(cd "$proj" && CLAUDE_PROJECT_DIR="$proj" "$shell" "$guard" <<<"$(refusal_payload log-1 'rm -rf src')" >/dev/null 2>"$tmp/guard-err"); code=$?
if [ "$code" -eq 2 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL  refusal with logging: exit $code, want 2"; fi
if [ "$(logged log-1 | jq -r 'select(.event == "refusal") | [.role, .tool, .agent_id] | join(" ")')" = 'verifier Bash ag1' ]; then
  pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL  refusal is logged: $(logged log-1)"; fi
if [ "$(logged log-1 | jq -r .reason)" = "$(sed 's/^tdd-team guard (verifier): //' "$tmp/guard-err")" ]; then
  pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL  logged reason is the guard's message: $(logged log-1)"; fi
(cd "$proj" && CLAUDE_PROJECT_DIR="$proj" "$shell" "$guard" <<<"$(refusal_payload log-2 'git status')" >/dev/null 2>&1); code=$?
if [ "$code" -eq 0 ] && [ -z "$(logged log-2)" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL  an allowed call logs nothing (exit $code)"; fi
mkdir -p "$gitdir/tdd-team/runs/log-3" && chmod a-w "$gitdir/tdd-team/runs/log-3"
(cd "$proj" && CLAUDE_PROJECT_DIR="$proj" "$shell" "$guard" <<<"$(refusal_payload log-3 'rm -rf src')" >"$tmp/guard-out" 2>"$tmp/guard-err"); code=$?
chmod u+w "$gitdir/tdd-team/runs/log-3"
if [ "$code" -eq 2 ] && [ ! -s "$tmp/guard-out" ] && [ "$(wc -l <"$tmp/guard-err")" -eq 1 ]; then pass=$((pass + 1))
else fail=$((fail + 1)); echo "FAIL  an unwritable log keeps the refusal and its one-line message (exit $code): $(cat "$tmp/guard-out" "$tmp/guard-err")"; fi

# --- review-reader / review-replier (Address review on PR #N) -------------------------
reply="$proj/.tdd-team/reply.md"
for a in review-reader review-replier; do
  allow $a 'git status'
  allow $a 'git log --oneline -3'
  allow $a 'git rev-parse --absolute-git-dir'
  deny  $a 'git push -u origin feat/1-thing'
  deny  $a 'git commit -m x'
  deny  $a 'gh pr merge 12 --squash'
  deny  $a 'gh api graphql -f query=x'
  deny  $a 'gh pr comment 12 --body x'
  deny  $a "$T/tdd-review read 12 13"
  deny  $a "$T/tdd-review resolve PRRT_a"
  deny  $a "$T/tdd-release --dry-run"
  deny_write $a "$proj/src/a.ts"
  deny_write $a "$body"
done
allow review-reader "$T/tdd-review read 12"
deny  review-reader "$T/tdd-review read 0"
deny  review-reader "$T/tdd-review read x"
deny  review-reader "$T/tdd-review read 12; rm -rf src"
deny  review-reader "$T/tdd-review reply 12 R1-1"
deny_write review-reader "$reply"
allow review-replier "$T/tdd-review reply 12 R1-1"
allow review-replier "$T/tdd-review reply 3 R12-104"
deny  review-replier "$T/tdd-review reply 12 r1-1"
deny  review-replier "$T/tdd-review reply 12 R1"
deny  review-replier "$T/tdd-review reply 12 R1-1 extra"
deny  review-replier "$T/tdd-review reply 12"
deny  review-replier "$T/tdd-review read 12"
allow_write review-replier "$reply"
check allow review-replier Edit "$reply"
deny_write review-replier "$proj/.tdd-team/reply.md.bak"
deny_write review-replier "$proj/.tdd-team/../.tdd-team/reply.md"
deny_write review-replier "$proj/reply.md"
mkdir -p "$proj/.tdd-team" && ln -s "$proj/src/a.ts" "$proj/.tdd-team/reply.md"
deny_write review-replier "$reply"
rm -f "$proj/.tdd-team/reply.md"
for a in implementer test-writer git-publisher committer; do deny_write $a "$reply"; deny $a "$T/tdd-review reply 12 R1-1"; deny $a "$T/tdd-review read 12"; done

# --- issue-filer (found items) and the analyst's read of them -------------------------
issuef="$proj/.tdd-team/issue.md"
f=issue-filer
allow $f "$T/tdd-issue list"
allow $f "$T/tdd-issue file bug"
allow $f "$T/tdd-issue file debt"
allow $f "$T/tdd-issue file test"
allow $f "$T/tdd-issue file docs"
allow $f "$T/tdd-issue file question"
allow $f "$T/tdd-issue file security low"
allow $f "$T/tdd-issue file security critical"
allow $f 'git status'
allow $f 'git rev-parse --absolute-git-dir'
allow $f "grep -rn 'token' src"
deny  $f "$T/tdd-issue file security"
deny  $f "$T/tdd-issue file security urgent"
deny  $f "$T/tdd-issue file bug high"
deny  $f "$T/tdd-issue file feature"
deny  $f "$T/tdd-issue list --all"
deny  $f "$T/tdd-issue file bug; rm -rf src"
deny  $f 'gh issue create --title x --body y'
deny  $f 'gh api -X POST repos/o/r/security-advisories'
deny  $f 'gh issue close 3'
deny  $f 'git push -u origin feat/1-thing'
deny  $f 'git commit -m x'
deny  $f "$T/tdd-review reply 12 R1-1"
allow_write $f "$issuef"
check allow $f Edit "$issuef"
deny_write $f "$proj/.tdd-team/issue.md.bak"
deny_write $f "$proj/.tdd-team/../.tdd-team/issue.md"
deny_write $f "$proj/issue.md"
deny_write $f "$proj/src/a.ts"
deny_write $f "$body"
deny_write $f "$reply"
mkdir -p "$proj/.tdd-team" && ln -s "$proj/src/a.ts" "$issuef"
deny_write $f "$issuef"
rm -f "$issuef"
allow requirements-analyst "$T/tdd-issue list"
deny  requirements-analyst "$T/tdd-issue file bug"
deny  requirements-analyst "$T/tdd-issue file security high"
for a in implementer test-writer git-publisher committer review-replier code-reviewer; do
  deny_write $a "$issuef"; deny $a "$T/tdd-issue file bug"; deny $a "$T/tdd-issue list"
done

# --- Xcode result bundles: read-only test-results queries on bundles under build/ ------------
mkdir -p "$proj/build/Test.xcresult" "$proj/build/ci/Run 1.xcresult" "$tmp/outside.xcresult"
ln -s "$tmp/outside.xcresult" "$proj/build/escape.xcresult"
ln -s "$tmp" "$proj/build/up"
xr='xcrun xcresulttool get test-results'
for a in verifier test-writer test-reviewer implementer refactorer tdd-team:verifier; do
  allow $a "$xr summary --path build/Test.xcresult"
  allow $a "$xr tests --path build/Test.xcresult --compact"
  allow $a "$xr test-details --test-id 'MyAppTests/testAverage()' --path build/Test.xcresult"
done
allow verifier "$xr summary --path=build/Test.xcresult"
allow verifier "$xr summary --path build/Test.xcresult/"
allow verifier "$xr summary --path $proj/build/Test.xcresult"
allow verifier "$xr summary --path 'build/ci/Run 1.xcresult'"
allow verifier "$xr test-details --test-id=MyAppTests/testAverage --path build/Test.xcresult"
allow verifier "$xr summary --compact --path build/Missing.xcresult"
# where the Swift template's -derivedDataPath build/DerivedData leaves each run's bundle
mkdir -p "$proj/build/DerivedData/Logs/Test/Test-Shop-2026.12.19_15-00-00-+0100.xcresult"
allow verifier 'ls -t build/DerivedData/Logs/Test'
allow test-writer "$xr tests --compact --path build/DerivedData/Logs/Test/Test-Shop-2026.12.19_15-00-00-+0100.xcresult"
for a in committer version-manager doc-writer; do deny $a "$xr summary --path build/Test.xcresult"; done
# in double quotes a backslash is itself, unless $ ` " \\ follows: grep patterns need it
allow verifier 'grep -nE "\*\* TEST|error:" package.json'; allow test-writer 'grep -n "enum Goal\|struct Goal" package.json'
deny verifier 'grep -n "\$HOME" package.json'; deny verifier 'grep -n "a\\\\b" package.json'; allow verifier 'grep -n "a\"b" package.json'; allow verifier "grep -n 'a'\\''b' package.json"; deny verifier "grep -n a\\ b package.json"; deny verifier "grep -n a\\'b package.json; ls"; deny verifier 'grep -n "\`id\`" package.json'
# outside build/, outside the project, or through a symlink out
deny  verifier "$xr summary --path Test.xcresult"
deny  verifier "$xr summary --path DerivedData/Test.xcresult"
deny  verifier "$xr summary --path build/../Test.xcresult"
deny  verifier "$xr summary --path build/./Test.xcresult"
deny  verifier "$xr summary --path build/up/outside.xcresult"
deny  verifier "$xr summary --path build/escape.xcresult"
deny  verifier "$xr summary --path $tmp/outside.xcresult"
deny  verifier "$xr summary --path /tmp/build/Test.xcresult"
deny  verifier "$xr summary --path build/Test"
deny  verifier "$xr summary --path build/.xcresult"
deny  verifier "$xr summary --path ~/build/Test.xcresult"
# shape: subcommand, options, values
deny  verifier "$xr summary"
deny  verifier "$xr test-details --path build/Test.xcresult"
deny  verifier "$xr tests --test-id x --path build/Test.xcresult"
deny  verifier "$xr summary --path build/Test.xcresult --path build/Other.xcresult"
deny  verifier "$xr test-details --test-id a --test-id b --path build/Test.xcresult"
deny  verifier "$xr summary --path"
deny  verifier "$xr summary --path --compact"
deny  verifier "$xr summary --path= "
deny  verifier "$xr summary --compact --compact --path build/Test.xcresult"
deny  verifier "$xr summary --path build/Test.xcresult extra"
deny  verifier "$xr summary --path build/Test.xcresult --output-path build/x"
deny  verifier "$xr activities --test-id x --path build/Test.xcresult"
deny  verifier "$xr metrics --path build/Test.xcresult"
deny  verifier "$xr insights --path build/Test.xcresult"
deny  verifier 'xcrun xcresulttool get --path build/Test.xcresult'
deny  verifier 'xcrun xcresulttool get object --legacy --format json --path build/Test.xcresult'
deny  verifier 'xcrun xcresulttool export attachments --path build/Test.xcresult --output-path build/out'
deny  verifier 'xcrun xcresulttool merge build/Test.xcresult build/Test.xcresult --output-path build/m.xcresult'
deny  verifier 'xcrun xcresulttool metadata add-external-location --path build/Test.xcresult'
deny  verifier 'xcrun xcresulttool'
deny  verifier "xcrun --sdk iphoneos xcresulttool get test-results summary --path build/Test.xcresult"
deny  verifier "xcrun -r xcresulttool get test-results summary --path build/Test.xcresult"
deny  verifier "TOOLCHAINS=x $xr summary --path build/Test.xcresult"
deny  verifier "$xr summary --path build/Test.xcresult; rm -rf src"
deny  verifier "$xr summary --path build/*.xcresult"
deny  verifier 'xcrun simctl list'
for a in committer version-manager git-publisher code-reviewer orchestrator requirements-analyst; do
  deny $a "$xr summary --path build/Test.xcresult"
done

# --- simulator-runner: one targeted xcodebuild test, results from the bundle -------------------
sr=simulator-runner
dest="-destination 'platform=iOS Simulator,name=iPhone Duo'"
mkdir -p "$proj/SwiftQuest.xcodeproj" "$proj/build/old.xcresult"
ln -s "$tmp" "$proj/build/out"
allow $sr "xcodebuild test -scheme SwiftQuest $dest -only-testing:SwiftQuestUITests/DuoPoseUITests/testLessonsInEveryPose -derivedDataPath build/dd-unit -resultBundlePath build/duo-dark-6.xcresult"
allow tdd-team:$sr "xcodebuild test -scheme SwiftQuest $dest -quiet"
allow $sr "xcodebuild test -project SwiftQuest.xcodeproj -scheme SwiftQuest $dest -testPlan Dark -only-testing SwiftQuestUITests -skip-testing:SwiftQuestUITests/Slow -derivedDataPath build/DerivedData -resultBundlePath build/runs/r1.xcresult -enableCodeCoverage NO -test-iterations 3 -retry-tests-on-failure -collect-test-diagnostics on-failure -parallel-testing-enabled NO"
allow $sr "xcodebuild test -scheme SwiftQuest -destination 'platform=iOS Simulator,name=iPhone 16,OS=18.2' -destination 'platform=iOS Simulator,name=iPad Air' -only-test-configuration 'Dark Mode' -testLanguage fr -testRegion FR"
allow $sr "xcodebuild test -scheme SwiftQuest $dest -resultBundlePath $proj/build/abs.xcresult"
allow $sr 'xcrun simctl list devices available'
allow $sr 'xcrun simctl list devices available -j'
allow $sr 'xcrun simctl list runtimes'
allow $sr "$xr summary --path build/Test.xcresult"
allow $sr "$xr test-details --test-id 'DuoPoseUITests/testLessonsInEveryPose()' --path build/Test.xcresult"
allow $sr 'xcrun xcresulttool export attachments --path build/Test.xcresult --output-path build/duo-attachments'
allow $sr "xcrun xcresulttool export attachments --path build/Test.xcresult --output-path build/a --only-failures --test-id 'DuoPoseUITests/testLessonsInEveryPose()'"
allow $sr 'ls -t build'
allow $sr "find build -name '*.png'"
# no build settings, config files, toolchains, archives or other actions
deny  $sr "xcodebuild test -scheme SwiftQuest $dest OTHER_SWIFT_FLAGS=-DX"
deny  $sr "xcodebuild test -scheme SwiftQuest $dest CC=/tmp/evil"
deny  $sr "xcodebuild test -scheme SwiftQuest $dest -xcconfig evil.xcconfig"
deny  $sr "xcodebuild test -scheme SwiftQuest $dest -toolchain evil"
deny  $sr "xcodebuild test -scheme SwiftQuest $dest -archivePath build/a.xcarchive"
deny  $sr "xcodebuild test -scheme SwiftQuest $dest -resultBundleVersion 3"
deny  $sr "xcodebuild build -scheme SwiftQuest $dest"
deny  $sr "xcodebuild test-without-building -scheme SwiftQuest $dest"
deny  $sr "xcodebuild -scheme SwiftQuest test $dest"
deny  $sr 'xcodebuild -list'
deny  $sr "xcodebuild test $dest"
deny  $sr "xcodebuild test -scheme A -scheme B $dest"
deny  $sr "xcodebuild test -scheme SwiftQuest $dest -quiet | tail"
deny  $sr "xcodebuild test -scheme SwiftQuest $dest; rm -rf src"
deny  $sr "xcodebuild test -scheme '\$(id)' $dest"
deny  $sr "xcodebuild test -scheme SwiftQuest -destination 'platform=iOS,name=Phone'"
deny  $sr "xcodebuild test -scheme SwiftQuest -destination 'platform=macOS'"
deny  $sr "xcodebuild test -scheme SwiftQuest -destination"
deny  $sr "xcodebuild test -scheme SwiftQuest $dest -only-testing:'A B'"
allow $sr "xcodebuild test -scheme SwiftQuest $dest '-only-testing:UITests/Serial/QuizTests/wrongAnswer()' -skip-testing 'UITests/Serial/QuizTests/adds(count:to:)'"
deny  $sr "xcodebuild test -scheme SwiftQuest $dest '-only-testing:UITests/a(b c)'"
deny  $sr "xcodebuild test -scheme SwiftQuest $dest -enableCodeCoverage maybe"
deny  $sr "xcodebuild test -scheme SwiftQuest $dest -test-iterations 0"
# output only under build/, new bundles, inside the project
deny  $sr "xcodebuild test -scheme SwiftQuest $dest -derivedDataPath DerivedData"
deny  $sr "xcodebuild test -scheme SwiftQuest $dest -derivedDataPath build/../dd"
deny  $sr "xcodebuild test -scheme SwiftQuest $dest -derivedDataPath /tmp/build/dd"
deny  $sr "xcodebuild test -scheme SwiftQuest $dest -derivedDataPath build/out/dd"
deny  $sr "xcodebuild test -scheme SwiftQuest $dest -resultBundlePath build/r"
deny  $sr "xcodebuild test -scheme SwiftQuest $dest -resultBundlePath r.xcresult"
deny  $sr "xcodebuild test -scheme SwiftQuest $dest -resultBundlePath build/old.xcresult"
deny  $sr "xcodebuild test -scheme SwiftQuest $dest -resultBundlePath build/out/r.xcresult"
deny  $sr "xcodebuild test -project ../Other.xcodeproj -scheme SwiftQuest $dest"
deny  $sr "xcodebuild test -project $proj/SwiftQuest.xcodeproj -scheme SwiftQuest $dest"
deny  $sr "xcodebuild test -workspace SwiftQuest.xcodeproj -scheme SwiftQuest $dest"
# simctl: list, appearance of one simulator, boot by UDID; nothing else
u=0F1E2D3C-4B5A-6978-8796-A5B4C3D2E1F0
allow $sr "xcrun simctl ui $u appearance"
allow $sr "xcrun simctl ui $u appearance dark"
allow $sr "xcrun simctl ui $u appearance light"
allow $sr 'xcrun simctl ui booted appearance dark'
allow $sr "xcrun simctl boot $u"
allow $sr "xcrun simctl boot 0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0"
deny  $sr "xcrun simctl ui $u appearance auto"
deny  $sr "xcrun simctl ui $u appearance dark light"
deny  $sr "xcrun simctl ui $u content_size extra-large"
deny  $sr "xcrun simctl ui $u increase_contrast enabled"
deny  $sr "xcrun simctl ui 'iPhone Duo' appearance dark"
deny  $sr "xcrun simctl ui all appearance dark"
deny  $sr "xcrun simctl ui $u"
deny  $sr "xcrun simctl ui ${u}0 appearance dark"
deny  $sr "xcrun simctl ui $u appearance dark; rm -rf src"
deny  $sr 'xcrun simctl boot booted'
deny  $sr "xcrun simctl boot $u --arch=x86_64"
deny  $sr "xcrun simctl shutdown $u"
deny  $sr "xcrun simctl spawn $u launchctl list"
deny  $sr "xcrun simctl status_bar $u override --time 9:41"
deny  $sr 'xcrun simctl boot "iPhone Duo"'
deny  $sr 'xcrun simctl erase all'
deny  $sr 'xcrun simctl list devices extra'
deny  $sr 'xcrun simctl'
# xcresulttool export: attachments only, into build/, never into a bundle
deny  $sr 'xcrun xcresulttool export attachments --path build/Test.xcresult'
deny  $sr 'xcrun xcresulttool export attachments --path build/Test.xcresult --output-path out'
deny  $sr 'xcrun xcresulttool export attachments --path build/Test.xcresult --output-path build/out/x'
deny  $sr 'xcrun xcresulttool export attachments --path build/Test.xcresult --output-path build/Test.xcresult/x'
deny  $sr 'xcrun xcresulttool export attachments --path build/escape.xcresult --output-path build/a'
deny  $sr 'xcrun xcresulttool export diagnostics --path build/Test.xcresult --output-path build/a'
deny  $sr 'xcrun xcresulttool export object --legacy --path build/Test.xcresult --output-path build/a --id x --type file'
deny  $sr 'xcrun xcresulttool merge build/Test.xcresult build/old.xcresult --output-path build/m.xcresult'
# no writes, no git, nothing else
deny_write $sr "$proj/src/a.ts"
deny_write $sr "$proj/build/notes.md"
deny  $sr 'git status'
deny  $sr 'swift test'
deny  $sr 'rm -rf build'
deny  $sr 'open -a Simulator'
# other roles keep their narrower rules
for a in verifier test-writer implementer orchestrator; do
  deny $a "xcodebuild test -scheme SwiftQuest $dest -only-testing:SwiftQuestUITests -resultBundlePath build/x.xcresult"
  deny $a 'xcrun xcresulttool export attachments --path build/Test.xcresult --output-path build/a'
  deny $a 'xcrun simctl ui booted appearance dark'
done

# --- extra test suites: paths.json → commands.test_suites ---------------------------------------
cp "$proj/.claude/paths.json" "$tmp/paths.suites.json"
suites() { jq --argjson s "$1" '.commands.test_suites = $s' "$tmp/paths.suites.json" >"$proj/.claude/paths.json"; }
says() {   # says AGENT CMD TEXT : the guard refuses CMD and its message contains TEXT
  local out
  out=$(cd "$proj" && CLAUDE_PROJECT_DIR="$proj" "$shell" "$guard" 2>&1 >/dev/null <<<"$(jq -cn --arg a "$1" --arg c "$(quoted "$2")" --arg d "$proj" '{agent_type:$a,tool_name:"Bash",tool_input:{command:$c},cwd:$d}')")
  case "$out" in
    *"$3"*) pass=$((pass + 1)) ;;
    *) fail=$((fail + 1)); printf 'FAIL  message lacks "%s"  [%s] %s: %s\n' "$3" "$1" "$2" "$out" ;;
  esac
}
suites '{"shell": "zsh -f tools/screenshots/tests/run.zsh", "e2e_ui-2": "bun run e2e"}'
for r in test-writer test-reviewer implementer refactorer verifier committer version-manager merge-guard; do
  allow $r 'zsh -f tools/screenshots/tests/run.zsh'
  allow $r 'zsh -f tools/screenshots/tests/run.zsh tools/screenshots/tests/frame.test.zsh'
  allow $r 'bun run e2e'
  allow $r 'bun test'                                   # the main suite is unchanged
  deny  $r 'zsh -f tools/screenshots/tests/other.zsh'  # not a configured suite
  deny  $r 'zsh -f tools/screenshots/tests'
  deny  $r 'zsh tools/screenshots/tests/run.zsh'        # words must match from the start
  deny  $r 'zsh -f tools/screenshots/tests/run.zsh; rm -rf src'
  deny  $r 'zsh -f tools/screenshots/tests/run.zsh && rm -rf src'
  deny  $r 'zsh -f tools/screenshots/tests/run.zsh | tee x'
  deny  $r 'zsh -f tools/screenshots/tests/run.zsh > out.txt'
  deny  $r 'shell'                                      # the suite name is not a command
done
for r in requirements-analyst architect branch-preparer code-reviewer architecture-guard security-reviewer \
  comment-cleaner doc-writer git-publisher review-reader review-replier issue-filer orchestrator simulator-runner; do
  deny $r 'zsh -f tools/screenshots/tests/run.zsh'
  deny $r 'bun run e2e'
done
# a folder of this checkout, written with its full path, is the same command; another checkout's is not
mkdir -p "$proj/tools/v" "$tmp/seed/tools/v"; suites '{"v": "bun --cwd tools/v test", "pool": "xcodebuild test {destinations}"}'
for a in implementer test-writer; do
  allow $a "bun --cwd $proj/tools/v test"; allow $a "bun --cwd $proj/tools/v test a.test.ts"
  for c in "bun --cwd $tmp/seed/tools/v test" "bun --cwd $proj/tools/w test" "bun --cwd $proj/tools/v/../v test" "bun --cwd $proj/tools/v build" "$proj/bun --cwd tools/v test"; do deny $a "$c"; done
done
says implementer 'bun --cwd tools/v build' 'command not allowed for implementer'
out=$(cd "$proj" && CLAUDE_PROJECT_DIR="$proj" "$shell" "$guard" 2>&1 >/dev/null <<<"$(jq -cn --arg d "$proj" '{agent_type:"implementer",tool_name:"Bash",tool_input:{command:"bun x"},cwd:$d}')")
case "$out" in *pool*) fail=$((fail + 1)); echo "FAIL  a suite with a place to fill is no mistake: $out" ;; *) pass=$((pass + 1)) ;; esac
rm -r "$proj/tools/v"
# malformed entries are ignored and named in the refusal; the valid ones still work
suites '{"ok": "bun run e2e", "Bad Name": "zsh x.zsh", "../x": "zsh y.zsh", "num": 3, "empty": "", "chain": "zsh a.zsh && rm -rf src", "sub": "zsh $(whoami).zsh"}'
allow verifier 'bun run e2e'
deny  verifier 'zsh x.zsh'
deny  verifier 'zsh y.zsh'
deny  verifier 'zsh a.zsh'
deny  verifier '3'
says  verifier 'zsh x.zsh' '"Bad Name"'
says  verifier 'zsh x.zsh' '"../x"'
says  verifier 'zsh x.zsh' '"num"'
says  verifier 'zsh x.zsh' '"empty"'
says  verifier 'zsh a.zsh' 'test_suites.chain ignored'
says  verifier 'zsh a.zsh' 'test_suites.sub ignored'
# not an object, empty or missing: nothing extra is allowed, nothing crashes
for s in '"zsh run.zsh"' '["zsh run.zsh"]' 'null' '{}' '3'; do
  suites "$s"
  allow verifier 'bun test'
  deny  verifier 'zsh run.zsh'
done
suites '"zsh run.zsh"'
says  verifier 'zsh run.zsh' 'commands.test_suites is not an object'
jq 'del(.commands.test_suites)' "$tmp/paths.suites.json" >"$proj/.claude/paths.json"
allow test-writer 'bun test'
deny  test-writer 'zsh -f tools/screenshots/tests/run.zsh'
jq '.commands = {"test_suites": {"shell": "zsh run.zsh"}}' "$tmp/paths.suites.json" >"$proj/.claude/paths.json"
allow test-writer 'zsh run.zsh'                     # a suite without a main test command still works
deny  test-writer 'bun test'
cp "$tmp/paths.suites.json" "$proj/.claude/paths.json"

# --- extra suites: object form {command, paths}, top-level test_suites -------------------------------
suites '{"shell": {"command": "zsh -f tools/x/run.zsh", "paths": ["tools/x/*"]}, "plain": "zsh run.zsh"}'
allow verifier 'zsh -f tools/x/run.zsh'
allow verifier 'zsh run.zsh'                                 # the string form still works
allow test-writer 'zsh -f tools/x/run.zsh'
deny  verifier 'zsh -f tools/y/run.zsh'
suites '{"bad": {"paths": ["x/*"]}}'
says  verifier 'zsh x' 'test_suites entries ignored'
jq '.test_suites = {"top": {"command": "zsh top.zsh", "paths": ["t/*"]}} | del(.commands.test_suites)' "$tmp/paths.suites.json" >"$proj/.claude/paths.json"
allow verifier 'zsh top.zsh'                                  # top-level test_suites, as in the docs
allow implementer 'zsh top.zsh'
cp "$tmp/paths.suites.json" "$proj/.claude/paths.json"

# --- final suites (UI tests): whole only by the verifier, one changed test by whoever works on it ---------------
suites '{"e2e": {"command": "bunx playwright test", "test_targeted": "bunx playwright test {tests}", "paths": ["e2e/*"], "final": true}, "shell": "zsh run.zsh"}'
allow verifier 'bunx playwright test'
for a in test-writer test-reviewer implementer refactorer committer version-manager merge-guard; do
  deny  $a 'bunx playwright test'
  allow $a 'zsh run.zsh'                                      # other suites as before
done
says  implementer 'bunx playwright test' 'this is not a blocker'
for a in test-writer test-reviewer implementer refactorer verifier; do allow $a 'bunx playwright test e2e/menu.test.ts'; done
deny  test-writer 'bunx playwright test --ui'
deny  test-writer 'bunx playwright test e2e/menu.test.ts --headed'
deny  committer 'bunx playwright test e2e/menu.test.ts'
suites '{"e2e": {"command": "bunx playwright test", "test_targeted": "bunx playwright test {tests}", "final": false}}'
allow implementer 'bunx playwright test'                      # not final
suites '{"e2e": {"command": "bunx playwright test", "final": "yes"}}'
deny  verifier 'bunx playwright test'
says  verifier 'bunx playwright test' 'test_suites entries ignored'
cp "$tmp/paths.suites.json" "$proj/.claude/paths.json"

# --- targeted test command: commands.test_targeted with {tests} --------------------------------------
cp "$proj/.claude/paths.json" "$tmp/paths.tt.json"
tt() { jq --arg t "$1" '.commands.test_targeted = $t' "$tmp/paths.tt.json" >"$proj/.claude/paths.json"; }
tt 'bunx vitest run {tests}'
for a in test-writer test-reviewer implementer refactorer verifier; do
  allow $a 'bunx vitest run test/a.test.ts'
  allow $a 'bunx vitest run test/a.test.ts src/menu/b.test.ts'
done
for a in committer merge-guard git-publisher doc-writer issue-filer requirements-analyst; do
  deny $a 'bunx vitest run test/a.test.ts'                          # roles that may not run tests at all
done
deny  verifier 'bunx vitest run --watch test/a.test.ts'                # options are not test ids
deny  verifier 'bunx vitest run test/a.test.ts --update-snapshots'
deny  verifier 'bunx vitest run ../outside.test.ts'
deny  verifier 'bunx vitest run test/../../x.test.ts'
deny  verifier 'bunx vitest run "test/a b.test.ts"'
deny  verifier 'bunx vitest run test/a.test.ts; rm -rf src'
tt "xcodebuild test -scheme App -destination 'platform=iOS Simulator,name=iPhone 16' -only-testing:{tests} -quiet"
allow verifier "xcodebuild test -scheme App -destination 'platform=iOS Simulator,name=iPhone 16' -only-testing:AppTests/CartTests -quiet"
allow verifier "xcodebuild test -scheme App -destination 'platform=iOS Simulator,name=iPhone 16' -only-testing:AppTests/CartTests -only-testing:AppTests/PriceTests/testA -quiet"
deny  verifier "xcodebuild test -scheme App -destination 'platform=iOS Simulator,name=iPhone 16' -quiet"     # no test: not targeted
deny  verifier "xcodebuild test -scheme App -destination 'platform=iOS Simulator,name=iPhone 16' -only-testing:AppTests/CartTests -skip-testing:AppTests/X -quiet"
deny  verifier "xcodebuild test -scheme Other -destination 'platform=iOS Simulator,name=iPhone 16' -only-testing:AppTests/CartTests -quiet"
deny  verifier "xcodebuild test -scheme App -destination 'platform=iOS Simulator,name=iPhone 16' -only-testing:-x -quiet"
tt "swift test --filter '{tests:|}'"            # quoted, or the shell would read | as a pipe
allow verifier 'swift test --filter AppTests/CartTests'
allow verifier "swift test --filter 'AppTests.CartTests|AppTests.PriceTests'"
allow verifier "swift test --filter 'AppTests/CartTests|AppTests/PriceTests'"
deny  verifier 'swift test --filter AppTests/CartTests|AppTests/PriceTests'   # a real pipe
deny  verifier 'swift test --filter AppTests/CartTests AppTests/PriceTests'
deny  verifier "swift test --filter 'AppTests/.*'"
deny  verifier "swift test --filter 'AppTests/(a|b)'"
deny  verifier "swift test --filter 'AppTests/CartTests|'"
deny  verifier "swift test --filter '|AppTests/CartTests'"
tt 'swift test'
deny  verifier 'swift test foo'                                # a template without {tests} allows nothing
jq 'del(.commands.test_targeted)' "$tmp/paths.tt.json" >"$proj/.claude/paths.json"
deny  verifier 'bunx vitest run test/a.test.ts'                 # not configured: only the plain commands

# --- test-select, diff-coverage, wait-result ------------------------------------------------------------
for a in test-writer test-reviewer implementer refactorer verifier; do
  allow $a "$T/test-select"
  allow $a "$T/test-select --base origin/main"
done
deny  verifier "$T/test-select --base --upload-pack=x"
deny  verifier "$T/test-select --all"
deny  committer "$T/test-select"
deny  simulator-runner "$T/test-select"
deny  verifier 'test-select'                                    # bare name
for a in implementer refactorer verifier; do allow $a "$T/complexity"; allow $a "$T/complexity --all"; allow $a "$T/complexity --all src"; done
deny  test-writer "$T/complexity"
deny  verifier "$T/complexity src"
deny  verifier "$T/complexity --all src test"
deny  verifier "$T/complexity --all /etc"
for a in test-writer test-reviewer verifier; do allow $a "$T/test-audit"; allow $a "$T/test-audit test"; allow $a "$T/test-audit --times build/r.xml"; done
deny  implementer "$T/test-audit"
deny  verifier "$T/test-audit --times"
deny  verifier "$T/test-audit ../other"
allow verifier "$T/gate mutation src/a.ts src/b.ts"
for c in 'test/a.test.ts' README.md /etc/hosts ../x.ts -r 'src/a.ts --final'; do deny verifier "$T/gate mutation $c"; done
deny  implementer "$T/gate mutation src/a.ts"
allow verifier "$T/mutation-files"
deny  verifier "$T/mutation-files --base x"
allow verifier "$T/mutation-files --runs"
deny  verifier "$T/mutation-files --runs x"
deny  test-writer "$T/mutation-files --runs"
deny  test-writer "$T/mutation-files"
allow verifier "$T/diff-coverage --lcov coverage/lcov.info"
allow verifier "$T/diff-coverage --base origin/main --lcov coverage/lcov.info"
allow verifier "$T/diff-coverage --xcresult build/DerivedData/Logs/Test/Run.xcresult"
deny  verifier "$T/diff-coverage --lcov /etc/passwd"
deny  verifier "$T/diff-coverage --lcov ../x.info"
deny  verifier "$T/diff-coverage --xcresult /tmp/R.xcresult"
deny  verifier "$T/diff-coverage --xcresult build/R.txt"
deny  verifier "$T/diff-coverage"
deny  test-writer "$T/diff-coverage --lcov coverage/lcov.info"
allow verifier "$T/wait-result build/R.xcresult 9"
allow simulator-runner "$T/wait-result build/R.xcresult 9"
allow verifier "$T/wait-result build/out.txt 1"
deny  verifier "$T/wait-result /tmp/R.xcresult 9"
deny  verifier "$T/wait-result build/R.xcresult 0"
deny  verifier "$T/wait-result build/R.xcresult 61"
deny  verifier "$T/wait-result build/R.xcresult"
deny  verifier "$T/wait-result -x 5"
deny  test-writer "$T/wait-result build/R.xcresult 9"
for c in sleep 'sleep 60' 'ps aux' date; do deny verifier "$c"; done    # waiting goes through wait-result
for a in verifier simulator-runner test-writer implementer refactorer; do
  allow $a "$T/artifact add build/R.xcresult"
  allow $a "$T/artifact add build/R.xcresult coverage/lcov.info"
done
allow committer "$T/artifact list"
deny  committer "$T/artifact add build/R.xcresult"
deny  verifier "$T/artifact add /tmp/x"
deny  verifier "$T/artifact add build/ok ../x"
deny  verifier "$T/artifact add --force"
deny  verifier "$T/artifact add"
deny  verifier "$T/artifact list --branch main x"
for a in verifier simulator-runner committer merge-guard git-publisher; do
  deny $a "$T/artifact clean"
  deny $a "$T/artifact clean --yes"
done
deny  verifier 'artifact add build/R.xcresult'                     # bare name
says  verifier "$T/artifact clean --yes" 'the person runs artifact clean'
cp "$tmp/paths.suites.json" "$proj/.claude/paths.json"

# --- what a pull request may say, a commit message that is a little long, grep's short context options --------------
for x in "--title 'written by Claude' --body x" "--title x --body 'Generated with a tool'" "--title x --body '<!-- claude-projects-attribution: {\"github_login\":\"\"} -->'" "--title=x --body='AI made this'"; do
  says git-publisher "gh pr create --base main --head feat/1-thing $x" 'take it out'
  says git-publisher "gh pr edit 12 $x" 'take it out'
done
printf 'What changed\n<!-- claude-projects-attribution: {"github_login":"x"} -->\n' >"$body"
says git-publisher "gh pr create --base main --head feat/1-thing --title x --body-file $body" 'take it out'
says git-publisher "gh pr edit 12 -F $body" 'take it out'
printf 'We maintain the email chain <!-- a note -->\n' >"$body"; allow git-publisher "gh pr edit 12 --body-file $body"; rm -f "$body"
says committer 'git commit -m "♻️ refactor: xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx (coverage: 85.00%)"' 'take 3 or more out'
for g in 'grep -rnA5 total src' 'grep -A5 total src/a.ts' 'grep -inC2 total src/a.ts'; do allow implementer "$g"; done
for g in 'grep -rfA5 total src' 'grep -A5x total src'; do deny implementer "$g"; done

# --- simulator pool: devices (read-only for agents) and device-run (needs_device) ---------------------------------
# Swift mutation: without a devices list muter runs directly; with one, only through device-run
jq '.stack = "swift" | .commands.mutation = "muter run --files-to-mutate"' "$tmp/paths.suites.json" >"$proj/.claude/paths.json"
allow verifier 'muter run --files-to-mutate src/a.ts'
deny  implementer 'muter run --files-to-mutate src/a.ts'
jq '.stack = "swift" | .devices = ["iPhone 16"] | .commands.mutation = "muter run --files-to-mutate"' "$tmp/paths.suites.json" >"$proj/.claude/paths.json"
deny  verifier 'muter run --files-to-mutate src/a.ts'
allow verifier "\"$T/device-run\" mutation src/a.ts"
# mutation_packages: a package has a run of its own, through device-run, with or without a devices list
pk='.stack = "swift" | .src += ["Pk/*"] | .mutation_packages = ["Pk/Core"] | .commands.mutation = "muter run --files-to-mutate"'
mkdir -p "$proj/Pk/Core" "$proj/Pk/Kit"; touch "$proj/Pk/Core/"{a,b}.swift "$proj/Pk/Kit/a.swift"
for d in '' ' | .devices = ["iPhone 16"]'; do
  jq "$pk$d" "$tmp/paths.suites.json" >"$proj/.claude/paths.json"
  allow verifier "\"$T/device-run\" mutation Pk/Core/a.swift Pk/Core/b.swift"
  deny  verifier "\"$T/device-run\" mutation Pk/Core/a.swift src/a.ts"
  allow verifier "\"$T/device-run\" --timeout 9 mutation --changed Pk/Core/a.swift Pk/Core/b.swift"
  deny  verifier "\"$T/device-run\" mutation --changed Pk/Core/a.swift src/a.ts"
  deny  verifier "\"$T/device-run\" mutation --changed"
  deny  verifier "\"$T/device-run\" mutation Pk/Core/a.swift --changed"
  deny  test-writer "\"$T/device-run\" mutation --changed Pk/Core/a.swift"
  deny  verifier "\"$T/device-run\" --timeout 9 mutation Pk/Kit/a.swift Pk/Core/a.swift"
  says  verifier "\"$T/device-run\" mutation Pk/Core/a.swift src/a.ts" 'a run each'
  deny  verifier 'muter run --files-to-mutate Pk/Core/a.swift'
  deny  verifier 'muter run --files-to-mutate src/a.ts,Pk/Core/a.swift'
done
jq "$pk" "$tmp/paths.suites.json" >"$proj/.claude/paths.json"
allow verifier 'muter run --files-to-mutate src/a.ts,Pk/Kit/a.swift'
# mutation_mac: the same for files whose tests run on the Mac
for d in '' ' | .devices = ["iPhone 16"]'; do
  jq "$pk | del(.mutation_packages) | .mutation_mac = [\"Pk/Core\"]$d" "$tmp/paths.suites.json" >"$proj/.claude/paths.json"
  allow verifier "\"$T/device-run\" mutation Pk/Core/a.swift Pk/Core/b.swift"
  says  verifier "\"$T/device-run\" mutation Pk/Core/a.swift src/a.ts" 'a run each'
  deny  verifier 'muter run --files-to-mutate src/a.ts,Pk/Core/a.swift'
done
rm -r "$proj/Pk"
jq '.devices = ["iPhone 16,OS=26.0"] | .commands.test = "xcodebuild test -scheme App {destinations} -quiet" | .commands.test_targeted = "xcodebuild test -scheme App {destinations} -only-testing:{tests}" | .commands.test_suites = {"ui": {"command": "xcodebuild test -scheme UI {destinations}", "paths": ["UI/*"]}}' "$tmp/paths.suites.json" >"$proj/.claude/paths.json"
for a in test-writer test-reviewer implementer refactorer verifier committer version-manager merge-guard; do
  allow $a "$T/device-run test"
  allow $a "$T/device-run --timeout 10 test"
  allow $a "$T/device-run suite:ui UITests/CardSnapshotTests"
  deny  $a "$T/device-run suite:ui -x"
  allow $a "$T/device-run coverage"
  allow $a "$T/device-run suite:ui"
done
for a in test-writer test-reviewer implementer refactorer verifier; do
  allow $a "$T/device-run test_targeted AppTests/CartTests AppTests/PriceTests/testA"
done
deny  committer "$T/device-run test_targeted AppTests/CartTests"
deny  verifier "$T/device-run test_targeted"
deny  verifier "$T/device-run test_targeted -x"
deny  verifier "$T/device-run test_targeted ../a"
allow test-reviewer "$T/device-run test_targeted 'AppTests/CartTests/total()' 'AppTests/CartTests/adds(count:to:)'"   # as Xcode writes them
for x in "'A/b(\$x)'" "'A/b()c'" "'A/b(x)'" "'A/b(()'" "'A/b();ls'" "'()'" 'A/b()'; do deny test-reviewer "$T/device-run test_targeted $x"; done
deny  verifier "$T/device-run test extra"
deny  verifier "$T/device-run lint"
deny  verifier "$T/device-run suite:nope"
jq '.commands.test_suites.ui.final = true' "$proj/.claude/paths.json" >"$tmp/final.json" && cp "$proj/.claude/paths.json" "$tmp/notfinal.json" && cp "$tmp/final.json" "$proj/.claude/paths.json"
allow verifier "$T/device-run suite:ui"
for a in test-writer test-reviewer implementer refactorer committer version-manager merge-guard; do deny $a "$T/device-run suite:ui"; done
says  test-writer "$T/device-run suite:ui" 'this is not a blocker'
allow test-writer "$T/device-run test_targeted AppUITests/FlowTests"
cp "$tmp/notfinal.json" "$proj/.claude/paths.json"
deny  verifier "$T/device-run --timeout 999 test"
deny  verifier "$T/device-run --timeout x test"
for a in doc-writer git-publisher issue-filer requirements-analyst simulator-runner; do deny $a "$T/device-run test"; done
deny  verifier 'device-run test'                                       # bare name
says  verifier 'xcodebuild test -scheme App -destination "platform=iOS Simulator,name=iPhone 16" -quiet' 'device-run'
deny  test-writer 'xcodebuild test -scheme App -quiet'
allow simulator-runner "xcodebuild test -scheme App -destination 'platform=iOS Simulator,name=iPhone 16' -resultBundlePath build/dv1.xcresult -quiet"
for a in verifier committer simulator-runner; do
  allow $a "$T/devices list"
  allow $a "$T/devices destinations"
  allow $a "$T/devices doctor"
  allow $a "$T/devices udid 'iPhone 16'"
  deny  $a "$T/devices clone"
  deny  $a "$T/devices delete"
  deny  $a "$T/devices doctor --fix"
done
deny  verifier "$T/devices destinations --unit other"
says  verifier "$T/devices clone" 'are for the person to run'
cp "$tmp/paths.suites.json" "$proj/.claude/paths.json"
allow verifier 'bun test'                                        # no devices list: plain rules apply

# --- campaigns: the planner (the conductor and unit sessions are in unit.test.sh) ------------------------------------
allow campaign-planner 'gh issue list --label bug --json number,title'
allow campaign-planner 'gh issue view 12 --json title,body'
allow campaign-planner 'git log --oneline -5'
for a in campaign-planner requirements-analyst; do
  allow $a 'gh pr list --state open --json number,title,headRefName,files'; allow $a "gh pr list --state all --limit 30 --search '206 in:body'"
  allow $a 'gh repo view --json visibility'; allow $a 'git branch -a --no-merged main'
  deny $a 'gh pr list --web'; deny $a 'gh pr list -R other/repo'; deny $a 'gh repo view other/repo'; deny $a 'gh repo delete'; deny $a 'gh pr close 3'; deny $a 'git branch new'; deny $a 'git branch -D --merged main'
done
git -C "$proj" remote set-url origin https://github.com/acme/app.git 2>/dev/null || git -C "$proj" remote add origin https://github.com/acme/app.git
allow campaign-planner 'gh repo view acme/app --json visibility'; deny campaign-planner 'gh repo view acme/other --json visibility'; deny campaign-planner 'gh repo view acme/app acme/other'
mkdir -p "$proj/.git/tdd-team/gates/feat-1/tests"; ln -s / "$proj/.git/tdd-team/gates/out"
allow test-writer "ls -la $proj/.git/tdd-team/gates/feat-1/tests"; deny test-writer "ls $proj/.git/tdd-team/gates/out/etc"; deny test-writer "ls $proj/.git/tdd-team/gates/../.."; deny test-writer "ls $tmp"
allow campaign-planner "$T/campaign status c1"
allow campaign-planner "$T/campaign check"
allow campaign-planner "$T/campaign list"; allow conductor "$T/campaign list"; deny campaign-planner "$T/campaign --help"; deny verifier "$T/campaign list"
deny  campaign-planner "$T/campaign set c1 u1 running"
deny  campaign-planner "$T/campaign approve c1 u1 --head 0123456789abcdef0123456789abcdef01234567 --found 0 --words yes --source https://x.y"
deny  campaign-planner 'gh pr create --title x --body y'
check deny campaign-planner Write "$proj/plan.md"
deny  verifier "$T/campaign status c1"
deny  verifier "$T/preflight"
deny  verifier "$T/artifact clean --yes"
deny  verifier "$T/devices clone"
allow git-publisher "$T/campaign may-push"

# --- plugin scripts: by full path only, from this plugin's own scripts folder ----------------------
v=version-manager
deny  $v 'tdd-changelog'                                   # bare name: never relies on PATH
deny  $v 'tdd-release --dry-run'
deny  requirements-analyst 'tdd-issue list'
deny  review-reader 'tdd-review read 12'
allow $v "\"$T/tdd-release\" --dry-run"                  # quoted path, as the prompts write it
allow $v "$T/../scripts/tdd-release --dry-run"            # resolves to the same folder
mkdir -p "$tmp/elsewhere/scripts" && cp "$T/tdd-release" "$tmp/elsewhere/scripts/"
deny  $v "$tmp/elsewhere/scripts/tdd-release --dry-run"   # a copy outside the plugin
deny  $v "./scripts/tdd-release --dry-run"
deny  $v "$T/tdd-release.sh --dry-run"
# a plugin installed under a path with spaces: the quoted full path is one word
sp="$tmp/plug in/tdd-team"; mkdir -p "$sp" && cp -R "$repo/plugins/tdd-team/scripts" "$sp/"
spguard() {   # spguard AGENT CMD → exit code of the copied guard
  local p; p=$(jq -cn --arg a "$1" --arg c "$2" --arg d "$proj" '{agent_type:$a,tool_name:"Bash",tool_input:{command:$c},cwd:$d}')
  (cd "$proj" && CLAUDE_PROJECT_DIR="$proj" "$shell" "$sp/scripts/guard.sh" <<<"$p" 2>/dev/null)
}
if spguard $v "\"$sp/scripts/tdd-release\" --dry-run"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL  quoted path with a space is allowed"; fi
spguard $v "\"$T/tdd-release\" --dry-run"; rc=$?
if [ "$rc" -eq 2 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL  another install's scripts are refused"; fi

echo "guard tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
