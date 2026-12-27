#!/usr/bin/env bash
# Tests for scripts/install-commands in both plugins: links into a folder under HOME, never elsewhere,
# leaves foreign files alone, relinks its own older links, removes only its own links, and every linked
# command still finds its plugin files when run through the link.
# Usage: tests/install-commands.test.sh [bash-binary]
# shellcheck disable=SC2015,SC2016  # ok||ko checks; literal text in single quotes
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
shell=${1:-bash}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/install-commands-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'chmod -R u+w "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT
export HOME="$tmp/home dir"   # a space in the path on purpose
mkdir -p "$HOME"

pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }
expect_eq() { if [ "$2" = "$3" ]; then ok; else ko "$1: got '$3', want '$2'"; fi; }
expect_has() { case "$3" in *"$2"*) ok ;; *) ko "$1: '$3' lacks '$2'" ;; esac; }

list_cmds() {   # list_cmds DIR → the command scripts in DIR (bash 3.2 cannot parse case inside $( ))
  local f
  for f in "$1"/*; do
    case "${f##*/}" in *.sh|*.py|install-commands) continue ;; esac
    [ -f "$f" ] && [ -x "$f" ] && echo "${f##*/}"
  done
  return 0
}

for p in tdd-team reviewer-team; do
  # an installed copy, as in the plugin cache
  inst="$tmp/cache/$p/9.9.9"; mkdir -p "$inst" && cp -R "$repo/plugins/$p/." "$inst/"
  ic="$inst/scripts/install-commands"
  bin="$HOME/.local/bin"
  cmds=$(list_cmds "$inst/scripts")
  count=$(echo "$cmds" | wc -l | tr -d ' ')

  out=$("$shell" "$ic" --dry-run 2>&1); code=$?
  expect_eq "$p dry-run exit" 0 "$code"
  [ -e "$bin" ] && ko "$p dry-run created $bin" || ok
  expect_has "$p dry-run says what it would do" "would link" "$out"

  out=$(PATH=/usr/bin:/bin "$shell" "$ic" 2>&1); code=$?
  expect_eq "$p install exit" 0 "$code"
  n=0; for c in $cmds; do [ "$(readlink "$bin/$c")" = "$inst/scripts/$c" ] && n=$((n + 1)); done
  expect_eq "$p every command linked" "$count" "$n"
  [ -e "$bin/install-commands" ] && ko "$p links install-commands itself" || ok
  [ -e "$bin/guard.sh" ] && ko "$p links a hook script" || ok
  expect_has "$p names a folder missing from PATH" "not on your PATH" "$out"
  expect_has "$p prints a summary" "$count command(s)" "$out"

  out=$("$shell" "$ic" 2>&1); expect_eq "$p second run is a no-op" 0 $?
  expect_has "$p second run reports ok" "ok $bin/" "$out"

  # a foreign file of the same name is kept and reported
  first=$(echo "$cmds" | head -1)
  rm -f "$bin/$first" && echo 'mine' >"$bin/$first"
  out=$("$shell" "$ic" 2>&1); expect_eq "$p foreign file: exit 1" 1 $?
  expect_eq "$p foreign file untouched" mine "$(cat "$bin/$first")"
  expect_has "$p foreign file reported" "skip $bin/$first" "$out"
  rm -f "$bin/$first"

  # an older version's link (even dangling) is relinked to this version
  ln -s "$tmp/cache/$p/0.0.1/scripts/$first" "$bin/$first"
  "$shell" "$ic" >/dev/null 2>&1
  expect_eq "$p old version relinked" "$inst/scripts/$first" "$(readlink "$bin/$first")"

  # run through the link: the script finds its own plugin files (help or usage, never "not found")
  out=$("$bin/$first" --help 2>&1 </dev/null); 
  case "$out" in *"not found"*|*"No such file"*) ko "$p $first through the link: $out" ;; *) ok ;; esac

  # system paths and paths outside HOME are refused before anything is written
  for d in /usr/local/bin /bin "$tmp/outside" "$HOME/../outside"; do
    out=$("$shell" "$ic" --dir "$d" 2>&1); expect_eq "$p refuses $d" 1 $?
    expect_has "$p says why for $d" "outside your home folder" "$out"
  done
  [ -e "$tmp/outside" ] && ko "$p created a folder outside HOME" || ok
  ln -s /usr/local "$HOME/sys"
  out=$("$shell" "$ic" --dir "$HOME/sys/bin" 2>&1); expect_eq "$p refuses a link out of HOME" 1 $?

  # a custom folder with a space, relative to the current folder
  (cd "$HOME" && "$shell" "$ic" --dir "my bin" >/dev/null 2>&1); expect_eq "$p custom dir" 0 $?
  expect_eq "$p custom dir link" "$inst/scripts/$first" "$(readlink "$HOME/my bin/$first")"

  # uninstall removes only this plugin's links
  echo 'keep' >"$bin/other-tool"
  out=$("$shell" "$ic" --uninstall 2>&1); expect_eq "$p uninstall exit" 0 $?
  left=0; for c in $cmds; do [ -L "$bin/$c" ] && left=$((left + 1)); done
  expect_eq "$p uninstall removed every link" 0 "$left"
  expect_eq "$p uninstall kept other files" keep "$(cat "$bin/other-tool")"
  expect_has "$p uninstall summary" "removed $count link(s)" "$out"
  rm -rf "$bin" "${HOME:?}/my bin" "${HOME:?}/sys"

  out=$("$shell" "$ic" --bogus 2>&1); expect_eq "$p usage error" 2 $?
done

echo "install-commands tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
