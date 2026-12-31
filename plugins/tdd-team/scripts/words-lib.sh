#!/usr/bin/env bash
# words-lib.sh — sourced by the guard, to vet a command, and by device-run, to run one without a shell; by both the guard
# and tdd-issue for ai_ref.
# Written for bash 3.2 (macOS /bin/bash).
# shellcheck disable=SC2034  # W and SPLIT_ERR are read by the sourcing script

# split CMD → W (array). Single quotes are literal; double quotes may not contain $ ` or an escape, except \" for the
# quote itself. \' and \" outside quotes are that quote, as in 'don'\''t': a person's words may hold both kinds.
# Unquoted, only letters, digits, non-ASCII and _ . / : = @ % + , - are allowed (and ~ mid-word, as in HEAD~1).
SPLIT_LAX=""
# SPLIT_LAX=1 also reads what is only spelled wrong: an escaped quote or a closing $ inside double quotes, an unquoted
# * or ?. The guard uses it to explain a command it refuses, never to allow one.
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
# words that would put an AI reference on GitHub; "ai" inside a word (maintain, AIM) is fine
ai_ref() {   # prints the first one it finds
  local w
  w=$(printf '%s' "$1" | grep -Eio '(^|[^[:alnum:]])(claude|anthropic|llm|llms|chatgpt|openai|copilot)([^[:alnum:]]|$)|generated (by|with)' | head -n 1)
  [ -n "$w" ] || w=$(printf '%s' "$1" | grep -Eo '(^|[^[:alnum:]])AI([^[:alnum:]]|$)' | head -n 1)
  [ -n "$w" ] && printf '%s' "$w" | sed 's/^[^[:alnum:]]*//; s/[^[:alnum:]]*$//'
}
