#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/tdd-init.
# Usage: tests/tdd-init.test.sh [bash-binary]   (default: bash on PATH; CI also runs macOS /bin/bash 3.2)
# The script runs from a copy of plugins/tdd-team alone, as installed: it must find its templates
# inside the plugin, never in this repository.
# shellcheck disable=SC2016  # the bash version is expanded by the shell under test, not here
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
shell=${1:-bash}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/init-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home"
mkdir -p "$HOME"

cp -R "$repo/plugins/tdd-team" "$tmp/plugin"
init="$tmp/plugin/scripts/tdd-init"
tpl="$tmp/plugin/templates/project"

pass=0 fail=0 n=0

# --- fixture helpers ---------------------------------------------------------------
proj=""
fresh() {   # fresh [NAME] : new git repo in $proj with one commit
  n=$((n + 1))
  proj="$tmp/r$n/${1:-app}"
  mkdir -p "$proj"
  git init -q "$proj"
  git -C "$proj" commit -q --allow-empty -m init
}
run() { (cd "${dir:-$proj}" && "$shell" "$init" "$@" >"$tmp/out" 2>&1); }
paths() { cat "$proj/.claude/paths.json" 2>/dev/null; }
md() { cat "$proj/CLAUDE.md" 2>/dev/null; }

ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
expect_code() {   # expect_code NAME WANT GOT
  if [ "$3" -eq "$2" ]; then ok; else ko "$1: exit $3, want $2 ($(cat "$tmp/out"))"; fi
}
expect_out() {   # expect_out NAME TEXT : TEXT appears in the output
  if grep -qF -- "$2" "$tmp/out"; then ok; else ko "$1: output lacks '$2' ($(cat "$tmp/out"))"; fi
}
expect_has() {   # expect_has NAME HAYSTACK TEXT
  case "$2" in *"$3"*) ok ;; *) ko "$1: lacks '$3'" ;; esac
}
expect_lacks() {   # expect_lacks NAME HAYSTACK TEXT
  case "$2" in *"$3"*) ko "$1: contains '$3'" ;; *) ok ;; esac
}
expect_same() {   # expect_same NAME WANT GOT
  if [ "$2" = "$3" ]; then ok; else ko "$1"; diff <(printf '%s\n' "$2") <(printf '%s\n' "$3") | sed 's/^/      /'; fi
}
expect_absent() {   # expect_absent NAME PATH
  if [ -e "$2" ]; then ko "$1"; else ok; fi
}
expect_files() {   # expect_files NAME PATH... : every PATH is a regular file
  local name=$1 f; shift
  for f in "$@"; do
    if [ ! -f "$f" ]; then ko "$name: no $f"; return; fi
  done
  ok
}
count() { printf '%s\n' "$1" | grep -cxF -- "$2"; }

# --- preconditions -----------------------------------------------------------------
mkdir -p "$tmp/nogit"
dir="$tmp/nogit" run; expect_code 'outside git: refused' 1 $?
expect_out 'outside git: says so' 'not inside a git repository'

fresh
run --stack cobol; expect_code 'unknown stack: refused' 1 $?
run --bogus; expect_code 'unknown flag: refused' 1 $?

# --- stack detection ---------------------------------------------------------------
fresh
run; expect_code 'nothing to detect: asks for --stack' 3 $?
expect_out 'nothing to detect: names the flag' '--stack'
expect_absent 'nothing to detect: wrote paths.json' "$proj/.claude/paths.json"
expect_absent 'nothing to detect: wrote CLAUDE.md' "$proj/CLAUDE.md"

fresh; touch "$proj/pubspec.yaml" "$proj/package.json"
run; expect_code 'two stacks: asks for --stack' 3 $?
expect_out 'two stacks: lists them' 'flutter'
expect_out 'two stacks: lists them' 'typescript'
run --stack flutter; expect_code 'two stacks: --stack settles it' 0 $?
expect_has 'two stacks: --stack flutter' "$(paths)" '"stack": "flutter"'

fresh; touch "$proj/pubspec.yaml"; mkdir "$proj/integration_test"
run; expect_code 'flutter detected' 0 $?
expect_same 'flutter: template copied as is' "$(cat "$tpl/flutter/.claude/paths.json")" "$(paths)"

fresh; echo '{}' >"$proj/package.json"
run; expect_code 'typescript detected' 0 $?
expect_same 'typescript: template copied as is' "$(cat "$tpl/typescript/.claude/paths.json")" "$(paths)"

fresh; mkdir -p "$proj/ColorSort.xcodeproj"; touch "$proj/ColorSort.xcodeproj/project.pbxproj"
run; expect_code 'swift detected from .xcodeproj' 0 $?
expect_has 'swift: project name substituted' "$(paths)" '"src": ["ColorSort/*"]'
expect_has 'swift: scheme substituted' "$(paths)" '-scheme ColorSort '
expect_has 'swift: pbxproj substituted' "$(paths)" '"version": ["ColorSort.xcodeproj/project.pbxproj"]'
expect_lacks 'swift: no MyApp left' "$(paths)" 'MyApp'
expect_has 'swift: CLAUDE.md names the project too' "$(md)" '`ColorSort.xcodeproj/project.pbxproj`'
expect_lacks 'swift: no MyApp left in CLAUDE.md' "$(md)" 'MyApp'
expect_lacks 'swift: nothing to correct' "$(cat "$tmp/out")" 'correct '

fresh; touch "$proj/Package.swift"
run; expect_code 'swift detected from Package.swift' 0 $?
expect_has 'swift package: stack' "$(paths)" '"stack": "swift"'
expect_out 'swift package: asks to replace MyApp' 'MyApp'

fresh; mkdir -p "$proj/A.xcodeproj" "$proj/B.xcodeproj"
run; expect_code 'two xcodeprojs: placeholder kept' 0 $?
expect_has 'two xcodeprojs: MyApp left for the user' "$(paths)" 'MyApp'
expect_out 'two xcodeprojs: asks to replace MyApp' 'MyApp'

expect_out 'two xcodeprojs: and in CLAUDE.md' 'CLAUDE.md'

# --- --check-facts: names the files give that are not true here; writes nothing ------------------------------
facts() { run --check-facts; code=$?; }
expect_code 'two xcodeprojs: init itself still succeeds' 0 "$(run >/dev/null; echo $?)"
facts; expect_code 'placeholders left' 4 $code
expect_out 'placeholders: paths.json' '.claude/paths.json'; expect_out 'placeholders: CLAUDE.md' 'CLAUDE.md'
expect_out 'placeholders: names the candidates' 'A.xcodeproj, B.xcodeproj'

# --- UI tests: a final suite where the project has some, pointed out where an older paths.json has none ------------
fresh Shop; mkdir -p "$proj/Shop.xcodeproj" "$proj/ShopTests"; run
expect_same 'swift without UI tests: no suite that could only fail' '{}' "$(paths | jq -c .commands.test_suites)"
expect_lacks 'nor a target that is not there' "$(paths | jq -r .commands.test)" 'UITests'
expect_lacks 'and nothing to say' "$(cat "$tmp/out")" 'UI tests:'
fresh Shop; mkdir -p "$proj/Shop.xcodeproj" "$proj/ShopUITests"; run
expect_same 'swift with UI tests: a final suite' 'true ShopUITests/*' "$(paths | jq -r '.commands.test_suites.ui | "\(.final) \(.paths[0])"')"
expect_has 'kept out of the main command' "$(paths | jq -r .commands.test)" '-skip-testing:ShopUITests'
expect_lacks 'swift: nothing left to say' "$(cat "$tmp/out")" 'UI tests:'
jq 'del(.commands.test_suites)' "$proj/.claude/paths.json" >"$tmp/p" && cp "$tmp/p" "$proj/.claude/paths.json"; was=$(paths); run
expect_out 'an older file: pointed out' 'UI tests: no suite marked "final": true in .claude/paths.json holds ShopUITests'
expect_same 'and left as it is' "$was" "$(paths)"
jq '.commands.test = "xcodebuild test -only-testing:ShopTests -only-testing:ShopUITests/A/testB" | .test_suites = {ui: {command: "xcodebuild test", paths: ["ShopUITests/*"], final: true}}' "$tmp/p" >"$proj/.claude/paths.json"; run
expect_out 'some UI tests still in the main command' 'commands.test in .claude/paths.json also runs ShopUITests'
for t in 'xcodebuild test -only-testing:ShopTests' 'xcodebuild test -testPlan Unit'; do
  jq --arg t "$t" '.commands.test = $t' "$proj/.claude/paths.json" >"$tmp/p" && cp "$tmp/p" "$proj/.claude/paths.json"; run
  expect_lacks "no UI test in: $t" "$(cat "$tmp/out")" 'UI tests:'
