---
name: cyclomatic-complexity-review
description: Bring the existing functions of a project under its cyclomatic complexity limit (complexity_max in .claude/paths.json, 8 by default), without changing what they do. Swift, Flutter and TypeScript. Run it with /tdd-team:cyclomatic-complexity-review [folder or file].
argument-hint: "[folder or file]"
disable-model-invocation: true
---

Bring functions under the complexity limit in: $ARGUMENTS (empty → the whole project).

Run this in a plain `claude` session, not under `claude --agent orchestrator` (`tdd`): that session may not run commands. You plan and check; the tdd-team agents do the work, so read lists, not source files.

## 1. Measure
`"${CLAUDE_PLUGIN_ROOT}/scripts/complexity" --all $ARGUMENTS` lists every function over the limit, the worst first.
- No `.claude/paths.json` → tell me to run `/tdd-team:init` first, and stop.
- `COMPLEXITY: passed` → say so and stop.
- `not measured: <file>` → name the file in your summary; the rest still counts.

## 2. Agree on the batch
Show me the count, the ten worst and how many files they are in. Propose one batch: the worst functions, in **at most 10 files**, one pull request. Wait for my yes. The tree must be clean first.

## 3. Work the batch
1. `tdd-team:branch-preparer`: branch `refactor/complexity-<area>` from the default branch.
2. **Tests first.** For each listed function, find the tests that reach it: `grep` under `test` for its own name and, for a private one, for its type and the public function that calls it, because a private function is tested through its callers and its name then stands in no test. Compare its branches with what those tests check. Only branches nothing checks → `tdd-team:test-writer`, brief starting with `TESTS REVIEW`, naming those branches and nothing else: pin down what they do today. They must pass before anything is changed. Everything checked already → no test-writer.
3. `tdd-team:refactorer`, one per group of files that belong together, at most 3 at once and never two on one file. Its brief: the `OVER` lines of its files, and "simplify each as step 5 of your instructions says".
4. `tdd-team:verifier`, targeted. A failure goes back to the refactorer, at most 3 rounds, then ask me.
5. A function that would only get harder to read when split (one flat list of cases, a parser's main loop): leave it, and tell me why. Never raise the limit to make it pass: that is my decision, `"complexity_max"` in `.claude/paths.json`.

## 4. Finish
`tdd-team:code-reviewer` on the changed files. For names, comments and layout it asks for, tell the refactorer that lint is enough and to run no tests: the Full verify runs them all next. Then steps 8b to 12 of `${CLAUDE_PLUGIN_ROOT}/agents/orchestrator.md` (Full verify, commit, integrate, my approval, publish). Commit type `♻️ refactor`. Nothing is pushed without my yes.
Close with: functions brought under the limit (before → after), the ones left and why, how many remain in the project, and whether to go on with the next batch.

## Rules
- A brief names functions, files and branches, never a command for tests, a simulator, lint or format: each agent has its own, and the guard refuses others.
- Behaviour never changes. A bug you find on the way is reported, not fixed here.
- Never edit a test to make a refactoring pass.
- Never silence the count: no exceptions in comments, no decision hidden in a lookup of closures.
