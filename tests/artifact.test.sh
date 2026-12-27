#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/artifact: records the files a run made (result bundles, coverage
# reports, simulator clones' outputs) in <git common dir>/tdd-team/artifacts.json, and removes only those,
# only once the branch's pull request is merged. gh is a stub on PATH.
# Usage: tests/artifact.test.sh [bash-binary]
# shellcheck disable=SC2015,SC2016,SC2181  # ok||ko checks, literal $ in -c, exit codes read after $( )
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
art="$repo/plugins/tdd-team/scripts/artifact"
shell=${1:-bash}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/artifact-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT

pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
has() { case "$2" in *"$1"*) ok ;; *) ko "$3: lacks '$1' in: $2" ;; esac; }
hasnt() { case "$2" in *"$1"*) ko "$3: has '$1' in: $2" ;; *) ok ;; esac; }

# gh stub: PR state per branch from $tmp/pr-<branch> (missing file = no pull request)
mkdir -p "$tmp/bin"
cat >"$tmp/bin/gh" <<'EOF'
#!/usr/bin/env bash
# gh pr view BRANCH --json state -q .state
[ "$1 $2" = "pr view" ] || { echo "gh stub: unexpected $*" >&2; exit 9; }
echo "$*" >>"$GH_LOG"
f="$GH_DIR/pr-${3//\//_}"
[ -f "$f" ] || { echo "no pull requests found for branch \"$3\"" >&2; exit 1; }
cat "$f"
EOF
chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH" GH_DIR="$tmp" GH_LOG="$tmp/gh.log"
: >"$GH_LOG"

proj="$tmp/proj"
git init -q -b main "$proj"
git -C "$proj" config user.email t@example.com; git -C "$proj" config user.name t
mkdir -p "$proj/src"; echo a >"$proj/src/a.ts"
git -C "$proj" add -A && git -C "$proj" commit -qm init
git -C "$proj" switch -q -c feat/1-thing
manifest="$proj/.git/tdd-team/artifacts.json"
run() { (cd "${CWD:-$proj}" && "$shell" "$art" "$@" 2>&1); }

# --- add ---------------------------------------------------------------------------------------------
mkdir -p "$proj/build/R1.xcresult/Data"; head -c 20000 /dev/zero >"$proj/build/R1.xcresult/Data/blob"
mkdir -p "$proj/coverage"; echo 'SF:src/a.ts' >"$proj/coverage/lcov.info"
out=$(run add build/R1.xcresult coverage/lcov.info); code=$?
[ "$code" -eq 0 ] && ok || ko "add: exit $code ($out)"
has 'recorded build/R1.xcresult' "$out" 'add names what it recorded'
[ "$(jq length "$manifest")" = 2 ] && ok || ko "manifest has 2 entries: $(cat "$manifest")"
[ "$(jq -r '.[0].branch' "$manifest")" = feat/1-thing ] && ok || ko 'entry records the branch'
[ "$(jq -r '.[0].path' "$manifest")" = "$proj/build/R1.xcresult" ] && ok || ko 'entry records the physical path'
[ "$(jq -r '.[0].root' "$manifest")" = "$proj" ] && ok || ko 'entry records the work tree'
out=$(run add build/R1.xcresult); [ "$(jq length "$manifest")" = 2 ] && ok || ko 'adding twice keeps one entry'
has 'already recorded' "$out" 'adding twice says so'
out=$(run add "$proj/build/R1.xcresult/"); [ "$(jq length "$manifest")" = 2 ] && ok || ko 'absolute path with a slash is the same entry'

# refusals: tracked files, outside the project, the project itself, .git, missing paths
for p in src/a.ts src . .git .git/config ../x /etc/passwd missing.txt ''; do
  out=$(run add "$p"); code=$?
  [ "$code" -eq 1 ] && ok || ko "add '$p' refused (exit $code: $out)"
