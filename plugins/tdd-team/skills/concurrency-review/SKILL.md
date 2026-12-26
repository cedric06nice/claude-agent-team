---
name: concurrency-review
description: Find data races, unsafe shared state and switched-off checks in an existing project, and move Swift projects to the Swift 6 language mode one target at a time. Swift first, also Flutter and TypeScript. Run it with /tdd-team:concurrency-review [folder or file].
argument-hint: "[folder or file]"
disable-model-invocation: true
---

Make shared state safe in: $ARGUMENTS (empty → the whole project).

Run this in a plain `claude` session, not under `claude --agent orchestrator` (`tdd`): that session may not run commands. You plan and check; the tdd-team agents do the work.

## 1. Look
`"${CLAUDE_PLUGIN_ROOT}/scripts/code-audit" concurrency $ARGUMENTS` (code_audit.py beside it explains each word). No `.claude/paths.json` → tell me to run `/tdd-team:init` first, and stop. `AUDIT: nothing found` → say so and stop. An `UNREAD` file was not scanned: name it.
The scan sees patterns, not races. Open each line it names, only there, and drop the safe ones: a `SHARED` value set once at launch, a lock that guards an `@unchecked Sendable` class and says so in a comment, a test seam. In TypeScript and Dart, look at the functions around each line for a value read before an `await` and written after it: that is the race those languages still have.

## 2. Show me the plan
One table: place, what can go wrong in one sentence (who writes while who reads), the fix, how sure you are. Then batches of **at most 10 files**, one pull request each, in this order:
1. **Races you can explain.** State owned by an actor or `@MainActor`; a value type passed instead of a shared object; the read and the write in one step without an `await` between.
2. **Checks switched off** (`UNCHECKED`, `UNSAFE`, `PRECONCURRENCY`): a real `Sendable` type instead. What has to stay gets a comment that says why it is safe.
3. **`QUEUE`, `DETACHED`, `FOREACH`:** async functions, task groups, `for` with `await`.
4. **Swift 6 mode** (`MODE`), one target at a time, the ones others depend on first. In a `Package.swift` the refactorer makes the change. In an Xcode project I do: give me the target and the setting (`SWIFT_VERSION` = 6.0), wait until I say it is set, then build and work through the errors.
Wait for my yes. The tree must be clean first.

## 3. Work the batch
1. `tdd-team:branch-preparer`: branch `fix/concurrency-<area>` from the default branch (`refactor/…` when no behaviour was wrong).
2. A race → `tdd-team:test-writer` first: a test that fails because of it, with the order of events controlled by the test, never by sleeping. If no reliable test can show it, say so in the plan and pin down the correct behaviour instead (brief starting with `TESTS REVIEW`).
3. `tdd-team:implementer` for a race, `tdd-team:refactorer` for the rest.
4. `tdd-team:verifier`, targeted, then `tdd-team:code-reviewer` on the changed files: "check actor isolation, work moved onto the main actor, and state that can change across an await". At most 3 rounds, then ask me.

## 4. Finish
Steps 8b to 12 of `${CLAUDE_PLUGIN_ROOT}/agents/orchestrator.md` (Full verify, commit, integrate, final suites, my approval, publish). Commit type `🐛 fix` for a race, `♻️ refactor` for the rest. Nothing is pushed without my yes.
Close with: what could go wrong before and cannot now, what is left and why, the targets still below Swift 6, and whether to go on.

## Rules
- Never silence the compiler: no new `@unchecked Sendable`, `nonisolated(unsafe)` or `@preconcurrency` without my yes to that line.
- Never move slow work onto the main actor to make an error go away.
