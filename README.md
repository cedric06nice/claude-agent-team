# claude-agent-team

A Claude Code plugin marketplace with two plugins:

- **tdd-team**: an orchestrator that takes a GitHub issue from branch to pull request through strict TDD, parallel reviews and derived semantic versioning, using 19 least-privilege agents.
- **reviewer-team**: a review lead and 9 least-privilege agents that validate every open pull request on its exact head sha, post questions and corrections for the tdd-team, and mark it ready to merge when nothing is open (or merge it, in repositories that opt in). See [plugins/reviewer-team/README.md](plugins/reviewer-team/README.md).

```
claude-agent-team/
├── .claude-plugin/marketplace.json      marketplace "cedric06nice-tools"
├── actions/
│   ├── release/                         composite action behind tdd-release.yml (release PR + tag)
│   └── pr-title/                        composite action behind tdd-pr-title.yml (squash-title tier)
├── plugins/tdd-team/
│   ├── .claude-plugin/plugin.json
│   ├── agents/                          orchestrator + 19 agents
│   ├── bin/tdd-changelog                writes CHANGELOG.md from git history
│   ├── bin/tdd-init                     writes .claude/paths.json + merges CLAUDE.md (/tdd-team:init)
│   ├── bin/tdd-release                  computes and writes the next release (CI; --dry-run for agents)
│   ├── bin/tdd-report                   the run report: time, tokens, loops and refusals per role
│   ├── bin/tdd-review                   reads a reviewer-team review and posts replies ("Address review on PR #N")
│   ├── hooks/hooks.json                 PreToolUse → guard.sh; SessionStart → init-nudge.sh; Subagent* → run-log.sh
│   ├── scripts/guard.sh                 per-agent write paths and allowed commands
│   ├── scripts/run-log.sh               logs each agent run and refusal, rewrites the run report
│   ├── scripts/init-nudge.sh            suggests /tdd-team:init in repos without paths.json
│   ├── skills/
│   │   ├── application-versioning/      commit, version, release-notes workflow
│   │   ├── fix-build/                   manual build-fix loop (/tdd-team:fix-build)
│   │   └── init/                        set a repository up (/tdd-team:init)
│   └── templates/
│       ├── global/CLAUDE.md             → merge into ~/.claude/CLAUDE.md
│       ├── global/settings.json         → merge into ~/.claude/settings.json
│       └── project/                     → written into each repository by /tdd-team:init
│           ├── CLAUDE.md
│           ├── github/workflows/        tdd-release.yml, tdd-pr-title.yml (--release ci)
│           ├── flutter/.claude/paths.json
│           ├── swift/.claude/paths.json
│           └── typescript/.claude/paths.json
├── plugins/reviewer-team/
│   ├── .claude-plugin/plugin.json
│   ├── agents/                          review-lead + 9 agents
│   ├── bin/review-gh                    the only GitHub calls: PRs, threads, COMMENT review, status, labels
│   ├── bin/review-workspace             a PR's worktree at its head sha, with diff, files, commits, threads
│   ├── bin/review-run                   runs a paths.json gate (from the default branch) in that worktree
│   ├── bin/review-merge                 squash-merges a validated PR, only where the repository opted in
│   ├── bin/review-loop                  the scheduled run from launchd: review, address, opt-in merge
│   ├── bin/review-report                the run report: verdicts, runs per role, refusals
│   ├── hooks/hooks.json                 PreToolUse → guard.sh; Subagent* → run-log.sh
│   ├── lib/shell-words.sh               the guard's word splitter, shared with review-run
│   ├── scripts/guard.sh                 per-agent commands and the one writable file
│   └── scripts/run-log.sh               logs each agent run and refusal, rewrites the run report
```

## Install

```
/plugin install tdd-team --marketplace cedric06nice/claude-agent-team
/plugin install reviewer-team --marketplace cedric06nice/claude-agent-team
```

## Pipeline

| # | Stage | Agents (‖ = parallel) |
|---|---|---|
| 1 | Plan + branch | requirements-analyst ‖ branch-preparer → architect |
| 2 | RED | test-writer × 3 (domain ‖ data ‖ presentation) |
| 2b | Test review | test-reviewer (gaps → test-writer) |
| 3 | GREEN | implementer × 3 (domain ‖ data ‖ presentation) |
| 4 | Verify | verifier (tests, lint, coverage, then mutation testing on the changed files; survivors → test-writer when `mutation_min` is set) |
| 5 | Review | code-reviewer ‖ architecture-guard ‖ security-reviewer ‖ comment-cleaner |
| 6 | Refactor + docs | refactorer → verifier → doc-writer |
| 7 | Integrate | committer → merge-guard → version-manager |
| 8 | Ship | **you approve** (with the run report) → git-publisher (push branch + PR) |

