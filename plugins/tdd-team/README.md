# tdd-team

An orchestrator plus 25 least-privilege agents that take a GitHub issue from a fresh branch to a pull request: requirements, Clean Architecture design by feature, strict TDD with separate test and code agents, a test review gate, parallel code, architecture, security and comment reviews, refactoring, docs, Gitmoji commits, a mergeability check, and a derived 🔖 release commit (semantic version from the latest tag, build = main + 1, release notes and `CHANGELOG.md` from commits), or with `"release": "ci"` a release PR that CI opens after each merge and tags when you merge it (`/tdd-team:init --release ci`). A PreToolUse guard hook limits every agent to its own files and commands, read from the project's `.claude/paths.json`, and those commands run inside Claude Code's Bash sandbox, which `/tdd-team:init` turns on and the guard never lets an agent leave. On Swift, `simulator-runner` runs a targeted simulator test (one test, a named simulator, a result bundle) in the background and reports failures and screenshots, so you can ask for one from anywhere instead of typing `xcodebuild test` on the Mac.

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
| `init-nudge.sh` | SessionStart hook | suggests `/tdd-team:init`, warns when the sandbox is off or stale (`tdd-init --check-sandbox`), and when `CLAUDE.md` or `paths.json` still has a template placeholder or names a version file that does not exist (`tdd-init --check-facts`); both only read | none | nothing |
| `run-log.sh` | SubagentStart/Stop hooks | logs each agent run, rewrites the run report | none | `<git dir>/tdd-team/` |
| `wait-for-agents.sh` | PreToolUse hook | has the session wait for the agents it starts, where fork mode is off | none | nothing |
| `tdd-init` | `/tdd-team:init` | writes `.claude/paths.json`, merges `CLAUDE.md`, the sandbox block and `CLAUDE_CODE_FORK_SUBAGENT` in `.claude/settings.local.json`, `.git/info/exclude`, the release workflows with `--release ci` | only with `--install-mutation` (Swift, after your yes): `brew install` muter, which downloads from formulae.brew.sh, ghcr.io and github.com and installs it | the repository's `.claude/`, `CLAUDE.md`, `.github/workflows/`; `~/Library/Caches/com.apple.dt.Xcode/TestReport` (Swift) |
| `tdd-issue` | issue-filer, analyst | lists and files found problems through `gh` | GitHub API | its own temp files |
| `tdd-review` | review-reader, review-replier | reads a PR review and posts replies through `gh` | GitHub API | its own temp files |
| `tdd-release` | version-manager (`--dry-run`), CI | computes the next version; outside `--dry-run` writes the version files | none | version files (CI only) |
| `tdd-changelog` | version-manager | rewrites `CHANGELOG.md` from git history | none | `CHANGELOG.md` |
| `tdd-report` | run-log.sh, you | builds the run report | none | `<git dir>/tdd-team/`, `<git common dir>/tdd-team/costs/` |
| `settings` | you, every agent with Bash | prints the project's settings with their final values on this computer, and lists the ones it cannot resolve (read-only) | none | nothing |
| `drop-file` | test-writer, implementer, refactorer | deletes one file the agent replaced, only when git can bring it back, an agent created it here, or it is an ignored image a test left in `__Snapshots__` | none | deletes that file |
| `take-reference` | test-writer | lists, or copies into a `__Snapshots__` folder, one reference image that the last Mac test run left in a folder of `snapshot_output` | none | that image |
| `tidy` | refactorer; verifier and committer (`check`) | only with `"boy_scout": true`: lists the files a small clean-up may change, checks its limits, puts the files back when it is dropped | git remote (`start`: is the branch pushed?) | `<git dir>/tdd-team/tidy.json`; `drop` restores the listed files and keeps what it undid in `tidy-dropped.patch` beside it |
| `test-select` | test-writer, test-reviewer, implementer, refactorer, verifier | lists the tests a change touches and fills in `commands.test_targeted` (read-only) | none | nothing |
| `gate` | verifier; `gate tests`: test-writer, test-reviewer, implementer, refactorer | `gate tests` runs the tests the change touches, waits, and prints only what failed and why. The other modes run every check of a verify in one call (`targeted`, `full [--final]`, `final`, `mutation [files]`), sums them up, and waits for a run in the background (`wait`) | what the project's own commands do | `<git common dir>/tdd-team/gates/`, `evidence/<commit>.json`, `gate-log.jsonl` |
| `diff-coverage` | `gate`, verifier | coverage of the changed lines from an lcov report or an Xcode bundle, gated by `coverage_changed_min` (read-only) | none | nothing |
| `complexity` | verifier, implementer, refactorer, `unit`, `tdd-init`, you | lists the functions over `complexity_max` that the branch added or changed, or with `--all` every one; needs python3 (read-only) | none | nothing |
| `test-audit` | test-writer, test-reviewer, verifier, `tdd-init`, you | lists what in the tests is worth a look (UI tests, XCTest, duplicates, fixed waits, …) and, with `--times`, the slowest of a finished run; needs python3 (read-only) | none | nothing |
| `project-map` | analyst, campaign planner, test-reviewer, `unit`, `campaign`, you | the project's modules, or the files of one folder with what they declare; needs python3 (read-only) | none | the last maps, under the git directory |
| `code-audit` | `/tdd-team:*-review`, `project-review`, you | one quick scan: `mutation`, `architecture`, `concurrency` or `dead-code`; needs python3 (read-only) | none | nothing |
| `project-review` | `/tdd-team:project-review`, you | runs the settings, complexity, test and code scans in one go and names the review command each needs (read-only) | none | nothing |
| `code_scan.py`, `code_audit.py`, `code_props.py` | `complexity`, `test-audit`, `code-audit` | read the Swift, Dart and TypeScript source for them | none | nothing |
| `mutation-files` | `gate`, verifier, `unit` | lists the changed source files mutation testing covers, or with `--runs` the commands that cover them (on Swift only the mutants on changed lines), or the files named after it, whole (read-only) | none | nothing |
| `wait-result` | verifier, simulator-runner | waits for a test run that moved to the background to finish writing its bundle or output | none | nothing |
| `artifact` | verifier, simulator-runner (`add`), you (`clean`) | records the reports and bundles a run leaves, and removes only those once the branch's PR is merged | GitHub API (`gh pr view`, `clean` only) | `<git common dir>/tdd-team/artifacts.json`; `clean --yes` deletes the recorded files |
| `devices` | you (`clone`, `delete`, `clean`, `doctor --fix`); a campaign's conductor (`clean`); agents read (`list`, `destinations`, `destination`, `udid`, `doctor`) | one set of simulators per branch (`xcrun simctl create`), recorded and removed only by that record | GitHub API (`gh pr list`: which branches were merged) | simulators; `<git common dir>/tdd-team/devices.json` |
| `device-run` | agents that run tests, when `devices` is set; verifier, for mutation testing | runs `test`, `coverage`, `test_targeted`, a suite or `mutation` on the branch's simulators, within the computer's limit, one mutation job at a time (and one on `mutation_packages` or `mutation_mac`, which use no simulator) | none | a slot folder in `~/Library/Caches/tdd-team/device-slots` (macOS) or `$XDG_CACHE_HOME/tdd-team/device-slots` |
| `preflight` | a campaign's conductor | tries what the units will need (trust, git, GitHub, sandbox, names in `CLAUDE.md`, tools, disk, simulators, tests, coverage) and lists every gap with its fix | git remote and GitHub API (`git fetch`, `gh auth status`), and what the project's own commands reach | a probe branch and file, removed again |
| `campaign` | the conductor; a unit's session (`ready`, `may-push`, `approve`); planner reads (`check`, `status`, `doctor`) | the campaign record: units, their order, states and approvals, and the clean-up after a merge; `pull` brings the main checkout up to date (forward only, never over uncommitted work), `close-issue` closes an issue the approved plan calls done; `check` needs git 2.20+, `gh auth` and jq | GitHub API (`gh auth status`, `gh pr view`, `gh issue close`), git remote (`pull`) | `<git common dir>/tdd-team/campaigns/<id>/`; `pull` moves the main checkout; `clean` deletes the merged unit's branch and simulators, and the files it recorded in its worktree |
| `issue-ready` | `/tdd-team:ready`; issue-checker (`read`), campaign-planner (`list`) | says which open issues can be built as written, and puts the check's result on them: one marked section and the label `ready` or `needs-answer`; on your answer also closes an issue, or makes one for each part of a big one | git remote (`list`), GitHub API (`gh api graphql`, `gh issue edit`, `close`, `create`, `gh label create`) | `<git common dir>/tdd-team/ready/` |
| `unit` | a unit's session; the conductor (`decide`, `answer`, `status`); campaign-decider (`settle`); unit-checker (`checked`) | takes a unit in its worktree, its status, questions and answers, the check that its commit is finished, the move onto a default branch that went on before the full check (`catch-up`), and that of a stacked one (`restack`) | git remote (`start`, `catch-up`, `restack`), GitHub API (`settle`: `gh issue view`) | `<git common dir>/tdd-team/campaigns/<id>/<unit>/`, the unit's own branch |
| `daily` | `/tdd-team:daily`: you (`propose`, `allow`, `stop`, `status`), and the run itself | the run that works ready issues one by one: your standing yes, the next issue no open pull request is related to, what may be pushed, what is parked or kept back, when the run ends | git remote (`git fetch`), GitHub API (`gh pr list`, `gh pr view`, and what `issue-ready list` and `campaign` read) | `<git common dir>/tdd-team/daily/`; puts its own worktree on another branch, and sets uncommitted work of a parked issue aside in `git stash` |
| `install-commands` | you, optional | links the commands above into a folder inside your home folder (default `~/.local/bin`), `--uninstall` removes them | none | symlinks in that folder |