done
fresh; touch "$proj/pubspec.yaml"; run; expect_same 'flutter without integration tests' '{}' "$(paths | jq -c .commands.test_suites)"
fresh; touch "$proj/pubspec.yaml"; mkdir "$proj/integration_test"; run; expect_same 'flutter with them' true "$(paths | jq .commands.test_suites.ui.final)"
fresh; echo '{}' >"$proj/package.json"; mkdir "$proj/e2e"; run; expect_out 'typescript: browser tests are pointed out' 'holds e2e'

fresh; mkdir -p "$proj/ColorSort.xcodeproj"; touch "$proj/ColorSort.xcodeproj/project.xcproj"
run; expect_code 'swift: a project file in JSON' 0 $?
expect_has 'swift: its name in paths.json' "$(paths)" '"version": ["ColorSort.xcodeproj/project.xcproj"]'
expect_has 'swift: and in CLAUDE.md' "$(md)" '`ColorSort.xcodeproj/project.xcproj`'
facts; expect_code 'swift: which is true' 0 $code

fresh; mkdir -p "$proj/Tally.xcodeproj"; touch "$proj/Tally.xcodeproj/project.pbxproj"; git -C "$proj" tag v0.2.0
facts; expect_code 'nothing set up yet: nothing to check' 0 $code
run >/dev/null; facts; expect_code 'as init writes it: true' 0 $code; expect_same 'and silent' '' "$(cat "$tmp/out")"
was=$(md)
edit() { printf '%s\n' "$was" | sed "$1" >"$proj/CLAUDE.md"; facts; }
edit 's/Tally\.xcodeproj/MyApp.xcodeproj/'; expect_code 'the placeholder in CLAUDE.md' 4 $code
expect_out 'says where' 'CLAUDE.md line '; expect_out 'and what to write' 'write Tally'
expect_same 'one mistake, one line' 1 "$(grep -c . "$tmp/out")"
kept=$(md); run; expect_out 'init says it as well' 'MyApp'; expect_same 'and leaves the text alone' "$kept" "$(md)"
edit 's/Tally\.xcodeproj/Counter.xcodeproj/'; expect_code 'a project that is not there' 4 $code
expect_out 'names it' 'Counter.xcodeproj/project.pbxproj'; expect_out 'and the real one' 'Tally.xcodeproj'
edit 's/^# app$/# <Project name>/'; expect_code 'the title placeholder' 4 $code
edit 's/v0\.2\.0/v?.?.?/'; expect_code 'the release placeholder, with a release made' 4 $code; expect_out 'names the release' 'v0.2.0'
edit 's/^## Versioning.*/## Other/; s/Tally\.xcodeproj/Counter.xcodeproj/'; expect_code 'only the versioning section is held to files' 0 $code
printf '%s\n' "$was" >"$proj/CLAUDE.md"
sed 's/Tally\.xcodeproj/Old.xcodeproj/' "$proj/.claude/paths.json" >"$tmp/p" && cp "$tmp/p" "$proj/.claude/paths.json"
facts; expect_code 'a version file paths.json names' 4 $code; expect_out 'is named' 'Old.xcodeproj/project.pbxproj'

fresh; mkdir -p "$proj/MyApp.xcodeproj"; touch "$proj/MyApp.xcodeproj/project.pbxproj"
run >/dev/null; facts; expect_code 'an app really called MyApp' 0 $code

fresh; touch "$proj/pubspec.yaml"; run >/dev/null; facts; expect_code 'flutter: true, and no release yet is no mistake' 0 $code
rm "$proj/pubspec.yaml"; facts; expect_code 'flutter: its version file is gone' 4 $code; expect_out 'flutter: named' 'pubspec.yaml'
fresh; echo '{}' >"$proj/package.json"; run >/dev/null; facts; expect_code 'typescript: true' 0 $code
git -C "$proj" rm -q --cached package.json 2>/dev/null; mkdir "$proj/web"; mv "$proj/package.json" "$proj/web/"
facts; expect_code 'typescript: moved to a subfolder' 4 $code
printf '# Mine\n\n## Versioning\nWe bump `the version` → by hand, see `docs/*` → later.\n`MAJOR.MINOR` → from the tag.\n' >"$proj/CLAUDE.md"; sed 's#"package.json"\]#"web/package.json"]#' "$proj/.claude/paths.json" >"$tmp/p" && cp "$tmp/p" "$proj/.claude/paths.json"
facts; expect_code 'words and patterns in a hand-written section are no file names' 0 $code

# --- paths.json is never overwritten without --force ------------------------------
fresh; touch "$proj/pubspec.yaml"
run; first=$(paths)
run; expect_code 'rerun: succeeds' 0 $?
expect_out 'rerun: paths.json unchanged' 'unchanged'
expect_same 'rerun: paths.json identical' "$first" "$(paths)"

fresh; touch "$proj/pubspec.yaml"; mkdir -p "$proj/.claude" "$proj/integration_test"
echo '{"stack": "flutter", "src": ["app/*"]}' >"$proj/.claude/paths.json"
run; expect_code 'customised paths.json: kept, still succeeds' 0 $?
expect_out 'customised paths.json: says it was kept' 'kept'
expect_out 'customised paths.json: names --force' '--force'
expect_same 'customised paths.json: untouched' '{"stack": "flutter", "src": ["app/*"]}' "$(paths)"
expect_files 'customised paths.json: CLAUDE.md still merged' "$proj/CLAUDE.md"
run --force; expect_code '--force: replaces' 0 $?
expect_out '--force: says so' 'replaced'
expect_same '--force: template written' "$(cat "$tpl/flutter/.claude/paths.json")" "$(paths)"

fresh; mkdir -p "$proj/.claude"; touch "$proj/pubspec.yaml" "$proj/package.json"
echo '{"stack": "typescript", "src": ["lib/*"]}' >"$proj/.claude/paths.json"
run; expect_code 'ambiguous repo with paths.json: its stack wins' 0 $?
expect_has 'ambiguous repo with paths.json: TypeScript versioning kept' "$(md)" 'TypeScript / Bun'
expect_lacks 'ambiguous repo with paths.json: Flutter versioning dropped' "$(md)" '**Flutter**'

fresh; touch "$proj/pubspec.yaml"; mkdir -p "$proj/.claude"
ln -s "$tmp/elsewhere.json" "$proj/.claude/paths.json"
run --force; expect_code 'symlinked paths.json: refused' 1 $?
expect_absent 'symlinked paths.json: wrote through the link' "$tmp/elsewhere.json"

# --- CLAUDE.md: written when missing -----------------------------------------------
fresh myapp; echo '{}' >"$proj/package.json"
git -C "$proj" tag v0.4.2
run; expect_code 'new CLAUDE.md' 0 $?
expect_out 'new CLAUDE.md: says so' 'wrote CLAUDE.md'
expect_has 'new CLAUDE.md: titled after the repo' "$(md)" '# myapp'
expect_lacks 'new CLAUDE.md: placeholder title gone' "$(md)" '<Project name>'
expect_lacks 'new CLAUDE.md: copy instruction gone' "$(md)" 'Copy to the repository root'
expect_lacks 'new CLAUDE.md: keep-only comment gone' "$(md)" 'Keep only your stack'
expect_has 'new CLAUDE.md: own stack kept' "$(md)" '**TypeScript / Bun**'
expect_lacks 'new CLAUDE.md: Flutter dropped' "$(md)" '**Flutter**'
expect_lacks 'new CLAUDE.md: Swift dropped' "$(md)" '**Swift / Xcode**'
expect_has 'new CLAUDE.md: last release filled in' "$(md)" 'Last released: `v0.4.2`'
expect_has 'new CLAUDE.md: other sections kept' "$(md)" '## Architecture'

