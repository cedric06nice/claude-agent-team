---
name: tests-review
description: Review all the tests of an existing project and put them in order - well organised, clearly named, no duplicates, quick to run and quick to mutate, unit tests instead of UI tests, Swift Testing instead of XCTest. Swift, Flutter and TypeScript. Run it with /tdd-team:tests-review [folder or file].
argument-hint: "[folder or file]"
disable-model-invocation: true
---

Review the tests in: $ARGUMENTS (empty → the whole project).

Run this in a plain `claude` session, not under `claude --agent orchestrator` (`tdd`): that session may not run commands. You plan and check; the tdd-team agents do the work. Open a test file only when a finding needs it.

## 1. Look, without running anything
`"${CLAUDE_PLUGIN_ROOT}/scripts/test-audit" $ARGUMENTS` (its header explains each word). No `.claude/paths.json` → tell me to run `/tdd-team:init` first, and stop. Then:
- **Organised:** each test file sits where its source file does (same feature and layer) and is named after it. Compare the two file lists only.
- **Quick to run:** the slowest tests of the last run: `"${CLAUDE_PLUGIN_ROOT}/scripts/test-audit" --times <file>`, with the newest finished `.xcresult` (Swift), or the report of one run of `commands.test` with the reporter the script's header names. Many tests with nearly the same long time ran in parallel and waited for one another: look for the one that holds them up, not at each.
- **Quick to mutate** (`commands.mutation` set, and no `"mutation": false`): every mutant pays for the whole test command. Check that `muter.conf.yml` and `stryker.config.json` leave out UI and snapshot tests, that Swift packages are in `mutation_packages`, and that app logic that also builds for macOS is in `mutation_mac` (see "Mutation testing" in the plugin repository's README).

## 2. Show me the plan
One table: finding, count, what you would do, worth it or not. The audit names places to look: drop the ones that are fine (a decoding test whose `try` is the check, the same test in two packages on purpose). Then batches of **at most 10 files**, one pull request each, in this order:
1. **UI tests that a unit test can replace.** UI tests stay only for navigation between screens, launch, system dialogs, gestures and window changes, with a `// UI test: <reason>` comment above. For each other one: what it checks, and the unit tests that will check it.
2. **XCTest → Swift Testing** (Swift). XCTest stays for performance tests, Objective-C tests, and UI tests on Xcode older than 27.3.
3. **Duplicates:** `SAME` → keep one. `ALIKE` → one parameterised test (`@Test(arguments:)`, a loop over a table).
4. **Slow tests and fixed waits:** inject the clock, wait for the event, build the fixture once.
5. **Names, places, tests that check nothing, tests switched off.**
Settings to change (`paths.json`, `muter.conf.yml`) come as exact lines, apart. Wait for my yes to the first batch and to each setting. The tree must be clean first.

## 3. Work the batch
1. `tdd-team:branch-preparer`: branch `test/review-<area>` from the default branch. Then `tdd-team:verifier`, mode `full`. Note the coverage and the number of tests; anything red → stop and tell me.
2. `tdd-team:test-writer`, brief starting with `TESTS REVIEW`: the findings of its files, and by name each test to replace, merge, convert or delete. At most 3 at once, never two on one file. The new test comes first and passes; only then the old one goes.
3. `tdd-team:test-reviewer`, brief starting with `TESTS REVIEW`: does every check of a removed test live on? A gap goes back, at most 2 rounds, then ask me.
4. `tdd-team:verifier`, targeted.
5. Code that cannot be unit-tested as it stands (logic inside a view, a clock read directly): list it with the smallest change that would open it up. Only on my yes, `tdd-team:refactorer` makes it, behaviour unchanged; otherwise the UI test stays.
6. New files are not in the Xcode target (projects without synchronised folders): tell me which file to add to which target.

## 4. Finish
Steps 8b to 12 of `${CLAUDE_PLUGIN_ROOT}/agents/orchestrator.md` (Full verify, commit, integrate, final suites, my approval, publish). Commit type `✅ test`. Nothing is pushed without my yes. Coverage from `commands.test` may not end below where it started.
Close with a before and after: tests, UI tests, XCTest cases, run time, coverage; what was left and why; and whether to go on with the next batch.

## Rules
- Never delete a test because it fails, is slow or is in the way: only when another test, named, holds its checks.
- Never change what the app does. A bug a test uncovers is reported, not fixed here.
- Never lower a coverage or mutation gate.
