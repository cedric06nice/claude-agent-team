---
name: architecture-review
description: Find existing code that breaks the project's layers (Clean Architecture by feature, or the layers the project describes itself) and move it where it belongs, without changing what it does. Swift, Flutter and TypeScript. Run it with /tdd-team:architecture-review [folder or file].
argument-hint: "[folder or file]"
disable-model-invocation: true
---

Bring the code back inside its layers in: $ARGUMENTS (empty → the whole project).

Run this in a plain `claude` session, not under `claude --agent orchestrator` (`tdd`): that session may not run commands. You plan and check; the tdd-team agents do the work.

## 1. Look
`"${CLAUDE_PLUGIN_ROOT}/scripts/code-audit" architecture $ARGUMENTS`. No `.claude/paths.json` → tell me to run `/tdd-team:init` first, and stop. `AUDIT: nothing found` → say so and stop. An `UNREAD` file was not scanned: name it.
- `NOLAYERS`, or most files "outside them": the project has its own layout. Read what `CLAUDE.md` (and the document it names) says about layers, then show me a `"layers"` block for `.claude/paths.json` that says the same, one entry per layer: `"<name>": {"paths": [globs], "may_use": [other layers], "without": [modules it may not import]}`. Write it only on my yes, then scan again. No layers described anywhere → propose the smallest split that fits the code as it is, and stop there: that is a decision for me, not a clean-up.
- Swift is read by type name, so a type of the same name in a system framework can look like a break: open the line before you count it.

## 2. Show me the plan
Group the lines by cause: one wrong dependency often explains ten lines. One table: cause, lines, the fix, how many files it touches. The usual fixes, smallest first: move the file; move a type to the layer that owns it; put an interface in the inner layer and the implementation in the outer one; move what 3 or more features share to `core/`.
Propose one batch: one cause, **at most 10 files**, one pull request. Wait for my yes. The tree must be clean first.

## 3. Work the batch
1. `tdd-team:branch-preparer`: branch `refactor/layers-<area>` from the default branch.
2. Code to be moved apart that no test covers → `tdd-team:test-writer`, brief starting with `TESTS REVIEW`: pin down what it does today.
3. A new interface → `tdd-team:architect` first, for its exact signature and place.
4. `tdd-team:refactorer` with the fix, one at a time. Tests that must follow a moved file → `tdd-team:test-writer`.
5. `tdd-team:verifier`, targeted, then `tdd-team:architecture-guard` on the changed files. At most 3 rounds, then ask me.
6. Scan again: the lines of this cause are gone and no new ones came.
Files moved or added in an Xcode project without synchronised folders: tell me which file goes in which target.

## 4. Finish
Steps 8b to 12 of `${CLAUDE_PLUGIN_ROOT}/agents/orchestrator.md` (Full verify, commit, integrate, final suites, my approval, publish). Commit type `♻️ refactor`. Nothing is pushed without my yes.
Close with: breaks before and after, what is left and why, and whether to go on with the next cause.

## Rules
- Behaviour and public names stay the same. A bug you find is reported, not fixed here.
- Never loosen `"layers"` to make a line go away.
