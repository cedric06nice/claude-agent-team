---
name: init
description: Set the current repository up for the tdd-team — writes .claude/paths.json for its stack (Swift, Flutter, TypeScript/bun) and merges the template sections into CLAUDE.md. Safe to rerun. Run it with /tdd-team:init [swift|flutter|typescript].
argument-hint: "[swift|flutter|typescript]"
disable-model-invocation: true
---

Set this repository up for the tdd-team. Stack requested: $ARGUMENTS (empty → detect it).

Run this in a plain `claude` session, not under `claude --agent orchestrator` (`tdd`): the guard hook blocks the orchestrator from writing files.

## 1. Run the script
```bash
"${CLAUDE_PLUGIN_ROOT}/bin/tdd-init"
```
Add `--stack $ARGUMENTS` when a stack was given. Run it exactly like this, one plain command; it never overwrites `.claude/paths.json` without `--force`.

## 2. Act on what it printed
- **Exit 3** (stack not detected, or several): ask me which stack, then rerun with `--stack <stack>`.
- **"kept your .claude/paths.json"**: show me the diff between mine and the template (`${CLAUDE_PLUGIN_ROOT}/templates/project/<stack>/.claude/paths.json`) and ask whether to replace it. Only on my yes, rerun with `--force`.
- **"replace MyApp"** (Swift): find the app's source folder, test folders, scheme (`xcodebuild -list`) and `.xcodeproj`, and replace every `MyApp` in `.claude/paths.json` with the right name.
- **"no vX.Y.Z tag yet"**: tell me the team needs one and suggest the command; never create or push a tag yourself.

## 3. Finish the files
- `.claude/paths.json`: check that `src`, `test` and every command match this repository (folders that exist, the simulator name from `xcrun simctl list devices available`, `coverage_min` ≥ 75). Remove `changelog` if the repo keeps no `CHANGELOG.md`; if it does and has past tags, suggest `tdd-changelog --backfill`.
- `CLAUDE.md`: fill in **Stack** and **Release notes** from what the repository shows. Never rewrite sections that were already there.

## Rules
- Don't commit or push. Finish with the list of files written or changed and anything left for me (tag, branch protection on the default branch).
