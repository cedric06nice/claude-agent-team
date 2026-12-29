#!/bin/bash
# PostToolUse hook: format every file Claude writes or edits, by extension.
# Swift → swiftformat when the project has a .swiftformat, else swift-format (Xcode 16+); Dart → dart format, TS/JS → the project's local Biome.
# Uses the project's own formatter config. Never blocks.

input=$(cat)
file_path=$(jq -r '.tool_input.file_path // empty' <<<"$input" 2>/dev/null)
[[ -n "$file_path" && -f "$file_path" ]] || exit 0
# shellcheck source=plugins/tdd-team/scripts/root-lib.sh
. "${BASH_SOURCE[0]%/*}/root-lib.sh"
root=$(work_root "${CLAUDE_PROJECT_DIR:-}" "$(jq -r '.cwd // empty' <<<"$input")")

# Version, release-notes and dependency files are written by the release commit and package tools:
# reformatting them would turn a one-line version bump into a whole-file diff.
cfg="$root/.claude/paths.json"
if [[ -f $cfg ]]; then
  rel=${file_path#"$root"/}
  while IFS= read -r p; do
    [[ -z $p ]] && continue
    p=${p//\*\*/*}
    # shellcheck disable=SC2053
    [[ $rel == $p ]] && exit 0
  done < <(jq -r '((.version // []) + (.notes // []) + (.deps // []))[]' "$cfg" 2>/dev/null)
fi

case "$file_path" in
  *.swift)
    # A .swiftformat means the project uses swiftformat's rules; swift-format would fight them,
    # so without swiftformat installed the file is left as written.
    if [[ -f "$root/.swiftformat" ]]; then
      # Between two edits a new parameter has no use yet: renaming it to "_" would break the next edit. The project's
      # own format check keeps the rule.
      command -v swiftformat >/dev/null 2>&1 && swiftformat --disable unusedArguments "$file_path" >/dev/null 2>&1
    else
      xcrun swift-format format --in-place "$file_path" >/dev/null 2>&1
    fi ;;
  *.dart)
    command -v dart >/dev/null 2>&1 && dart format "$file_path" >/dev/null 2>&1 ;;
  *.ts|*.tsx|*.js|*.jsx|*.json)
    biome="$root/node_modules/.bin/biome"
    [[ -x $biome && ( -f "$root/biome.json" || -f "$root/biome.jsonc" ) ]] && "$biome" format --write "$file_path" >/dev/null 2>&1 ;;
esac
exit 0