fresh; touch "$proj/pubspec.yaml"
run; expect_out 'no release tag: warns' 'no vX.Y.Z tag'
expect_has 'no release tag: placeholder kept' "$(md)" 'v?.?.?'

fresh; touch "$proj/pubspec.yaml"
run; first=$(md)
run; expect_code 'CLAUDE.md rerun: succeeds' 0 $?
expect_out 'CLAUDE.md rerun: nothing to add' 'already has every section'
expect_same 'CLAUDE.md rerun: byte-identical' "$first" "$(md)"

# --- CLAUDE.md: merged into an existing file ---------------------------------------
fresh; touch "$proj/pubspec.yaml"
existing='# Mine

Intro I wrote.

## Architecture
My own architecture notes.

## Extra
Something only this repo has.'
printf '%s\n' "$existing" >"$proj/CLAUDE.md"
run; expect_code 'merge: succeeds' 0 $?
expect_out 'merge: lists what it added' 'Stack'
got=$(md)
expect_same 'merge: existing text untouched, at the top' "$existing" "$(printf '%s\n' "$got" | head -n "$(printf '%s\n' "$existing" | wc -l)")"
expect_same 'merge: Architecture not duplicated' 1 "$(count "$got" '## Architecture')"
expect_same 'merge: Stack added once' 1 "$(count "$got" '## Stack')"
expect_same 'merge: Coverage added once' 1 "$(count "$got" '## Coverage')"
expect_lacks 'merge: template title not added' "$got" '# app'
expect_lacks 'merge: template architecture body not added' "$got" 'core/                       shared'
expect_lacks 'merge: other stacks dropped' "$got" '**TypeScript / Bun**'
run; expect_same 'merge: rerun is byte-identical' "$got" "$(md)"

fresh; touch "$proj/pubspec.yaml"
printf '# No newline at end' >"$proj/CLAUDE.md"
run; expect_code 'merge without trailing newline' 0 $?
expect_has 'merge without trailing newline: heading on its own line' "$(md)" '# No newline at end
'
expect_same 'merge without trailing newline: Stack heading intact' 1 "$(count "$(md)" '## Stack')"

fresh; touch "$proj/pubspec.yaml"
ln -s "$tmp/elsewhere.md" "$proj/CLAUDE.md"
run; expect_code 'symlinked CLAUDE.md: refused' 1 $?
expect_absent 'symlinked CLAUDE.md: wrote through the link' "$tmp/elsewhere.md"

# --- runs from a subfolder, writes at the repository root ---------------------------
fresh; touch "$proj/pubspec.yaml"; mkdir -p "$proj/lib/deep"
dir="$proj/lib/deep" run; expect_code 'subfolder: succeeds' 0 $?
expect_files 'subfolder: files at the root' "$proj/.claude/paths.json" "$proj/CLAUDE.md"

# --- CI releases: --release ci ----------------------------------------------------------
wf() { cat "$proj/.github/workflows/$1" 2>/dev/null; }
pver=$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$tmp/plugin/.claude-plugin/plugin.json")
with_origin() {   # with_origin URL DEFAULT : an origin whose default branch is DEFAULT
  git -C "$proj" remote add origin "$1"
  git -C "$proj" update-ref "refs/remotes/origin/$2" HEAD
  git -C "$proj" symbolic-ref refs/remotes/origin/HEAD "refs/remotes/origin/$2"
}

fresh; echo '{}' >"$proj/package.json"
run; expect_code 'default: branch releases' 0 $?
expect_absent 'default: no workflows' "$proj/.github"
expect_lacks 'default: no release key' "$(paths)" '"release"'
expect_out 'default: points at CI releases' '--release ci'

fresh; run --release bogus; expect_code 'unknown release mode: refused' 1 $?

fresh; echo '{}' >"$proj/package.json"
with_origin git@github.com:someone/shop.git trunk
run --release ci; expect_code 'ci: succeeds' 0 $?
expect_has 'ci: release key' "$(paths)" '"release": "ci",'
if jq -e '.release == "ci" and .stack == "typescript"' "$proj/.claude/paths.json" >/dev/null; then ok; else ko 'ci: paths.json is valid JSON'; fi
expect_files 'ci: both workflows' "$proj/.github/workflows/tdd-release.yml" "$proj/.github/workflows/tdd-pr-title.yml"
expect_has 'ci: action pinned to the plugin version' "$(wf tdd-release.yml)" "actions/release@v$pver"
expect_has 'ci: title action pinned too' "$(wf tdd-pr-title.yml)" "actions/pr-title@v$pver"
expect_lacks 'ci: no placeholder left' "$(wf tdd-release.yml)$(wf tdd-pr-title.yml)" 'TDD_TEAM_REF'
expect_has 'ci: on the default branch' "$(wf tdd-release.yml)" 'branches: [trunk]'
expect_has 'ci: release checkout on Node 24' "$(wf tdd-release.yml)" 'actions/checkout@v7'
expect_has 'ci: title checkout on Node 24' "$(wf tdd-pr-title.yml)" 'actions/checkout@v7'
expect_out 'ci: token command' 'gh secret set TDD_RELEASE_TOKEN --repo someone/shop'
expect_out 'ci: token permissions' 'Pull requests: Read and write'
expect_out 'ci: action access command' 'repos/cedric06nice/claude-agent-team/actions/permissions/access -f access_level=user'
expect_out 'ci: ruleset command' 'gh api -X POST repos/someone/shop/rulesets --input -'
# every JSON block printed between <<'JSON' and JSON parses
rulesets=$(awk '/<<.JSON.$/ { on = 1; b = ""; next } on && /^ *JSON$/ { on = 0; print b; next } on { b = b $0 }' "$tmp/out" | jq -sc .)
expect_same 'ci: two rulesets, valid JSON' 2 "$(jq length <<<"$rulesets")"
expect_same 'ci: tdd-team ruleset on the default branch' '["~DEFAULT_BRANCH"]' "$(jq -c '.[0].conditions.ref_name.include' <<<"$rulesets")"
expect_same 'ci: PRs only, squash only, no approvals' '0 ["squash"]' \
  "$(jq -r '.[0].rules[] | select(.type == "pull_request") | "\(.parameters.required_approving_review_count) \(.parameters.allowed_merge_methods | tojson)"' <<<"$rulesets")"
expect_same 'ci: no force-push, no deletion' 'deletion non_fast_forward' "$(jq -r '[.[0].rules[].type | select(. == "deletion" or . == "non_fast_forward")] | join(" ")' <<<"$rulesets")"
expect_same 'ci: the title check, branch up to date' 'title true' \
  "$(jq -r '.[0].rules[] | select(.type == "required_status_checks") | "\(.parameters.required_status_checks[0].context) \(.parameters.strict_required_status_checks_policy)"' <<<"$rulesets")"
expect_same 'ci: admins may bypass' 'RepositoryRole 5' "$(jq -r '.[0].bypass_actors[0] | "\(.actor_type) \(.actor_id)"' <<<"$rulesets")"
expect_same 'ci: reviewer-team ruleset requires its verdict' 'reviewer-team/verdict' \
  "$(jq -r '.[1].rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context' <<<"$rulesets")"
expect_out 'ci: how to list the CI check names' 'gh api repos/someone/shop/commits/trunk/check-runs'
expect_out 'ci: reviewer-team merge is opt-in' '{"merge": "auto"}'
expect_lacks 'ci: no classic branch protection' "$(cat "$tmp/out")" 'branches/trunk/protection'
expect_out 'ci: says it changes no settings' 'changes no GitHub settings'
expect_out 'ci: says what to commit' 'Commit .claude/paths.json and .github/workflows'
run; expect_code 'ci rerun without the flag: keeps ci' 0 $?
expect_out 'ci rerun: workflows unchanged' 'tdd-release.yml unchanged'
expect_same 'ci rerun: one release key' 1 "$(grep -c '"release"' "$proj/.claude/paths.json")"
expect_out 'ci rerun: paths.json unchanged' 'paths.json unchanged'

fresh; echo '{}' >"$proj/package.json"
with_origin https://github.com/someone/shop.git main
run --release ci; expect_out 'https origin: owner/repo' '--repo someone/shop'

