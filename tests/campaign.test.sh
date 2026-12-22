#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/campaign: prerequisites, campaign and unit records, state changes,
# the approval record that publish checks, state.md, and doctor. git and gh run for real; gh is a stub.
# Usage: tests/campaign.test.sh [bash-binary]
# shellcheck disable=SC2015,SC2016,SC2181  # ok||ko checks, literal $ in -c, exit codes read after $( )
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
cmp="$repo/plugins/tdd-team/scripts/campaign"
shell=${1:-bash}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/campaign-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT

pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
has() { case "$2" in *"$1"*) ok ;; *) ko "$3: lacks '$1' in: $2" ;; esac; }
hasnt() { case "$2" in *"$1"*) ko "$3: has '$1' in: $2" ;; *) ok ;; esac; }

mkdir -p "$tmp/bin"
cat >"$tmp/bin/gh" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
  "auth status") [ -n "${GH_OUT:-}" ] && exit 1; echo "Logged in"; exit 0 ;;
  "pr view") f="$GH_DIR/pr-${3//\//_}"; [ -f "$f" ] && cat "$f" || { echo "no pull requests found" >&2; exit 1; } ;;
  *) exit 9 ;;
esac
EOF
chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH" GH_DIR="$tmp"

git init -q --bare -b main "$tmp/origin.git"
proj="$tmp/app"
git clone -q "$tmp/origin.git" "$proj" 2>/dev/null
git -C "$proj" config user.email t@example.com; git -C "$proj" config user.name t
mkdir -p "$proj/.claude"; echo '{"stack": "typescript", "src": ["src/*"], "test": ["test/*"], "commands": {"test": "bun test"}}' >"$proj/.claude/paths.json"
git -C "$proj" add -A && git -C "$proj" commit -qm init && git -C "$proj" push -q origin main 2>/dev/null
run() { (cd "${CWD:-$proj}" && "$shell" "$cmp" "$@" 2>&1); }
cdir="$proj/.git/tdd-team/campaigns/c1"

# --- check -----------------------------------------------------------------------------------------------
out=$(run check); [ $? -eq 0 ] && ok || ko "check: $out"
has 'git' "$out" 'check names git'; has 'gh: logged in' "$out" 'check names gh'
out=$(GH_OUT=1 run check); [ $? -eq 1 ] && ok || ko "gh logged out fails the check: $out"

# --- new and units -------------------------------------------------------------------------------------------
out=$(run new c1); [ $? -eq 0 ] && ok || ko "new: $out"
[ -f "$cdir/units.json" ] && [ -f "$cdir/state.md" ] && ok || ko 'files made'
out=$(run new c1); [ $? -eq 1 ] && ok || ko "new twice refused: $out"
out=$(run unit c1 u1 --issue 12 --branch feat/12-cart); [ $? -eq 0 ] && ok || ko "unit: $out"
out=$(run unit c1 u2 --issue 13 --branch fix/13-total --after u1 --needs-device); [ $? -eq 0 ] && ok || ko "unit with options: $out"
out=$(run unit c1 sec1 --advisory GHSA-xxxx-yyyy-zzzz --branch fix/sec-1 --security); [ $? -eq 0 ] && ok || ko "security unit: $out"
[ "$(jq -r '.[] | select(.unit == "u2") | .after | join(",")' "$cdir/units.json")" = u1 ] && ok || ko 'dependency recorded'
[ "$(jq -r '.[] | select(.unit == "sec1") | .security' "$cdir/units.json")" = true ] && ok || ko 'security flag'
[ "$(jq -r '.[] | select(.unit == "u1") | .state' "$cdir/units.json")" = planned ] && ok || ko 'starts planned'
out=$(run unit c1 u1 --issue 14 --branch feat/14-x); [ $? -eq 1 ] && ok || ko "duplicate unit: $out"
out=$(run unit c1 u3 --issue 15 --branch feat/12-cart); [ $? -eq 1 ] && ok || ko "duplicate branch: $out"
out=$(run unit c1 u3 --issue 15 --branch main); [ $? -eq 1 ] && ok || ko "default branch refused: $out"
out=$(run unit c1 u3 --issue 15 --branch feat/15-y --after nope); [ $? -eq 1 ] && ok || ko "unknown dependency: $out"

