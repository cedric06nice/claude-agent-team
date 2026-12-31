#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/preflight: every gap in one list, each with its fix, and nothing left behind.
# Usage: tests/preflight.test.sh [bash-binary]
# shellcheck disable=SC2015,SC2016,SC2181  # ok||ko checks, literal $ in stubs, exit codes read after $( )
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
shell=${1:-bash}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/preflight-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home"
mkdir -p "$HOME" "$tmp/bin"
pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
has() { case "$2" in *"$1"*) ok ;; *) ko "$3: lacks '$1' in: $2" ;; esac; }
hasnt() { case "$2" in *"$1"*) ko "$3: has '$1' in: $2" ;; *) ok ;; esac; }
is() { [ "$2" = "$1" ] && ok || ko "$3: want '$1', got '$2'"; }

printf '#!/bin/sh\n[ -z "$GH_OUT" ]\n' >"$tmp/bin/gh"
printf '#!/bin/sh\nexit 0\n' >"$tmp/bin/bun"
cat >"$tmp/bin/xcrun" <<'EOS'
#!/bin/sh
[ -z "$SIM_OUT" ] || { echo "CoreSimulatorService connection became invalid" >&2; exit 1; }
echo '{"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-26-0": [{"name": "iPhone 17", "udid": "A", "state": "Shutdown", "isAvailable": true, "deviceTypeIdentifier": "t"}]}}'
EOS
# neither Xcode nor free disk space may depend on the computer the tests run on
printf '#!/bin/sh\necho "xcodebuild: error: no project here" >&2; exit 66\n' >"$tmp/bin/xcodebuild"
printf '#!/bin/sh\necho "Filesystem 1024-blocks Used Available Capacity Mounted on"; echo "/dev/disk1 1 1 $((FREE_GB * 1048576)) 1%% /"\n' >"$tmp/bin/df"
chmod +x "$tmp/bin/"*; export PATH="$tmp/bin:$PATH" GH_OUT="" SIM_OUT="" FREE_GB=100 TDD_DEVICE_SLOTS="$tmp/slots"

main="$tmp/app"; git init -q --bare -b main "$tmp/origin.git"; git clone -q "$tmp/origin.git" "$main" 2>/dev/null
mkdir -p "$main/.claude"; echo '{"stack": "typescript", "src": ["src/*"], "test": ["test/*"], "commands": {"test": "bun test", "lint": "bun run lint"}}' >"$main/.claude/paths.json"
printf '.claude/worktrees/\n.claude/settings.local.json\n' >"$main/.gitignore"
git -C "$main" add -A; git -C "$main" commit -qm init; git -C "$main" push -q origin HEAD:main 2>/dev/null
git -C "$main" remote set-head origin main
wt="$main/.claude/worktrees/x"; git -C "$main" worktree add -q --detach "$wt" HEAD
jq -n --arg m "$main" '{projects: {($m): {hasTrustDialogAccepted: true}}}' >"$HOME/.claude.json"
printf '#!/bin/sh\necho "Now drawing from '"'"'${POWER:-AC Power}'"'"'"\n' >"$tmp/bin/pmset"; chmod +x "$tmp/bin/pmset"
has 'NOTE this computer runs on its battery' "$(cd "$wt" && POWER='Battery Power' "$shell" "$repo/plugins/tdd-team/scripts/preflight" --quick 2>&1)" 'on the battery'
hasnt 'battery' "$(cd "$wt" && "$shell" "$repo/plugins/tdd-team/scripts/preflight" --quick 2>&1)" 'on the mains'
(cd "$main" && "$shell" "$repo/plugins/tdd-team/scripts/tdd-init" --stack typescript >/dev/null 2>&1); git -C "$main" checkout -q -- .; git -C "$main" clean -fdq
pf() { (cd "${CWD:-$wt}" && "$shell" "$repo/plugins/tdd-team/scripts/preflight" 2>&1); }

refs=$(git -C "$main" for-each-ref)
out=$(pf); is 3 $? 'no release yet: a gap'; has 'release tag' "$out" 'versions are counted from it'
git -C "$main" tag v1.0.0; refs=$(git -C "$main" for-each-ref)
out=$(pf); is 0 $? "everything in order: $out"; has 'PREFLIGHT: passed' "$out" 'says so'
is "$refs" "$(git -C "$main" for-each-ref)" 'no branch left'; is '' "$(git -C "$wt" status --porcelain)" 'no file left'
out=$(FREE_GB=1 pf); is 3 $? "a full disk: $out"; has 'only 1 GB of disk is free' "$out" 'is a gap'
out=$(CWD=$main pf); is 3 $? "not in the main checkout: $out"; has 'worktree' "$out" 'says where'

