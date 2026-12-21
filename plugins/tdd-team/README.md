# tdd-team

An orchestrator plus 21 least-privilege agents that take a GitHub issue from a fresh branch to a pull request: requirements, Clean Architecture design by feature, strict TDD with separate test and code agents, a test review gate, parallel code, architecture, security and comment reviews, refactoring, docs, Gitmoji commits, a mergeability check, and a derived 🔖 release commit (semantic version from the latest tag, build = main + 1, release notes and `CHANGELOG.md` from commits), or with `"release": "ci"` a release PR that CI opens after each merge and tags when you merge it (`/tdd-team:init --release ci`). A PreToolUse guard hook limits every agent to its own files and commands, read from the project's `.claude/paths.json`, and those commands run inside Claude Code's Bash sandbox, which `/tdd-team:init` turns on and the guard never lets an agent leave. On Swift, `simulator-runner` runs a targeted simulator test (one test, a named simulator, a result bundle) in the background and reports failures and screenshots, so you can ask for one from anywhere instead of typing `xcodebuild test` on the Mac.

Start it with `claude --agent orchestrator` and give it an issue number. Problems it finds but does not fix are filed after your yes as issues labelled `tdd-team:found` (security problems on a public repository as draft private security advisories), and each new run checks them first. To work a reviewer-team review, tell it `Address review on PR #12`: review-reader collects the open corrections and questions (threads, and findings on lines outside the diff that only live in the review body), corrections go through the same TDD loop, questions are answered from the issue, stories and contracts or left for you, and after your yes git-publisher pushes the branch and review-replier answers each item with its fixing commit. Nothing is resolved or merged: reviewer-team decides on its next run. Setup: follow the step-by-step guide in the [repository README](../../README.md).

## Install

```/plugin install tdd-team --marketplace cedric06nice/claude-agent-team```

## What it runs and what it reaches

Every script is plain bash (written for bash 3.2) in `scripts/`, readable as committed. Agents, hooks and skills call them by full path, `"${CLAUDE_PLUGIN_ROOT}/scripts/<name>"`; nothing is put on `PATH` and nothing runs in the background.

| Script | Run by | What it does | Network | Writes |
| --- | --- | --- | --- | --- |
| `guard.sh` | PreToolUse hook | allows or refuses each agent's file write or command, from `.claude/paths.json` | none | the run log in `<git dir>/tdd-team/` |
| `protect-xcode-files.sh` | PreToolUse hook | refuses edits to Xcode project files | none | nothing |
| `git-commit-reminder.py` | PreToolUse hook | reminds the commit format on `git commit` | none | nothing |
| `format-on-edit.sh` | PostToolUse hook | runs the project's own formatter on the edited file | none | the edited file |
| `init-nudge.sh` | SessionStart hook | suggests `/tdd-team:init`, warns when the sandbox is off or stale (`tdd-init --check-sandbox`, read-only) | none | nothing |
| `run-log.sh` | SubagentStart/Stop hooks | logs each agent run, rewrites the run report | none | `<git dir>/tdd-team/` |
| `tdd-init` | `/tdd-team:init` | writes `.claude/paths.json`, merges `CLAUDE.md`, the sandbox block in `.claude/settings.local.json`, `.git/info/exclude`, the release workflows with `--release ci` | only with `--install-mutation` (Swift, after your yes): `brew install` muter, which downloads from formulae.brew.sh, ghcr.io and github.com and installs it | the repository's `.claude/`, `CLAUDE.md`, `.github/workflows/`; `~/Library/Caches/com.apple.dt.Xcode/TestReport` (Swift) |
| `tdd-issue` | issue-filer, analyst | lists and files found problems through `gh` | GitHub API | its own temp files |
| `tdd-review` | review-reader, review-replier | reads a PR review and posts replies through `gh` | GitHub API | its own temp files |
| `tdd-release` | version-manager (`--dry-run`), CI | computes the next version; outside `--dry-run` writes the version files | none | version files (CI only) |
| `tdd-changelog` | version-manager | rewrites `CHANGELOG.md` from git history | none | `CHANGELOG.md` |
| `tdd-report` | run-log.sh, you | builds the run report | none | `<git dir>/tdd-team/report.md` |
| `install-commands` | you, optional | links the commands above into a folder inside your home folder (default `~/.local/bin`), `--uninstall` removes them | none | symlinks in that folder |

Agents also run the project's own commands from `.claude/paths.json` (tests, lint, format, coverage, mutation) and `git`/`gh`, inside Claude Code's Bash sandbox; the guard limits each agent to its own.

**Hosts.** `plugin.json` declares `github.com` and `api.github.com` (git and `gh`), plus `formulae.brew.sh` and `ghcr.io` for the optional muter install. The declaration is informational: it neither allows nor blocks anything. **GitHub Enterprise:** the manifest cannot name a host that varies per user, so it keeps github.com. Log `gh` in to your host (`gh auth login --hostname ghe.example.com`) and set `GH_HOST` when you run `/tdd-team:init`: init then adds that host to the sandbox's `allowedDomains`, and every script reaches GitHub only through `git` and `gh`, which follow your remote and `GH_HOST`.
