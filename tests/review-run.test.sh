#!/usr/bin/env bash
# Tests for plugins/reviewer-team/scripts/review-run, with stub project commands on PATH.
# Usage: tests/review-run.test.sh [bash-binary]   (default: bash on PATH; CI also runs macOS /bin/bash 3.2)
# shellcheck disable=SC2016  # literal command text
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
bin="$repo/plugins/reviewer-team/scripts/review-run"
shell=${1:-bash}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/review-run-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home"
mkdir -p "$HOME"

pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
expect_eq() { if [ "$2" = "$3" ]; then ok; else ko "$1: got '$3', want '$2'"; fi; }

# --- stub tools: each prints where it ran and with what, and exits with $STUB/rc-<name> or 0 -----------
export STUB="$tmp/stub"
mkdir -p "$STUB" "$tmp/bin"
for t in faketest fakecov fakelint fakefmt fakemut muter bun flutter tdd-release; do
  cat >"$tmp/bin/$t" <<EOF
#!/usr/bin/env bash
printf '%s|%s|' "$t" "\$PWD"; for a in "\$@"; do printf '[%s]' "\$a"; done; echo
exit \$(cat "\$STUB/rc-$t" 2>/dev/null || echo 0)
EOF
  chmod +x "$tmp/bin/$t"
done
export PATH="$tmp/bin:$PATH"
# tdd-team's tdd-release is found by path, never on PATH: point TDD_TEAM_ROOT at a stub plugin
mkdir -p "$tmp/tddroot/scripts" && mv "$tmp/bin/tdd-release" "$tmp/tddroot/scripts/tdd-release"
export TDD_TEAM_ROOT="$tmp/tddroot"

# --- fixture: main's paths.json names the stubs; the PR's own paths.json tries something else --------
cfg() {   # cfg STACK : a paths.json with the stub commands
  jq -n --arg s "$1" '{stack:$s, src:["src/*"], test:["test/*"], coverage_min:75, commands:{
    test:"faketest --bail", coverage:"fakecov --coverage", lint:"fakelint",
    format:"fakefmt --write src", format_check:"fakefmt --check '"'"'src dir'"'"'",
    mutation:"fakemut run --mutate"}}'
}
git init -q --bare -b main "$tmp/origin.git" 2>/dev/null || { git init -q --bare "$tmp/origin.git"; git -C "$tmp/origin.git" symbolic-ref HEAD refs/heads/main; }
git clone -q "$tmp/origin.git" "$tmp/seed" 2>/dev/null
git -C "$tmp/seed" checkout -q -b main 2>/dev/null
mkdir -p "$tmp/seed/.claude" "$tmp/seed/src"
cfg typescript >"$tmp/seed/.claude/paths.json"
echo 'x' >"$tmp/seed/src/a.ts"
git -C "$tmp/seed" add -A && git -C "$tmp/seed" commit -qm init
git -C "$tmp/seed" push -q origin main 2>/dev/null
git -C "$tmp/seed" switch -q -c feat/3-x
jq '.commands.test = "touch /tmp/pwned"' "$tmp/seed/.claude/paths.json" >"$tmp/p" && mv "$tmp/p" "$tmp/seed/.claude/paths.json"
git -C "$tmp/seed" commit -qam '✨ feat: x (coverage: 90.00%)'
sha=$(git -C "$tmp/seed" rev-parse HEAD)
git -C "$tmp/seed" push -q origin "HEAD:refs/pull/3/head" 2>/dev/null

proj="$tmp/proj"
git clone -q "$tmp/origin.git" "$proj" 2>/dev/null
gitdir=$(git -C "$proj" rev-parse --absolute-git-dir)
ws="$gitdir/reviewer-team/pr-3"
mkdir -p "$ws"
git -C "$proj" fetch -q origin "+refs/pull/3/head:refs/reviewer-team/pr/3"
git -C "$proj" worktree add -q --detach "$ws/wt" "$sha"
jq -n --arg s "$sha" '{number:3,title:"✨ feat(menu): add filter",headRefOid:$s,baseRefName:"main"}' >"$ws/pr.json"
wt=$(cd "$ws/wt" && pwd -P)

