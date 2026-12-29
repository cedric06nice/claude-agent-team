#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/protect-xcode-files.sh: no hand edits of Xcode project files, except the version
# lines by the version-manager, in both forms of the project file.
# Usage: tests/protect-xcode-files.test.sh [bash-binary]
# shellcheck disable=SC2016  # the bash version is expanded by the shell under test, not here
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
hook="$here/../plugins/tdd-team/scripts/protect-xcode-files.sh"
shell=${1:-bash}
pass=0 fail=0

try() {   # try WANT AGENT FILE [OLD NEW [TOOL]] : the exit code of the hook
  local got
  jq -cn --arg a "$2" --arg f "$3" --arg o "${4:-}" --arg n "${5:-}" --arg t "${6:-Edit}" \
    '{tool_name: $t, agent_type: $a, tool_input: {file_path: $f, old_string: $o, new_string: $n}}' | "$shell" "$hook" >/dev/null 2>&1
  got=$?
  if [ "$got" = "$1" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); printf 'FAIL  want %s got %s: %s\n' "$1" "$got" "$*"; fi
}
vm=tdd-team:version-manager old=/p/A.xcodeproj/project.pbxproj new=/p/A.xcodeproj/project.xcproj

for f in "$old" "$new" /p/A.entitlements /p/A.xcodeproj/xcshareddata/xcschemes/A.xcscheme; do
  try 2 tdd-team:implementer "$f" 'a' 'b'; try 2 '' "$f" 'a' 'b'
done
try 0 tdd-team:implementer /p/A/Cart.swift 'a' 'b'
try 0 "$vm" "$old" '				MARKETING_VERSION = 1.0;' '				MARKETING_VERSION = 1.1.0;'
try 0 "$vm" "$new" '  "MARKETING_VERSION": "1.0",' '  "MARKETING_VERSION": "1.1.0",'
try 0 "$vm" "$new" '  "CURRENT_PROJECT_VERSION" : "4"' '  "CURRENT_PROJECT_VERSION" : "5"'
# each form only in its own file, and never another line with it
try 2 "$vm" "$new" 'MARKETING_VERSION = 1.0;' 'MARKETING_VERSION = 1.1.0;'
try 2 "$vm" "$old" '"MARKETING_VERSION": "1.0",' '"MARKETING_VERSION": "1.1.0",'
try 2 "$vm" "$new" '"PRODUCT_NAME": "A",' '"PRODUCT_NAME": "B",'
try 2 "$vm" "$new" '"MARKETING_VERSION": "1.0",' $'"MARKETING_VERSION": "1.1.0",\n"X": "y",'
try 2 "$vm" "$new" '"MARKETING_VERSION": "1.0",' '"MARKETING_VERSION": "1.1.0", "X": "y",'
try 2 "$vm" "$old" 'MARKETING_VERSION = 1.0;' $'MARKETING_VERSION = 1.1;\nX = 1;'
try 2 "$vm" "$new" '' '' Write

echo "protect-xcode-files tests: $pass passed, $fail failed (bash $("$shell" -c 'echo "$BASH_VERSION"'))"
[ "$fail" -eq 0 ]
