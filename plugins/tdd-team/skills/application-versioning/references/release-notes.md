# Release notes / changelog — derived since the latest release tag

Only relevant when a project ships release notes or maintains a changelog. Notes are **not** edited
commit by commit: they are regenerated in the 🔖 release commit (`SKILL.md` §4), like the version.

## The core rule

Notes are **incremental between actual releases, not per-commit**. The release boundary is the
**latest release tag** on the default branch. The notes always list **every user-facing change since
that tag** — including what other branches merged but have not released — so nothing is overwritten or
lost when branches run in parallel.

Each note cannot exceed the maximum length of 4000 characters and must be in plain text, with line
breaks as needed. HTML format is not supported.

## How to build them (inside §4, after the branch is up to date with `origin/<default>`)

1. Baseline: `TAG` from `SKILL.md` §2.
2. Collect user-facing commits: `git log --format=%s "$TAG"..HEAD`, keep `feat`, `fix` and breaking
   (`!`) subjects, drop 🔖 commits.
3. Turn each subject into a plain bullet, newest first: strip the emoji, the `type(scope)!:` prefix,
   the `(coverage: XX.XX%)` suffix and PR numbers; capitalise the first word.
   `✨ feat(home): add menu category filter (coverage: 82.41%)` → `- Add menu category filter`
4. Optionally group as Added (`feat`) / Fixed (`fix`) / Changed (breaking).
5. Over 4000 characters → keep breaking and `feat` bullets first, then `fix`, and cut from the
   oldest; never cut mid-bullet.
6. Write the **same text** to every locale / surface the project uses (see below), then stage them
   with the version files.

Commit summaries **are** the release notes. To change the wording, write a better commit summary —
a manual edit in a notes file is overwritten at the next sync.

Editing the notes is not "done" until the 🔖 commit reaches the remote and is merged — release tooling
(CI, fastlane, store pipelines) reads from the remote, not your local tree.

## Common surfaces (examples, not requirements — confirm per project)

- **iOS / TestFlight** — tester `WhatToTest` notes, one file per locale, all kept identical to the
  base language; plus App Store "What's New" (`fastlane/metadata/<locale>/release_notes.txt`).
  A missing English locale file can make a region fall back to the wrong language — keep every locale
  in sync with the source-language default.
- **Android / Play** — `fastlane/metadata/android/<locale>/changelogs/<versionCode>.txt`
  (the file name follows the build number, so it is created anew at each sync; delete the one the
  previous 🔖 commit created if the build number changed).
- **Library / app with a changelog** — root `CHANGELOG.md`, "Keep a Changelog" style: keep released
  sections untouched and regenerate only the top `## [X.Y.Z] - Unreleased` section; on release, the
  tag turns it into the dated version entry.

The exact files, locales, and tone live in the project's own `CLAUDE.md` / memory — read those first
and follow them; this page is the general pattern.