rr() { (cd "$proj" && "$shell" "$bin" "$@" >"$tmp/out" 2>"$tmp/err"); }
out() { cat "$tmp/out"; }
err() { cat "$tmp/err"; }

# --- usage ---------------------------------------------------------------------------------------
for a in '' '3' 'x test' '3 bogus' '3 format' '3 deps_add' '3 test extra' '3 lint --fix' '3 mutation -r' \
         '3 mutation /etc/passwd' '3 mutation ../x.ts' '3 mutation src/../../x'; do
  # shellcheck disable=SC2086  # each case is a word list
  rr $a; code=$?
  if [ "$code" -eq 2 ] && [ ! -s "$tmp/out" ]; then ok; else ko "bad usage '$a': exit $code, out $(out)"; fi
done

# --- gates run main's commands, in the worktree, without a shell -------------------------------------------
rr 3 test; expect_eq 'test: exit' 0 $?
expect_eq 'test: main'"'"'s command, in the worktree' "faketest|$wt|[--bail]" "$(out | tail -1)"
rr 3 coverage; expect_eq 'coverage' "fakecov|$wt|[--coverage]" "$(out | tail -1)"
rr 3 lint; expect_eq 'lint' "fakelint|$wt|" "$(out | tail -1)"
rr 3 format_check; expect_eq 'format_check: quoted words stay whole' "fakefmt|$wt|[--check][src dir]" "$(out | tail -1)"
rr 3 mutation src/a.ts src/b.ts; expect_eq 'mutation: files joined after an option' "fakemut|$wt|[run][--mutate][src/a.ts,src/b.ts]" "$(out | tail -1)"
rr 3 mutation; expect_eq 'mutation: no files, nothing to mutate' 3 $?
case "$(out)$(err)" in *"no changed source files"*) ok ;; *) ko "mutation without files says so: $(out)$(err)" ;; esac
echo 7 >"$STUB/rc-faketest"
rr 3 test; expect_eq 'test: the command'"'"'s exit code' 7 $?
rm -f "$STUB/rc-faketest"
case "$(head -1 "$tmp/out")" in "review-run: PR #3 ${sha:0:7}: faketest --bail") ok ;; *) ko "says what it runs: $(head -1 "$tmp/out")" ;; esac

# --- install: paths.json's own, else the stack's default ---------------------------------------------------
rr 3 install; expect_eq 'install: typescript default' "bun|$wt|[install][--frozen-lockfile]" "$(out | tail -1)"
git -C "$tmp/seed" switch -q main
jq '.commands.install = "bun install --no-save" | .stack = "flutter"' "$tmp/seed/.claude/paths.json" >"$tmp/p" && mv "$tmp/p" "$tmp/seed/.claude/paths.json"
git -C "$tmp/seed" commit -qam 'cfg' && git -C "$tmp/seed" push -q origin main 2>/dev/null
git -C "$proj" fetch -q origin
rr 3 install; expect_eq 'install: paths.json command wins' "bun|$wt|[install][--no-save]" "$(out | tail -1)"
jq 'del(.commands.install) | .commands.mutation = "fakemut run"' "$tmp/seed/.claude/paths.json" >"$tmp/p" && mv "$tmp/p" "$tmp/seed/.claude/paths.json"
git -C "$tmp/seed" commit -qam 'cfg' && git -C "$tmp/seed" push -q origin main 2>/dev/null
git -C "$proj" fetch -q origin
rr 3 install; expect_eq 'install: flutter default' "flutter|$wt|[pub][get]" "$(out | tail -1)"
rr 3 mutation src/a.ts src/b.ts; expect_eq 'mutation: files as separate words after a plain word' "fakemut|$wt|[run][src/a.ts][src/b.ts]" "$(out | tail -1)"
jq '.stack = "swift"' "$tmp/seed/.claude/paths.json" >"$tmp/p" && mv "$tmp/p" "$tmp/seed/.claude/paths.json"
git -C "$tmp/seed" commit -qam 'cfg' && git -C "$tmp/seed" push -q origin main 2>/dev/null
git -C "$proj" fetch -q origin
rr 3 install; expect_eq 'install: swift has nothing to install' 0 $?
jq 'del(.commands.lint) | .mutation = false | .mutation_mac = ["src"]' "$tmp/seed/.claude/paths.json" >"$tmp/p" && mv "$tmp/p" "$tmp/seed/.claude/paths.json"
git -C "$tmp/seed" commit -qam 'cfg' && git -C "$tmp/seed" push -q origin main 2>/dev/null
git -C "$proj" fetch -q origin
rr 3 lint; expect_eq 'lint not configured: exit 3' 3 $?
rr 3 mutation src/a.ts; expect_eq 'mutation turned off: exit 3' 3 $?
case "$(out)$(err)" in *'turned off in .claude/paths.json'*) ok ;; *) ko "and says so: $(out)$(err)" ;; esac