## Mutation testing

`paths.json` → `commands.mutation` runs after the other checks, on the source files the branch changed: Stryker (command runner on `bun test`, `stryker.config.json` written by init) for TypeScript, `mutation_test` for Flutter, Muter for Swift (excluded from the sandbox like `xcodebuild test`, which it runs per mutant). The verifier reports `MUTATION: XX.XX%` and every surviving mutant. Without `mutation_min` the run is report-only and the survivors appear in the approval summary; with it, a lower score sends the survivors to test-writer for tests that kill them. Init never installs the tool: it prints the command (`bun add -d @stryker-mutator/core`, `dart pub add dev:mutation_test`, `brew install muter-mutation-testing/formulae/muter`).

## Run report

Every tdd-team agent run is logged by `scripts/run-log.sh` (SubagentStart and SubagentStop hooks) and every guard refusal by the guard itself, one JSON line each, in `<git-dir>/tdd-team/runs/<session>/events.jsonl`. Each line carries the role, agent id, branch, HEAD sha and time; a stop adds the agent's STATUS and transcript path, and its whole hand-back block is kept beside the log as `<agent-id>.handback`. After each agent stops, `bin/tdd-report` rewrites `<git-dir>/tdd-team/report.md` for the current branch: runs, model, time and tokens per role, loop counts (test-review, verify, refactor rounds) and refusals grouped by reason. The orchestrator shows it at the approval step. Run `tdd-report [--branch NAME]` yourself to see any branch's run, across sessions when a run was resumed. Beside it, `<git-dir>/tdd-team/resume.md` (`tdd-report --resume`) lists every agent run of the branch in order with its pipeline step, status, HEAD and saved hand-back, the loop rounds used and the files the agents touched. Tell a new orchestrator session `Resume issue #42`: it reads that file, has branch-preparer check (without changing anything) that the branch and HEAD are as the run left them and that only the files the agents reported are uncommitted, rebuilds its context from the hand-backs and goes on at the first step that did not finish, with loop limits counting the rounds already run. When the old session can still be continued, `claude --resume` is simpler. Nothing in it is committed, and no agent can write there. Hook and transcript formats are not a stable contract, so anything missing shows as `unknown`.

## Releases

Two modes, set by `release` in `.claude/paths.json`:

