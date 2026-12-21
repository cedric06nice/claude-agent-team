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
| `test-select` | test-writer, test-reviewer, implementer, refactorer, verifier | lists the tests a change touches and fills in `commands.test_targeted` (read-only) | none | nothing |
| `diff-coverage` | verifier (Full verify) | coverage of the changed lines from an lcov report or an Xcode bundle, gated by `coverage_changed_min` (read-only) | none | nothing |
| `wait-result` | verifier, simulator-runner | waits for a test run that moved to the background to finish writing its bundle or output | none | nothing |
| `artifact` | verifier, simulator-runner (`add`), you (`clean`) | records the reports and bundles a run leaves, and removes only those once the branch's PR is merged | GitHub API (`gh pr view`, `clean` only) | `<git common dir>/tdd-team/artifacts.json`; `clean --yes` deletes the recorded files |
| `devices` | you (`clone`, `delete`, `doctor --fix`); agents read (`list`, `destinations`, `udid`, `doctor`) | one set of simulator clones per branch (`xcrun simctl clone`), recorded and removed only by that record | none | simulators; `<git common dir>/tdd-team/devices.json` |
| `device-run` | agents that run tests, when `devices` is set | runs `test`, `coverage`, `test_targeted` or a suite on the branch's clones, holding one of N machine-wide slots | none | a slot folder in `~/Library/Caches/tdd-team/device-slots` (macOS) or `$XDG_CACHE_HOME/tdd-team/device-slots` |
| `install-commands` | you, optional | links the commands above into a folder inside your home folder (default `~/.local/bin`), `--uninstall` removes them | none | symlinks in that folder |

## Targeted tests

Inner loops (RED, GREEN, fixes, refactoring) run only the tests the change touches; the full suite runs once, in the verifier's **Full verify** before you are asked to approve (and again if a merge or rebase changed the branch).

- `scripts/test-select` maps changed files to tests: a changed test selects itself; a changed source file selects its same-name test (`cart.dart` → `cart_test.dart`, `cart.ts` → `cart.test.ts`, type `Cart` → `CartTests`) and every test that imports it (Dart, TypeScript) or names a type it declares (Swift). A source file nothing maps to is a `GAP`, which goes to test-writer; there is no silent "run everything" fallback.
- `commands.test_targeted` is the command with a placeholder: `{tests}` alone becomes one word per test (`bun test {tests}`), with text around it the word repeats (`-only-testing:{tests}`), and `{tests:|}` joins the tests with `|` (`swift test --filter '{tests:|}'`; quote it, or the shell reads a pipe). Without it, agents run `commands.test`. Test ids may hold letters, digits and `_ . / -` only; the guard checks each one.
- An extra suite can be selected by paths: `"test_suites": { "shell": { "command": "zsh -f tools/run.zsh", "paths": ["tools/*"] } }`. The plain string form still works: test-select never picks it, the agents run it when it covers what they change, and Full verify always runs it.
- Diff coverage: Full verify runs `scripts/diff-coverage --lcov <coverage_file>` (Flutter and Bun write `coverage/lcov.info`; Bun needs `--coverage-reporter=lcov`, as in the template) or `--xcresult <bundle>` (Swift). The changed lines must reach `coverage_changed_min` (the template sets 80; without it `coverage_min` applies). The overall `coverage_min` gate is unchanged.

## Simulator pool

Two branches testing on the same simulator at once fail in confusing ways. List the simulators a project tests on in `paths.json`, and put `{destinations}` (or `{device:<name>}` for one udid) in the commands instead of a fixed `-destination`:

```json
"devices": ["iPhone 16,OS=26.0", "iPad Pro 13-inch (M4)"],
"campaign": { "max_devices_running": 2 },
"commands": {
  "test": "xcodebuild test -scheme MyApp {destinations} -enableCodeCoverage YES -derivedDataPath build/DerivedData -quiet",
  "test_targeted": "xcodebuild test -scheme MyApp {destinations} -derivedDataPath build/DerivedData -only-testing:{tests} -quiet"
}
```

- `"$TDD/scripts/devices" clone` (on the branch) makes one clone of each listed simulator for that branch, named `tdd-team <branch> <device>`. `devices delete` removes them after the merge, and `devices doctor` reports missing base devices, records of clones that are gone, and `tdd-team` clones nobody recorded (it never deletes those).
- With a `devices` list, agents run tests only as `scripts/device-run test | coverage | test_targeted <ids> | suite:<name>`. It fills in the branch's clones (the base devices by name when the branch has none), waits for one of N machine-wide slots, and runs the command. N is `campaign.max_devices_running`, else one per 8 GiB of memory. The guard refuses `xcodebuild` run directly, except for simulator-runner's own targeted runs, and test-select prints the device-run form as its `COMMAND:`.
- Agents may read the pool (`devices list`, `destinations`, `udid`, `doctor`); creating and deleting clones is yours (or the campaign's worktree-manager in 2.3.0).

## Cleanup after merge

Result bundles, coverage reports and screenshots pile up in `build/` and `coverage/`. The verifier and simulator-runner record what they leave with `scripts/artifact add`, in `<git common dir>/tdd-team/artifacts.json` (shared by every worktree). After a merge:

```bash
"$TDD/scripts/artifact" list            # what is recorded, per branch
"$TDD/scripts/artifact" clean           # dry run: what would go for each merged branch, and the space freed
"$TDD/scripts/artifact" clean --yes     # remove it
```

Only recorded paths are removed, only for branches whose pull request `gh` reports as MERGED, and only while they are still untracked and inside their worktree. No agent may run `clean`.

Agents also run the project's own commands from `.claude/paths.json` (tests, lint, format, coverage, mutation) and `git`/`gh`, inside Claude Code's Bash sandbox; the guard limits each agent to its own.

**Hosts.** `plugin.json` declares `github.com` and `api.github.com` (git and `gh`), plus `formulae.brew.sh` and `ghcr.io` for the optional muter install. The declaration is informational: it neither allows nor blocks anything. **GitHub Enterprise:** the manifest cannot name a host that varies per user, so it keeps github.com. Log `gh` in to your host (`gh auth login --hostname ghe.example.com`) and set `GH_HOST` when you run `/tdd-team:init`: init then adds that host to the sandbox's `allowedDomains`, and every script reaches GitHub only through `git` and `gh`, which follow your remote and `GH_HOST`.