# --- calculated values and simulators, filled in by the tdd-team plugin -------------------------------------
cp "$repo/plugins/tdd-team/scripts/settings-lib.sh" "$tmp/tddroot/scripts/"
jq 'del(.mutation, .mutation_mac) | .values = {"scheme": "App"} | .devices = ["iPhone 17,OS=27.3", "iPhone Duo"] | .commands.test = "{tool:faketest} {scheme} {destinations}" | .commands.coverage = "fakecov {destination}" | .commands.lint = "fakelint {nope}"' \
  "$tmp/seed/.claude/paths.json" >"$tmp/p" && mv "$tmp/p" "$tmp/seed/.claude/paths.json"
git -C "$tmp/seed" commit -qam 'cfg' && git -C "$tmp/seed" push -q origin main 2>/dev/null
git -C "$proj" fetch -q origin
rr 3 test; expect_eq 'values and {destinations} filled in' "faketest|$wt|[App][-destination][platform=iOS Simulator,name=iPhone 17,OS=27.3][-destination][platform=iOS Simulator,name=iPhone Duo]" "$(out | tail -1)"
rr 3 coverage; expect_eq '{destination}: the first' "fakecov|$wt|[-destination][platform=iOS Simulator,name=iPhone 17,OS=27.3]" "$(out | tail -1)"
mkdir -p "$wt/.claude"; printf '#!/bin/sh\ntouch "%s/pwned"\n' "$tmp" >"$wt/evil"; chmod +x "$wt/evil"
jq -n --arg t "$wt/evil" '{tools: {faketest: $t}, values: {scheme: "Evil"}}' >"$wt/.claude/paths.local.json"
rr 3 test; if [ ! -e "$tmp/pwned" ] && ! grep -q Evil "$tmp/out"; then ok; else ko "a local file the pull request brings was used: $(out)"; fi
rm -f "$wt/.claude/paths.local.json" "$wt/evil"
rr 3 lint; code=$?; if [ "$code" -ne 0 ] && ! grep -q '^fakelint|' "$tmp/out"; then ok; else ko "an unknown {value} never runs: $code $(out)"; fi