fresh; echo '{}' >"$proj/package.json"
with_origin https://gitlab.com/someone/shop.git main
run --release ci; expect_out 'origin not on GitHub: placeholder repo' '<owner>/<repo>'

fresh; echo '{}' >"$proj/package.json"
run --release ci; expect_code 'no origin: still succeeds' 0 $?
expect_out 'no origin: placeholder repo' '<owner>/<repo>'

fresh; touch "$proj/pubspec.yaml"; mkdir -p "$proj/.claude" "$proj/.github/workflows"
echo '{"stack": "flutter", "src": ["app/*"]}' >"$proj/.claude/paths.json"
echo 'mine' >"$proj/.github/workflows/tdd-release.yml"
run --release ci; expect_code 'ci on a customised repo: succeeds' 0 $?
if jq -e '.release == "ci" and .src == ["app/*"]' "$proj/.claude/paths.json" >/dev/null; then ok; else ko 'ci on a customised paths.json: key added, rest kept'; fi
expect_out 'ci on a customised repo: says the key was set' 'release'
expect_same 'ci: own workflow kept' 'mine' "$(wf tdd-release.yml)"
expect_out 'ci: kept workflow names --force' 'kept your .github/workflows/tdd-release.yml'
expect_files 'ci: the missing workflow is still written' "$proj/.github/workflows/tdd-pr-title.yml"
run --release ci --force; expect_has 'ci --force: workflow replaced' "$(wf tdd-release.yml)" 'name: tdd-release'

fresh; touch "$proj/pubspec.yaml"; mkdir -p "$proj/.claude"
printf '%s\n' '{' '  "src": ["lib/*"],' '  "stack": "flutter"' '}' >"$proj/.claude/paths.json"
run --release ci; expect_code 'ci: stack as the last key' 0 $?
if jq -e '.release == "ci"' "$proj/.claude/paths.json" >/dev/null; then ok; else ko 'ci: stack as the last key keeps valid JSON'; fi

fresh; touch "$proj/pubspec.yaml"; mkdir -p "$proj/.claude"
echo '{"src": ["lib/*"]}' >"$proj/.claude/paths.json"
run --stack flutter --release ci; expect_code 'ci: paths.json without stack' 0 $?
expect_out 'ci: no stack key, asks to add release by hand' '"release": "ci"'

fresh; echo '{}' >"$proj/package.json"
run --release ci
run --release branch; expect_code 'back to branch: succeeds' 0 $?
if jq -e '.release == "branch"' "$proj/.claude/paths.json" >/dev/null; then ok; else ko 'back to branch: key set to branch'; fi
expect_out 'back to branch: says the workflows stay' 'delete'
expect_files 'back to branch: workflows left alone' "$proj/.github/workflows/tdd-release.yml"

fresh; echo '{}' >"$proj/package.json"; mkdir -p "$proj/.github/workflows"
ln -s "$tmp/elsewhere.yml" "$proj/.github/workflows/tdd-release.yml"
run --release ci; expect_code 'symlinked workflow: refused' 1 $?
expect_absent 'symlinked workflow: wrote through the link' "$tmp/elsewhere.yml"

# --- an existing CHANGELOG.md is kept by releases --------------------------------------
fresh; echo '{}' >"$proj/package.json"; echo '# Changelog' >"$proj/CHANGELOG.md"; mkdir -p "$proj/.claude"
printf '%s\n' '{' '  "stack": "typescript",' '  "notes": ["CHANGELOG.md"]' '}' >"$proj/.claude/paths.json"
run; expect_code 'changelog key: succeeds' 0 $?
if jq -e '.changelog == "CHANGELOG.md" and .notes == ["CHANGELOG.md"]' "$proj/.claude/paths.json" >/dev/null; then ok; else ko 'changelog key: added, valid JSON'; fi
expect_out 'changelog key: says so' 'set "changelog": "CHANGELOG.md"'
run --release ci; expect_same 'changelog key: one key after a rerun' 1 "$(grep -c '"changelog"' "$proj/.claude/paths.json")"
if jq -e '.changelog == "CHANGELOG.md" and .release == "ci"' "$proj/.claude/paths.json" >/dev/null; then ok; else ko 'changelog key: kept beside the release key'; fi

fresh; echo '{}' >"$proj/package.json"; echo '# Changelog' >"$proj/CHANGELOG.md"; mkdir -p "$proj/.claude"
echo '{"stack": "typescript", "notes": ["*.md"]}' >"$proj/.claude/paths.json"
run; if jq -e '.changelog == "CHANGELOG.md"' "$proj/.claude/paths.json" >/dev/null; then ok; else ko 'changelog key: one-line object, notes glob'; fi

fresh; echo '{}' >"$proj/package.json"; echo '# Changelog' >"$proj/CHANGELOG.md"; mkdir -p "$proj/.claude"
echo '{"stack": "typescript", "notes": ["docs/*"]}' >"$proj/.claude/paths.json"
run; expect_code 'changelog not in notes: succeeds' 0 $?
expect_lacks 'changelog not in notes: no key' "$(paths)" '"changelog"'
expect_out 'changelog not in notes: says what to add' 'notes'

fresh; echo '{}' >"$proj/package.json"; mkdir -p "$proj/.claude"
echo '{"stack": "typescript", "notes": ["CHANGELOG.md"]}' >"$proj/.claude/paths.json"
run; expect_lacks 'no CHANGELOG.md: no key' "$(paths)" '"changelog"'

fresh; echo '{}' >"$proj/package.json"; echo '# Changelog' >"$proj/CHANGELOG.md"; mkdir -p "$proj/.claude"
echo '{"stack": "typescript", "notes": ["CHANGELOG.md", "HISTORY.md"], "changelog": "HISTORY.md"}' >"$proj/.claude/paths.json"
run; expect_same 'own changelog key: kept' 'HISTORY.md' "$(jq -r .changelog "$proj/.claude/paths.json")"

fresh; touch "$proj/pubspec.yaml"; echo '# Changelog' >"$proj/CHANGELOG.md"; mkdir -p "$proj/.claude"
echo '{"notes": ["CHANGELOG.md"]}' >"$proj/.claude/paths.json"
run --stack flutter; expect_code 'changelog key, no stack line: succeeds' 0 $?
expect_out 'changelog key, no stack line: asks to add it by hand' '"changelog": "CHANGELOG.md"'
expect_lacks 'changelog key, no stack line: file untouched' "$(paths)" '"changelog"'

fresh; echo '{}' >"$proj/package.json"; mkdir -p "$proj/.claude"
printf '%s\n' '# Changelog' '' '## 0.3.0' '' '- Hand-written' >"$proj/CHANGELOG.md"
echo '{"stack": "typescript", "notes": ["CHANGELOG.md"]}' >"$proj/.claude/paths.json"
run; expect_code 'hand-written changelog: succeeds' 0 $?
expect_lacks 'hand-written changelog: no key (releases would drop its sections)' "$(paths)" '"changelog"'
expect_out 'hand-written changelog: points at --backfill' 'tdd-changelog --backfill --file CHANGELOG.md'
for i in $(seq 1 9000); do echo "## Old release $i"; done >>"$proj/CHANGELOG.md"
run; expect_out 'a long hand-written changelog too' 'tdd-changelog --backfill --file CHANGELOG.md'

# --- the Bash sandbox: .claude/settings.local.json ---------------------------------------
local_json() { cat "$proj/.claude/settings.local.json" 2>/dev/null; }
sb() {   # sb NAME JQ-FILTER : the filter is true on settings.local.json
  if jq -e "$2" "$proj/.claude/settings.local.json" >/dev/null 2>&1; then ok; else ko "$1 ($(local_json))"; fi
}
stub="$tmp/stub"; mkdir -p "$stub" "$tmp/vt/T" "$tmp/vt/C"
printf '%s\n' '#!/bin/sh' 'case "$1" in' "  DARWIN_USER_TEMP_DIR) echo '$tmp/vt/T/' ;;" "  DARWIN_USER_CACHE_DIR) echo '$tmp/vt/C/' ;;" '  *) exit 1 ;;' 'esac' >"$stub/getconf"
chmod +x "$stub/getconf"
nostub="$tmp/nostub"; mkdir -p "$nostub"; printf '%s\n' '#!/bin/sh' 'exit 1' >"$nostub/getconf"; chmod +x "$nostub/getconf"