done
[ "$(jq length "$manifest")" = 2 ] && ok || ko 'refusals add nothing'
ln -s /etc "$proj/build/etc-link"
out=$(run add build/etc-link/hosts); [ $? -eq 1 ] && ok || ko "a symlink out of the project is refused: $out"
mkdir -p "$proj/build/mixed"; echo t >"$proj/build/mixed/kept.txt"
git -C "$proj" add -f build/mixed/kept.txt && git -C "$proj" commit -qm 'tracked under build'
out=$(run add build/mixed); [ $? -eq 1 ] && ok || ko "a folder holding tracked files is refused: $out"

# from a subfolder, paths are relative to where it runs
mkdir -p "$proj/build/sub"; echo x >"$proj/build/sub/out.txt"
out=$(CWD="$proj/build" run add sub/out.txt); [ $? -eq 0 ] && ok || ko "add from a subfolder: $out"
[ "$(jq -r '.[2].path' "$manifest")" = "$proj/build/sub/out.txt" ] && ok || ko 'subfolder path resolved'

# a second branch
git -C "$proj" switch -q -c fix/2-other
echo y >"$proj/build/other.txt"
run add build/other.txt >/dev/null

# --- list --------------------------------------------------------------------------------------------
out=$(run list); [ $? -eq 0 ] && ok || ko "list: $out"
has 'feat/1-thing' "$out" 'list shows branch 1'
has 'fix/2-other' "$out" 'list shows branch 2'
has 'build/R1.xcresult' "$out" 'list shows paths relative to their work tree'
out=$(run list --branch fix/2-other)
hasnt 'R1.xcresult' "$out" 'list --branch filters'

# --- clean: dry run by default, only merged branches ---------------------------------------------------
echo OPEN >"$tmp/pr-feat_1-thing"
out=$(run clean); code=$?
[ "$code" -eq 0 ] && ok || ko "clean dry run: exit $code ($out)"
has 'keep feat/1-thing: pull request is OPEN' "$out" 'open PR kept'
has 'keep fix/2-other: no pull request' "$out" 'no PR kept'
[ -d "$proj/build/R1.xcresult" ] && ok || ko 'dry run removes nothing'

echo MERGED >"$tmp/pr-feat_1-thing"
out=$(run clean)
has 'would remove build/R1.xcresult' "$out" 'dry run lists the bundle'
has 'would remove coverage/lcov.info' "$out" 'dry run lists the report'
has 'would free' "$out" 'dry run says the space freed'
has 'run again with --yes' "$out" 'dry run says how to remove'
[ -d "$proj/build/R1.xcresult" ] && ok || ko 'still nothing removed'

# a file tracked since it was recorded is never removed
git -C "$proj" add -f build/sub/out.txt && git -C "$proj" commit -qm 'now tracked'
out=$(run clean --yes); code=$?
[ "$code" -eq 0 ] && ok || ko "clean --yes: exit $code ($out)"
[ ! -e "$proj/build/R1.xcresult" ] && ok || ko 'bundle removed'
[ ! -e "$proj/coverage/lcov.info" ] && ok || ko 'report removed'
[ -d "$proj/coverage" ] && ok || ko 'only the recorded path goes, not its folder'
[ -e "$proj/build/sub/out.txt" ] && ok || ko 'a now-tracked file stays'
has 'skip build/sub/out.txt: tracked by git' "$out" 'tracked skip is reported'
[ -e "$proj/build/other.txt" ] && ok || ko 'other branch untouched'
[ -e "$proj/src/a.ts" ] && ok || ko 'source untouched'
[ "$(jq -r '[.[].branch] | unique | join(",")' "$manifest")" = fix/2-other ] && ok || ko "merged branch entries dropped: $(cat "$manifest")"

# a path that left the project (manifest edited by hand) is never removed
mkdir -p "$tmp/outside"; echo keep >"$tmp/outside/f"
jq --arg p "$tmp/outside/f" --arg r "$proj" '. + [{path: $p, root: $r, branch: "fix/2-other", added: "x"}]' "$manifest" >"$tmp/m" && mv "$tmp/m" "$manifest"
echo MERGED >"$tmp/pr-fix_2-other"
out=$(run clean --yes --branch fix/2-other)
[ -e "$tmp/outside/f" ] && ok || ko 'outside path never removed'
has 'skip' "$out" 'outside path reported as skipped'
[ ! -e "$proj/build/other.txt" ] && ok || ko 'branch 2 file removed'
[ "$(jq length "$manifest")" = 0 ] && ok || ko "manifest empty: $(cat "$manifest")"

