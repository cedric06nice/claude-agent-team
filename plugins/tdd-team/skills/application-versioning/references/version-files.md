# Version files — per-ecosystem recipes

Every ecosystem reduces to **two abstract fields**:

- **Semantic version** — user-facing `MAJOR.MINOR.PATCH` = the latest release tag bumped by the
  greatest tier among all commits since that tag (BREAKING → major, feat → minor, fix → patch; see
  `SKILL.md` §2 and `commit-format.md`).
- **Build number** — a monotonic integer = the build on `origin/<default>` + 1, recomputed at every
  sync. Some ecosystems don't have one — skip the build-number step there.

Both are written **only** by the 🔖 release commit (`SKILL.md` §4), never by feature commits.

Always read the project's own `CLAUDE.md` / memory first for the authoritative field names, file path,
and how many places to sync; the table below is the fallback and the starting point for a new project.

| Ecosystem | Semantic version field | Build number field | File(s) |
| --- | --- | --- | --- |
| **Xcode** | `MARKETING_VERSION` | `CURRENT_PROJECT_VERSION` | `*.xcodeproj/project.pbxproj`, or `project.xcproj` (JSON) in newer projects |
| **Flutter / Dart** | the `x.y.z` of `version:` | the `+N` of `version:` | `pubspec.yaml` |
| **Node** | `"version"` | — (none) | `package.json` (+ lockfile) |
| **Android (Gradle)** | `versionName` | `versionCode` | `app/build.gradle[.kts]` |
| **Rust** | `version` | — (none) | `Cargo.toml` (+ `Cargo.lock`) |
| **Python** | `version` / `__version__` | — (none) | `pyproject.toml` / package `__init__` |

## Per-ecosystem notes

### Xcode
`MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` typically appear **multiple times** in
`project.pbxproj` (once per build configuration × target — e.g. 3 targets × Debug/Release = **6**).
Update **every** occurrence of a field to the same value. After bumping, the in-app version display
(e.g. a Settings footer reading `v{MARKETING_VERSION} ({CURRENT_PROJECT_VERSION})`) stays honest.
A newer project has `project.xcproj` instead, with the same fields as JSON (`"MARKETING_VERSION": "1.2.0"`).
Prefer editing the values directly; `agvtool` is an alternative but rewrites all entries at once.

### Flutter / Dart
One line: `version: 1.4.2+37`. Left of `+` is the semantic version, right of `+` is the build number.
Example: tag `v1.4.2`, `main` at build 37, a ✨ since the tag → `1.5.0+38`. Pure-package libraries (no app) often have no build number — drop the `+N`.

### Node
`package.json` `"version"` is plain SemVer with **no build number** — skip the build-number step.
`npm version <major|minor|patch>` bumps it and updates the lockfile, but it also creates a git tag by
default (`--no-git-tag-version` to avoid). No build number to track.

### Android (Gradle)
`versionName` (string, the semantic version) and `versionCode` (integer, the build number, `origin/<default>` + 1
— see the build-number rule above) live in `defaultConfig`. If a Flutter app wraps
Android, the `pubspec.yaml` `version:`
usually feeds these — bump pubspec, not the Gradle file, unless the project overrides it.

### Rust / Python (and similar library ecosystems)
Single SemVer `version` field, no build number — bump only the semantic version, sync the lockfile if
present (`Cargo.lock`). For published libraries, follow SemVer strictly: a breaking public-API change
is a MAJOR bump.