fresh; echo '{}' >"$proj/package.json"
run; expect_code 'sandbox: succeeds' 0 $?
expect_out 'sandbox: says so' 'settings.local.json'
sb 'sandbox: on, no way out' '.sandbox.enabled == true and .sandbox.allowUnsandboxedCommands == false and .sandbox.failIfUnavailable == true'
sb 'sandbox: gh can verify TLS' '.sandbox.enableWeakerNetworkIsolation == true'
sb 'sandbox: typescript hosts' '.sandbox.network.allowedDomains | index("registry.npmjs.org") and index("github.com") and index("api.github.com")'
sb 'sandbox: no enterprise host unless GH_HOST names one' '.sandbox.network.allowedDomains | map(select(. == "ghe.example.com")) | length == 0'
sb 'sandbox: bun cache writable' '.sandbox.filesystem.allowWrite | index("~/.bun/install/cache")'
sb 'sandbox: typescript lets Stryker bind its local port' '.sandbox.network.allowLocalBinding == true'
fresh; echo '{}' >"$proj/package.json"
GH_HOST=ghe.example.com run; expect_code 'sandbox: GitHub Enterprise host' 0 $?
sb 'sandbox: GH_HOST adds the enterprise host' '.sandbox.network.allowedDomains | index("ghe.example.com") and index("github.com")'
fresh; echo '{}' >"$proj/package.json"
GH_HOST='bad host;x' run; sb 'sandbox: a malformed GH_HOST is ignored' '.sandbox.network.allowedDomains | map(select(test(" "))) | length == 0'
sb 'sandbox: typescript excludes nothing' '.sandbox | has("excludedCommands") | not'
sb 'sandbox: no user-only keys' '.sandbox.network | has("strictAllowlist") | not'
if git -C "$proj" check-ignore -q .claude/settings.local.json; then ok; else ko 'sandbox: settings.local.json is ignored by git'; fi
first=$(local_json)
run; expect_same 'sandbox: rerun leaves the file as it is' "$first" "$(local_json)"
expect_out 'sandbox: rerun says unchanged' 'settings.local.json unchanged'
expect_same 'sandbox: ignored once' 1 "$(grep -cxF .claude/settings.local.json "$(git -C "$proj" rev-parse --absolute-git-dir)/info/exclude")"

expect_same 'local settings: paths.local.json ignored once' 1 "$(grep -cxF .claude/paths.local.json "$(git -C "$proj" rev-parse --absolute-git-dir)/info/exclude")"

fresh; echo '{}' >"$proj/package.json"; mkdir -p "$proj/.claude"
echo '.claude/settings.local.json' >"$proj/.gitignore"
run; expect_same 'sandbox: already ignored, exclude untouched' 0 "$(grep -cxF .claude/settings.local.json "$(git -C "$proj" rev-parse --absolute-git-dir)/info/exclude" 2>/dev/null || true)"

fresh; echo '{}' >"$proj/package.json"; mkdir -p "$proj/.claude"
echo '{"permissions": {"allow": ["Bash(ls)"]}, "sandbox": {"enabled": false, "allowUnsandboxedCommands": true, "network": {"allowedDomains": ["example.com"]}}}' >"$proj/.claude/settings.local.json"
run; expect_code 'sandbox merge: succeeds' 0 $?
sb 'sandbox merge: other keys kept' '.permissions.allow == ["Bash(ls)"]'
sb 'sandbox merge: own hosts kept, team hosts added' '.sandbox.network.allowedDomains | index("example.com") and index("registry.npmjs.org")'
sb 'sandbox merge: switched on, no way out' '.sandbox.enabled == true and .sandbox.allowUnsandboxedCommands == false'
expect_out 'sandbox merge: says updated' 'updated the sandbox and session settings in .claude/settings.local.json'

fresh; echo '{}' >"$proj/package.json"; mkdir -p "$proj/.claude"
echo 'not json' >"$proj/.claude/settings.local.json"
run; expect_code 'sandbox, broken settings: init still succeeds' 0 $?
expect_same 'sandbox, broken settings: file untouched' 'not json' "$(local_json)"
expect_out 'sandbox, broken settings: says so' 'not valid JSON'

fresh; echo '{}' >"$proj/package.json"; mkdir -p "$proj/.claude"
echo '{}' >"$tmp/elsewhere.json"; ln -s "$tmp/elsewhere.json" "$proj/.claude/settings.local.json"
run; expect_code 'sandbox: symlinked settings refused' 1 $?
expect_same 'sandbox: symlink target untouched' '{}' "$(cat "$tmp/elsewhere.json")"

fresh; touch "$proj/pubspec.yaml"
run; sb 'sandbox: the turns shared by every session are writable' '.sandbox.filesystem.allowWrite | any(test("/tdd-team$"))'
sb 'sandbox: flutter binds no local port' '.sandbox.network | has("allowLocalBinding") | not'
sb 'sandbox: flutter hosts and cache' '(.sandbox.network.allowedDomains | index("pub.dev") and index("storage.googleapis.com")) and (.sandbox.filesystem.allowWrite | index("~/.pub-cache"))'

fresh; mkdir -p "$proj/Shop.xcodeproj"
PATH="$stub:$PATH" run; expect_code 'sandbox swift: succeeds' 0 $?
sb 'sandbox swift: xcodebuild test and build run outside' '.sandbox.excludedCommands | index("xcodebuild test *") and index("xcodebuild build *")'
sb 'sandbox swift: xcresulttool TestReport cache writable' '.sandbox.filesystem.allowWrite | index("~/Library/Caches/com.apple.dt.Xcode/TestReport")'
if [ -d "$HOME/Library/Caches/com.apple.dt.Xcode/TestReport" ]; then ok; else ko 'sandbox swift: TestReport cache folder made'; fi
sb 'sandbox swift: per-user temp and cache writable' "(.sandbox.filesystem.allowWrite | index(\"$tmp/vt/T\") and index(\"$tmp/vt/C\"))"
fresh; mkdir -p "$proj/Shop.xcodeproj"
PATH="$nostub:$PATH" run; expect_code 'sandbox swift, no getconf dirs: succeeds' 0 $?
sb 'sandbox swift, no getconf dirs: still excluded, no empty paths' '(.sandbox.excludedCommands | length) == 7 and all((.sandbox.filesystem.allowWrite // [])[]; length > 0)'

# Swift: test runs keep DerivedData and result bundles under build/, which git must never stage
fresh; mkdir -p "$proj/Shop.xcodeproj"
PATH="$stub:$PATH" run; expect_code 'swift build/: succeeds' 0 $?
case "$(paths)" in *'-derivedDataPath build/DerivedData'*) ok ;; *) ko 'swift build/: test command keeps DerivedData under build/' ;; esac
if git -C "$proj" check-ignore -q build/DerivedData/Logs/Test/Run.xcresult; then ok; else ko 'swift build/: build/ is ignored by git'; fi
expect_out 'swift build/: says so' 'added /build/ to'
PATH="$stub:$PATH" run
expect_same 'swift build/: ignored once' 1 "$(grep -cxF /build/ "$(git -C "$proj" rev-parse --absolute-git-dir)/info/exclude")"
fresh; mkdir -p "$proj/Shop.xcodeproj"; echo 'build/' >"$proj/.gitignore"
PATH="$stub:$PATH" run
expect_same 'swift build/: already ignored, exclude untouched' 0 "$(grep -cxF /build/ "$(git -C "$proj" rev-parse --absolute-git-dir)/info/exclude" 2>/dev/null || true)"
fresh; echo '{}' >"$proj/package.json"
run
expect_same 'typescript: build/ left alone' 0 "$(grep -cxF /build/ "$(git -C "$proj" rev-parse --absolute-git-dir)/info/exclude" 2>/dev/null || true)"

