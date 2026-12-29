---
name: fix-build
description: Build the project, read the compiler errors and fix them until the build succeeds. Swift/Xcode, Flutter and TypeScript. Run it manually with /tdd-team:fix-build [scheme or target].
argument-hint: "[scheme or target]"
disable-model-invocation: true
---

Fix the build for: $ARGUMENTS (empty → pick the default, see step 1).

## 1. Find the build command
Read `.claude/paths.json` → `stack` and `commands.build`.

- **commands.build exists** → use it.
- **swift** (no build command):
  1. Scheme: `$ARGUMENTS`, or run `xcodebuild -list` and pick the app scheme.
  2. Simulator: run `xcrun simctl list devices available` and pick a recent iPhone. Never guess a device name.
  3. Command: `xcodebuild build -scheme <scheme> -destination 'platform=iOS Simulator,name=<device>' -quiet`, with `build` right after `xcodebuild` and no pipe: the sandbox lets only `xcodebuild build …` and `xcodebuild test …` run outside it, and a pipe would also hide the exit code. Use `-workspace <name>.xcworkspace` if one exists, otherwise `-project`.
- **flutter** → `flutter analyze`, then `flutter build apk --debug 2>&1 | tail -n 80`.
- **typescript** → `bunx tsc --noEmit 2>&1 | head -n 80`.

## 2. Fix loop (max 5 attempts)
1. Build. If it succeeds, stop.
2. Read the **first** errors, open the files involved and fix the root cause. Fix errors in order: later errors are often caused by earlier ones.
3. Rebuild.

## Rules
- **TDD still applies.** Allowed without a test: compile and type errors, missing imports, renamed symbols, signature mismatches, analyzer fixes — anything that restores intended behaviour. If a fix would **change behaviour**, stop and say so: it needs a failing test first (or the tdd-team pipeline).
- Never edit `.pbxproj`, `.xcproj`, schemes or entitlements (a hook blocks it anyway). If a file is missing from the target, tell me which file to add to which target.
- Never silence Swift concurrency errors with `@unchecked Sendable`, `nonisolated(unsafe)` or `@preconcurrency` unless you explain why it is safe.
- Never delete code or tests, add `// ignore`, `@ts-ignore`, `as any`, or disable analyzer rules to make the build pass.
- If the fixes touch more than 10 files, pause and report before continuing.
- Don't commit. When the build is green, I decide whether to commit.

## Finish
A short summary: what was wrong (root cause, not each error), what you changed (file list), and anything left for me (files to add to a target, behaviour changes that need a test).
