#!/usr/bin/env python3
"""PreToolUse(Bash) hook: when the command is a `git commit`, inject a reminder to
follow the application-versioning skill. Non-blocking — only ever adds context, never
denies. Any parse error or non-commit command produces no output and exits 0.
"""
import sys
import json
import re
import shlex

REMINDER = (
    "git commit detected — follow the tdd-team:application-versioning skill before finalizing: "
    "(1) a feature commit never stages version fields, build numbers or release notes — only the "
    "🔖 release commit writes them (semver = latest release tag bumped by the greatest tier since that "
    "tag, after syncing with origin/<default>; build = origin/<default> build + 1; see §2–§4), "
    "(2) format the message as `<emoji> <type>[(scope)][!]: <imperative summary> (coverage: XX.XX%)` "
    "per gitmoji + Conventional Commits, single line, <= 72 chars, "
    "(3) never --no-verify, (4) never mention Claude/Anthropic/AI anywhere."
)

# git global options that consume the following token as their value.
_VALUE_OPTS = {"-C", "-c", "--git-dir", "--work-tree", "--namespace", "--exec-path", "--super-prefix"}
# leading command wrappers to skip past before expecting `git`.
_WRAPPERS = {"sudo", "command", "env", "nice", "time", "nohup", "stdbuf", "exec"}
_ENV_ASSIGN = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")


def _is_git_commit(segment):
    """True if this shell segment's command is `git` with `commit` as its subcommand."""
    try:
        tokens = shlex.split(segment)
    except ValueError:
        tokens = segment.split()
    k = 0
    # skip leading env assignments (FOO=bar) and simple command wrappers (sudo, env, ...)
    while k < len(tokens) and (_ENV_ASSIGN.match(tokens[k]) or tokens[k] in _WRAPPERS):
        k += 1
    if k >= len(tokens):
        return False
    if tokens[k] != "git" and not tokens[k].endswith("/git"):
        return False
    j = k + 1
    while j < len(tokens):
        t = tokens[j]
        if t in _VALUE_OPTS:
            j += 2
            continue
        if t.startswith("-"):
            j += 1
            continue
        # first non-option token after `git` is the subcommand
        return t == "commit"
    return False


def _invokes_git_commit(command):
    # split on shell separators/newlines so `cd x && git commit` and scripts are handled
    for segment in re.split(r"&&|\|\||;|\||\n", command):
        if _is_git_commit(segment):
            return True
    return False


def main():
    try:
        data = json.load(sys.stdin)
    except Exception:
        return
    command = ""
    if isinstance(data, dict):
        tool_input = data.get("tool_input")
        if isinstance(tool_input, dict):
            command = tool_input.get("command") or ""
    if not isinstance(command, str) or not command.strip():
        return
    if not _invokes_git_commit(command):
        return
    print(json.dumps({
        "hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "additionalContext": REMINDER,
        }
    }))


if __name__ == "__main__":
    main()