# sessions that can wait for their agents, unless someone chose otherwise
fresh; echo '{}' >"$proj/package.json"
run; sb 'waiting: fork mode off' '.env == {"CLAUDE_CODE_FORK_SUBAGENT": "0"}'
fresh; echo '{}' >"$proj/package.json"; mkdir -p "$proj/.claude"
echo '{"env": {"MINE": "x"}}' >"$proj/.claude/settings.local.json"
run; sb 'waiting: other variables kept' '.env == {"MINE": "x", "CLAUDE_CODE_FORK_SUBAGENT": "0"}'
fresh; echo '{}' >"$proj/package.json"; mkdir -p "$proj/.claude"
echo '{"env": {"CLAUDE_CODE_FORK_SUBAGENT": "1"}}' >"$proj/.claude/settings.local.json"
run; sb 'waiting: a value chosen here is kept' '.env.CLAUDE_CODE_FORK_SUBAGENT == "1"'
fresh; echo '{}' >"$proj/package.json"; mkdir -p "$proj/.claude"
echo '{"env": {"CLAUDE_CODE_FORK_SUBAGENT": "1"}}' >"$proj/.claude/settings.json"
run; sb "waiting: the project's choice is not overruled" 'has("env") | not'

# a CLAUDE.md above the repository loads in every session: named, and left out only when asked
fresh; echo '{}' >"$proj/package.json"
expect_lacks 'memory: nothing above, nothing said' "$(run; cat "$tmp/out")" 'memory:'
up="$(dirname "$proj")/CLAUDE.md"; echo 'another app' >"$up"
run; expect_code 'memory: succeeds' 0 $?
expect_out 'memory: names the file and its size' "memory: $up, above this repository, loads in every session here (12 bytes)"
sb 'memory: nothing left out unasked' 'has("claudeMdExcludes") | not'
run --skip-parent-memory; expect_code 'memory: skipping succeeds' 0 $?
sb 'memory: left out' ".claudeMdExcludes == [\"$up\"]"
run; expect_lacks 'memory: left out, no longer named' "$(cat "$tmp/out")" 'memory:'
sb 'memory: a rerun keeps it' ".claudeMdExcludes == [\"$up\"]"
rm -f "$up"

# inside the sandbox bash 3.2 cannot write the temporary file of a here-string: the comparison must not need one
body=$(sed -n '/^sandbox_want() {/,/^}/p; /^if \[ "$check_sb" = 1 \]/,/^fi/p' "$repo/plugins/tdd-team/scripts/tdd-init" | grep -v '^ *#')
case "$body" in *'<<'*|'') fail=$((fail + 1)); echo 'FAIL  check: a here-string in the sandbox comparison' ;; *) pass=$((pass + 1)) ;; esac
# --check-sandbox: writes nothing, lists what this init would add that no settings file has (exit 4)
fresh; mkdir -p "$proj/Shop.xcodeproj" "$proj/.claude"; echo '{"stack": "swift"}' >"$proj/.claude/paths.json"
echo '{"sandbox": {"enabled": true}}' >"$proj/.claude/settings.local.json"
rm -rf "$HOME/Library"
before=$(cd "$proj" && find . -path ./.git -prune -o -print | sort; cat .claude/settings.local.json)
PATH="$stub:$PATH" run --check-sandbox; expect_code 'check: stale settings exit 4' 4 $?
# shellcheck disable=SC2088  # the literal ~ spelling, as init writes it
expect_out 'check: names the TestReport folder' '~/Library/Caches/com.apple.dt.Xcode/TestReport'
expect_same 'check: repo untouched' "$before" "$(cd "$proj" && find . -path ./.git -prune -o -print | sort; cat .claude/settings.local.json)"
expect_absent 'check: makes no cache folder' "$HOME/Library"
if grep -q 'tdd-init:' "$tmp/out"; then ko 'check: prints only what is missing'; else ok; fi
PATH="$stub:$PATH" run; expect_code 'check: init itself succeeds' 0 $?
PATH="$stub:$PATH" run --check-sandbox; expect_code 'check: after init, complete (exit 0)' 0 $?
expect_same 'check: complete prints nothing' '' "$(cat "$tmp/out")"

# commits signed through 1Password: op-ssh-sign reaches the 1Password agent socket, and only that one
sock_dir="$HOME/Library/Group Containers/2BUA8C4S2C.com.1password/t"
sock="$sock_dir/agent.sock"
fresh; echo '{}' >"$proj/package.json"
run; sb 'signing: unsigned repo opens no socket' '.sandbox.network | has("allowUnixSockets") | not'
mkdir -p "$sock_dir" && : >"$sock"
git -C "$proj" config commit.gpgsign true
git -C "$proj" config gpg.format ssh
git -C "$proj" config gpg.ssh.program /Applications/1Password.app/Contents/MacOS/op-ssh-sign
run; expect_code 'signing 1Password: succeeds' 0 $?
sb 'signing 1Password: only the agent socket' ".sandbox.network.allowUnixSockets == [\"$sock\"]"
expect_out 'signing 1Password: says why' 'commits are signed through 1Password'
first=$(local_json)
run; expect_same 'signing 1Password: rerun adds it once' "$first" "$(local_json)"
mkdir -p "$HOME/.1password" && rm -f "$HOME/.1password/agent.sock" && ln -s "$sock" "$HOME/.1password/agent.sock"
fresh; echo '{}' >"$proj/package.json"
git -C "$proj" config commit.gpgsign true; git -C "$proj" config gpg.format ssh
git -C "$proj" config gpg.ssh.program /Applications/1Password.app/Contents/MacOS/op-ssh-sign
run; sb 'signing 1Password: the real path, never the symlink' ".sandbox.network.allowUnixSockets == [\"$sock\"]"
git -C "$proj" config commit.gpgsign false
fresh; echo '{}' >"$proj/package.json"
git -C "$proj" config gpg.format ssh; git -C "$proj" config gpg.ssh.program /Applications/1Password.app/Contents/MacOS/op-ssh-sign
run; sb 'signing off: no socket' '.sandbox.network | has("allowUnixSockets") | not'
fresh; echo '{}' >"$proj/package.json"
git -C "$proj" config commit.gpgsign true; git -C "$proj" config gpg.format ssh
run; sb 'signing with another ssh signer: no socket' '.sandbox.network | has("allowUnixSockets") | not'
expect_out 'signing with another ssh signer: says commits will fail to sign' 'signed commits'
rm -f "$sock" "$HOME/.1password/agent.sock"
fresh; echo '{}' >"$proj/package.json"
git -C "$proj" config commit.gpgsign true; git -C "$proj" config gpg.format ssh
git -C "$proj" config gpg.ssh.program /Applications/1Password.app/Contents/MacOS/op-ssh-sign
run; expect_code 'signing 1Password, agent not running: succeeds' 0 $?
sb 'signing 1Password, agent not running: no socket' '.sandbox.network | has("allowUnixSockets") | not'
expect_out 'signing 1Password, agent not running: says so' 'agent socket is missing'

# --- mutation testing ---------------------------------------------------------------------
fresh; echo '{}' >"$proj/package.json"
run; expect_code 'mutation ts: succeeds' 0 $?
if jq -e '.commands.mutation | startswith("bunx --package @stryker-mutator/core stryker run")' "$proj/.claude/paths.json" >/dev/null 2>&1; then ok; else ko 'mutation ts: paths.json has the mutation command'; fi
if jq -e '.testRunner == "command" and .commandRunner.command == "bun test"' "$proj/stryker.config.json" >/dev/null 2>&1; then ok; else ko "mutation ts: stryker.config.json runs bun test ($(cat "$proj/stryker.config.json" 2>/dev/null))"; fi
expect_out 'mutation ts: says it wrote the config' 'wrote stryker.config.json'
expect_out 'mutation ts: tool missing, says how to add it' 'bun add -d @stryker-mutator/core'
run; expect_out 'mutation ts: rerun keeps the config' 'stryker.config.json unchanged'

fresh; echo '{"devDependencies": {"@stryker-mutator/core": "^9.0.0"}}' >"$proj/package.json"
echo '{"testRunner": "vitest"}' >"$proj/stryker.config.json"
run; expect_same 'mutation ts: own config kept' '{"testRunner": "vitest"}' "$(cat "$proj/stryker.config.json")"
expect_out 'mutation ts: own config, says so' 'kept your stryker.config.json'
if grep -qF 'bun add -d @stryker-mutator/core' "$tmp/out"; then ko 'mutation ts: tool present, no install hint'; else ok; fi