# --- state changes -----------------------------------------------------------------------------------------------
out=$(run set c1 u1 running); [ $? -eq 1 ] && ok || ko "planned → running skips worktree: refused ($out)"
run set c1 u1 worktree >/dev/null && run set c1 u1 running --note 'RED done' >/dev/null && ok || ko 'planned → worktree → running'
out=$(run set c1 u2 worktree); [ $? -eq 1 ] && ok || ko "u2 waits for u1 (after): $out"
has 'waits for u1' "$out" 'says what it waits for'
out=$(run set c1 u1 bogus); [ $? -eq 2 ] && ok || ko "unknown state: $out"
out=$(run status c1)
has '| u1 | #12 | feat/12-cart | running |' "$out" 'state.md row'
has 'RED done' "$out" 'note shown'
has 'sec1' "$out" 'security unit listed'
hasnt 'GHSA-xxxx' "$out" 'advisory id never in state.md'

# --- approval record ---------------------------------------------------------------------------------------------
git -C "$proj" switch -q -c feat/12-cart; echo x >"$proj/x"; git -C "$proj" add x; git -C "$proj" commit -qm x
head=$(git -C "$proj" rev-parse HEAD)
out=$(run ready c1 u1 --head "$head" --found 2); [ $? -eq 1 ] && ok || ko "ready without a verified commit: $out"
[ "$(jq -r '.[] | select(.unit == "u1") | .state' "$cdir/units.json")" = running ] && ok || ko 'and nothing waits for approval'
mkdir -p "$proj/.git/tdd-team/evidence"; echo '{"checks": {"test": {"result": "passed"}}}' >"$proj/.git/tdd-team/evidence/$head.json"
out=$(run ready c1 u1 --head "$head" --found 2); [ $? -eq 0 ] && ok || ko "ready: $out"
[ "$(jq -r '.[] | select(.unit == "u1") | .state' "$cdir/units.json")" = approval ] && ok || ko 'ready → approval'
out=$(run approved c1 u1 --head "$head" --found 2); [ $? -eq 1 ] && ok || ko "not approved yet: $out"
out=$(run approve c1 u1 --head 0000000000000000000000000000000000000000 --found 2); [ $? -eq 1 ] && ok || ko "approve with another head refused: $out"
out=$(run approve c1 u1 --head "$head" --found 2); [ $? -eq 0 ] && ok || ko "approve: $out"
out=$(run approved c1 u1 --head "$head" --found 2); [ $? -eq 0 ] && ok || ko "approved matches: $out"
out=$(run approved c1 u1 --head "$head" --found 3); [ $? -eq 1 ] && ok || ko "found count differs: $out"
echo y >"$proj/y"; git -C "$proj" add y; git -C "$proj" commit -qm y
out=$(run approved c1 u1 --head "$(git -C "$proj" rev-parse HEAD)" --found 2); [ $? -eq 1 ] && ok || ko "HEAD moved: $out"
has 'approved' "$out" 'says what differs'

# --- publish and merge, doctor -------------------------------------------------------------------------------------
run set c1 u1 published --pr 41 >/dev/null && ok || ko 'approval → published'
out=$(run doctor c1); has 'u1' "$out" 'doctor lists the unit'
echo MERGED >"$tmp/pr-feat_12-cart"
out=$(run doctor c1)
has 'u1: pull request merged: run cleanup' "$out" 'doctor sees the merge'
out=$(run sync c1); [ "$(jq -r '.[] | select(.unit == "u1") | .state' "$cdir/units.json")" = merged ] && ok || ko "sync marks merged: $out"
out=$(run set c1 u2 worktree); [ $? -eq 0 ] && ok || ko "u2 may start after u1 merged: $out"

# --- usage ---------------------------------------------------------------------------------------------------------
for a in '' 'nope' 'new' 'new "a b"' 'new ../x' 'unit c1' 'unit c1 U9 --issue 1 --branch x' 'unit c1 u9 --issue x --branch feat/x' 'set c1' 'status' 'approve c1 u1' 'approve c1 u1 --head zz --found 1'; do
  eval "set -- $a"
  out=$(run "$@"); [ $? -eq 2 ] && ok || ko "usage: '$a' ($out)"
done
out=$(run status nope); [ $? -eq 1 ] && ok || ko "unknown campaign: $out"

echo "campaign tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