- **`branch`** (default): version-manager adds a 🔖 release commit (version, build, `CHANGELOG.md`) to every feature branch and rebuilds it at each sync; you tag `vX.Y.Z` after merging.
- **`ci`** (`/tdd-team:init --release ci`): branches carry no 🔖 commit; version-manager only predicts the version with `tdd-release --dry-run`. After each merge the `tdd-release` workflow opens or rebuilds one release PR (`release/next`). Merging it releases: the workflow tags `vX.Y.Z`. Init writes the workflows and prints the GitHub settings (a fine-grained token as `TDD_RELEASE_TOKEN`, access to this repository's actions while it is private, branch protection); it never changes them itself. The workflows pin `actions/release` and `actions/pr-title` to the plugin's version tag.

## Least privilege

`tools` in each agent removes what it doesn't need. `scripts/guard.sh` runs before every Write/Edit/Bash call made inside a tdd-team agent and checks it against the project's `.claude/paths.json`:

| Agent | May write | May run |
|---|---|---|
| test-writer | `test` globs | git read, test, coverage, format_check |
| implementer, refactorer | `src`, `deps` globs — never `test` | git read, test, coverage, lint, format, format_check, deps_add |
| doc-writer | `docs` globs | — |
| version-manager | `version`, `notes` globs (none with release `ci`) | git read, add, commit (🔖 format checked), test, coverage, `tdd-changelog [--check]`, `tdd-release --dry-run`; with release `ci` no add, commit or changelog write |
| committer | — | git read, add, commit (format and ≤ 72 chars checked), `commit --amend -m` on an unpushed feature branch whose HEAD is not 🔖, restore --staged, test, coverage |
| merge-guard | — | git read, rebase/reset only before first push, merge origin/*, `checkout --theirs/--ours` on version and notes files only, test |
| git-publisher | its PR body file (`<git-dir>/tdd-team/pr-body.md`) | git read, `git push -u origin <current-branch>` (never the default branch), gh pr create/view/edit/list |
| everyone else | — | git read, including `git tag --list` (+ `gh issue view` for the analyst and branch-preparer, test for test-reviewer, and for the verifier test, coverage, lint, format_check and mutation) |

Every agent that has Bash may also search: on native macOS and Linux builds Claude Code gives such an agent no Glob or Grep tool (it searches with `find` and `grep`, run as embedded bfs and ugrep), so the guard allows read-only `find`, `grep` and `ls` inside the project. `find` takes only tests such as `-name`, `-path`, `-type` and `-maxdepth` (never `-exec`, `-ok`, `-delete`, `-fprint`, `-L`); `grep` takes the usual read flags but not `-R`, `-f` or `-z`; any path, and any symlink on the way to it, must stay in the project. Agents without Bash (architect, the four reviewers, doc-writer, the orchestrator) keep the Glob and Grep tools and get no shell.

Every command is split into words the way the shell would; anything the shell would interpret (pipes, `;`, `&&`, redirects, `$`, backticks, globs, braces, `~` expansion, newlines) is refused. Each allowed git and gh subcommand has its own flag allowlist, so unknown or abbreviated flags (`--upload-pack`, `--output`, `--exec`, `--force`, `-n` on commit, …) are refused too, and pushes must name exactly the current branch. `.claude/`, `.git/`, `.github/`, `CLAUDE.md` and writes through symlinks are never allowed. An internal error blocks the call instead of letting it through. The main session and other agents are not affected.

The guard is a policy layer. The hard boundary is Claude Code's Bash sandbox (Seatbelt on macOS), which `/tdd-team:init` turns on in the project's `.claude/settings.local.json` (kept out of git: its paths are per machine): `enabled`, `failIfUnavailable`, `allowUnsandboxedCommands: false`, the stack's package hosts plus GitHub under `network.allowedDomains`, its package cache under `filesystem.allowWrite`, and `enableWeakerNetworkIsolation` so `gh` can verify GitHub's certificate. When the repository's commits are signed through 1Password (`commit.gpgsign`, `gpg.format ssh`, `gpg.ssh.program` = `op-ssh-sign`), init also adds the 1Password agent socket, by its real path and nothing else, to `network.allowUnixSockets`, so committer can sign inside the sandbox; 1Password still asks you to approve signatures as it is set to. Other signers are not opened: init says so, and those commits have to be made outside the sandbox. The guard refuses any agent call that sets `dangerouslyDisableSandbox`, and the SessionStart hook warns when a repo with `paths.json` has the sandbox off. Swift is the exception: `xcodebuild test` cannot run sandboxed (xctest needs a pseudo-terminal), so init excludes `xcodebuild test *` and `xcodebuild build *` and the guard's bare-command rule is the only control on them; it also allows writes to the per-user temp and cache folders (`getconf DARWIN_USER_TEMP_DIR`, `DARWIN_USER_CACHE_DIR`) for xccov and SwiftPM. A SwiftPM package's own `swift build` / `swift test` need `--disable-sandbox` in `paths.json`, since SwiftPM's sandbox cannot nest. The sandbox is not a full security boundary either: sandboxed commands can still read most files, so add `sandbox.credentials` entries for anything sensitive.

## Tests

```
tests/guard.test.sh            # 690+ allow/deny cases across every role
tests/guard.test.sh /bin/bash  # the same cases on macOS bash 3.2
tests/tdd-changelog.test.sh    # changelog format, frozen sections, --check, --backfill
tests/tdd-init.test.sh         # stack detection, paths.json kept without --force, CLAUDE.md merge, --release ci, sandbox block, mutation config and hints
tests/tdd-release.test.sh      # version, build and files per stack, --pending-tag, --check-title
tests/release-action.test.sh   # the release workflow script against a local origin and a stub gh
tests/init-nudge.test.sh       # SessionStart reminder: a git repo without paths.json, or with the sandbox off
tests/run-log.test.sh          # run log lines, hand-back capture, never blocks or prints
tests/tdd-report.test.sh       # report per branch across sessions, token dedup, unknown fields, resume summary
```

CI runs shellcheck and the suites on Linux (bash 5) and macOS (bash 3.2).

## Requirements

- Claude Code (recent version), `git`, `gh` (`gh auth login`), `jq` (`brew install jq`).
- Each repository: `.claude/paths.json` and a `vX.Y.Z` tag for the last release.
- Release `ci`: the repository on GitHub, the settings printed by `/tdd-team:init --release ci`, and a `v<plugin version>` tag on this repository (the workflows use the actions at that tag).

## Updating the plugin

Bump `version` in `plugins/tdd-team/.claude-plugin/plugin.json`, commit, push, then in Claude Code: `/plugin marketplace update cedric06nice-tools`.