# every extra suite runs too: one that cannot pass in a new worktree is a gap before the plan, not after the work
suites() { jq --argjson s "$1" '.test_suites = $s' "$main/.claude/paths.json" >"$wt/.claude/paths.json"; }
suites '{"good": "true", "web": {"command": "false", "paths": ["web/*"]}, "sim": "xcodebuild test -scheme X", "open": "true {tests}"}'
out=$(pf); is 3 $? "a suite that fails: a gap: $out"
has 'GAP suite web fails' "$out" 'names it'; has 'worktree_copy' "$out" 'says how to bring what git ignores'
has 'ok  suite good ran' "$out" 'one that passes'
has 'NOTE suite sim was not run' "$out" 'xcodebuild leaves the sandbox only by itself'; has 'NOTE suite open was not run' "$out" 'a place to fill'
suites '{"gpu": "false --snapshots", "other": "false --snapshots x"}'
cp "$main/.claude/settings.local.json" "$tmp/local.json"; jq '.sandbox.excludedCommands = ["false --snapshots"]' "$tmp/local.json" >"$main/.claude/settings.local.json"
out=$(pf); has 'NOTE suite gpu was not run' "$out" 'one the settings run outside the sandbox proves nothing in here'; has 'GAP suite other fails' "$out" 'only that very command'
cp "$tmp/local.json" "$main/.claude/settings.local.json"
suites '{"ui": {"command": "false", "paths": ["ui/*"], "final": true}}'
out=$(pf); has 'NOTE suite ui was not run: it is marked "final"' "$out" 'a final suite waits for the end'; hasnt 'GAP suite ui' "$out" 'and is no gap'
suites '{"web": "false"}'
out=$(cd "$wt" && "$shell" "$repo/plugins/tdd-team/scripts/preflight" --quick 2>&1); case "$out" in *'suite web'*) ko '--quick leaves the suites out' ;; *) ok ;; esac
# the ignored folders the units need
echo 'deps/' >>"$main/.git/info/exclude"; mkdir "$main/deps"; echo d >"$main/deps/d"
jq '.worktree_copy = ["deps", "gone"] | .test_suites = {deps: "test -f deps/d"}' "$main/.claude/paths.json" >"$wt/.claude/paths.json"
out=$(pf); has 'ok  suite deps ran' "$out" 'they are here before the suites run'
has 'GAP worktree_copy: gone' "$out" 'one the main checkout lacks is a gap'
git -C "$wt" checkout -q -- .claude/paths.json

