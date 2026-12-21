#!/usr/bin/env bash
# Layout checks for every plugin in the marketplace, so both load on claude.ai and in Cowork as well
# as in the CLI:
#   - no plugin has a bin/ directory (claude.ai refuses to install one);
#   - every plugin script is executable, starts with a shebang and lives in scripts/;
#   - nothing calls a plugin script by bare name: prompts, hooks, skills, templates, docs and the
#     scripts themselves call "${CLAUDE_PLUGIN_ROOT}/scripts/<name>" or a resolved path, never PATH;
#   - each plugin.json declares its network hosts and a square PNG icon of 512-2048 px under 2 MB;
#   - the marketplace entries name the same plugins as the manifests.
# Usage: tests/layout.test.sh [bash-binary]
# shellcheck disable=SC2015,SC2016  # ok||ko checks; literal text in single quotes
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
shell=${1:-bash}
: "$shell"

pass=0 fail=0
ok() { pass=$((pass + 1)); }
ko() { fail=$((fail + 1)); printf 'FAIL  %s\n' "$1"; }

plugins=$(jq -r '.plugins[].source' "$repo/.claude-plugin/marketplace.json")

# --- user-facing scripts per plugin: everything in scripts/ without a .sh/.py suffix ----------------
names() {   # names PLUGIN_DIR → the plugin's command scripts, one per line
  local f
  for f in "$1"/scripts/*; do
    case "$f" in *.sh|*.py) continue ;; esac
    [ -f "$f" ] && echo "${f##*/}"
  done
}
all_names=""
for p in $plugins; do
  d="$repo/${p#./}"
  [ -d "$d" ] || { ko "marketplace source $p is not a directory"; continue; }
  if [ -e "$d/bin" ]; then ko "$p has a bin/ directory (claude.ai refuses it): move it to scripts/"; else ok; fi
  for n in $(names "$d"); do
    all_names="$all_names $n"
    f="$d/scripts/$n"
    if [ -x "$f" ]; then ok; else ko "$p/scripts/$n is not executable"; fi
    if head -1 "$f" | grep -q '^#!'; then ok; else ko "$p/scripts/$n has no shebang"; fi
  done
done
[ -n "$all_names" ] && ok || ko "no plugin scripts found"

# --- bare-name calls ----------------------------------------------------------------------------
# A call is the name at command position: first word of a code span or a code line, after $( or a
# shell operator, or in `command -v`. A path in front of it (…/scripts/name) makes it a resolved call.
alt=$(echo "$all_names" | tr ' ' '\n' | sed '/^$/d' | paste -sd '|' -)
bare_md() {   # bare_md FILE → offending lines of a Markdown file (code spans and fenced blocks)
  # a code span is a call when the name has arguments (`tdd-issue list`); the bare name alone is a mention
  awk -v re="$alt" '
    /^[[:space:]]*```/ { inblock = !inblock; next }
    {
      line = $0
      if (inblock) {
        s = line; sub(/^[[:space:]]*(\$[[:space:]]+)?/, "", s)
        if (s ~ "^(" re ")([[:space:]]|$)") { print FILENAME ":" NR ": " line; next }
        if (line ~ "(\\$\\(|&&|\\|\\||;)[[:space:]]*(" re ")([[:space:]]|$)") { print FILENAME ":" NR ": " line; next }
        next
      }
      if (line ~ "`[[:space:]]*(" re ") [^`]+`") print FILENAME ":" NR ": " line
    }' "$1"
}
bare_code() {   # bare_code FILE → offending lines of a script, hook or workflow file
  # a name at a command position; ")" ends it only inside $( ) or =( ), never a case pattern such as "name)"
  grep -n -E "((^[[:space:]]*|(&&|\\|\\||;)[[:space:]]*|command -v[[:space:]]+|run: ['\"]?)($alt)([[:space:]]|\$)|(\\\$\\(|=\\()($alt)([[:space:]]|\$|\\)))" "$1" \
    | grep -v -E '^[0-9]+:[[:space:]]*#' | sed "s|^|$1:|"
}
hits=""
for p in $plugins; do
  d="$repo/${p#./}"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    case "$f" in
      *.md) h=$(bare_md "$f") ;;
      *) h=$(bare_code "$f") ;;
    esac
    [ -n "$h" ] && hits="$hits
$h"
  done < <(find "$d" -type f \( -name '*.md' -o -name '*.json' -o -name '*.yml' -o -name '*.sh' -o -path '*/scripts/*' \) ! -name '*.png' | sort)
