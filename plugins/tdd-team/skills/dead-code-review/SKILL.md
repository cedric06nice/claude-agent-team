---
name: dead-code-review
description: Find functions and types of an existing project that nothing uses, and remove them safely with their tests. Swift, Flutter and TypeScript. Run it with /tdd-team:dead-code-review [folder or file].
argument-hint: "[folder or file]"
disable-model-invocation: true
---

Remove code nothing uses in: $ARGUMENTS (empty → the whole project).

Run this in a plain `claude` session, not under `claude --agent orchestrator` (`tdd`): that session may not run commands. You plan and check; the tdd-team agents do the work.

## 1. Look
`"${CLAUDE_PLUGIN_ROOT}/scripts/code-audit" dead-code $ARGUMENTS`. No `.claude/paths.json` → tell me to run `/tdd-team:init` first, and stop. `AUDIT: nothing found` → say so and stop. An `UNREAD` file was not scanned: name it.
It goes by name, so a name used anywhere counts as used: it misses some dead code, and removing one round can uncover the next. It does not look at variables.

## 2. Check each one
- `DEAD`: search the whole repository for the name, configuration, scripts and documents too. In a library or a package others use, a public name is never dead for that reason alone: ask me.
- `TESTONLY`: only tests use it. Either the feature is gone, and its tests go with it, or it is a hook the tests need (`waitUntilIdle`, a counter): that stays.
- `MAYBE`: a protocol, a framework or a macro may call it (`makeUIView`, `placeSubviews`). Drop it from the list unless you can name the protocol and it does not ask for it.
- Written lately (`git log -1 --format=%ar -- <file>`) and not used yet: it may belong to work under way. Ask me.

Show me one table: name, place, why it is dead, what goes with it. Propose one batch of **at most 10 files**, one pull request. Wait for my yes. The tree must be clean first.

## 3. Work the batch
1. `tdd-team:branch-preparer`: branch `refactor/dead-code-<area>` from the default branch.
2. Tests of the removed code only → `tdd-team:test-writer`, brief starting with `TESTS REVIEW`, naming each test to delete: the code it checks goes too, so no test replaces it.
3. `tdd-team:refactorer`: the exact names to remove, nothing else.
4. `tdd-team:verifier`, targeted. An error that names a removed thing means it was not dead: put it back, never work around it.
5. Scan again: what this round uncovered joins the batch only while it stays within 10 files.

## 4. Finish
Steps 8b to 12 of `${CLAUDE_PLUGIN_ROOT}/agents/orchestrator.md` (Full verify, commit, integrate, final suites, my approval, publish). Commit type `🔥 refactor`. Nothing is pushed without my yes.
Close with: names and lines removed, what was kept and why, and whether to go on with the next batch.

## Rules
- Removing only: no renaming, no tidying of what stays.
- Coverage may move because lines are gone. Never lower a gate for it: ask me.