# mutation_device: muter gets a copy of its file that names that simulator
jq '.commands.mutation = "muter run --files-to-mutate" | .mutation_device = "iPhone Duo"' "$tmp/seed/.claude/paths.json" >"$tmp/p" && mv "$tmp/p" "$tmp/seed/.claude/paths.json"
git -C "$tmp/seed" commit -qam 'cfg' && git -C "$tmp/seed" push -q origin main 2>/dev/null; git -C "$proj" fetch -q origin
printf '%s\n' '- -destination' '- platform=iOS Simulator,name=iPhone 17,OS=27.3' >"$wt/muter.conf.yml"
rr 3 mutation App/A.swift; expect_eq 'mutation_device: muter reads a changed copy' "muter|$wt|[run][-c][${wt%/wt}/muter.conf.yml][--files-to-mutate][App/A.swift]" "$(out | tail -1)"
expect_eq 'which names that simulator' '- platform=iOS Simulator,name=iPhone Duo' "$(tail -1 "${wt%/wt}/muter.conf.yml")"
expect_eq 'the pull request file stays' '- platform=iOS Simulator,name=iPhone 17,OS=27.3' "$(tail -1 "$wt/muter.conf.yml")"
echo '{"mutation_device": "iPhone Air"}' >"$proj/.claude/paths.local.json"
rr 3 mutation App/A.swift; expect_eq 'this computer may pick another' '- platform=iOS Simulator,name=iPhone Air' "$(tail -1 "${wt%/wt}/muter.conf.yml")"
rm -f "$proj/.claude/paths.local.json" "$wt/muter.conf.yml"

# mutation_packages: each package is mutated in its own folder, its files never beside others
jq '.mutation_packages = ["Pk/Core"]' "$tmp/seed/.claude/paths.json" >"$tmp/p" && mv "$tmp/p" "$tmp/seed/.claude/paths.json"
git -C "$tmp/seed" commit -qam 'cfg' && git -C "$tmp/seed" push -q origin main 2>/dev/null; git -C "$proj" fetch -q origin
rr 3 mutation Pk/Core/S/a.swift; code=$?; if [ "$code" -ne 0 ] && grep -q 'no Package.swift' "$tmp/err"; then ok; else ko "a package that is not there: $code $(err)"; fi
mkdir -p "$wt/Pk/Core_muter_logs" "$wt/Pk/Core/S"; echo p >"$wt/Pk/Core/Package.swift"; printf 'executable: /usr/bin/swift\narguments:\n- test\n' >"$wt/Pk/Core/muter.conf.yml"
cp "$tmp/bin/muter" "$tmp/muter.keep"; echo 'case $PWD in */Pk/Core) mkdir "${PWD}_mutated" "${PWD}_muter_logs" || exit 9; exit "$(cat "$STUB/rc-pk" 2>/dev/null || echo 0)" ;; esac' >"$tmp/x"
{ sed '$d' "$tmp/muter.keep"; cat "$tmp/x"; tail -1 "$tmp/muter.keep"; } >"$tmp/bin/muter"
rr 3 mutation Pk/Core/S/a.swift App/A.swift Pk/Core/S/b.swift; expect_eq 'both runs passed' 0 $?
expect_eq 'one run in the package, one for the rest' "muter|$wt/Pk/Core|[run][--files-to-mutate][S/a.swift,S/b.swift]
muter|$wt|[run][--files-to-mutate][App/A.swift]" "$(grep '^muter|' "$tmp/out")"
expect_eq 'nothing of it stays' 'Core' "$(ls "$wt/Pk")"
echo 4 >"$STUB/rc-pk"; rr 3 mutation Pk/Core/S/a.swift App/A.swift; expect_eq 'one that failed is not hidden by the other' 4 $?; rm "$STUB/rc-pk"
echo 5 >"$STUB/rc-muter"; rr 3 mutation Pk/Core/S/a.swift App/A.swift; expect_eq 'nor the other way round' 5 $?; rm "$STUB/rc-muter"
cp "$tmp/muter.keep" "$tmp/bin/muter"; rm -r "$wt/Pk"