done
for f in "$repo/README.md" "$repo"/actions/*/*; do
  case "$f" in *.md) h=$(bare_md "$f") ;; *) h=$(bare_code "$f") ;; esac
  [ -n "$h" ] && hits="$hits
$h"
done
hits=$(sed '/^$/d' <<<"$hits" | sed "s|$repo/||")
if [ -z "$hits" ]; then ok; else ko "plugin scripts called by bare name (use \"\${CLAUDE_PLUGIN_ROOT}/scripts/<name>\" or a resolved path):
$hits"; fi

# the checker itself must catch each form
probe=$(mktemp "${TMPDIR:-/tmp}/layout-test.XXXXXX")
trap 'rm -f "$probe" "$probe.md"' EXIT
first=$(echo "$all_names" | awk '{print $1}')
printf 'Run `%s list` first.\n' "$first" >"$probe.md"
[ -n "$(bare_md "$probe.md")" ] && ok || ko "checker misses a bare call in a code span"
printf '```sh\n%s list\n```\n' "$first" >"$probe.md"
[ -n "$(bare_md "$probe.md")" ] && ok || ko "checker misses a bare call in a code block"
printf 'Run `"${CLAUDE_PLUGIN_ROOT}/scripts/%s" list` first.\n' "$first" >"$probe.md"
[ -z "$(bare_md "$probe.md")" ] && ok || ko "checker flags a full-path call"
printf 'out=$(%s --dry-run)\n' "$first" >"$probe"
[ -n "$(bare_code "$probe")" ] && ok || ko "checker misses \$(name …) in a script"
printf 'command -v %s >/dev/null\n' "$first" >"$probe"
[ -n "$(bare_code "$probe")" ] && ok || ko "checker misses command -v name"
printf '"$here/%s" list\n' "$first" >"$probe"
[ -z "$(bare_code "$probe")" ] && ok || ko "checker flags a resolved call in a script"

# --- manifests: hosts, icon, marketplace entries -------------------------------------------------
png_size() {   # png_size FILE → "W H" from the IHDR chunk, or nothing
  local sig
  sig=$(od -An -tx1 -N8 "$1" | tr -d ' \n')
  [ "$sig" = 89504e470d0a1a0a ] || return 1
  od -An -tu1 -j16 -N8 "$1" | tr -s " \n" "  " | awk '{ print $1*16777216+$2*65536+$3*256+$4, $5*16777216+$6*65536+$7*256+$8 }'
}
# od pads its output with whitespace-only lines on some platforms; the size must still be one "W H" line.
printf '\211PNG\r\n\032\n\0\0\0\rIHDR\0\0\002\0\0\0\003\0' >"$probe"
[ "$(png_size "$probe")" = "512 768" ] && ok || ko "png_size reads a 512x768 header as '$(png_size "$probe")'"
for p in $plugins; do
  d="$repo/${p#./}"
  m="$d/.claude-plugin/plugin.json"
  name=$(jq -r .name "$m")
  if jq -e --arg n "$name" '.plugins | map(select(.name == $n)) | length == 1' "$repo/.claude-plugin/marketplace.json" >/dev/null; then ok
  else ko "$name: no single marketplace entry with that name"; fi
  for h in github.com api.github.com; do
    if jq -e --arg h "$h" '.network.hosts // [] | index($h)' "$m" >/dev/null; then ok; else ko "$name: network.hosts lacks $h"; fi
  done
  icon=$(jq -r '.icon // empty' "$m")
  if [ -z "$icon" ]; then ko "$name: no icon in plugin.json"; continue; fi
  f="$d/${icon#./}"
  [ "$icon" = ./.claude-plugin/icon.png ] && ok || ko "$name: icon should be ./.claude-plugin/icon.png, is $icon"
  if [ ! -f "$f" ]; then ko "$name: icon file missing: $icon"; continue; fi
  wh=$(png_size "$f") || { ko "$name: icon is not a PNG"; continue; }
  w=${wh% *} hgt=${wh#* }
  [ "$w" = "$hgt" ] && ok || ko "$name: icon is not square ($w x $hgt)"
  [ "$w" -ge 512 ] && [ "$w" -le 2048 ] && ok || ko "$name: icon side $w is not within 512-2048 px"
  bytes=$(wc -c <"$f" | tr -d ' ')
  [ "$bytes" -lt 2097152 ] && ok || ko "$name: icon is $bytes bytes (limit 2 MB)"
done
a=$(cmp -s "$repo/plugins/tdd-team/.claude-plugin/icon.png" "$repo/plugins/reviewer-team/.claude-plugin/icon.png" && echo same)
[ -z "$a" ] && ok || ko "both plugins use the same icon"

# --- agent counts in descriptions ---------------------------------------------------------------
# "<lead> plus N least-privilege agents" (plugin.json) and "using N least-privilege agents" (README)
# must match the agents folder: every agent file but the main session's.
for p in tdd-team reviewer-team; do
  d="$repo/plugins/$p"
  n=$(( $(find "$d/agents" -name '*.md' | wc -l) - 1 ))
  said=$(jq -r .description "$d/.claude-plugin/plugin.json" | sed -n 's/.* plus \([0-9][0-9]*\) least-privilege agents.*/\1/p')
  [ "$said" = "$n" ] && ok || ko "$p plugin.json says ${said:-no} agents, agents/ holds $n besides the lead"
done
said=$(sed -n 's/.*tdd-team\*\*:.* using \([0-9][0-9]*\) least-privilege agents.*/\1/p' "$repo/README.md")
n=$(( $(find "$repo/plugins/tdd-team/agents" -name '*.md' | wc -l) - 1 ))
[ "$said" = "$n" ] && ok || ko "README says ${said:-no} tdd-team agents, agents/ holds $n besides the orchestrator"

echo "layout: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
