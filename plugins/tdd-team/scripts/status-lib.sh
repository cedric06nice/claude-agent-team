#!/usr/bin/env bash
# status-lib.sh — sourced by the hooks that read an agent's report: handback.sh, which checks it, and run-log.sh, which
# records it. Written for bash 3.2 (macOS /bin/bash).
# shellcheck disable=SC2016  # $names inside single quotes are jq variables

# last_words MESSAGE TRANSCRIPT : the report. The stop event may leave it out, or carry only the closing line of an agent
# that delivered it with SubagentHandback: then the transcript's hand-back call, or its last text
last_words() {
  local t=""
  if [ -n "$1" ] && [ "$(status_of "$1")" != unknown ]; then printf '%s\n' "$1"; return; fi
  [ ! -f "$2" ] || t=$(jq -Rr --arg had "$1" 'fromjson? | select(.type == "assistant") | .message.content[]?
    | if .type == "tool_use" and .name == "SubagentHandback" then .input.message
      elif .type == "text" and $had == "" then .text else empty end | tostring | @json' "$2" 2>/dev/null | tail -1 | jq -r .)
  printf '%s\n' "${t:-$1}"
}
# status_of REPORT : done, blocked, failed or unknown. It ends its line, maybe in bold or after a sentence
# ("… STATUS: done."); the last one wins, and the template line "done | blocked | failed" never counts
status_of() {
  jq -rn --arg m "$1" \
    '[$m | splits("\n") | capture("(^|[^A-Za-z0-9_])[*_`]*STATUS[*_`]*:[*_`\\s]*(?<s>done|blocked|failed)[*_`]*[.!]?\\s*$"; "i").s]
     | last // "unknown" | ascii_downcase'
}
