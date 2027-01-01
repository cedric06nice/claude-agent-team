#!/usr/bin/env bash
# settings-lib.sh — sourced by the plugin's scripts: the project's settings with their final values.
#
# settings_load ROOT [JSON LOCAL-ROOT] reads ROOT/.claude/paths.json (shared, in git; or takes JSON, and the
# local file of LOCAL-ROOT, when ROOT holds code nobody has reviewed yet), overlays .claude/paths.local.json (one
# person's computer, never in git; a linked worktree without one uses the main checkout's), fills in the
# calculated values of the commands, and sets:
#   cfg_json   the resolved settings, for jq … <<<"$cfg_json"
#   cfg_err    why loading failed (settings_load then returns 1)
#   cfg_gaps   one line per value that could not be resolved; its placeholder stays in the command
#   cfg_local  the local file in use, or empty
#
# Calculated values, in commands and suites only: {tool:NAME} (where a program is installed), {NAME} for each
# entry of "values", {worktree}, {branch} and {unit}. Placeholders filled in when a command runs ({tests},
# {destinations}, {destination}, {device:NAME}) are left alone. There is no free shell command: the guard has to
# know the exact command before it runs, and a cloned repository could hide anything in one.
#
# The local file may set devices, mutation_device, campaign, values and tools, and may raise a quality gate. It can never lower
# one, nor change a command, a folder or the release mode.
# "mutation": false (paths.json only) turns mutation testing off: every mutation setting is then left out of cfg_json.
# Written for bash 3.2 (macOS /bin/bash).
# shellcheck disable=SC2016,SC2034  # jq programs use $names; the cfg_* results are read by the sourcing script