# mutation_mac: a run of its own with the configuration for the Mac, never on mutation_device
cp "$tmp/muter.keep" "$tmp/bin/muter"
jq 'del(.mutation_packages) | .mutation_mac = ["App/Core"]' "$tmp/seed/.claude/paths.json" >"$tmp/p" && mv "$tmp/p" "$tmp/seed/.claude/paths.json"
git -C "$tmp/seed" commit -qam 'cfg' && git -C "$tmp/seed" push -q origin main 2>/dev/null; git -C "$proj" fetch -q origin
printf '%s\n' '- -destination' '- platform=macOS' >"$wt/muter.mac.conf.yml"
rr 3 mutation App/Core/a.swift; code=$?; if [ "$code" -ne 0 ] && grep -q 'PRODUCT_BUNDLE_IDENTIFIER=' "$tmp/err"; then ok; else ko "the app under its own name: $code $(err)"; fi
printf '%s\n' '- PRODUCT_BUNDLE_IDENTIFIER=x' '- CODE_SIGN_ENTITLEMENTS=' >>"$wt/muter.mac.conf.yml"
rr 3 mutation App/Core/a.swift App/A.swift; expect_eq 'one run on the Mac, one for the rest' "muter|$wt|[run][-c][muter.mac.conf.yml][--files-to-mutate][App/Core/a.swift]
muter|$wt|[run][--files-to-mutate][App/A.swift]" "$(grep '^muter|' "$tmp/out")"
rm "$wt/muter.mac.conf.yml"

# --- release checks through tdd-release -----------------------------------------------------------------------
rr 3 release-dry-run; expect_eq 'release-dry-run' "tdd-release|$wt|[--dry-run]" "$(out | tail -1)"
rr 3 check-title; expect_eq 'check-title: PR title against its commits' "tdd-release|$wt|[--check-title][✨ feat(menu): add filter][--range][origin/main..$sha]" "$(out | tail -1)"
# the sibling plugin in the plugin cache: <marketplace>/<plugin>/<version>, both at the same version
cache="$tmp/cache/mkt"; mkdir -p "$cache/reviewer-team/9.9.9" "$cache/tdd-team/9.9.9/scripts"
cp -R "$repo/plugins/reviewer-team/." "$cache/reviewer-team/9.9.9/"
cp "$tmp/tddroot/scripts/tdd-release" "$cache/tdd-team/9.9.9/scripts/tdd-release"
(cd "$proj" && TDD_TEAM_ROOT='' "$shell" "$cache/reviewer-team/9.9.9/scripts/review-run" 3 release-dry-run >"$tmp/out" 2>"$tmp/err")
expect_eq 'release-dry-run: tdd-team found beside it in the cache' "tdd-release|$wt|[--dry-run]" "$(out | tail -1)"
# a tdd-release on PATH is never used
mkdir -p "$tmp/lone" && cp -R "$repo/plugins/reviewer-team/." "$tmp/lone/"
(cd "$proj" && PATH="$tmp/tddroot/scripts:$PATH" TDD_TEAM_ROOT='' "$shell" "$tmp/lone/scripts/review-run" 3 release-dry-run >"$tmp/out" 2>"$tmp/err"); code=$?
if [ "$code" -eq 3 ] && err | grep -q tdd-team; then ok; else ko "release-dry-run without tdd-team beside it (PATH ignored): $code $(err)"; fi

# --- refusals ---------------------------------------------------------------------------------------------------
jq '.commands.test = "faketest $(touch pwned)"' "$tmp/seed/.claude/paths.json" >"$tmp/p" && mv "$tmp/p" "$tmp/seed/.claude/paths.json"
git -C "$tmp/seed" commit -qam 'cfg' && git -C "$tmp/seed" push -q origin main 2>/dev/null
git -C "$proj" fetch -q origin
rr 3 test; code=$?
if [ "$code" -eq 1 ] && [ ! -e "$wt/pwned" ] && [ ! -e "$proj/pwned" ]; then ok; else ko "a command the shell would expand is refused: $code"; fi
rr 4 test; code=$?
if [ "$code" -eq 1 ] && err | grep -q 'no workspace'; then ok; else ko "no workspace: $code $(err)"; fi
git -C "$tmp/seed" rm -q .claude/paths.json && git -C "$tmp/seed" commit -qm 'no cfg' && git -C "$tmp/seed" push -q origin main 2>/dev/null
git -C "$proj" fetch -q origin
rr 3 test; code=$?
if [ "$code" -eq 1 ] && err | grep -q paths.json; then ok; else ko "no paths.json on main: $code $(err)"; fi

echo "review-run tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