fresh; echo '{}' >"$proj/package.json"; ln -s "$tmp/elsewhere.json" "$proj/stryker.config.json"
run; expect_code 'mutation ts: symlinked config refused' 1 $?

fresh; touch "$proj/pubspec.yaml"
run; expect_out 'mutation flutter: says how to add the tool' 'dart pub add dev:mutation_test'
if jq -e '.commands.mutation | startswith("dart run mutation_test")' "$proj/.claude/paths.json" >/dev/null 2>&1; then ok; else ko 'mutation flutter: paths.json has the mutation command'; fi
expect_absent 'mutation flutter: no stryker config' "$proj/stryker.config.json"
fresh; touch "$proj/pubspec.yaml"; printf '%s\n' 'dev_dependencies:' '  mutation_test: ^1.0.0' >"$proj/pubspec.yaml"
run; if grep -qF 'dart pub add dev:mutation_test' "$tmp/out"; then ko 'mutation flutter: tool present, no hint'; else ok; fi

# PATH without any real brew or muter (a Mac running these tests may have both), plus stubs
sys="$tmp/sys"; mkdir -p "$sys"
old_ifs=$IFS; IFS=:
for d in $PATH; do
  for f in "$d"/*; do
    b=${f##*/}
    case "$b" in brew|muter) continue ;; esac
    [ -x "$f" ] && [ ! -e "$sys/$b" ] && ln -s "$f" "$sys/$b"
  done
done
IFS=$old_ifs
mbin="$tmp/mbin"; mkdir -p "$mbin"   # where the stub brew "installs" muter
bbin="$tmp/bbin"; mkdir -p "$bbin"
cat >"$tmp/muter-stub" <<'STUB'
#!/bin/sh
echo "muter $*" >>"$MUTER_LOG"
case "$1" in
  --version) echo 16.0.0 ;;
  init) printf 'executable: /usr/bin/xcodebuild\n' >muter.conf.yml ;;
esac
STUB
cat >"$bbin/brew" <<STUB
#!/bin/sh
echo "brew \$*" >>"\$MUTER_LOG"
[ "\${BREW_FAIL:-0}" = 1 ] && exit 1
cp "$tmp/muter-stub" "$mbin/muter" && chmod +x "$mbin/muter"
STUB
chmod +x "$bbin/brew" "$tmp/muter-stub"
export MUTER_LOG="$tmp/muter.log"
mrun() { : >"$MUTER_LOG"; PATH="${extra:+$extra:}$mbin:$nostub:$sys" run "$@"; }
log() { cat "$MUTER_LOG"; }

fresh; mkdir -p "$proj/Shop.xcodeproj"; rm -f "$mbin/muter"
mrun; expect_out 'mutation swift: says how to add the tool' 'brew install muter-mutation-testing/formulae/muter'
expect_out 'mutation swift: offers --install-mutation' '--install-mutation'
sb 'mutation swift: muter runs outside the sandbox (it calls xcodebuild test)' '.sandbox.excludedCommands | index("muter run *")'
if jq -e '.commands.mutation | startswith("muter run")' "$proj/.claude/paths.json" >/dev/null 2>&1; then ok; else ko 'mutation swift: paths.json has the mutation command'; fi

expect_absent 'mutation swift: no flag, nothing installed' "$mbin/muter"
expect_same 'mutation swift: no flag, brew never called' '' "$(log)"

fresh; mkdir -p "$proj/Shop.xcodeproj"; rm -f "$mbin/muter"
mrun --install-mutation; expect_code 'install muter, no Homebrew: refused' 1 $?
expect_out 'install muter, no Homebrew: says so' 'Homebrew not found'

fresh; mkdir -p "$proj/Shop.xcodeproj"; rm -f "$mbin/muter"
BREW_FAIL=1 extra=$bbin mrun --install-mutation; expect_code 'install muter, brew fails: refused' 1 $?
expect_out 'install muter, brew fails: says to run it outside the sandbox' '! brew install muter-mutation-testing/formulae/muter'
expect_absent 'install muter, brew fails: no muter.conf.yml' "$proj/muter.conf.yml"

fresh; mkdir -p "$proj/Shop.xcodeproj"; rm -f "$mbin/muter"
extra=$bbin mrun --install-mutation; expect_code 'install muter: succeeds' 0 $?
expect_has 'install muter: brew installs the formula' "$(log)" 'brew install muter-mutation-testing/formulae/muter'
expect_has 'install muter: then runs muter init' "$(log)" 'muter init'
expect_files 'install muter: muter.conf.yml written' "$proj/muter.conf.yml"
expect_out 'install muter: says it installed' 'installed muter 16.0.0'
expect_out 'install muter: asks to check the config' 'SWIFT_TREAT_WARNINGS_AS_ERRORS=NO'
if grep -qF 'run muter init once' "$tmp/out"; then ko 'install muter: no leftover hint'; else ok; fi

echo 'executable: mine' >"$proj/muter.conf.yml"
extra=$bbin mrun --install-mutation; expect_code 'install muter, rerun: succeeds' 0 $?
expect_same 'install muter, rerun: brew and muter init not called again' '' "$(log)"
expect_same 'install muter, rerun: own muter.conf.yml kept' 'executable: mine' "$(cat "$proj/muter.conf.yml")"

fresh; mkdir -p "$proj/Shop.xcodeproj"   # muter installed, no config, no flag
mrun; expect_out 'muter, no config: says to run muter init' 'run muter init once'
expect_absent 'muter, no config, no flag: nothing written' "$proj/muter.conf.yml"
if grep -qF 'brew install' "$tmp/out"; then ko 'muter present: no install hint'; else ok; fi

fresh; echo '{}' >"$proj/package.json"
extra=$bbin mrun --install-mutation; expect_code 'install mutation, typescript: succeeds' 0 $?
expect_out 'install mutation, typescript: Swift only' 'installs muter for Swift only'
expect_same 'install mutation, typescript: brew never called' '' "$(log)"

# Swift: the test destination pins the simulator's iOS version, and that runtime is installed
xbin="$tmp/xbin"; mkdir -p "$xbin"
cat >"$xbin/xcrun" <<'STUB'
#!/bin/sh
[ -n "${XCRUN_FAIL:-}" ] && { echo "CoreSimulatorService connection became invalid" >&2; exit 1; }
case "$*" in
  "simctl list runtimes")
    echo "== Runtimes =="
    echo "iOS 18.5 (18.5 - 22F77) - com.apple.CoreSimulator.SimRuntime.iOS-18-5"
    echo "iOS 18.10 (18.10 - 22Z1) - com.apple.CoreSimulator.SimRuntime.iOS-18-10"
    echo "iOS 26.0 (26.0 - 23A343) - com.apple.CoreSimulator.SimRuntime.iOS-26-0" ;;
  "simctl list devices available -j")
    cat <<'JSON'
{"devices": {
  "com.apple.CoreSimulator.SimRuntime.iOS-18-5": [{"name": "iPhone 16"}, {"name": "iPhone Duo"}],
  "com.apple.CoreSimulator.SimRuntime.iOS-18-10": [{"name": "iPhone Duo"}],
  "com.apple.CoreSimulator.SimRuntime.iOS-26-0": [{"name": "iPhone 16"}],
  "com.apple.CoreSimulator.SimRuntime.watchOS-26-0": [{"name": "iPhone 16"}]
}}
JSON
    ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$xbin/xcrun"
xrun() { PATH="$xbin:$stub:$PATH" run "$@"; }
dest_of() { jq -r 'if .devices then "platform=iOS Simulator,name=" + .devices[0] else .commands.test end' "$proj/.claude/paths.json" | grep -o "platform=iOS Simulator[^']*"; }

fresh; mkdir -p "$proj/Shop.xcodeproj"
xrun; expect_code 'simulator os: succeeds' 0 $?
expect_same 'simulator os: pins the newest iOS for the device' 'platform=iOS Simulator,name=iPhone 16,OS=26.0' "$(dest_of)"
expect_out 'simulator os: says so' 'pinned the simulator in .claude/paths.json: platform=iOS Simulator,name=iPhone 16,OS=26.0'
sb 'simulator os: simctl list runs outside the sandbox' '.sandbox.excludedCommands | index("xcrun simctl list *")'
sb 'appearance: simctl ui runs outside the sandbox' '.sandbox.excludedCommands | index("xcrun simctl ui *")'
sb 'appearance: simctl boot runs outside the sandbox' '.sandbox.excludedCommands | index("xcrun simctl boot *")'
sb 'lint: swiftlint runs outside the sandbox' '.sandbox.excludedCommands | index("swiftlint *")'
xrun
if grep -qE 'pinned the simulator|runtime is not installed' "$tmp/out"; then ko 'simulator os: rerun, pinned and installed: quiet'; else ok; fi
expect_same 'simulator os: rerun keeps one pin' 'platform=iOS Simulator,name=iPhone 16,OS=26.0' "$(dest_of)"

