#!/usr/bin/env bash
# refs-lib.sh — sourced by handback.sh: does the code a report names exist? A made-up file or function costs little in a
# report and a lot in the tests and code written on it. Text is compared with files here, no model judges anything.
#
#   plan_refs ROOT REPORT    the REFERENCES block of the architect's plan, one entry per line:
#                              path:line symbol       is in the project, and the file holds that symbol
#                              NEW path [symbol]      this change makes it
#                              UNKNOWN: what          could not be found out: a question, never an error
#   cited_refs ROOT REPORT   every path:line anywhere in a report, such as a reviewer's finding
#
# Each prints one line per entry that does not hold: "!" when what it names is not there, "?" when it is only not
# written as asked, a tab, the entry as written, a tab, and what is wrong with it. Nothing printed: all of it holds.
# A file the branch deleted, or the lines it took out, can still be named. Written for bash 3.2 (macOS /bin/bash).
# shellcheck disable=SC2016  # $names inside single quotes are jq variables

refs_root="" refs_old="" refs_all=""
refs_load() {   # refs_load ROOT : its files, and those of the commit the branch started from
  local base
  refs_root=$(cd "$1" 2>/dev/null && pwd -P) || return 1
  base=$(git -C "$1" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null) || base=origin/main
  refs_old=$(git -C "$1" merge-base "$base" HEAD 2>/dev/null) || refs_old=$(git -C "$1" rev-parse -q --verify HEAD 2>/dev/null)
  refs_all=$({ git -C "$1" -c core.quotePath=false ls-files -co --exclude-standard
    [ -z "$refs_old" ] || git -C "$1" -c core.quotePath=false ls-tree -r --name-only "$refs_old"; } 2>/dev/null | sort -u)
}
# refs_paths PATH : the files it can mean, from the root. A report may leave out the first folders,
# and write "+Design.swift" for an extension of the type it speaks of.
refs_paths() {
  local p=${1#./}
  if [ -f "$refs_root/$p" ]; then printf '%s\n' "$p"; return; fi
  case "$p" in /*) if [ -f "$p" ]; then printf '%s\n' "$p"; return; fi; p=${p#/} ;; esac
  P=$p awk 'BEGIN { p = ENVIRON["P"]; n = length(p) }
    $0 == p { print; next }
    length($0) > n && substr($0, length($0) - n + 1) == p && (p ~ /^[+]/ || substr($0, length($0) - n, 1) ~ /[\/ ]/)' <<<"$refs_all"
}
refs_at() { case "$1" in /*) printf '%s' "$1" ;; *) printf '%s' "$refs_root/$1" ;; esac; }
# refs_long PATH LINE : some file it can mean has that many lines, now or before the branch changed it
refs_long() {
  local f
  [ "$2" -ge 1 ] || return 1
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    [ "$(awk 'END { print NR }' "$(refs_at "$f")" 2>/dev/null || echo 0)" -lt "$2" ] || return 0
    [ -z "$refs_old" ] || [ "$(git -C "$refs_root" show "$refs_old:$f" 2>/dev/null | awk 'END { print NR }')" -lt "$2" ] || return 0
  done <<<"$1"
  return 1
}
refs_hold() {   # refs_hold PATHS SYMBOL : one of the files holds it as a whole word
  local f
  while IFS= read -r f; do
    [ -z "$f" ] || ! grep -qFw -e "$2" -- "$(refs_at "$f")" 2>/dev/null || return 0
  done <<<"$1"
  return 1
}
refs_plain() {   # refs_plain ROOT REPORT : paths from the root, no backticks
  local t=${2//\`/} r
  # the last one is a path cut short: .../src/a.ts. bash 3.2 misreads a slash written in the pattern itself
  for r in "${1%/}/" "$refs_root/" ".../"; do t=${t//"$r"/}; done
  printf '%s' "$t"
}
refs_bad() { printf '%s\t%s\t%s\n' "$1" "$2" "$3"; }

# every entry of the block as KIND PATH LINE SYMBOL ENTRY, with a unit separator between them (a tab would swallow empty ones)
refs_entries() {
  jq -rn --arg m "$1" '
    def key: test("^[*_\\s]*[A-Z][A-Z_]{3,}[*_]*:") and (test("^[*_\\s]*UNKNOWN") | not);
    def symbol: gsub("[\"\u0027*]"; "") | sub("^[\\s:—–-]+"; "")
      | [splits("[\\s(<{,;]+") | select(. != "" and (test("^@") | not))]
      | map(select(IN("struct","class","enum","protocol","actor","func","fun","function","let","var","const","interface","type","typedef",
          "typealias","extension","mixin","case","static","final","abstract","async","export","default","public","private","internal","fileprivate","open","override","mutating","get","set") | not))
      | (.[0] // "") | [splits("[.#]|::?") | select(test("^[\\p{L}\\p{N}_$-]+$"))]
      | if length > 1 and (last | IN("init", "constructor", "new", "call")) then .[-2] else last end // "";
    ($m | split("\n")) as $l
    | ([range($l | length) | select($l[.] | test("^[*_\\s]*REFERENCES[*_]*:"))] | last) as $at
    | if $at == null then "none" else
        ($l[$at] | sub("^[*_\\s]*REFERENCES[*_]*:[*_\\s]*"; "")) as $same
        | (if $same == "" or ($same | test("^\\(?none\\b"; "i")) then [] else [$same] end) as $first
        | [$first[], (label $done | $l[$at + 1:][] | if key then break $done else . end)]
        | map(select(test("^\\s*$|^\\s*```") | not)
            | if test("^\\[") then gsub("^\\[|\\]\\s*$"; "") | splits(",\\s+") | "- " + . else . end) as $e
        | if $e == [] then "none" else $e[]
          | test("^\\s*([-*•]|[0-9]+[.)])\\s+") as $item
          | sub("^\\s*([-*•]|[0-9]+[.)])\\s+"; "") | sub("\\s+$"; "") as $entry | $entry
          | if test("^[*_]*UNKNOWN\\b") then empty
            elif test("^[*_]*NEW\\b") then sub("^[*_]*NEW[*_:]*\\s*"; "")
              | (capture("^(?<p>.+?[.][A-Za-z0-9]+)(:[0-9]+)?(?<s>([\\s—–(:].*)?)$") // capture("^(?<p>\\S+)(?<s>.*)$") // {p: "", s: ""})
              | ["new", .p, "", (.s | symbol), $entry]
            elif test("^.+?:[0-9]+") then capture("^(?<p>.+?):(?<a>[0-9]+)(-(?<b>[0-9]+))?(?<s>.*)$")
              | ["old", .p, (.b // .a), (.s | symbol), $entry]
            elif $item then ["odd", "", "", "", $entry] else empty end
          | join("\u001f") end end' 2>/dev/null
}

plan_refs() {
  local entries kind path line symbol entry found
  refs_load "$1" || return 0
  entries=$(refs_entries "$(refs_plain "$1" "$2")")
  if [ "$entries" = none ]; then refs_bad '!' REFERENCES 'there is no such block, so nothing in the plan can be checked'; return; fi
  while IFS=$'\037' read -r kind path line symbol entry; do
    case "$kind" in
      new)
        [ -n "$path" ] || { refs_bad '?' "$entry" 'write it as NEW path symbol'; continue; }
        [ -f "$(refs_at "${path#./}")" ] || continue
        [ -n "$symbol" ] || refs_bad '!' "$entry" 'that file is there already: name what is new in it, or cite it by line' ;;
      old)
        found=$(refs_paths "$path")
        if [ -z "$found" ]; then refs_bad '!' "$entry" 'no such file'
        elif ! refs_long "$found" "$line"; then refs_bad '!' "$entry" "the file has no line $line"
        elif [ -z "$symbol" ]; then refs_bad '?' "$entry" 'name the symbol you use there'
        elif ! refs_hold "$found" "$symbol"; then refs_bad '!' "$entry" "'$symbol' is nowhere in that file"; fi ;;
      odd) refs_bad '?' "$entry" 'write it as path:line symbol, NEW path symbol, or UNKNOWN: what' ;;
    esac
  done <<<"$entries"
}

cited_refs() {   # only names that end as some file here does: host:port and 12:30 are no code
  local text kinds new path line entry
  refs_load "$1" || return 0
  text=$(refs_plain "$1" "$2")
  kinds=$(sed -n 's/.*[^/]\.\([A-Za-z][A-Za-z0-9]*\)$/\1/p' <<<"$refs_all" | sort -u)
  new=$'\n'$(refs_entries "$text" | awk -F'\037' '$1 == "new" { print $2 }')$'\n'
  while IFS=$'\t' read -r path line entry; do
    [ -n "$path" ] || continue
    case "$new" in *$'\n'"$path"$'\n'*) continue ;; esac
    # "T/Name.swift", where the report wrote T for a folder: the file is what counts
    if [ -z "$(refs_paths "$path")" ] && [[ $path =~ ^[A-Z]{1,3}/.+ ]] && [ ! -d "$refs_root/${path%%/*}" ]; then path=${path#*/}; fi
    if [ -z "$(refs_paths "$path")" ]; then refs_bad '!' "$entry" 'no such file'
    elif ! refs_long "$(refs_paths "$path")" "$line"; then refs_bad '!' "$entry" "the file has no line $line"; fi
  done < <(jq -rn --arg m "$text" --arg k "$kinds" '($k | split("\n")) as $k
    | [$m | match("(?<![\\p{L}\\p{N}_.@+~/-])([\\p{L}\\p{N}_@+.~/-]*[\\p{L}\\p{N}_+-][.]([A-Za-z][A-Za-z0-9]*)):([0-9]{1,7})(-([0-9]{1,7}))?(?![0-9])"; "g")
      | .captures as $c | select($c[1].string | IN($k[])) | [$c[0].string, ($c[4].string // $c[2].string), .string]] | unique[] | @tsv' 2>/dev/null)
}