# the mutation copy device-run records sits beside the work tree: that one path, and only with that record
mkdir -p "${proj}_mutated/.git"; echo MERGED >"$tmp/pr-feat_5-m"
for kind in other mutation; do
  jq -n --arg p "${proj}_mutated" --arg r "$proj" --arg k "$kind" '[{path: $p, root: $r, branch: "feat/5-m", kind: $k, added: "x"}]' >"$manifest"
  run clean --yes --branch feat/5-m >/dev/null
  if [ "$kind" = other ]; then [ -d "${proj}_mutated" ] && ok || ko 'a folder beside the work tree was removed without a mutation record'
  else [ ! -e "${proj}_mutated" ] && ok || ko 'the recorded mutation copy stayed'; fi
done
mkdir "${proj}_muter_package"; jq -n --arg p "${proj}_muter_package" --arg r "$proj" '[{path: $p, root: $r, branch: "feat/5-m", kind: "mutation", added: "x"}]' >"$manifest"
run clean --yes --branch feat/5-m >/dev/null; [ ! -e "${proj}_muter_package" ] && ok || ko 'the recorded copy of a package run stayed'
for c in _muter_mac _muter_mac_mutated _muter_mac_muter_logs; do mkdir "$proj$c"; jq -n --arg p "$proj$c" --arg r "$proj" '[{path: $p, root: $r, branch: "feat/5-m", kind: "mutation", added: "x"}]' >"$manifest"
run clean --yes --branch feat/5-m >/dev/null; [ ! -e "$proj$c" ] && ok || ko "the recorded copy of a Mac run stayed: $c"; done

# for a checkout in a folder macOS guards the copy is in the cache folder, under this checkout's own name there
base=$(HOME="${proj%/*}/none" TDD_OUTSIDE=1; mkdir -p "$HOME"; . "$repo/plugins/tdd-team/scripts/root-lib.sh"; mutation_base "$proj"); [ "$base" = "$proj" ] && ok || ko "elsewhere it stays beside the checkout: $base"
guarded="$tmp/h/Desktop/a b"; mkdir -p "$guarded"
base=$(HOME="$tmp/h" TDD_OUTSIDE=1; . "$repo/plugins/tdd-team/scripts/root-lib.sh"; mutation_base "$guarded"); case "$base" in "$tmp/h/Library/Caches/tdd-team/mutation/a b-"[0-9]*) ok ;; *) ko "in Desktop: $base" ;; esac

[ -d "$proj" ] && ok || ko 'the work tree itself went'

# missing paths are dropped quietly; gh failures keep everything
echo z >"$proj/build/z.txt"; run add build/z.txt >/dev/null; rm "$proj/build/z.txt"
out=$(run clean --yes --branch fix/2-other)
[ "$(jq length "$manifest")" = 0 ] && ok || ko 'a gone path is dropped from the manifest'
git -C "$proj" switch -q -c 'feat/3 x' 2>/dev/null || git -C "$proj" switch -q -c feat/3-x
echo w >"$proj/build/w.txt"; run add build/w.txt >/dev/null
printf '#!/usr/bin/env bash\nexit 4\n' >"$tmp/bin/gh"
out=$(run clean --yes); code=$?
[ -e "$proj/build/w.txt" ] && ok || ko 'gh failure removes nothing'
has 'keep' "$out" 'gh failure keeps the branch'

# --- usage -------------------------------------------------------------------------------------------
for a in '' 'nope' 'add' 'clean --branch' 'clean --yes --yes x' 'list --branch'; do
  # shellcheck disable=SC2086
  run $a >/dev/null; [ $? -eq 2 ] && ok || ko "usage: '$a'"
done
out=$(CWD="$tmp" run list); [ $? -eq 1 ] && ok || ko "outside a git repo: $out"

echo "artifact tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