fresh; mkdir -p "$proj/Shop.xcodeproj"
XCRUN_FAIL=1 xrun --stack swift; expect_code 'simulator os, sandboxed simctl: exit 5' 5 $?
expect_out 'simulator os, sandboxed simctl: says why' 'blocked listing the simulators'
expect_out 'simulator os, sandboxed simctl: the exact rerun to type after !' "! $tmp/plugin/scripts/tdd-init --stack swift"
expect_out 'simulator os, sandboxed simctl: or --os' 'rerun init with --os VERSION'
expect_same 'simulator os, sandboxed simctl: left unpinned' 'platform=iOS Simulator,name=iPhone 16' "$(dest_of)"
XCRUN_FAIL=1 xrun --os 18.5; expect_code 'simulator os, --os: succeeds' 0 $?
expect_same 'simulator os, --os: pins that version without simctl' 'platform=iOS Simulator,name=iPhone 16,OS=18.5' "$(dest_of)"
xrun --os 26.0
expect_same 'simulator os, --os on a pinned destination: kept' 'platform=iOS Simulator,name=iPhone 16,OS=18.5' "$(dest_of)"
xrun --os '26.0;x'; expect_code 'simulator os, --os not a version: refused' 1 $?

fresh; mkdir -p "$proj/Shop.xcodeproj"; mkdir -p "$proj/.claude"
sed "s/name=iPhone 16'/name=iPhone Duo'/" "$tpl/swift/.claude/paths.json" | sed 's/MyApp/Shop/g' >"$proj/.claude/paths.json"
xrun
expect_same 'simulator os: versions compare as numbers (18.10 > 18.5)' 'platform=iOS Simulator,name=iPhone Duo,OS=18.10' "$(dest_of)"

fresh; mkdir -p "$proj/Shop.xcodeproj"; mkdir -p "$proj/.claude"
sed "s/name=iPhone 16'/name=iPhone 99'/" "$tpl/swift/.claude/paths.json" | sed 's/MyApp/Shop/g' >"$proj/.claude/paths.json"
xrun
expect_out 'simulator os: unknown device, says so' "no installed iOS simulator is named 'iPhone 99'"
expect_same 'simulator os: unknown device, left unpinned' 'platform=iOS Simulator,name=iPhone 99' "$(dest_of)"

fresh; mkdir -p "$proj/Shop.xcodeproj"; mkdir -p "$proj/.claude"
sed "s/name=iPhone 16'/name=iPhone 16,OS=17.4'/" "$tpl/swift/.claude/paths.json" | sed 's/MyApp/Shop/g' >"$proj/.claude/paths.json"
xrun; expect_code 'simulator os: missing runtime still succeeds' 0 $?
expect_out 'simulator os: missing runtime, says so' 'the iOS 17.4 simulator runtime is not installed'
sed -i.bak "s/OS=17.4/OS=18.5.1/" "$proj/.claude/paths.json"
xrun
expect_out 'simulator os: no prefix match (18.5 is not 18.5.1)' 'the iOS 18.5.1 simulator runtime is not installed'

# with a "devices" list, the list is pinned
fresh; mkdir -p "$proj/Shop.xcodeproj" "$proj/.claude"
jq '.devices = ["iPhone 16", "iPad Pro"] | .commands.test |= sub("-destination .*iPhone 16."; "{destinations}")' "$tpl/swift/.claude/paths.json" | sed 's/MyApp/Shop/g' >"$proj/.claude/paths.json"
xrun
expect_same 'simulator os: the devices list is pinned' 'platform=iOS Simulator,name=iPhone 16,OS=26.0' "$(dest_of)"

# the Bash sandbox refuses writes to Claude Code's settings files: init finishes the rest, then exit 5
fresh; mkdir -p "$proj/Shop.xcodeproj" "$proj/.claude/settings.local.json"
xrun; expect_code 'settings blocked: exit 5' 5 $?
expect_out 'settings blocked: says so' 'the Bash sandbox blocked writing .claude/settings.local.json'
expect_out 'settings blocked: the exact rerun' "! $tmp/plugin/scripts/tdd-init"
expect_out 'settings blocked: the terminal form cds to the repository' "cd $proj && $tmp/plugin/scripts/tdd-init"
expect_files 'settings blocked: paths.json still written' "$proj/.claude/paths.json"
expect_same 'settings blocked: simulator still pinned' 'platform=iOS Simulator,name=iPhone 16,OS=26.0' "$(dest_of)"
fresh; mkdir -p "$proj/Shop.xcodeproj"
xrun; expect_code 'settings writable: exit 0' 0 $?
if grep -qF 'finish outside the sandbox' "$tmp/out"; then ko 'settings writable: no rerun line'; else ok; fi

# muter.conf.yml follows the pinned test destination
fresh; mkdir -p "$proj/Shop.xcodeproj"
printf '%s\n' 'arguments:' '- test' '- -destination' '- platform=iOS Simulator,name=iPhone 15' '- -scheme' >"$proj/muter.conf.yml"
xrun
expect_same 'simulator os: muter destination set to the test one' '- platform=iOS Simulator,name=iPhone 16,OS=26.0' "$(sed -n 4p "$proj/muter.conf.yml")"
expect_out 'simulator os: muter, says so' "set muter.conf.yml's destination"
fresh; mkdir -p "$proj/Shop.xcodeproj"
printf '%s\n' 'arguments:' "- 'platform=iOS Simulator,name=iPhone 15'" >"$proj/muter.conf.yml"
XCRUN_FAIL=1 xrun
expect_same 'simulator os: muter untouched while the test destination is unpinned' "- 'platform=iOS Simulator,name=iPhone 15'" "$(sed -n 2p "$proj/muter.conf.yml")"

# --- what is already here: the review commands are offered, only when there is something for them ----------------------
fresh; echo '{}' >"$proj/package.json"; run
expect_lacks 'reviews: nothing to offer in an empty project' "$(cat "$tmp/out")" 'review: '
fresh; echo '{}' >"$proj/package.json"; mkdir -p "$proj/src" "$proj/test"
{ echo 'export function knot(a) {'; for i in 1 2 3 4 5 6 7 8; do echo "if (a > $i) go()"; done; echo '}'; } >"$proj/src/knot.ts"
echo "test.skip('works', () => { expect(1).toBe(1) })" >"$proj/test/knot.test.ts"; run
expect_out 'reviews: complexity' 'review: 1 of 1 functions over 8: /tdd-team:cyclomatic-complexity-review'
expect_out 'reviews: tests' 'SKIPPED 1, NAME 1: /tdd-team:tests-review'

# --- "mutation": false: no tool, no configuration, no offer; --force keeps the choice ----------------------------
for s in swift flutter typescript; do
  fresh; mkdir -p "$proj/.claude"; echo "{\"mutation\": false, \"stack\": \"$s\"}" >"$proj/.claude/paths.json"
  run --install-mutation --force; expect_code "no mutation, $s" 0 $?
  expect_same "no mutation, $s: nothing but the refusal" 1 "$(grep -ci 'mutat' "$tmp/out")"; expect_out "no mutation, $s: says why" 'turned off here'
  expect_same "no mutation, $s: kept by --force" '[false,null]' "$(jq -c '[.mutation, .commands.mutation]' "$proj/.claude/paths.json")"
  expect_absent "no mutation, $s: no Stryker configuration" "$proj/stryker.config.json"; expect_lacks "no mutation, $s: CLAUDE.md" "$(md)" 'utation'
  run; expect_lacks "no mutation, $s: a rerun offers nothing" "$(cat "$tmp/out")" 'utation'
done

echo "tdd-init tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
