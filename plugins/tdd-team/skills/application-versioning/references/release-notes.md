# Release notes / changelog — derived since the latest release tag

Only relevant when a project ships release notes or maintains a changelog. Notes are **not** edited
commit by commit: they are regenerated in the 🔖 release commit (`SKILL.md` §4), like the version.

## The core rule

Notes are **incremental between actual releases, not per-commit**. The release boundary is the
**latest release tag** on the default branch. The notes always list **every user-facing change since
that tag** — including what other branches merged but have not released — so nothing is overwritten or
lost when branches run in parallel.

Store and TestFlight notes cannot exceed 4000 characters and must be plain text, with line breaks as
needed; HTML is not supported. `CHANGELOG.md` is markdown and is never truncated.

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
- **Changelog** — `CHANGELOG.md`, written only by tdd-changelog (see below).

The exact files, locales, and tone live in the project's own `CLAUDE.md` / memory — read those first
and follow them; this page is the general pattern.

## CHANGELOG.md — tdd-changelog

The plugin ships `scripts/tdd-changelog`, called by its full path `"${CLAUDE_PLUGIN_ROOT}/scripts/tdd-changelog"`. It reads the file
name from `paths.json` → `changelog` (which must also match a `notes` glob) and writes the whole file, so
every repo gets the same bytes from the same history.

- `"${CLAUDE_PLUGIN_ROOT}/scripts/tdd-changelog"` rewrites the file; `"${CLAUDE_PLUGIN_ROOT}/scripts/tdd-changelog" --check` exits 1 when the file is stale and writes
  nothing. Those two are what version-manager may run.
- `"${CLAUDE_PLUGIN_ROOT}/scripts/tdd-changelog" --backfill` rebuilds one section per existing release tag (dated by the tagged commit);
  `--file PATH` targets a repo without `paths.json`. Maintainer use only.

Rules:

1. A section whose version has a `vX.Y.Z` tag is released and copied byte for byte.
2. Every other section is dropped and replaced by one section for the version computed as in `SKILL.md`
   §2 (latest tag bumped by the highest tier in `<tag>..HEAD`), dated by the newest non-🔖 commit in that
   range, so a re-sync refreshes it. No user-facing commit since the tag → no new section.
3. Groups, in this order, newest first inside each, empty ones left out: **Changed** (`!` or
   `BREAKING CHANGE:`, prefixed `**BREAKING:**`), **Added** (`feat`), **Fixed** (`fix`), **Security**
   (🔒 `fix`). Every other type, 🔖 and merge commits are left out.
4. Bullet = summary without emoji, type, coverage suffix or PR number, first letter capitalised, scope as
   a bold prefix: `✨ feat(menu): add category filter (coverage: 82.41%)` →
   `- **menu:** Add category filter`.

```
# Changelog

All notable changes to this project. Generated from commit history at each release commit: do not edit by hand.
Format: Keep a Changelog 1.1.0. Versions follow Semantic Versioning.

## [1.3.0] - 2026-12-14

### Added

- **menu:** Add category filter

### Fixed

- Crash on empty cart
```

Sync conflicts on the file are resolved like version files: take either side, then run `"${CLAUDE_PLUGIN_ROOT}/scripts/tdd-changelog"`.
With **squash merge** only the PR title survives, so each PR becomes one bullet.
