---
name: mutation-review
description: Find where the existing tests of a project let bugs through, with mutation testing, and add the tests that catch them, one small batch of files at a time. Swift, Flutter and TypeScript. Run it with /tdd-team:mutation-review [folder or file].
argument-hint: "[folder or file]"
disable-model-invocation: true
---

Add tests where the existing ones let bugs through, in: $ARGUMENTS (empty → the whole project).

Run this in a plain `claude` session, not under `claude --agent orchestrator` (`tdd`): that session may not run commands. You plan and check; the tdd-team agents do the work.

## 1. Pick the files
`"${CLAUDE_PLUGIN_ROOT}/scripts/code-audit" mutation $ARGUMENTS` lists the source files no recorded mutation run has covered, those with the most decisions first. No `.claude/paths.json` → tell me to run `/tdd-team:init` first, and stop. `AUDIT: nothing found` → say so and stop. An `UNREAD` file was not scanned: name it.
- `turned off` → the project chose no mutation testing (`"mutation": false` in `.claude/paths.json`). Say so, and that removing that line brings it back, and stop.
- `no mutation tool` → tell me `/tdd-team:init` sets it up, and stop.
- The last word says how a file is mutated: `package` and `mac` take seconds per mutant, `app` runs the simulator for each one and can take an hour per file. Say so. Offer the fast ones first, and name the `app` files that hold logic only and could move to `mutation_mac` ("Mutation testing" in the plugin repository's README).

Propose one batch of **at most 5 files** that belong together. Wait for my yes. The tree must be clean first.

## 2. Measure
1. `tdd-team:branch-preparer`: branch `test/mutation-<area>` from the default branch.
2. `tdd-team:verifier`, brief: "Mode mutation, on these files:" and the files, changed or not. It reports the score and every survivor. A run that did not happen is not a score: show me its reason and stop.

## 3. Close the gaps
1. Sort the survivors. A mutant that changes nothing anyone could notice (a log text, an equal rewrite) gets no test: list it with one line why.
2. `tdd-team:test-writer`, one per layer, with the other survivors (step 8 of its instructions). Only tests, never the app's code.
3. `tdd-team:test-reviewer`, brief starting with `TESTS REVIEW`: does each new test check behaviour, not the shape of the code? At most 2 rounds, then ask me.
4. `tdd-team:verifier` with the same files again. At most 2 rounds; what still survives is listed.
5. A survivor that shows a real bug: report it, with the test that would catch it. Do not fix it here.

## 4. Finish
Steps 8b to 12 of `${CLAUDE_PLUGIN_ROOT}/agents/orchestrator.md` (Full verify, commit, integrate, final suites, my approval, publish). Commit type `✅ test`. Nothing is pushed without my yes.
Close with: the score before and after per file, tests added, survivors left and why, how many files remain, and whether to go on with the next batch.

## Rules
- Never chase the number: no test without a behaviour it protects.
- Never set or change `mutation_min`; suggest a value only once several batches are done.