settings_path_extra() {   # folders of common installers, for sessions started without the user's shell PATH
  echo "/opt/homebrew/bin:/usr/local/bin:${HOME:-/nonexistent}/.bun/bin:${HOME:-/nonexistent}/.local/bin:${HOME:-/nonexistent}/.cargo/bin:${HOME:-/nonexistent}/.volta/bin"
}
settings_tool() {   # settings_tool NAME : its full path, from "tools" or the PATH
  local p
  # these leave the Bash sandbox by their bare name (excludedCommands): with a full path they would stay in it
  case "$1" in xcodebuild|xcrun|muter|swiftlint) type -P "$1" >/dev/null || return 1; echo "$1"; return ;; esac
  p=$(jq -r --arg n "$1" '.tools[$n] // empty' <<<"$cfg_json")
  [ -n "$p" ] || p=$(PATH="$PATH:$(settings_path_extra)" type -P "$1")
  [[ $p == /* ]] && [ -f "$p" ] && [ -x "$p" ] || return 1
  printf '%s\n' "$p"
}
settings_word() {   # settings_word TEXT : TEXT as one shell word
  if [[ $1 =~ ^[A-Za-z0-9_./:@%+,-]+$ ]]; then printf '%s' "$1"; else printf "'%s'" "$1"; fi
}

settings_free_command() {   # settings_free_command COMMAND : why it is not run, when it holds a free shell command
  case "$1" in *'$('*|*'`'*) echo "free commands such as \$(which bun) are not run: use {tool:bun} (in: $1)" ;; *) return 1 ;; esac
}

SETTINGS_LOCAL_CHECK='
  def gate($k): if has($k) then
      (if (.[$k] | type) != "number" then "\($k) must be a number"
       elif .[$k] < ($shared[$k] // 0) then "\($k) may not be lower than in paths.json (\($shared[$k]))" else empty end)
    else empty end;
  if type != "object" then "it is not a JSON object" else
    ((keys - ["devices", "mutation_device", "campaign", "values", "tools", "check_limit", "coverage_min", "coverage_changed_min", "mutation_min"])[]
      | "\(.) can only be set in paths.json"),
    gate("coverage_min"), gate("coverage_changed_min"), gate("mutation_min"),
    (if has("devices") and ((.devices | type) != "array") then "devices must be a list" else empty end),
    ("campaign", "values", "tools" | . as $k | $local | if has($k) and ((.[$k] | type) != "object") then "\($k) must be an object" else empty end),
    ((.values | objects) // {} | to_entries[]
      | select((.value | type) != "string" or (.value | test("^[A-Za-z0-9_./:@%+,][A-Za-z0-9_./:@%+,=-]*$") | not))
      | "values.\(.key) must be one plain word"),
    ((.tools | objects) // {} | to_entries[]
      | select((.value | type) != "string" or (.value | test("^/[^\u0027\n]*$") | not))
      | "tools.\(.key) must be the full path of a program")
  end'
SETTINGS_CHECK='
  if type != "object" then "it is not a JSON object" else
    (if has("boy_scout") and ((.boy_scout | type) != "boolean") then "boy_scout must be true or false" else empty end),
    (if has("mutation") and ((.mutation | type) != "boolean") then "mutation must be false (no mutation testing at all) or true; the command goes in commands.mutation" else empty end),
    (if has("complexity_max") and ((.complexity_max | type) != "number" or .complexity_max < 1 or .complexity_max != (.complexity_max | floor)) then "complexity_max must be a whole number, 1 or more" else empty end),
    (if has("unit_max_files") and ((.unit_max_files | type) != "number" or .unit_max_files < 0 or .unit_max_files != (.unit_max_files | floor)) then "unit_max_files must be a whole number of files, or 0 for no limit" else empty end),
    (if has("modules") and ((.modules | type) != "array" or (.modules | map(type != "string" or . == "") | any)) then "modules must be a list of folder globs (\"App/Features/*\")" else empty end),
    (if has("project_map") and ((.project_map | type) != "boolean") then "project_map must be true or false" else empty end),
    (if has("check_limit") and ((.check_limit | type) != "number" or .check_limit < 1 or .check_limit != (.check_limit | floor)) then "check_limit must be a whole number of minutes, 1 or more" else empty end),
    (if has("layers") and ((.layers | type) != "object" or ([.layers | objects | (keys) as $names | .[]
        | select(type != "object" or (.paths | type) != "array" or (.paths | map(type != "string") | any) or ((.may_use // []) | type) != "array"
            or ((.without // []) | type) != "array" or (((.may_use // []) - $names) != []))] != []))
      then "layers must map each layer to {\"paths\": [globs], \"may_use\": [other layers], \"without\": [modules]}" else empty end),
    (if has("mutation_packages") and ((.mutation_packages | type) != "array" or ([.mutation_packages[]
        | select(type != "string" or (test("^[A-Za-z0-9_][A-Za-z0-9_./ +@-]*$") | not) or test("(^|/)[.]{0,2}(/|$)"))] != []))
      then "mutation_packages must be a list of package folders inside the project (\"Packages/Core\")" else empty end),
    (if has("mutation_mac") and ((.mutation_mac | type) != "array" or ([.mutation_mac[]
        | select(type != "string" or (test("^[A-Za-z0-9_][A-Za-z0-9_./ +@-]*$") | not) or test("(^|/)[.]{0,2}(/|$)"))] != []))
      then "mutation_mac must be a list of folders or files inside the project (\"App/Services\")" else empty end),
    (if has("mutation_device") and ((.mutation_device | type) != "string" or (.mutation_device | test("^[A-Za-z0-9][A-Za-z0-9 ().,=_+-]*$") | not))
      then "mutation_device must be one device, written as in \"devices\" (\"iPhone 17\" or \"iPhone 17,OS=26.0\")" else empty end),
    (if has("coverage_mins") and ((.coverage_mins | type) != "object" or ([.coverage_mins | objects | to_entries[]
        | select((.value | type) != "number" or .value < 0 or .value > 100 or (.key | test("^[A-Za-z0-9_][A-Za-z0-9_./ +@-]*$") | not) or (.key | rtrimstr("/") | test("(^|/)[.]{0,2}(/|$)")))] != []))
      then "coverage_mins must map folders inside the project to a percentage ({\"Packages/Core/Sources\": 90})" else empty end),
    (if has("snapshot_output") and ((.snapshot_output | type) != "array" or ([.snapshot_output[]
        | select(type != "string" or (test("^(~/|/)[^\u0027\n]+$") | not) or test("(^|/)[.]{1,2}(/|$)"))] != []))
      then "snapshot_output must be a list of folders, full or from ~/ (\"~/Library/Containers/com.example.App/Data/tmp/Snapshots\")" else empty end),
    (if has("affects") then ((["test", "mutation"] + (((.commands.test_suites // {}) | objects) + ((.test_suites // {}) | objects) | keys)) as $known
      | if (.affects | type) != "object" or ([.affects | objects | to_entries[]
          | select((.key | test("^[A-Za-z0-9_.][^\u0027\n\t\\\\]*$") | not) or (.key | test("(^|/)[.]{1,2}(/|$)|^[.]claude(/|$|[*?\\[])|^[.][*?\\[]")) or (.value | type) != "array")] != [])
        then "affects must map files inside the project, never .claude, to the only tests that read them ({\"tools/validator/*\": [\"validator\"]})"
        elif ([.affects[][]] - $known) != [] then "affects names \(([.affects[][]] - $known)[0] | tojson), which is no suite: use \"test\", \"mutation\" or a name in test_suites" else empty end) else empty end),
    (.campaign | objects
      | (if has("answers") and (.answers | IN("agent", "person") | not) then "campaign.answers must be \"agent\" or \"person\"" else empty end),
        (if has("rules") and ((.rules | type) != "array" or ([.rules[] | select(type != "string" or (test("[^\\s]") | not) or test("\n") or length > 400)] != []))
          then "campaign.rules must be a list of sentences, 400 characters each at most (\"Fix small flaws in files the unit changes, do not file them\")" else empty end)),
    (if has("values") and ((.values | type) != "object") then "values must be an object" else empty end),
    ((.values | objects) // {} | to_entries[]
      | (select(.key | test("^[a-z][a-z0-9_]*$") | not) | "values.\(.key): names are lower case letters, digits and _"),
        (select(.key | IN("tests", "destinations", "destination", "device", "tool", "worktree", "branch", "unit", "cmd")) | "values.\(.key) is a calculated value, pick another name"),
        (select((.value | type) != "string" or (.value | test("^[^-$`\\\\\"\u0027\n][^$`\\\\\"\u0027\n]*$") | not)) | "values.\(.key) must be plain text that does not start with -"))
  end'

settings_load() {
  local root=${1%/} lroot=${3:-$1} file common main local_json bad ph map name val branch
  cfg_json="" cfg_err="" cfg_gaps="" cfg_local=""
  file="$root/.claude/paths.json"
  if [ $# -ge 2 ]; then cfg_json=$2; else
    [ -f "$file" ] || { cfg_err="missing $file"; return 1; }
    cfg_json=$(cat "$file")
  fi
  jq -e 'type == "object"' <<<"$cfg_json" >/dev/null 2>&1 || { cfg_err="$file is not valid JSON"; return 1; }

  lroot=${lroot%/}; cfg_local="$lroot/.claude/paths.local.json"
  if [ ! -e "$cfg_local" ] && [ ! -L "$cfg_local" ]; then
    cfg_local=""
    common=$(git -C "$lroot" rev-parse --git-common-dir 2>/dev/null)
    case "$common" in
      ""|.git) ;;
      */.git) main=${common%/.git}; [ -e "$main/.claude/paths.local.json" ] || [ -L "$main/.claude/paths.local.json" ] && cfg_local="$main/.claude/paths.local.json" ;;
    esac
  fi
  bad=$(jq -r "$SETTINGS_CHECK" <<<"$cfg_json" 2>&1 | head -1)
  [ -z "$bad" ] || { cfg_err="$file: $bad"; return 1; }
  if [ -n "$cfg_local" ]; then
    [ ! -L "$cfg_local" ] && [ -f "$cfg_local" ] || { cfg_err="$cfg_local must be a plain file"; return 1; }
    local_json=$(jq -c . "$cfg_local" 2>/dev/null) && [ -n "$local_json" ] || { cfg_err="$cfg_local is not valid JSON"; return 1; }
    bad=$(jq -r --argjson shared "$(jq -c '{coverage_min, coverage_changed_min, mutation_min}' <<<"$cfg_json")" --argjson local "$local_json" \
      "$SETTINGS_LOCAL_CHECK" <<<"$local_json" 2>&1 | head -1)
    [ -n "$bad" ] || bad=$(jq -r "$SETTINGS_CHECK" <<<"$local_json" 2>&1 | head -1)
    if [ -z "$bad" ]; then
      while IFS=$'\t' read -r name val; do
        [ -n "$name" ] || continue
        [ -f "$val" ] && [ -x "$val" ] || { bad="tools.$name is not a program on this computer: $val"; break; }
      done < <(jq -r '.tools // {} | to_entries[] | "\(.key)\t\(.value)"' <<<"$local_json")
    fi
    [ -z "$bad" ] || { cfg_err="$cfg_local: $bad"; return 1; }
    cfg_json=$(jq --argjson l "$local_json" '
      . + ($l | del(.campaign, .values, .tools))
      + (if $l.campaign or .campaign then {campaign: ((.campaign // {}) + ($l.campaign // {}))} else {} end)
      + (if $l.values or .values then {values: ((.values // {}) + ($l.values // {}))} else {} end)
      + (if $l.tools then {tools: $l.tools} else {} end)' <<<"$cfg_json")
  fi

  # "mutation": false: no reader of the settings sees a mutation setting any more, so none of them has a case for it
  cfg_json=$(jq 'if .mutation == false then del(.mutation_packages, .mutation_mac, .mutation_device, .mutation_min)
    | (if (.commands | type) == "object" then del(.commands.mutation) else . end) else . end' <<<"$cfg_json")

  if jq -e 'has("mutation_device") and ((.devices | arrays | length) // 0) == 0' <<<"$cfg_json" >/dev/null; then
    cfg_err="${cfg_local:-$file}: mutation_device needs a \"devices\" list, which gives each branch its own simulators"; return 1
  fi

  # a gap, not a stop: one bad suite must not block the others, and neither the guard nor device-run runs it
  while IFS= read -r name; do
    [ -z "$name" ] || cfg_gaps="$cfg_gaps$(settings_free_command "$name")"$'\n'
  done < <(jq -r '[(.commands // {} | .. | strings), (.test_suites // {} | .. | strings)] | unique[] | select(test("\\$\\(|`")) | gsub("\n"; " ")' <<<"$cfg_json")

  # --- fill in the calculated values ---
  ph=$(jq -r '[(.commands // {} | .. | strings), (.test_suites // {} | .. | strings)] | map(scan("[{][a-z][a-z0-9_]*(?::[A-Za-z0-9_.+-]+)?[}]")) | unique[]' <<<"$cfg_json")
  [ -n "$ph" ] || return 0
  map='{}'
  while IFS= read -r name; do
    val=""
    case "$name" in
      '{tests}'|'{destinations}'|'{destination}'|'{device:'*) continue ;;
      '{worktree}') val=$(settings_word "$root") ;;
      '{branch}'|'{unit}')
        branch=$(git -C "$root" symbolic-ref -q --short HEAD 2>/dev/null)
        [ "$name" = '{unit}' ] && branch=${branch//\//-}
        if [[ $branch =~ ^[A-Za-z0-9._/-]+$ ]]; then val=$branch
        else cfg_gaps="$cfg_gaps$name: no branch with a plain name is checked out"$'\n'; continue; fi ;;
      '{tool:'*)
        val=${name#\{tool:}; val=${val%\}}
        if val=$(settings_tool "$val") && [[ $val != *"'"* ]]; then val=$(settings_word "$val")
        else cfg_gaps="$cfg_gaps$name is not installed on this computer: install it, or set its full path under \"tools\" in .claude/paths.local.json"$'\n'; continue; fi ;;
      *)
        val=${name#\{}; val=${val%\}}
        val=$(jq -r --arg n "$val" '.values[$n] // empty' <<<"$cfg_json")
        [ -n "$val" ] || { cfg_gaps="$cfg_gaps$name has no value: add it under \"values\" in .claude/paths.json"$'\n'; continue; } ;;
    esac
    map=$(jq -c --arg k "$name" --arg v "$val" '.[$k] = $v' <<<"$map")
  done <<<"$ph"
  cfg_json=$(jq --argjson m "$map" '
    def fill: reduce ($m | to_entries[]) as $e (.; split($e.key) | join($e.value));
    def fill_command: if type == "string" then fill elif type == "object" and (.command | type) == "string" then .command |= fill else . end;
    def fill_suites: if type == "object" then map_values(fill_command) else . end;
    (if (.commands | type) == "object" then .commands |= with_entries(if .key == "test_suites" then .value |= fill_suites else .value |= fill_command end) else . end)
    | (if has("test_suites") then .test_suites |= fill_suites else . end)' <<<"$cfg_json")
  return 0
}

settings_package() {   # settings_package FILE : the folder in "mutation_packages" that holds it, the deepest one, or nothing
  jq -r --arg f "$1" '[(.mutation_packages // [])[] | select(. as $p | $f | startswith($p + "/"))] | max_by(length) // empty' <<<"$cfg_json"
}
settings_mutation_group() {   # settings_mutation_group FILE : which run mutates it: its package, ":mac" (in "mutation_mac"), or nothing
  local p; p=$(settings_package "$1")
  [ -n "$p" ] || p=$(jq -r --arg f "$1" 'if any((.mutation_mac // [])[]; . as $p | $f == $p or ($f | startswith($p + "/"))) then ":mac" else empty end' <<<"$cfg_json")
  printf '%s\n' "$p"
}
# The app hosts its own tests, and on the Mac it would open the person's own data and iCloud: the run has to give it
# another name and other entitlements.
settings_mac_gap() {   # settings_mac_gap ROOT : what keeps the app's tests from running on the Mac safely, or nothing
  local f="$1/muter.mac.conf.yml" args
  [ -f "$f" ] || { echo "there is no muter.mac.conf.yml"; return; }
  args=$(sed -nE 's/^[[:space:]]*-[[:space:]]+//p' "$f" | tr -d "\"'")
  if ! grep -q '^platform=macOS' <<<"$args" || grep -qi 'simulator' <<<"$args"; then echo "muter.mac.conf.yml must test on platform=macOS, and on no simulator"
  elif ! grep -qE '^PRODUCT_BUNDLE_IDENTIFIER=.' <<<"$args"; then echo "muter.mac.conf.yml must give the app another name with a PRODUCT_BUNDLE_IDENTIFIER= argument, or its tests open your own data"
  elif ! grep -q '^CODE_SIGN_ENTITLEMENTS=' <<<"$args"; then echo "muter.mac.conf.yml must replace the app's entitlements with a CODE_SIGN_ENTITLEMENTS= argument (empty for none), or its tests reach your iCloud"; fi
}
settings_package_gap() {   # settings_package_gap ROOT PACKAGE : what keeps swift test from mutating it, or nothing
  local f d="$1/$2"
  [ -f "$d/Package.swift" ] || { echo "$2 has no Package.swift"; return; }
  if [ -f "$d/muter.conf.yml" ]; then f="$d/muter.conf.yml"
    awk '/^executable:/ { e = $2; gsub(/["\047]/, "", e); sub(/.*\//, "", e) } /^arguments:/ { a = 1; next } a == 1 { sub(/^[[:space:]]*-[[:space:]]*/, ""); gsub(/["\047]/, ""); sub(/[[:space:]]+$/, ""); t = $0; a = 2 }
      /^buildSystem:/ { b = 1 } END { exit !(e == "swift" && t == "test" && !b) }' "$f" && return
  elif [ -f "$d/muter.conf.json" ]; then f="$d/muter.conf.json"
    jq -e '(.executable | split("/") | last) == "swift" and .arguments[0] == "test" and .buildSystem == null' "$f" >/dev/null 2>&1 && return
  else echo "$2 has no muter.conf.yml"; return; fi
  echo "$2/${f##*/} must run swift test: executable /usr/bin/swift, first argument test"
}

settings_complexity_max() { jq -r '.complexity_max // 8' <<<"$cfg_json"; }   # the most decisions a function may hold (scripts/complexity)

settings_max_simulators() {   # simulators this computer may run at once; "auto" is one per 8 GiB of memory
  local n mem=${TDD_MEM_BYTES:-}
  n=$(jq -r '.campaign | objects | .max_simulators // .max_devices_running // empty' <<<"$cfg_json")
  if [[ $n =~ ^[1-9][0-9]?$ ]]; then echo "$n"; return; fi
  if [ -z "$mem" ]; then
    if [ "$(uname)" = Darwin ]; then mem=$(sysctl -n hw.memsize 2>/dev/null)
    else mem=$(awk '/^MemTotal:/ { printf "%.0f", $2 * 1024 }' /proc/meminfo 2>/dev/null); fi
  fi
  [[ ${mem:-} =~ ^[0-9]+$ ]] || mem=8589934592
  n=$((mem / 8589934592)); [ "$n" -ge 1 ] || n=1
  echo "$n"
}
settings_max_parallel() {   # campaign units at once; "auto" is as many as have room for their simulator set
  local n set
  n=$(jq -r '.campaign | objects | .max_parallel // empty' <<<"$cfg_json")
  if [[ $n =~ ^[1-9][0-9]?$ ]]; then echo "$n"; return; fi
  set=$(jq -r '.devices | arrays | length' <<<"$cfg_json")
  if [ "$n" != auto ] || [ "${set:-0}" = 0 ]; then echo 3; return; fi
  n=$(($(settings_max_simulators) / set)); [ "$n" -ge 1 ] || n=1
  echo "$n"
}
