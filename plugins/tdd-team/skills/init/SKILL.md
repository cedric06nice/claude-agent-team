---
name: init
description: Set the current repository up for the tdd-team — writes .claude/paths.json for its stack (Swift, Flutter, TypeScript/bun), turns on Claude Code's Bash sandbox in .claude/settings.local.json, merges the template sections into CLAUDE.md, and with "ci" installs the CI release workflows. Safe to rerun. Run it with /tdd-team:init [swift|flutter|typescript] [ci].
argument-hint: "[swift|flutter|typescript] [ci]"
disable-model-invocation: true
---

Set this repository up for the tdd-team. Arguments: $ARGUMENTS (a stack, and/or `ci`; no stack → detect it).

Run this in a plain `claude` session, not under `claude --agent orchestrator` (`tdd`): the guard hook blocks the orchestrator from writing files.

## 1. Run the script
```bash
"${CLAUDE_PLUGIN_ROOT}/scripts/tdd-init"
```
Add `--stack <stack>` when a stack was given, and `--release ci` when `ci` was given. Run it exactly like this, one plain command; it never overwrites `.claude/paths.json` or a workflow without `--force`.

## 2. Act on what it printed
- **Exit 3** (stack not detected, or several): ask me which stack, then rerun with `--stack <stack>`.
- **Exit 5** ("finish outside the sandbox"): the Bash sandbox kept init from writing `.claude/settings.local.json` (Claude Code protects its settings files) or from listing the simulators. Everything else is done. Copy me the `! …` line it printed, word for word, and say: type it at the prompt (commands after `!` run outside the sandbox), then restart the session. Never edit `.claude/settings*.json` yourself and never retry init outside the sandbox on your own: changing the sandbox is my call.
- **"kept your .claude/paths.json"**: show me the diff between mine and the template (`${CLAUDE_PLUGIN_ROOT}/templates/project/<stack>/.claude/paths.json`) and ask whether to replace it. Only on my yes, rerun with `--force`.
- **"correct: …"**: a name in `CLAUDE.md` or `.claude/paths.json` that is not true here, with what to write. A leftover `MyApp` (Swift): find the app's source folder, test folders, scheme (`xcodebuild -list`) and `.xcodeproj`, and replace every `MyApp` in both files. In a file init has just written, correct it; in one that was there before, show me the line and correct it only on my yes. Then `"${CLAUDE_PLUGIN_ROOT}/scripts/tdd-init" --check-facts` until it prints nothing.
- **"no vX.Y.Z tag yet"**: tell me the team needs one and suggest the command; never create or push a tag yourself.
- **"CI releases: … Left for you"**: copy those numbered steps to me word for word, with the commands as printed. Never run `gh secret`, `gh api` or any other command that changes GitHub settings, even if I seem to agree: I run them myself.
- **"… settings.local.json is not valid JSON"**: show me the error from `jq . .claude/settings.local.json` and the block init printed; fix the file only on my yes, then rerun.
- **"pinned the simulator …"** (Swift): init pinned the test destination to the newest installed iOS for its device, and **"set muter.conf.yml's destination …"** made muter's the same; tell me which version it chose, in one line. **"no installed iOS simulator is named …"**: show me the devices that list shows and write the one I pick in `paths.json`, then rerun init. **"the iOS X simulator runtime is not installed"**: relay it; I either install it (`xcodebuild -downloadPlatform iOS`) or pick an installed version, which you write in `paths.json`. Snapshot references recorded on one iOS version fail on another.
- **"UI tests: …"**: the project's UI tests are not in a suite that runs last. Show me the change to `paths.json` that would move them (a `"final": true` suite, and the main command without them; see "Unit tests first" in the plugin's README) and make it only on my yes. Tell me the coverage gate then counts unit tests alone.
- **"review: …"**: the project already has functions over the complexity limit, or tests worth a review. Offer me the commands it names as the last thing you say, one line each with its numbers (`/tdd-team:project-review` first: it looks at everything and says where to start): I type them myself, once the setup is merged. Do not start one.
- **"mutation testing: add the tool with …"**: relay the command; never install it yourself. In the same line, say that `"mutation": false` turns mutation testing off for the project.
- **I want no mutation testing**: put `"mutation": false` at the top level of `.claude/paths.json`, and delete the "Mutation testing" line under Coverage in `CLAUDE.md` if there is one. Every step that runs, checks or reports it then skips it, and init stops offering the tool. Never suggest it again.
- **"install muter …"** or **"muter has no muter.conf.yml"** (Swift): ask me whether to install muter now, or whether I want no mutation testing at all (next point). Only on my yes, rerun init with `--install-mutation` (and the flags of the first run): it runs `brew install muter-mutation-testing/formulae/muter` when muter is missing, then `muter init` when there is no `muter.conf.yml`. If it fails inside the Bash sandbox, relay its command for me to run myself with `!`. On **"wrote muter.conf.yml"**, show me the file and point out where its arguments differ from `paths.json`'s test command (scheme, destination, `-derivedDataPath`); add `SWIFT_TREAT_WARNINGS_AS_ERRORS=NO` only on my yes. A kept `paths.json` without `commands.mutation`: show me the template's `mutation` line and add it only on my yes. Leave `mutation_min` unset (report-only) until a few runs show real scores.
- **"memory: … loads in every session here"**: a `CLAUDE.md` in a folder above the repository. Read its first lines and tell me what it is about. When it is about another project, it costs tokens in every request and can mislead the agents: ask whether to leave it out, and only on my yes rerun init with `--skip-parent-memory` (and the flags of the first run).
- **Sandbox block written or updated**: tell me the Bash sandbox is on for this repository from the next session (`/sandbox` shows it). For a SwiftPM package (no `.xcodeproj`), add `--disable-sandbox` after `swift build` / `swift test` in `paths.json`: SwiftPM's own sandbox cannot run inside Claude Code's.
- **"kept your .github/workflows/…"**: show me the diff with the template (`${CLAUDE_PLUGIN_ROOT}/templates/project/github/workflows/<file>`) and rerun with `--force` only on my yes.