## Settings: shared, local and calculated

`.claude/paths.json` is shared and committed. It should hold nothing that is true on one computer only, so three kinds of values exist:

- **Typed values.** Your own names go under `values`, then `{name}` in any command: `"values": { "scheme": "MyApp" }` and `xcodebuild test -scheme {scheme} …`.
- **Calculated values.** `{tool:bun}` is where a program is installed on this computer (instead of `/opt/homebrew/bin/bun`), `{worktree}` the folder, `{branch}` and `{unit}` the branch (`feat/7-cart` and `feat-7-cart`). `campaign.max_simulators` and `campaign.max_parallel` accept `"auto"`: one simulator per 8 GiB of memory, and as many units as have room for their simulators.
- **Your computer's own values.** `.claude/paths.local.json` overlays the shared file and is never committed (`/tdd-team:init` makes git ignore it). It may set `devices`, `mutation_device`, `campaign`, `values`, `tools` (full paths, for a program that is not found), `check_limit`, and may raise `coverage_min`, `coverage_changed_min` or `mutation_min`. It cannot lower a gate, nor change a command, a folder or the release mode. A linked worktree uses the main checkout's local file.

```json
{
  "devices": ["iPhone Air"],
  "campaign": { "max_simulators": 4 },
  "tools": { "bun": "/Users/me/tools/bun" }
}
```

`"$TDD/scripts/settings" show` prints every final value and where it came from; `settings check` lists everything that does not resolve here, with its fix. A free shell command such as `$(which bun)` is refused on purpose: the guard must know the exact command before an agent runs it, and a repository you cloned could hide anything in one.

## Small clean-ups (`boy_scout`)

