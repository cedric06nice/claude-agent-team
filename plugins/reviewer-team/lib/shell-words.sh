# reviewer-team shell words — split a command the way the shell would, refusing anything beyond
# plain word splitting. Sourced by scripts/guard.sh (to vet a command) and scripts/review-run (to run a
# paths.json command without eval). The split function is a copy of tdd-team's words-lib.sh; tests/
# reviewer-guard.test.sh fails if the two drift apart. Written for bash 3.2 (macOS /bin/bash).
# shellcheck shell=bash
# shellcheck disable=SC2034  # W and SPLIT_ERR are read by the caller

# split CMD → W (array). Single quotes are literal; double quotes may not contain $ ` \.
# Unquoted, only letters, digits, non-ASCII and _ . / : = @ % + , - are allowed (and ~ mid-word, as in HEAD~1).
split() {
  local s=$1 n=${#1} i=0 ch q="" cur="" have=0
  W=()
  while [ "$i" -lt "$n" ]; do
    ch=${s:$i:1}
    i=$((i + 1))
    if [ "$q" = "'" ]; then
      if [ "$ch" = "'" ]; then q=""; else cur="$cur$ch"; fi
    elif [ "$q" = '"' ]; then
      case "$ch" in
        '"') q="" ;;
        '$'|'`')
          if [ -n "${SPLIT_LAX:-}" ] && [ "$ch" = '$' ]; then case "${s:$i:1}" in '"'|'|'|')'|' ') cur="$cur$ch"; continue ;; esac; fi
          SPLIT_ERR="no \$ or \` inside double quotes (single quotes keep them as they are)"; return 1 ;;
        \\)   # the shell keeps it, except before one of these
          if [ "${s:$i:1}" = '"' ]; then cur="$cur\""; i=$((i + 1)); continue; fi
          if [ -n "${SPLIT_LAX:-}" ]; then case "${s:$i:1}" in '$'|'`'|'"'|\\) cur="$cur${s:$i:1}"; i=$((i + 1)); continue ;; esac; fi
          case "${s:$i:1}" in '$'|'`'|\\|'') SPLIT_ERR="no \\ before \$, \` or \\ inside double quotes (use single quotes)"; return 1 ;; esac
          cur="$cur$ch" ;;
        *) cur="$cur$ch" ;;
      esac
    else
      case "$ch" in
        ' ') [ $have = 1 ] && W[${#W[@]}]=$cur; cur=""; have=0 ;;
        "'"|'"') q=$ch; have=1 ;;
        \\) case "${s:$i:1}" in "'"|'"') cur="$cur${s:$i:1}"; have=1; i=$((i + 1)); continue ;; esac
          SPLIT_ERR="no chaining, pipes, redirects, globs, expansions or substitutions (found '$ch')"; return 1 ;;
        [A-Za-z0-9_./:@%+,-]) cur="$cur$ch"; have=1 ;;
        '=') [ $have = 1 ] || { SPLIT_ERR="no word may start with ="; return 1; }; cur="$cur$ch" ;;
        '~')   # tilde expands at word start and after = or : ; elsewhere (HEAD~1) it is literal
          case "$have:${cur: -1}" in 0:*|*:=|*::) SPLIT_ERR="no ~ expansion"; return 1 ;; esac
          cur="$cur$ch" ;;
        *)
          if [ -n "${SPLIT_LAX:-}" ]; then case "$ch" in '*'|'?') cur="$cur$ch"; have=1; continue ;; esac; fi
          case "$ch" in [[:print:]]|[[:cntrl:]]|[[:space:]])
            SPLIT_ERR="no chaining, pipes, redirects, globs, expansions or substitutions (found '$ch')"; return 1 ;;
          esac
          cur="$cur$ch"; have=1 ;;   # non-ASCII byte (emoji, accents)
      esac
    fi
  done
  [ -n "$q" ] && { SPLIT_ERR="unterminated quote"; return 1; }
  [ $have = 1 ] && W[${#W[@]}]=$cur
  return 0
}