## 3. Finish the files
- `.claude/paths.json`: check that `src`, `test` and every command match this repository (folders that exist, the simulator name and its iOS version (`OS=` in the destination) from `xcrun simctl list devices available`, `coverage_min` ≥ 75). When `CLAUDE.md` sets a higher coverage for one folder or package, offer to put it in `"coverage_mins": {"<its source folder>": <percent>}`, which the gate then checks. Remove `changelog` if the repo keeps no `CHANGELOG.md`. On a kept `paths.json`, init adds `"changelog": "CHANGELOG.md"` itself when `CHANGELOG.md` exists and is under `notes` (without it, releases leave the file as it is and tdd-release warns); relay any line asking to add it by hand. A hand-written `CHANGELOG.md` (headings other than `## [X.Y.Z] - date`) gets no key: tdd-changelog refuses to rewrite it rather than drop its sections. Relay init's line: `"${CLAUDE_PLUGIN_ROOT}/scripts/tdd-changelog" --backfill --file CHANGELOG.md` rebuilds it once from the release tags, replacing the hand-written text (a tag with no feat or fix commit gets no section), so ask the user before running it.
- Swift or TypeScript: tell me in one line that a language server helps the agents on a large project, with the command: `/plugin install swift-lsp@claude-plugins-official`, or `/plugin install typescript-lsp@claude-plugins-official` after `npm install -g typescript-language-server typescript`. I run it myself; it is optional.
- `CLAUDE.md`: fill in **Stack** and **Release notes** from what the repository shows. Never rewrite sections that were already there.

## Rules
- Don't commit or push. Finish with the list of files written or changed and anything left for me (tag, the rulesets on the default branch, the CI release settings).