# several gaps at once, each with a fix; none hides another
echo '{"stack": "swift", "src": ["src/*"], "test": ["test/*"], "devices": ["iPhone 99"], "commands": {"test": "xcodebuild test {destinations}", "lint": "nosuchtool --strict", "format": "{tool:alsomissing} ."}}' >"$wt/.claude/paths.json"
sed -i.bak 's/"lint": /"mutation": "muter run --files-to-mutate", "lint": /' "$wt/.claude/paths.json"; rm "$wt/.claude/paths.json.bak"
has 'muter.conf.yml' "$(pf)" 'mutation testing without its configuration'
printf 'arguments:\n- platform=iOS Simulator,name=iPhone 5\n' >"$wt/muter.conf.yml"
cp "$wt/.claude/paths.json" "$tmp/nomins.json"; jq '.coverage_mins = {"Pk/Gone": 90}' "$tmp/nomins.json" >"$wt/.claude/paths.json"
has 'GAP coverage_mins: there is no folder Pk/Gone' "$(pf)" 'a minimum for a folder that is not there'; cp "$tmp/nomins.json" "$wt/.claude/paths.json"
jq '.mutation_packages = ["Pk/Core"]' "$wt/.claude/paths.json" >"$tmp/p" && cp "$wt/.claude/paths.json" "$tmp/nopk.json" && cp "$tmp/p" "$wt/.claude/paths.json"
has 'GAP mutation_packages: Pk/Core has no Package.swift' "$(pf)" 'a package that is not there'
mkdir -p "$wt/Pk/Core"; echo p >"$wt/Pk/Core/Package.swift"; has 'Pk/Core has no muter.conf.yml' "$(pf)" 'one without its configuration'
printf 'executable: /usr/bin/xcodebuild\narguments:\n- test\n' >"$wt/Pk/Core/muter.conf.yml"; has 'must run swift test' "$(pf)" 'one that needs a simulator'
printf 'executable: "/usr/bin/swift"\narguments:\n- test\n' >"$wt/Pk/Core/muter.conf.yml"; hasnt 'mutation_packages' "$(pf)" 'one that is ready'
jq '.commands.mutation = "true"' "$tmp/p" >"$wt/.claude/paths.json"; has 'commands.mutation is not muter run' "$(pf)" 'another tool'
jq '.mutation_mac = ["src/Core"]' "$tmp/nopk.json" >"$tmp/p"; cp "$tmp/p" "$wt/.claude/paths.json"
has 'GAP mutation_mac: there is no src/Core' "$(pf)" 'a folder that is not there'
mkdir -p "$wt/src/Core"; has 'no muter.mac.conf.yml' "$(pf)" 'no configuration for the Mac'
macconf() { printf '%s\n' 'executable: /usr/bin/xcodebuild' 'arguments:' '- test' '- -destination' "$@" >"$wt/muter.mac.conf.yml"; }
macconf '- platform=iOS Simulator,name=iPhone 17' '- PRODUCT_BUNDLE_IDENTIFIER=x' '- CODE_SIGN_ENTITLEMENTS='; has 'platform=macOS' "$(pf)" 'one that names a simulator'
macconf '- platform=macOS' '- CODE_SIGN_ENTITLEMENTS='; has 'PRODUCT_BUNDLE_IDENTIFIER=' "$(pf)" "one that would open the person's own data"
macconf '- platform=macOS' '- PRODUCT_BUNDLE_IDENTIFIER=x'; has 'CODE_SIGN_ENTITLEMENTS=' "$(pf)" 'or their iCloud'
macconf '- platform=macOS' '# - PRODUCT_BUNDLE_IDENTIFIER=x' '- CODE_SIGN_ENTITLEMENTS='; has 'PRODUCT_BUNDLE_IDENTIFIER=' "$(pf)" 'a comment does not count'
macconf '- "platform=macOS,arch=arm64"' '- PRODUCT_BUNDLE_IDENTIFIER=x' '- CODE_SIGN_ENTITLEMENTS='; hasnt 'mutation_mac' "$(pf)" 'one that is ready'
jq '.commands.mutation = "true"' "$tmp/p" >"$wt/.claude/paths.json"; has 'mutation_mac is set, but' "$(pf)" 'another tool'
rm -r "$wt/src/Core" "$wt/muter.mac.conf.yml"
rm -r "$wt/Pk"; cp "$tmp/nopk.json" "$wt/.claude/paths.json"
# dart run finds only what pubspec.yaml lists: every unit would end blocked on its mutation run
cp "$wt/.claude/paths.json" "$tmp/swift.json"; echo '{"stack": "flutter", "src": ["lib/*"], "test": ["test/*"], "commands": {"test": "true", "mutation": "dart run mutation_test"}}' >"$wt/.claude/paths.json"
echo 'name: x' >"$wt/pubspec.yaml"; has 'dart pub add dev:mutation_test' "$(pf)" 'the mutation tool is not in pubspec.yaml'
printf 'dev_dependencies:\n  mutation_test: ^1.0.0\n' >"$wt/pubspec.yaml"; hasnt 'dev:mutation_test' "$(pf)" 'it is'
rm "$wt/pubspec.yaml"; cp "$tmp/swift.json" "$wt/.claude/paths.json"
echo '{}' >"$HOME/.claude.json"
out=$(GH_OUT=1 pf); is 3 $? 'gaps: exit 3'
for g in 'gh ' 'iPhone 99' 'nosuchtool' 'alsomissing' 'trust' 'not committed'; do has "$g" "$out" "lists: $g"; done
is "$(grep -c '^GAP ' <<<"$out")" "$(grep -c '^  fix: ' <<<"$out")" 'a fix for each gap'
has "PREFLIGHT: $(grep -c '^GAP ' <<<"$out") gaps" "$out" 'counts them'
has 'iPhone 5' "$out" 'notes the device written in muter.conf.yml'
out=$(SIM_OUT=1 pf); has 'simulator service' "$out" 'the sandbox keeps the simulators out of reach'; hasnt 'iPhone 99' "$out" 'and no device is judged on an empty list'
# a gate with places to fill is run or named, never passed over in silence
echo '{"stack": "swift", "src": ["src/*"], "test": ["test/*"], "devices": ["iPhone 17"], "commands": {"test": "xcodebuild test {destinations}", "lint": "true {files}"}}' >"$wt/.claude/paths.json"
out=$(pf); grep -qE '^(ok|GAP|NOTE) +test ' <<<"$out" && ok || ko "says what became of the tests: $out"
hasnt 'of disk is free' "$out" 'enough disk for simulators'; out=$(FREE_GB=13 pf); has 'only 13 GB of disk is free' "$out" 'they need more'
# tests that succeed without a test, or without one the command names
cp "$tmp/bin/xcodebuild" "$tmp/xcodebuild.keep"; cp "$tmp/bin/xcrun" "$tmp/xcrun.keep"; cp "$wt/.claude/paths.json" "$tmp/kept.json"
printf '#!/bin/sh\nrm -rf build/T.xcresult; mkdir -p build/T.xcresult\n' >"$tmp/bin/xcodebuild"
cat >"$tmp/bin/xcrun" <<EOS
#!/bin/sh
case "\$*" in *z.old.xcresult*) echo '{"totalTestCount": 0, "passedTests": 0}' ;; *"test-results summary"*) echo "{\"totalTestCount\": \$TOTAL, \"passedTests\": \$TOTAL}" ;; *"test-results tests"*) echo '{"testNodes": [{"nodeType": "Unit test bundle", "name": "ATests", "children": [{"nodeType": "Test Case", "nodeIdentifier": "CartTests/adds()"}]}]}' ;; *xccov*) ;;
*"simctl create"*|*"simctl clone"*) echo B0000000-0000-0000-0000-000000000000 ;; *"simctl list"*) "$tmp/xcrun.keep" "\$@" | sed 's/\[{/[{"name": "made", "udid": "B0000000-0000-0000-0000-000000000000", "isAvailable": true}, {/' ;; *simctl*) ;;
*) exec "$tmp/xcrun.keep" "\$@" ;; esac
EOS
chmod +x "$tmp/xcrun.keep"; jq '.commands.test = "xcodebuild test {destinations} -only-testing:ATests/CartTests -only-testing:ATests/GoneTests"' "$tmp/kept.json" >"$wt/.claude/paths.json"
git -C "$wt" switch -q -c lead   # a branch, as the app's worktrees have: the simulators are made for it
out=$(TOTAL=0 pf); has 'GAP test succeeds without running a test' "$out" 'a run of nothing'
mkdir -p "$wt/build/z.old.xcresult"; touch -t 202001010000 "$wt/build/z.old.xcresult"   # an earlier run's, which the worktree may have come with
out=$(TOTAL=1 pf); hasnt 'without running a test' "$out" 'one test ran'; has 'GAP test names ATests/GoneTests, but no test of it ran' "$out" 'but not the one that is named'; hasnt 'names ATests/CartTests' "$out" 'the other did'
cp "$tmp/xcodebuild.keep" "$tmp/bin/xcodebuild"; cp "$tmp/xcrun.keep" "$tmp/bin/xcrun"; cp "$tmp/kept.json" "$wt/.claude/paths.json"; rm -rf "$wt/build"; git -C "$wt" switch -q --detach; git -C "$wt" branch -q -D lead; out=$(pf)
grep -qE '^(ok|GAP|NOTE) +lint ' <<<"$out" && ok || ko "and of lint: $out"
echo '{"stack": "swift", "src": ["src/*"], "test": ["test/*"], "commands": {"test": "xcodebuild test"}}' >"$wt/.claude/paths.json"
out=$(pf); has 'test was not run' "$out" 'no device list: the tests are left out, and it says so'; hasnt 'test ran' "$out" 'and not that they ran'
rm "$HOME/.claude.json"; out=$(pf); has 'NOTE' "$out" 'trust that cannot be read is a note'
# a check that passes because it looked at nothing: worktrees sit in .claude, which a project may exclude
printf '#!/bin/sh\necho "Checked 0 files in 1ms." >&2\n' >"$tmp/bin/emptycheck"; chmod +x "$tmp/bin/emptycheck"; cp "$wt/.claude/paths.json" "$tmp/kept.json"
echo '{"stack": "typescript", "src": ["src/*"], "test": ["test/*"], "commands": {"test": "bun test", "format_check": "emptycheck ."}}' >"$wt/.claude/paths.json"
out=$(pf); has 'GAP format_check looks at no file' "$out" 'an empty check is a gap'; has '.claude' "$out" 'and names the likely cause'; hasnt 'ok  format_check' "$out" 'not a pass'
cp "$tmp/kept.json" "$wt/.claude/paths.json"
printf '## Versioning\n- **TypeScript / Bun**: `MyApp.xcodeproj/project.pbxproj` → `x`\n' >"$wt/CLAUDE.md"
out=$(pf); has 'GAP CLAUDE.md line 2' "$out" 'a name in CLAUDE.md that is not true here'
rm "$wt/CLAUDE.md" "$wt/.claude/paths.json"; out=$(pf); is 3 $? "no paths.json: $out"; has '/tdd-team:init' "$out" 'its fix'

echo "preflight tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
