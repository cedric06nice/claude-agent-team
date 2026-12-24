# <Project name>

<!-- Copy to the repository root as CLAUDE.md, keep the section for your stack, delete the others. -->

## Stack
<!-- e.g. Flutter 3.x, Dart 3.x, Riverpod, Android-first / SwiftUI, iOS 17+, Xcode 27.3 / Bun + Hono API -->

## Commands and folders
`.claude/paths.json` is the source of truth for folders and commands; the tdd-team guard hook enforces it. Keep this file and that one in step.
When the guard refuses a command an agent needs, report the refusal; never patch the guard or other plugin files by hand (the copies under `~/.claude/plugins` are replaced on every update). A missing rule is a change to the tdd-team plugin.

## Architecture
```
<src root>/
  core/                       shared by 3+ features: errors, network client, DI, theme, utils
  features/<feature>/
    domain/                   entities, repository interfaces, use cases — no framework imports
    data/                     DTOs, data sources, repository implementations
    presentation/             state, pages / views, widgets / components
```
Tests mirror the same tree under the test root. Shared fakes and builders live in `<test root>/helpers/`.

## Tests
Unit tests first: every behaviour has one. A UI test (it launches the app or a browser) needs a reason a unit test cannot meet, such as navigation between screens, launch, system dialogs, gestures or window changes, written in a comment above it. UI tests live in the folder of the suite marked `"final": true` in `.claude/paths.json` and run whole only once, as the last step before approval.
<!-- Swift: keep this line --> New Swift tests use Swift Testing, not XCTest, except performance tests, Objective-C tests, and UI tests on Xcode older than 27.3. Existing XCTest files stay as they are until someone asks to convert them.

## Coverage
Minimum: 75% (see `coverage_min`). Never lower it.
Mutation testing (`commands.mutation`) runs on the changed source files; `mutation_min`, once set, is a gate that is never lowered either.

## Versioning (facts for the application-versioning skill)
<!-- Keep only your stack -->
- **Flutter**: `pubspec.yaml` → `version: X.Y.Z+N` (one occurrence). Coverage % = sum of `LH` ÷ sum of `LF` in `coverage/lcov.info`.
- **Swift / Xcode**: `MyApp.xcodeproj/project.pbxproj` → `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION`, every occurrence of both (one per target and configuration) — update all. The test command keeps DerivedData in `build/DerivedData` (ignored by git), so a run's result bundle is the newest `build/DerivedData/Logs/Test/*.xcresult` when it ends. Coverage % comes from the bundle of the main test command, never of the UI tests, which run later: `xcrun xccov view --report --only-targets <that bundle>`; why a test failed from `xcrun xcresulttool get test-results tests --path <that bundle> --compact`. Use Xcode 16 synchronized folders so new files need no pbxproj edits.
- **TypeScript / Bun**: `package.json` → `"version"`, no build number. Coverage % from the `bun test --coverage` summary (All files, % Lines).

## Release notes
<!-- e.g. fastlane/metadata/en-GB/release_notes.txt + every other locale identical; WhatToTest for TestFlight; CHANGELOG.md -->

## Release tag
The latest release must be tagged `vX.Y.Z` on the default branch. Last released: `v?.?.?`.