Off by default. With `"boy_scout": true` in `.claude/paths.json`, a run may also tidy a few older names, dead code and comments, only in files its branch already changed and that tests cover, at most 40 changed lines, without changing behaviour, in one commit of its own that you can revert alone. Everything else it notices stays a found item. What it does, what it never touches and what you will see in your pull request: [Small clean-ups in the repository README](../../README.md#small-clean-ups-the-boy-scout-rule).

## RED: every new test fails on its own assertion

A test proves something only once it has run and failed because the value was wrong. When a type is missing, a Swift or Dart test does not compile, and a TypeScript test cannot load its module: nothing runs, and a test that could never fail stays hidden until the code exists.

So when the plan has a new type, function or file, one implementer writes empty stubs from the architect's contracts while the test-writers write the tests. A stub has the exact signature and returns a plainly wrong value (a wrong object rather than `nil`, so that a test gets past its setup to its own check); it never crashes or throws. The first test run then shows each new test failing on its assertion, and test-reviewer approves nothing that did not run. After that the implementers replace the stubs with the real code. A change that only touches existing code needs no stubs.

`scripts/gate` prints `NOT BUILT` under a failed run when the compiler or the module loader stopped it, so a run without tests is not taken for a red one.

The agents hold this rule, not a hook: the script reports that nothing was built, and test-reviewer judges the reason of each failure.

## Targeted tests

Inner loops (RED, GREEN, fixes, refactoring) run only the tests the change touches; the full unit suite runs in the verifier's **Full verify** before you are asked to approve (and again if a merge or rebase changed the branch), and the UI tests once after that (see [Unit tests first](#unit-tests-first)).

- `scripts/test-select` maps changed files to tests: a changed test selects itself; a changed source file selects its same-name test (`cart.dart` → `cart_test.dart`, `cart.ts` → `cart.test.ts`, type `Cart` → `CartTests`) and every test that imports it (Dart, TypeScript) or names a type it declares (Swift). A source file nothing maps to is a `GAP`, which goes to test-writer; there is no silent "run everything" fallback. Swift Testing suites are found by what they hold (`@Suite`, or a type with a `@Test` in it), whatever their name; a `@Test` function outside any type is a `GAP`, because nothing can run it alone. In a package, a test's target is the folder after `Tests/`. A test file that is one `#if os(macOS)` block is not run on a simulator, where it holds no test: a suite with `platform=macOS` whose `paths` hold the file runs it, and without such a suite it is a `GAP`.
- `commands.test_targeted` is the command with a placeholder: `{tests}` alone becomes one word per test (`bun test {tests}`), with text around it the word repeats (`-only-testing:{tests}`), and `{tests:|}` joins the tests with `|` (`swift test --filter '{tests:|}'`; quote it, or the shell reads a pipe). Without it, agents run `commands.test`. Test ids may hold letters, digits and `_ . / -` only; the guard checks each one.
- An extra suite can be selected by paths: `"test_suites": { "shell": { "command": "zsh -f tools/run.zsh", "paths": ["tools/*"] } }`. The plain string form still works: test-select never picks it, the agents run it when it covers what they change, and Full verify always runs it. `"final": true` makes it wait for the end.
- Diff coverage: Full verify runs `scripts/diff-coverage --lcov <coverage_file>` (Flutter and Bun write `coverage/lcov.info`; Bun needs `--coverage-reporter=lcov`, as in the template) or `--xcresult <bundle>` (Swift). The changed lines must reach `coverage_changed_min` (the template sets 80; without it `coverage_min` applies). The overall `coverage_min` gate is unchanged.
- A folder can have a minimum of its own: `"coverage_mins": { "Packages/Core/Sources": 90 }`. Full verify prints `COVERAGE Packages/Core/Sources: 93.10%, minimum 90 (12 source files)` and fails below it. The figure comes from the run of `commands.test` (or `coverage`) alone, so that run must include the folder's tests and measure coverage; when its report has no file of the folder, the check is blocked rather than passed.
- A run that ran nothing is a failure. `xcodebuild` succeeds when a name in `-only-testing` or a test plan matches no test, for example a Swift Testing function without its `()`. So the gate reads from the result bundle how many tests there were, and whether each test, class and target the command names was among them. A class whose file has a `#if` may be meant for another platform: it is mentioned, not failed. A run in which every test was skipped passes, and says so.
- What passed on exactly the same files is not run again, whoever started it: when `gate tests` of an agent passed, the verify after it says `TESTS: passed on these files already`. A failure always runs again, except for the test-reviewer: on unchanged files `gate tests --kept` gives it the test-writer's run with its reasons.


### One gate

The verifier starts one command, `scripts/gate`, and the script does the rest: the quick checks first, every check even when an earlier one failed, mutation testing and the final suites only when everything before them passed. It reads the counts, coverage and mutation score itself and prints a summary of a few lines, with the shortest useful part of a failure below it.

- **On the same files a check that passed is not run again**, committed or not: a second verify after a stopped or blocked run costs only what is missing, and the full run after a commit only does what is left. Tests, suites and mutation testing are not repeated when only `docs` or `notes` files changed, unless a file is also in `src`, `test`, `deps`, `version` or a suite's `paths`; lint and format are.
- **A check runs only when it can say something new.** Unless you say otherwise, every check reads every file. `"affects"` in `.claude/paths.json` names files that only some tests read:

  ```json
  "affects": {
    "tools/validator/*": ["validator"],
    "MyApp/*": ["test", "mac", "ui"]
  }
  ```

  The names are `test` (coverage and diff coverage with it), `mutation` (a Swift, Dart or TypeScript file always counts for it) and those in `test_suites`; a suite's own `paths` count as well. Two things follow. When the default branch moved, a check runs again only if a file it reads changed, by you or by somebody else, whether or not the branch touches the same files. And a check none of the branch's files can affect is `not needed`: the summary says so, and the coverage is the last figure in the default branch's commits. A file that no entry names, a new one too, brings back the full check, and so does a last figure that is missing or under `coverage_min`. Lint and format always run on everything. List a folder only when you know that no other test reads it: a test that loads a file from there makes the entry wrong.
- **It keeps the proof.** `<git common dir>/tdd-team/evidence/<commit>.json` says which checks passed on which commit, and `evidence/trees/<tree>.json` the same for the files as they are, committed or not. `gates/<branch>/` holds the summaries and one log per check; the run report shows the time each check took.
- **Coverage** comes from `coverage_file` (lcov), from the Xcode result bundle of that very run (the files under `src` that are not under `test`, each counted once), or from the table the test runner prints. A figure it cannot read is `unknown`, never a guess.
- **Sandbox.** On a Mac the simulator runs leave the sandbox as they did before. Another command does only when your own `sandbox.excludedCommands` names it, for exactly that command.
- You can run it too: `"$TDD/scripts/gate" full`.

**Reports are checked.** When an agent ends without `STATUS: done`, `blocked` or `failed`, a hook sends it back once to say which. The verifier's `done` also has to match the gate: with a failed, missing or running gate, or another coverage figure, it is sent back, and after two tries it is logged as failed. Code a plan or a finding names is looked up too: see "Checked references" in the main README.

## Function complexity

A function may hold at most 8 decisions, counted as cyclomatic complexity: 1, plus one for each `if`, `guard`, `for`, `while`, `case`, `catch`, ternary, `&&` and `||`. Another limit for a project, in `.claude/paths.json`:

```json
"complexity_max": 10
```

- The verifier measures it with lint, on the functions the branch added or changed. One that is new, or more complex than on the default branch, fails the gate. An older one that was changed but got no worse passes and is listed as a found item, so turning this on never blocks work in old code.
- A `switch` that only looks a value up (each case one short statement, no decision inside) counts once, however many cases it has: a 60-case enum with a title per case is not a complex function. SwiftLint's `cyclomatic_complexity` counts each case, and leaves out ternaries, `&&`, `||` and computed properties, so its numbers can differ.
- A named function inside another counts on its own; an unnamed closure counts in the function around it. Code outside any function is not measured.
- `"$TDD/scripts/complexity" --all [folder]` lists every function over the limit. It reads the source directly: no build, and about a second for a whole app.

## Large projects

The more unrelated code a session holds, the more easily it mixes things up. Two things keep it small:

- **A project map.** In a project of 30 source files or more, the analyst, the architect and the campaign planner start with a map of its modules: how large each is, what it uses, and the types and functions other code relies on most. It is read from the source every time a file changed, never written by a model, so it cannot fall behind. `"$TDD/scripts/project-map"` prints it, and `project-map <folder>` lists the files of one folder with what each declares. It needs python3 and no build.
- **A size limit.** A plan that changes more than 15 production files goes back to the architect once, to be split into parts that each work and are merged by themselves. You choose: build the first part and file the rest as issues, or build it whole.

All of it can be set in `.claude/paths.json`; these are optional:

```json
"modules": ["App/Features/*", "Packages/*/Sources/*"],
"project_map": false,
"unit_max_files": 15
```

`modules` says which folders are modules; without it large folders are split into their subfolders until the map is detailed enough. `unit_max_files: 0` turns the limit off.

## Reviews of an existing project

Commands you type in a plain `claude` session, for code written before the team arrived. `/tdd-team:init` offers the ones that would find something. The reviews start with a scan that costs no model time, show you what they found, and work in batches of at most 10 files, one pull request each, only after your yes.

| Command | What it does |
|---|---|
| `/tdd-team:project-review` | start here: runs every quick scan in a few seconds, changes nothing, and says which of the others to run first |
| `/tdd-team:cyclomatic-complexity-review [folder]` | brings functions under `complexity_max`, worst first; pins down untested ones with tests before touching them |
| `/tdd-team:tests-review [folder]` | replaces UI tests with unit tests where a unit test can do the job, moves XCTest to Swift Testing, merges duplicates, speeds up slow tests and mutation runs, fixes names and places; no test goes before another one holds its checks |
| `/tdd-team:mutation-review [folder]` | mutates files no run has covered, at most 5 at a time, and adds tests for the mutants that survive |
| `/tdd-team:architecture-review [folder]` | moves code that breaks the layers back where it belongs |
| `/tdd-team:concurrency-review [folder]` | finds data races and unsafe shared state, removes switched-off checks, and moves Swift targets to Swift 6 |
| `/tdd-team:dead-code-review [folder]` | removes functions, types and stored properties nothing uses, with their tests |
| `/tdd-team:fix-build [scheme]` | builds, and fixes the errors until it passes |

The layers are `domain`, `data`, `presentation` and `core`, found by folder name. A project with its own layout describes it in `.claude/paths.json`; each layer may use only itself and the layers it names, and `without` lists modules it may not import:

```json
"layers": {
  "core": { "paths": ["Packages/Core/*"], "without": ["SwiftUI", "UIKit"] },
  "services": { "paths": ["App/Services/*"], "may_use": ["core"] },
  "features": { "paths": ["App/Features/*"], "may_use": ["services", "core"] }
}
```

Only `architecture-review` and `project-review` read it: it is no gate. The scans read names, not types, so what they list is a place to look at, never a verdict.

## Unit tests first

Behaviour is covered by unit tests. A UI test, one that launches the app or a browser, needs a reason a unit test cannot meet: navigation between screens, launch, system dialogs, gestures or window changes. test-writer writes the reason above the test, test-reviewer sends back a UI test without one, and reviewer-team's test-auditor asks the same of every PR. That judgement is the agents'; the scripts enforce when UI tests run.

| | Counts as a unit test | Goes in the final suite |
|---|---|---|
| Swift | Swift Testing, snapshot tests that render a view directly | XCUIAutomation tests, snapshots of the running app |
| Flutter | unit and widget tests, goldens | `integration_test/` |
| TypeScript | `bun test` | browser tests (Playwright, …) |

New Swift tests use Swift Testing. XCTest remains for performance tests, Objective-C tests and, on Xcode older than 27.3, UI tests. Existing XCTest files are left alone until you ask to convert them ([`/tdd-team:tests-review`](#reviews-of-an-existing-project) does).

UI tests get a suite marked `"final": true`, whose `paths` say which tests are its own:

```json
"commands": {
  "test": "xcodebuild test -scheme MyApp {destinations} -enableCodeCoverage YES -derivedDataPath build/DerivedData -skip-testing:MyAppUITests -quiet",
  "test_suites": {
    "ui": { "command": "xcodebuild test -scheme MyApp {destinations} -derivedDataPath build/DerivedData -only-testing:MyAppUITests -quiet", "paths": ["MyAppUITests/*"], "final": true }
  }
}
```

- The verifier runs a final suite whole, once, after everything else has passed, on the last commit before approval, and again only when that commit changes. The guard refuses it to every other agent.
- While the work goes on, only a UI test the branch itself changed runs, and only when its own files changed since its last run: after a pass it waits for the final suite, after a failure it runs again once nothing else fails: test-select lists it as `FINAL_TEST` with a `FINAL_COMMAND`. A changed source file never selects a UI test, and a UI test closes no `GAP`.
- Another runner, such as Playwright, needs its own targeted form in the suite: `"e2e": { "command": "bunx playwright test", "test_targeted": "bunx playwright test {tests}", "paths": ["e2e/*"], "final": true }`. Name those files so that `bun test` does not pick them up (`menu.e2e.ts`, with Playwright's `testMatch` set to it). Swift always uses `commands.test_targeted`.
- Coverage comes from `commands.test` alone, so UI tests no longer count towards `coverage_min`. If the figure drops below it, the missing unit tests are the fix.
- Mutation testing runs its own test command for every mutant: keep UI tests out of it too (Muter: `-skip-testing:MyAppUITests` in `muter.conf.yml`, or a test plan without them).
- Preflight does not try a final suite; it says so in a `NOTE`.

`/tdd-team:init` writes the suite when the project has a UI test folder. In a project set up before, it only points out UI tests that no final suite holds, or that the main command still runs: moving them is your call.

## Simulator pool

Two branches testing on the same simulator at once fail in confusing ways. List the simulators a project tests on in `paths.json`, and put `{destinations}` (`{destination}` for the first one only, `{device:<name>}` for one udid) in the commands instead of a fixed `-destination`:

```json
"devices": ["iPhone 16,OS=26.0", "iPad Pro 13-inch (M4)"],
"campaign": { "max_simulators": 4 },
"commands": {
  "test": "xcodebuild test -scheme MyApp {destinations} -enableCodeCoverage YES -derivedDataPath build/DerivedData -quiet",
  "test_targeted": "xcodebuild test -scheme MyApp {destinations} -derivedDataPath build/DerivedData -only-testing:{tests} -quiet"
}
```

- `"$TDD/scripts/devices" clone` (on the branch) makes a new simulator of each listed device for that branch, same model and iOS version, named `tdd-team <branch> <device>`. In a linked worktree `device-run` does it on the first run. Nothing is copied, so a simulator you have open is never shut down. Those of a branch that is merged or gone are deleted when the next branch gets its own; `devices clean` does it at once, `devices delete` for one branch. A branch open in a worktree is never touched. `devices doctor` reports missing base devices, records of clones that are gone, clones of merged branches, `tdd-team` clones nobody recorded, and the copies Xcode left behind from test runs that were cut off (it never deletes any).
- With a `devices` list, agents run tests only as `scripts/device-run test | coverage | test_targeted <ids> | suite:<name> [<ids>]`. A suite with test ids runs its own command with only those tests, also ones it skips. It fills in the branch's simulators (the listed devices by name when the branch has none), waits for its turn, runs the command without a shell, and shuts down only the branch's own simulators afterwards. The limit, `campaign.max_simulators` (else one per 8 GiB of memory), counts simulators: two worktrees testing on two devices each use 4, and the ones you have open count too. A run always goes ahead when no other one is going, even above the limit.
- `"mutation_device": "iPhone 17"` picks the simulator Muter runs on, written as in `devices`; without it, Muter uses the branch's first simulator. A device of the list shares the branch's simulator with the tests. Any other device gets a simulator of its own for the branch, made on the first mutation run and used by nothing else. If the device is not installed, preflight and the run say so; they never fall back to another one. It goes in `paths.json` for everyone or in `paths.local.json` for one computer, and needs a `devices` list. It only changes runs that use a simulator.
- `"mutation": false` turns mutation testing off for the project ([more](../../README.md#mutation-testing)).
- `"mutation_packages": ["Packages/Core"]` mutates the files of those Swift packages with `swift test` in the package, on the Mac, without a simulator: one mutant then costs that package's tests instead of the whole app's. See [Mutation testing](../../README.md#mutation-testing) in the main README.
- `"mutation_mac": ["MyApp/Services"]` mutates those app files with the app's own tests on the Mac, configured in `muter.mac.conf.yml`, without a simulator. The run is refused unless that file gives the app a name and entitlements of its own, so that it cannot open your data. See the same section.
- **Other platforms.** A suite may be a build: `"test_suites": { "visionos": { "command": "xcodebuild build -scheme MyApp -destination 'generic/platform=visionOS Simulator' -derivedDataPath build/DerivedData -quiet", "paths": ["MyApp/Platform/*"] } }`. Every Full verify then compiles that platform, and a targeted verify does when a file of `paths` changed. Without it no check compiles code that is only built there.
- **Reference images of Mac tests.** The app that hosts them is sandboxed, so new images land in the app's folder instead of the project. Name that folder, `"snapshot_output": ["~/Library/Containers/com.example.MyApp/Data/tmp/Snapshots"]`, and test-writer brings them in one by one with `take-reference`: only a real PNG, only from there, only newer than the last test run began, only into a `__Snapshots__` folder of the tests. test-reviewer opens each one, and your approval lists them. macOS may ask once whether the terminal or the app may read another app's data.
- On a Swift project `device-run` runs `xcodebuild test`, `xcodebuild build` and `muter run`, and nothing else. The guard refuses `xcodebuild` run directly, except for simulator-runner's own targeted runs, and test-select prints the device-run form as its `COMMAND:`.
- Agents may read the pool (`devices list`, `destinations`, `destination`, `udid`, `doctor`); creating and deleting them is yours, `device-run`'s (a worktree's set, the first time) and the campaign's (its clean-up, and `devices clean`).

## Issues ready to build

A question that comes up during the work stops it until you are back. `/tdd-team:ready` asks it before. In a plain session on your computer, on an up-to-date default branch: `/tdd-team:ready` for every open issue, or `/tdd-team:ready 12 13`.

1. **Check.** `issue-checker` reads each issue against the code, the docs and earlier decisions: is the problem still there, is the expected result clear, can a test tell when it is done, does it reverse something decided before, is it one pull request? What the docs, the code or your own words settle is not asked; the script looks each quote up.
2. **Ask.** You get all the questions in one message, each with its options and a recommendation: "12:q1 b, the rest as recommended" answers them. A choice may come with something besides: "12:q1 b, and keep the old name".
3. **Complete.** Your answers and the acceptance criteria go on the issue in one marked section below your own text, which stays as it was. The issue is labelled `ready` once nothing is open, `needs-answer` until then, so you can stop and go on later with `/tdd-team:ready questions`.

An issue that is done already, or too big for one pull request, comes as a question too: your yes closes it, or makes one issue for each part. An answer that means "close it" closes it as well. One that means "after #203" leaves the issue waiting (`waits`) until that one is closed, and then it is checked again; the list says when nobody works on #203. An issue that changes `CLAUDE.md`, `.claude/` or `.github/` is never ready (`by-hand`), since no agent may write there: do it yourself, or in a plain session. An issue with an open pull request or in a campaign is left alone.

**Ready ends by itself** when the title, the text, the section or one of the files the issue is about changes, when somebody who can write to the repository comments, or when you take the label off. `scripts/issue-ready list` says which issues are ready and why the others are not; with `--json` for other tools. The label alone proves nothing: go by `list`.

**Only your answers count.** The guard compares them with what you wrote in that session after the question, as for a campaign. Comments by people who cannot write to the repository are left out. An issue opened by one of them is ready only after you took it on, and edited by them afterwards it is not ready any more.

**Security problems stay out.** Nothing is written to such an issue, not even a label; they belong in a private advisory. Issues labelled `security` are skipped.

A campaign takes what such a section settles as settled. It does not need it: issues that were never checked can still be planned.

## Campaigns

A campaign works several issues at once: one unit, one worktree, one branch, one simulator set and one session each. You approve the plan, answer what only you can, approve each push, and merge. In a Claude Code session on your computer, in a worktree of its own, say `/tdd-team:campaign 12 13 14` (or a label, or "all open issues").

1. **Plan.** campaign-planner reads the issues, groups related ones into units and compares the files each will change. Units that share no file start at once. A unit that shares one **waits** (`--after`) until the other is merged. A unit that only needs another's code **stacks** (`--stack`): it starts from that unit's finished commits. The record refuses two units with a shared file that are not in order. You see the plan and the open decisions, and say yes once.
2. **Preflight.** `scripts/preflight` tries everything the units will need and lists every gap at once, each with its fix. Nothing starts until the list is empty.
3. **Start.** The conductor starts one session per unit, up to `campaign.max_parallel`, each in a worktree the Claude app makes. Outside the app it prints one `claude --bg --worktree` command per unit for you to run. The unit's session takes its unit (`unit start`), which puts the worktree on the unit's branch, and then acts as its orchestrator.
4. **Watch.** Units report through files (below). A question goes to `campaign-decider` first ([below](#what-the-campaign-answers-itself)). What no source settles reaches you in the conductor's session, and your reply goes back to the unit, word for word. A session that stops without saying how its unit stands is told to once, then the unit is `blocked`: stopped without a result.
5. **Check and approve.** `unit-checker` reads a finished unit's diff against its issues first: what is missing or extra, weaker tests, answers not followed, the pull request's text. What is wrong goes back to the unit, twice at most; then you see it. The record takes no approval for a commit nobody checked. After that the unit waits with its summary, the check's result, and every answer the campaign gave. You say yes in the campaign's conversation, and that same session then files the found items, pushes and opens the pull request, through issue-filer and git-publisher. The guard lets them touch only a unit whose approval is on record, at the exact commit you approved. A yes in one session never publishes from another: Claude Code's auto mode may refuse that, and a rule such as "never push without my approval in this session" forbids it. A stacked unit is approved only after the one under it is merged and its own commits have moved onto the default branch (`unit restack`) and passed again; it is never rewritten once pushed.
6. **Clean up.** You merge. `campaign clean` removes the files the unit recorded in its worktree, its simulators and its branch, without waking the unit's session (where the plugin cannot leave the Bash sandbox, that session removes its own files first). Nothing goes when work is uncommitted, or when the branch has a commit GitHub did not merge; a squash merge counts. The worktree itself is the app's: after you archive the session, the app keeps the folder for a later session, build files included, and you can free it under Settings, Storage.

`campaign list` names every campaign on record with its units, their states and files. `campaign status <id>` prints one row per unit with its issue, branch, state, order and PR, and each unit's own status below. `campaign doctor <id>` lists what needs attention. To give a campaign up, tell its session which units nobody goes on with: it sets them `stopped` and runs `campaign close`, which frees the issues and leaves every branch.

**What stays manual:** the first folder-trust prompt, adding the folder in the app, macOS permission prompts, a permission prompt inside a session, the merges, and a computer that is awake with the app open.

### The daily campaign: ready issues without you

`/tdd-team:daily` works the issues marked ready one after the other in a single session, each up to its opened pull request, and asks nothing on the way. You merge on GitHub while it goes on. It needs [issues that are ready](#issues-ready-to-build).

**Switch it on** in a session of your own: `/tdd-team:daily`. It asks how much one run may do and when it runs, and shows the limits. Only then you type one sentence, for example: "Run the daily campaign here: push each checked branch and open its pull request without asking me, for 30 days." That is your standing yes. The guard takes it only from what you typed in that session, never from a card, a scheduled prompt or another session. `/tdd-team:daily stop` takes it back at once; `/tdd-team:daily status` shows what it did and what waits for you.

**Schedule it** as a task of the Claude app with the prompt `Use the tdd-team:daily skill: run`. On the task's page, Edit, only you can set two things it needs: **Worktree** on (in the main checkout it refuses to start) and the permission mode **Auto** (otherwise it waits at the first permission prompt). It runs only while the computer is awake and the app is open.

**Rules that say "never push"** in your `CLAUDE.md` files still hold for its agents. When you want the run to push, add the exception there yourself; the setup names the lines and never edits them.

| The issue | What happens |
| --- | --- |
| is ready, and no open pull request touches the files it is about | worked, checked by `unit-checker`, pushed, pull request opened |
| is about a file or folder an open pull request changes, or names no file while one is open | waits for your merge |
| is finished, but conflicts with an open pull request after all (`git merge-tree`) | kept back, not pushed; finished again and pushed once that one is merged |
| has a question that neither it, the code, the docs nor your rules settle | parked with the question. Comment the answer on the issue and run `/tdd-team:ready <n>`; the next run takes it again |
| fails its checks, or the unit check three times | parked with the reason, its work kept on its branch |
| waits for another issue, or changes a file no agent may write (`CLAUDE.md`, `.claude/`, `.github/`) | not taken, and listed at the end |
| is about security | never taken |

Merges are noticed before every issue, so what they free is taken in the same run. An issue whose files a merge changed is read again by `issue-checker` first. **The run ends** when no ready issue is left, when all of them wait for an open pull request, or at a limit. A run that took the most issues for one run has not failed: it says how many more are ready, and the next one goes on with them. To take more at once, run `/tdd-team:daily` again with the number you want and type the sentence again. A merge after that is seen by the next scheduled run: schedule it every few hours rather than once a day.

| Limit | Default | Option of `daily propose` |
| --- | --- | --- |
| issues in one run, which keeps its session short and cheap | 5 | `--issues` (0 = none) |
| its pull requests open at once | 5 | `--prs` (0 = none) |
| failures in a row, questions not counted | 2 | `--failures` |
| days until the yes ends | 30 | `--days` |

It files the problems it found as issues, without the label `ready`, so it never makes work for itself. It never merges, forces a push or pushes the default branch. Reference images it made are listed in the pull request: look at them before you merge. With `"release": "branch"` every pull request writes the version and the release notes, so some will be kept back until another is merged; `"release": "ci"` avoids that.

### What the campaign answers itself

Most questions have an answer in the project already. `campaign-decider` looks for it, and answers only from one of three sources, which it has to quote: the unit's own issue, a line of the code or docs on the default branch, or a rule of yours. `unit settle` looks the quoted words up at that place and refuses what is not there. A question about images, devices, security, coverage, cost or settings is always yours, and so is every question of a security unit.

Such an answer is recorded as the campaign agent's, never as your words. You see it in one line when it is given, and again in the list before each push. Say what you want instead at any time before the push: while the unit works, your words replace the answer; afterwards it is a change, and the unit goes back to work.

Your standing rules save the questions you always answer the same way. They go in `.claude/paths.json`, or in `.claude/paths.local.json` for you alone (that list then replaces the shared one):

```json
"campaign": {
  "answers": "agent",
  "rules": ["Fix a small flaw in a file the unit already changes, do not file it as an issue."]
}
```

`"answers": "person"` sends you every question, as before 3.21.0.

**Commands a unit asks for.** The campaign never runs a command because a unit prints it. It has a short fixed list: reference images are deleted or taken by the unit's own test-writer (`drop-file`, `take-reference`), the main checkout is moved forward (`campaign pull`), the plugin's own simulators of finished branches are deleted (`devices clean`), and issues your approved plan calls done are closed (`campaign close-issue`). Everything else is shown to you: Xcode's own simulator copies, old worktrees, uploads.

### What a unit writes

In `<git common dir>/tdd-team/campaigns/<id>/<unit>/`, one JSON file each, always written whole:

| File | Written by | Holds |
| --- | --- | --- |
| `status.json` | the unit; the guard, when it stops an agent for a repeated refusal | `state` (`running`, `waiting` for an answer or another unit's merge, `blocked`, `ready`), `step`, `reason`, `commit`, `updated_at`; after a refusal also `command`, `rule`, `fix` |
| `questions/q1.json` | the unit; the conductor, for what you settled with the plan | `question`, `why`, `options` (`key`, `label`), `recommended`, `commit`, `asked_at` |
| `answers/q1.json` | the session you reply in | `words` (exactly yours, they win over `choice`), `choice`, `source` (a link), `question_sha256`; written once, and replaced only when you overrule an answer of the campaign agent (`"by": "agent"`, with `source` and `quote`), which then moves to `overruled/` |
| `checks/<commit>.json` | unit-checker | `result` (`passed`, `problems`) and `words`, once for each commit |
| `approval.json` | the session you reply in | `commit`, `found`, `words`, `source`, `approved_at`; void once the unit goes back to work |
| `evidence/<commit>.json` | copied by `campaign ready` | each gate's result, command, time and figure; for mutation testing also the files covered, the mutants of each run and why a run failed |

**Finished is checked.** `campaign ready` accepts a commit only when it exists beyond the default branch, everything is committed, no question is open, and coverage (or `test`), every suite, lint, `format_check` and diff coverage passed on that exact commit. The passes are written by the script that ran the checks ([the gate](#one-gate)), not by what an agent says. The gate holds overall coverage and the mutation score against their limits; `campaign ready` does not judge them again.

**A check that hangs is stopped.** A check may take twice as long as its longest run that passed in this repository, and at least 30 minutes; one that never passed here gets two hours. Time in which the computer sleeps, or a run waits for its simulator, does not count. Then it is stopped with everything it started and the verify ends `blocked`, saying so. The usual cause is a question on the computer's screen. Another limit, in minutes, for every check, in `.claude/paths.json` or for one computer in `.claude/paths.local.json`: `"check_limit": 90`.

**Mutation testing has to have run.** When `commands.mutation` is set and the branch changed source files, a recorded run on that commit must cover each of them. Any score will do (`mutation_min` stays the verifier's gate), and so does a run that found nothing to change in the files. When the tool is missing or could not start, the unit is `blocked` with the tool's own error and the two ways on: make the command work and verify the same commit again, or take `mutation` out of `paths.json` on the default branch. `preflight` reports a missing tool before the campaign starts where it can tell. Without `commands.mutation`, or when only tests, docs or resources changed, nothing is asked.

**Answers in your name and approvals are yours.** The guard refuses both from any agent, and compares the words with what you wrote in that session after the question was asked or the commit was finished. A message another session passed on, a tool's output or a summary of the conversation does not count. A session that took a unit with `unit start` writes no code itself and runs only the reporting commands; another session you open in that worktree is not limited.

Security units (`--security`, from a GitHub security advisory) work in the advisory's temporary private fork. Their branch and unit names are neutral, `state.md` shows `security` instead of the advisory id, and they are never published through a pull request on the public repository: you finish them in the advisory.

Keys in `.claude/paths.json` (all optional):

| Key | Default | What it does |
| --- | --- | --- |
| `campaign.max_parallel` | 3 | units running at once (`"auto"`: as many as have room for their simulators) |
| `campaign.max_simulators` (older name: `max_devices_running`) | `"auto"`: one per 8 GiB of memory | test runs on simulators at once, across every worktree |
| `campaign.answers` | `"agent"` | `"person"`: every question comes to you |
| `campaign.rules` | none | your standing rules, one sentence each, which may settle a question |

**What a new worktree lacks.** It has only what git tracks: no `node_modules`, no resolved Swift packages. The sandbox lets no command write a repository's `.git/hooks` or `.git/config`, so Swift Package Manager cannot clone a package there either. List what the tests need in `paths.json`, as paths or globs:

```json
"worktree_copy": [
  "tools/web/node_modules",
  "Packages/*/.build/checkouts", "Packages/*/.build/repositories", "Packages/*/.build/workspace-state.json"
]
```

The guard hook copies them from the main checkout before `unit start` and `preflight`, outside the sandbox. It copies only files git ignores, replaces nothing, never touches `.claude`, and installs or runs nothing. So keep the main checkout installed and its packages resolved. A unit that itself adds or updates a package cannot fetch it in the sandbox: resolve it for that unit yourself. For small files such as `.env.local`, a `.worktreeinclude` file, which Claude Code reads when it makes a worktree, does as well; it leaves out folders that are git repositories themselves, as Swift packages are.

**A suite the sandbox stops.** Some tests need what no sandbox setting opens, for example image snapshots of SwiftUI views, which are drawn with the graphics chip. Add that suite's exact command, without a wildcard, to `sandbox.excludedCommands` in `.claude/settings.local.json`: only that command then runs outside. `preflight` runs every other suite and names this one as not run.

Needs git 2.20 or later, `gh` logged in and `jq`; `campaign check` says what is missing. Nothing is merged, force-pushed or pushed without your yes, and nothing touches the default branch.

## Cleanup after merge

Result bundles, coverage reports and screenshots pile up in `build/` and `coverage/`. The verifier and simulator-runner record what they leave with `scripts/artifact add`, in `<git common dir>/tdd-team/artifacts.json` (shared by every worktree). After a merge:

```bash
"$TDD/scripts/artifact" list            # what is recorded, per branch
"$TDD/scripts/artifact" clean           # dry run: what would go for each merged branch, and the space freed
"$TDD/scripts/artifact" clean --yes     # remove it
```

Only recorded paths are removed, only for branches whose pull request `gh` reports as MERGED, and only while they are still untracked and inside their worktree. A mutation run removes its own project copies; one that was interrupted leaves them recorded, for `clean`. No agent may run `clean`.

Agents also run the project's own commands from `.claude/paths.json` (tests, lint, format, coverage, mutation) and `git`/`gh`, inside Claude Code's Bash sandbox; the guard limits each agent to its own.

**Hosts.** `plugin.json` declares `github.com` and `api.github.com` (git and `gh`), plus `formulae.brew.sh` and `ghcr.io` for the optional muter install. The declaration is informational: it neither allows nor blocks anything. **GitHub Enterprise:** the manifest cannot name a host that varies per user, so it keeps github.com. Log `gh` in to your host (`gh auth login --hostname ghe.example.com`) and set `GH_HOST` when you run `/tdd-team:init`: init then adds that host to the sandbox's `allowedDomains`, and every script reaches GitHub only through `git` and `gh`, which follow your remote and `GH_HOST`.
