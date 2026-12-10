#!/bin/bash
# PostToolUse hook: format every file Claude writes or edits, by extension.
# Swift → swift-format (Xcode 16+), Dart → dart format, TS/JS → the project's local Biome.
# Uses the project's own formatter config. Never blocks.

input=$(cat)
file_path=$(jq -r '.tool_input.file_path // empty' <<<"$input" 2>/dev/null)
[[ -n "$file_path" && -f "$file_path" ]] || exit 0
root=${CLAUDE_PROJECT_DIR:-$(jq -r '.cwd // empty' <<<"$input")}

case "$file_path" in
  *.swift)
    xcrun swift-format format --in-place "$file_path" >/dev/null 2>&1 ;;
  *.dart)
    command -v dart >/dev/null 2>&1 && dart format "$file_path" >/dev/null 2>&1 ;;
  *.ts|*.tsx|*.js|*.jsx|*.json)
    biome="$root/node_modules/.bin/biome"
    [[ -x $biome && ( -f "$root/biome.json" || -f "$root/biome.jsonc" ) ]] && "$biome" format --write "$file_path" >/dev/null 2>&1 ;;
esac
exit 0
