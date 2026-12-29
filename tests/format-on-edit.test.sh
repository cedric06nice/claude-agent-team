#!/usr/bin/env bash
# Tests for plugins/tdd-team/scripts/format-on-edit.sh.
# Usage: tests/format-on-edit.test.sh [bash-binary]   (default: bash on PATH; CI also runs macOS /bin/bash 3.2)
# A fake Biome records every file it is asked to format, so each case checks whether the hook formatted the file.
# shellcheck disable=SC2016  # the bash version is expanded by the shell under test, not here
set -u

here=$(cd "$(dirname "$0")" && pwd -P)
repo=$(cd "$here/.." && pwd -P)
hook="$repo/plugins/tdd-team/scripts/format-on-edit.sh"
shell=${1:-bash}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/format-test.XXXXXX")
tmp=$(cd "$tmp" && pwd -P)
trap 'rm -rf "$tmp"' EXIT

pass=0 fail=0

# --- fixture -------------------------------------------------------------------
proj="$tmp/proj"
mkdir -p "$proj/.claude" "$proj/src/feature" "$proj/test" "$proj/docs" "$proj/node_modules/.bin"
cp "$repo/plugins/tdd-team/templates/project/typescript/.claude/paths.json" "$proj/.claude/paths.json"
echo '{}' >"$proj/biome.json"
log="$tmp/formatted.log"
cat >"$proj/node_modules/.bin/biome" <<EOF
#!/bin/sh
# fake biome: record the last argument (the file) instead of formatting it
for a in "\$@"; do f=\$a; done
echo "\$f" >>"$log"
EOF
chmod +x "$proj/node_modules/.bin/biome"
mkdir -p "$tmp/bin" "$tmp/swiftformat-bin"
cp "$proj/node_modules/.bin/biome" "$tmp/bin/xcrun"     # stands in for xcrun swift-format
cp "$proj/node_modules/.bin/biome" "$tmp/bin/dart"
# fake swiftformat (Nick Lockwood's): logs "swiftformat FILE" so a case can tell it from xcrun swift-format
cat >"$tmp/swiftformat-bin/swiftformat" <<EOF
#!/bin/sh
for a in "\$@"; do f=\$a; done
case " \$* " in *" --disable unusedArguments "*) ;; *) f="\$f, renaming unused parameters" ;; esac
echo "swiftformat \$f" >>"$log"
EOF
chmod +x "$tmp/swiftformat-bin/swiftformat"
for f in src/a.swift src/a.dart src/a.ts src/feature/b.tsx src/c.json test/a.test.ts package.json bun.lock biome.json CHANGELOG.md tsconfig.json; do
  echo '{}' >"$proj/$f"
done

# --- harness -------------------------------------------------------------------
run() {   # run FILE [PROJECT] [EXTRA-PATH] : feed the hook one PostToolUse payload for FILE
  local file=$1 dir=${2:-$proj} extra=${3:-} payload
  payload=$(jq -cn --arg p "$file" --arg d "$dir" '{tool_name:"Edit",tool_input:{file_path:$p},cwd:$d}')
  : >"$log"
  (cd "$dir" && PATH="$extra${extra:+:}$tmp/bin:$PATH" CLAUDE_PROJECT_DIR="$dir" "$shell" "$hook" <<<"$payload" >/dev/null 2>&1)
}
check() {   # check formatted|skipped FILE [PROJECT]
  local want=$1 file=$2 got=skipped code
  run "$file" "${3:-$proj}"; code=$?
  [ -s "$log" ] && got=formatted
  if [ "$got" = "$want" ] && [ "$code" -eq 0 ]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL  want %-9s got %-9s exit %s: %s\n' "$want" "$got" "$code" "$file"
  fi
}

# --- source, test and docs files are formatted -----------------------------------
check formatted "$proj/src/a.ts"
check formatted "$proj/src/a.swift"
check formatted "$proj/src/a.dart"
check formatted "$proj/src/feature/b.tsx"
check formatted "$proj/src/c.json"
check formatted "$proj/test/a.test.ts"
check formatted "$proj/tsconfig.json"

# --- Swift: swiftformat when the project has a .swiftformat, else xcrun swift-format ---
swift_with() {   # swift_with WANT PROJECT [EXTRA-PATH] : WANT is the exact log expected ("" = nothing ran)
  local want=$1 dir=$2 extra=${3:-} got code
  run "$dir/src/a.swift" "$dir" "$extra"; code=$?
  got=$(cat "$log")
  if [ "$got" = "$want" ] && [ "$code" -eq 0 ]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL  want [%s] got [%s] exit %s: %s\n' "$want" "$got" "$code" "$dir/src/a.swift"
  fi
}
sw="$tmp/swift"
mkdir -p "$sw/src"
echo '{}' >"$sw/src/a.swift"
swift_with "$sw/src/a.swift" "$sw" "$tmp/swiftformat-bin"             # no .swiftformat: swift-format, even with swiftformat installed
echo '--indent 4' >"$sw/.swiftformat"
swift_with "swiftformat $sw/src/a.swift" "$sw" "$tmp/swiftformat-bin"  # .swiftformat: swiftformat only
swift_with "" "$sw"                                                    # .swiftformat, no swiftformat: leave the file, never swift-format

# --- version, release-notes and dependency files are left as they are --------------
check skipped "$proj/package.json"            # version + deps
check skipped "$proj/bun.lock"
check skipped "$proj/CHANGELOG.md"            # notes

# --- no paths.json: format as before ---------------------------------------------
bare="$tmp/bare"
mkdir -p "$bare/node_modules/.bin"
cp "$proj/node_modules/.bin/biome" "$bare/node_modules/.bin/biome"
echo '{}' >"$bare/biome.json"
echo '{}' >"$bare/package.json"
check formatted "$bare/package.json" "$bare"

# --- never blocks ----------------------------------------------------------------
check skipped "$proj/missing.ts"
check skipped ""

echo "format-on-edit tests: $pass passed, $fail failed ($("$shell" -c 'echo "bash $BASH_VERSION"'))"
[ "$fail" -eq 0 ]
