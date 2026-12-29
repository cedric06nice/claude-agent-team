#!/bin/bash
# PreToolUse hook: stop hand-editing of Xcode project files.
# One exception: the tdd-team version-manager may edit project.pbxproj, or project.xcproj (its JSON form), only to write
# MARKETING_VERSION / CURRENT_PROJECT_VERSION (application-versioning §4).
# Exit code 2 blocks the tool call and sends stderr back to Claude.

input=$(cat)
file_path=$(jq -r '.tool_input.file_path // empty' <<<"$input" 2>/dev/null)
agent=$(jq -r '.agent_type // empty' <<<"$input" 2>/dev/null)

block() {
  echo "Blocked: $file_path is an Xcode project file and must not be edited by hand. Add new files on disk only, then tell the user which files to add to the target in Xcode (or regenerate with XcodeGen/Tuist if the project uses them)." >&2
  exit 2
}

case "$file_path" in
  *.pbxproj|*.xcproj)
    if [[ ${agent##*:} == version-manager ]]; then
      old=$(jq -r '.tool_input.old_string // empty' <<<"$input")
      new=$(jq -r '.tool_input.new_string // empty' <<<"$input")
      tool=$(jq -r '.tool_name // empty' <<<"$input")
      line="^[[:space:]]*(MARKETING_VERSION|CURRENT_PROJECT_VERSION) = [^"$'\n'"]*;\$"
      [[ $file_path != *.xcproj ]] || line="^[[:space:]]*\"(MARKETING_VERSION|CURRENT_PROJECT_VERSION)\"[[:space:]]*:[[:space:]]*\"[^\""$'\n'"]*\",?\$"
      if [[ $tool == Edit && $old =~ $line && $new =~ $line ]]; then
        exit 0
      fi
      echo "Blocked: version-manager may only Edit single MARKETING_VERSION / CURRENT_PROJECT_VERSION lines in $file_path (use replace_all for all occurrences)." >&2
      exit 2
    fi
    block ;;
  *.xcscheme|*.entitlements|*.xcworkspacedata|*/xcshareddata/*)
    block ;;
esac
exit 0
