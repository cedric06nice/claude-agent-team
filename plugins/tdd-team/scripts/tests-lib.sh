#!/usr/bin/env bash
# tests-lib.sh — what a test run really ran. Sourced by gate and preflight, never run. Needs words-lib.sh and jq.
#
# A test runner may succeed without having run a test: xcodebuild says nothing when a name in -only-testing or in a test
# plan matches none (a Swift Testing function without its "()", a class that was renamed), and swift test only warns.
# Written for bash 3.2 (macOS /bin/bash).
# shellcheck disable=SC2016  # jq programs use $names of their own

plain() { sed -E $'s/\033\\[[0-9;]*[A-Za-z]//g' "$1" | tr -d '\000-\010\013-\037'; }
xctests() { xcrun xcresulttool get test-results summary --path "$1" --compact 2>/dev/null; }
count() {   # count LOG BUNDLE : " (N tests)" when the run says how many passed, " (0 tests)" only when there was none at all
  local n="" all="" log
  if [ -n "$2" ]; then
    read -r n all < <(xctests "$2" | jq -r 'select(.passedTests) | "\(.passedTests) \(.totalTestCount // (.passedTests + (.failedTests // 0) + (.skippedTests // 0) + (.expectedFailures // 0)))"' 2>/dev/null)
  fi
  if [ -z "$n" ]; then
    log=$(plain "$1")
    n=$(grep -oE '[0-9]+ (pass|passed|passing)([^A-Za-z]|$)|[+][0-9]+(: All tests passed)' <<<"$log" | tail -1 | grep -oE '[0-9]+' | head -1)
    # swift test: XCTest's own total, then Swift Testing's; either of them may be 0
    [ -n "$n" ] || n=$(awk '/Executed [0-9]+ tests?,/ { for (i = 1; i < NF; i++) if ($i == "Executed") x = $(i + 1); s = 1 }
      /Test run with [0-9]+ tests? / { for (i = 1; i < NF; i++) if ($i == "with") { t += $(i + 1); break } s = 1 } /No matching test cases were run/ { s = 1 } END { if (s) print x + t }' <<<"$log")
    all=$n; [ "$n" != 0 ] || ! grep -qE '(^|[^0-9])[1-9][0-9]* (skip|skipped|todo|pending)([^A-Za-z]|$)' <<<"$log" || all=1
  fi
  if [ -z "$n" ]; then return 0
  elif [ "$n" = 0 ] && [ "$all" != 0 ]; then printf ' (0 passed: all were skipped)'
  else printf ' (%s tests)' "$n"; fi
}
unbuilt() {   # unbuilt LOG : the compiler or the module loader stopped it, so tests in it never ran and no failure of theirs is shown
  # a compile error of Swift has a line and a column before "error:"; so may a failed expectation, which did run
  plain "$1" | grep -vE 'Expectation failed|Issue recorded|Caught error' | grep -qE '[*][*] BUILD FAILED|because the build failed|[.]swift:[0-9]+:[0-9]+: error: |Compilation failed|^(error: |Error: |SyntaxError: )*(Cannot find (module|package) |Export named .* not found in module|Failed to resolve import )|Test suite failed to run'
}
chosen() {   # chosen COMMAND : the tests it names, one per line: -only-testing words, or device-run test_targeted's
  local W=() i
  split "$(sed -E 's/[{][a-z0-9_:|]*[}]/-/g' <<<"$1")" 2>/dev/null || return 0   # {destinations} and the like are filled in later
  for ((i = 0; i < ${#W[@]}; i++)); do
    case "${W[$i]}" in
      -only-testing:*) printf '%s\n' "${W[$i]#-only-testing:}" ;;
      -only-testing) i=$((i + 1)); [ $i -ge ${#W[@]} ] || printf '%s\n' "${W[$i]}" ;;
      test_targeted) printf '%s\n' "${W[@]:$((i + 1))}"; return 0 ;;
    esac
  done
}
# not_run COMMAND BUNDLE : the tests it names of which the bundle has none, as "KIND TAB ID". KIND is missing, or
# elsewhere when the file that declares the type has a #if: it may be meant for another platform, so that is no mistake.
not_run() {
  local id ids ran of kind f
  ids=$(chosen "$1"); [ -n "$ids" ] || return 0
  ran=$(xcrun xcresulttool get test-results tests --path "$2" --compact 2>/dev/null | jq -r '
    def cases($of): if (.nodeType // "" | test("test bundle$"; "i")) then .name as $n | .children[]? | cases($n)
      elif .nodeType == "Test Case" then "\($of)/\(.nodeIdentifier // .name)" else .children[]? | cases($of) end;
    .testNodes[]? | cases("")' 2>/dev/null)
  [ -n "$ran" ] || return 0   # nothing to hold the names against
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    ! ID=$id awk 'BEGIN { id = ENVIRON["ID"] } $0 == id || $0 == id "()" || index($0, id "/") == 1 { hit = 1 } END { exit !hit }' <<<"$ran" || continue
    kind=missing of=${id#*/}; of=${of%%/*}
    if [[ $id == */* && $of =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
      while IFS= read -r f; do
        ! grep -qE '^[[:space:]]*#if ' "$f" 2>/dev/null || kind=elsewhere
        # Swift Testing never finds a function without its "()", on any platform
        [[ $id != */*/* || $id == *")" ]] || ! grep -q '^[[:space:]]*import Testing' "$f" || ! grep -qE "func[[:space:]]+${id##*/}[(<]" "$f" || { kind=missing; break; }
      done < <(git grep --untracked -lE "(class|struct|actor|enum|extension)[[:space:]]+$of([^A-Za-z0-9_]|\$)" -- '*.swift' 2>/dev/null)
    fi
    printf '%s\t%s\n' "$kind" "$id"
  done <<<"$ids"
}
