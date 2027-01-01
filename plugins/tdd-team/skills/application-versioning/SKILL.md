---
name: application-versioning
description: >-
  Commit + version + release workflow for any project (Xcode, Flutter, Node, Android...).
  Use when committing, choosing a gitmoji / Conventional Commit type, bumping a version, syncing a
  feature branch with main, preparing a push or PR, or updating release notes / changelog. Covers:
  gitmoji + Conventional Commits message format, semver = latest release tag bumped by the greatest
  tier since that tag (BREAKING→major, feat→minor, fix→patch), build number = main's build + 1, all
  written by one regenerable 🔖 release commit, per-ecosystem version files.
---

# Application versioning

The single workflow for committing, version bumping, and release notes — in any project or language.
Project-specific facts (exact version field names, how many places to sync, where release notes live)
belong in that project's own `CLAUDE.md` / memory; **read those first** and let them override anything
here. This skill is the generalized procedure they plug into.

## Core model — version state is derived, never edited by hand

Three things are **derived from git**, not maintained commit by commit:

- **semantic version** — latest release tag bumped by the greatest tier since that tag (§2);
- **build number** — the build on `origin/<default>` + 1 (§2);
- **release notes** — every user-facing commit since that tag (§3).

They are written **only** by the **🔖 release commit** at the tip of the branch (§4). Feature commits
never touch them. Where the release commit is made depends on `release` in `.claude/paths.json`:

- **`"branch"`** (default): every feature branch carries its own 🔖 commit, rebuilt at each sync (§4).
- **`"ci"`**: no branch carries one. After each merge, CI (the tdd-release workflow) opens or rebuilds
  a single release PR whose only commit is the 🔖 commit; merging it tags `vX.Y.Z`. See "Release by CI".

Why: several sessions can work on different issues in parallel branches. If every commit edited the
version lines, every rebase would conflict on them, and each branch would only see its own commits, so
the version could even go *backwards*. A derived commit can simply be thrown away and recomputed from
the latest `main`, so it never conflicts and is always right at the moment it matters: just before a
push or a merge.

## Running inside the tdd-team plugin

The plugin's guard hook allows **one plain command per call**: no pipes, `;`, `&&`, redirects or
`$(...)`. The bash snippets below show the logic; under the guard, run each `git` command on its own
(`git describe …`, `git log --format=%s <tag>..HEAD`, `git show origin/<default>:<file>`), work out the
tier and numbers yourself, and write files with the Edit tool. Quote every pattern, or the guard
refuses it as a shell glob: `git describe --tags --abbrev=0 --match 'v[0-9]*' origin/<default>`,
`git tag --list 'v*' --sort=-v:refname`. Name refs plainly (`v1.2.0`, not `v1.2.0^{commit}`) and never
use `git -C`: you already run in the project root. Roles: `committer` runs §1,
`merge-guard` §4 steps 1–2, `version-manager` §2, §3 and §4 steps 3–6, `git-publisher` the push.

## When to run

- **Every commit** → §1 commit procedure. It never touches version fields or release notes.
- **Before every push, and whenever `origin/<default>` moves while a PR is open** → §4 sync, which
  rebuilds the 🔖 release commit from §2 and §3.

## Hard constraints (always, even outside a commit)

These are also stated in the global `~/.claude/CLAUDE.md` (the source of truth) so they hold even when
this skill is not loaded — keep both in step:

- **Never** push without the user's explicit approval in the current session. **Never** push to the
  default branch: push the feature branch and open a PR. **Never** `--force` / `--force-with-lease`.
- **Never** `git commit --no-verify`; respect pre-commit hooks. If a hook fails → halt and report it.
- **Never** rewrite a commit that exists on the remote. The only rewriting allowed without asking is
  inside §4 on a branch **not yet pushed**: rebasing its commits onto `origin/<default>` and dropping /
  recreating its 🔖 release commit. Any other amend, rebase, reset or force-update needs an explicit
  request in the current conversation.
- **Never** lower a coverage threshold (e.g. 75%), even by 0.01%. Never disable analyzer rules or skip
  tests to make the pipeline pass.
- **Never** mention Claude / Anthropic / AI / LLM anywhere — message, body, PR, trailers, comments.
- If a repair pass touches more than 10 files, pause and report before continuing.

## 1 — Commit procedure

1. `git add -A`
2. If the staged diff includes version fields or release-notes files, unstage them
   (`git restore --staged <files>`): they belong to the 🔖 release commit (§4).
3. Read `git diff --staged --stat` and `git diff --staged` (truncate if large) to find the dominant
   change.
4. Pick **one** gitmoji and its matching Conventional Commit type — see
   [`references/commit-format.md`](references/commit-format.md). If the change spans categories, pick
   the one for the largest / most user-visible change. This choice fixes **this commit's tier**, and
   for `feat` / `fix` its summary becomes a release-notes bullet (§3): write it for users.
5. Compose a **single-line** message, no body, no trailers:

   ```
   <emoji> <type>[(scope)][!]: <imperative summary> (coverage: XX.XX%)
   ```

   Example: `✨ feat(home): add menu category filter (coverage: 82.41%)`

   - Imperative mood ("add", not "added"); lowercase after the type; no trailing period.
   - `!` (and/or a `BREAKING CHANGE:` footer) marks a breaking change.
   - Keep ≤ 72 chars total including emoji and coverage suffix; shorten the summary if needed —
     **never drop the coverage suffix**.
   - `(coverage: XX.XX%)` is this user's house rule. Use the real current figure; if the change is a
     pure docs/config edit that can't move coverage, carry the last known figure.
6. `git commit -m "<message>"`. Some setups sign commits and need a non-sandboxed shell — check the
   project's memory. Never `--no-verify`.

### Reporting

**On success:**

```
✓ Committed <sha-short> on <branch>
  Message: <full commit message>
  Coverage: XX.XX%  |  Tests: N passed  |  Files changed: M
  Auto-repairs: <brief summary, or "none">
```

**On halt** (e.g. a failing hook):

```
✗ HALTED at <step> — <step name>
Reason: <one-line failure summary>
Details:
  <command output / specific issues, trimmed to what's actionable>
State:
  Staged: <yes/no>
  Auto-fixes applied this run: <list of files, or "none">
Next: <one concrete action the user should take>
```

## 2 — Version computation

The semantic version must always equal the **latest release tag** bumped by the **greatest tier among
all commits since that tag** — counted on this branch **after** it has been brought up to date with
`origin/<default>` (§4 step 2), so work other branches merged but not yet released is included.

1. **Baseline** `B` = latest release tag reachable from the default branch:

   ```bash
   DEFAULT=$(git symbolic-ref --short refs/remotes/origin/HEAD | sed 's@^origin/@@')
   git fetch origin "$DEFAULT" --tags
   TAG=$(git describe --tags --abbrev=0 --match 'v[0-9]*' "origin/$DEFAULT")
   ```

   No release tag yet → **halt** and ask the user which version / commit was last released, then tag
   it (`git tag v<x.y.z> <sha>`). Without a tag there is no release boundary to count from.

2. **Tier** `T` = highest tier among commits in `$TAG..HEAD`, excluding 🔖 commits
   (major > minor > patch > none):
   - **MAJOR** ← any `!` before the colon, a `BREAKING CHANGE:` footer, or an explicit 🚀 release
   - **MINOR** ← `feat` (✨)
   - **PATCH** ← `fix` (🐛, incl. 🔒 security fix)
   - any other type (refactor/docs/chore/style/test/perf/…) → **none**

   ```bash
   SUBJ=$(git log --format=%s "$TAG"..HEAD | grep -v '^🔖' || true)
   BODY=$(git log --format=%b "$TAG"..HEAD)
   if   grep -qE '^[^ ]+ [a-z]+(\([^)]*\))?!:|^🚀' <<<"$SUBJ" || grep -qE '^BREAKING[ -]CHANGE:' <<<"$BODY"; then T=major
   elif grep -qE '^[^ ]+ feat(\([^)]*\))?:' <<<"$SUBJ"; then T=minor
   elif grep -qE '^[^ ]+ fix(\([^)]*\))?:'  <<<"$SUBJ"; then T=patch
   else T=none; fi
   ```

3. **Version** = `B` bumped to `T`: major → `X+1.0.0`, minor → `X.Y+1.0`, patch → `X.Y.Z+1`,
   none → `B` unchanged.

**Worked example** — tag `v1.13.1`; another branch already merged a ✨ into `main` (unreleased); this
branch only adds a 🐛:

| Rule | Commits counted | Tier | Version |
| --- | --- | --- | --- |
| ✗ old: last push + this branch's unpushed commits | 🐛 | patch | `1.13.2` — lower than `main`'s `1.14.0` |
| ✓ new: tag + everything since the tag, after syncing with `main` | ✨, 🐛 | minor | `1.14.0` |

### Build number — `origin/<default>` + 1

Build = the build number currently on `origin/<default>` + 1, read from the remote file
(e.g. `git show origin/$DEFAULT:pubspec.yaml`). Recomputed at every §4 sync, so after another branch
merges and bumps it, this branch moves one above it. Never derive it from commit counts (squash merges
shrink them). Some ecosystems have no build number — skip it there.

**Sync every occurrence** of each field (some files repeat it — e.g. Xcode pbxproj has 6). For the
concrete field names, file, and occurrence count: read the project's `CLAUDE.md` / memory first;
otherwise use the per-ecosystem recipes in
[`references/version-files.md`](references/version-files.md).

## 3 — Release notes / changelog (derived, in the 🔖 commit)

If the project ships release notes or a changelog, regenerate them in the 🔖 release commit from every
`feat` / `fix` / breaking commit in `$TAG..HEAD` — newest first, cumulating everything unreleased, so
nothing another branch merged is lost. Commit summaries **are** the release notes: anything edited by
hand in a notes file is overwritten at the next sync. See
[`references/release-notes.md`](references/release-notes.md).

`CHANGELOG.md` is never written by hand or by a model: when `paths.json` has a `changelog` key, run the
plugin command tdd-changelog. Sections whose version has a `vX.Y.Z` tag are frozen; everything else is
rebuilt as one section for the computed version. Format and rules: [`references/release-notes.md`](references/release-notes.md).

## 4 — Sync: build the 🔖 release commit

Run before every push, and again whenever `origin/<default>` moves while the PR is open.

1. Working tree must be clean; `git fetch origin "$DEFAULT" --tags`.
2. **Bring the branch up to date with `origin/<default>`:**
   - **Not yet pushed** (`git ls-remote --exit-code --heads origin <branch>` fails): if `HEAD` is a 🔖
     commit, drop it (`git reset --hard HEAD~1`), then `git rebase "origin/$DEFAULT"`.
   - **Already pushed**: never rewrite. `git merge --no-ff "origin/$DEFAULT"`. If the only conflicts
     are in version / release-notes files, take either side (`git checkout --theirs -- <files>`) —
     step 4 recomputes them anyway.
   - Any conflict in other files → **halt** and report the files. Never resolve code or test conflicts
     inside this procedure: `merge-guard` leaves the rebase or merge open, and goes on when their owners solved it.
3. Run the test suite; take the coverage figure.
4. Compute the version and build (§2) and the release notes (§3); write every occurrence; `git add`
   only those files.
5. Nothing changed versus `HEAD` → no commit. Otherwise commit:

   ```
   🔖 chore(release): X.Y.Z (build N) (coverage: XX.XX%)
   ```

6. Report:

   ```
   ✓ Synced <branch> on origin/<default> <sha-short>
     Base: <tag>  |  Tier: <tier> (set by <sha-short> <subject>)
     Version: X.Y.Z (build N)  |  Release notes: K entries
     Coverage: XX.XX%  |  Tests: N passed
   ```

Then push **only** after the user approves: `git push origin <branch>` (never `--force`).

## Release by CI (`"release": "ci"`)

Set up with `/tdd-team:init --release ci`, which writes `.github/workflows/tdd-release.yml` and
`tdd-pr-title.yml` and prints the GitHub settings to make by hand (a fine-grained token stored as
`TDD_RELEASE_TOKEN`, branch protection). Then:

- **On branches:** §1 as usual. §4 keeps steps 1–3 (sync, tests) and skips steps 4–5: `version-manager`
  runs `"${CLAUDE_PLUGIN_ROOT}/scripts/tdd-release" --dry-run` and reports the version this branch would release; it writes nothing.
  The guard refuses version and notes writes, `git add`/`git commit` by version-manager and
  tdd-changelog (write) in this mode.
- **After every merge to the default branch** the workflow runs `scripts/tdd-release`, the same §2 and §3
  rules as a script: version = latest tag + highest tier since it, build = the build on the default
  branch + 1, version files written per stack, `CHANGELOG.md` by tdd-changelog. It commits
  `🔖 chore(release): X.Y.Z (build N) (coverage: XX.XX%)` (coverage carried from the newest commit
  that has one) on `release/next`, rebuilt from the default branch each time, and opens or updates
  the release PR. Nothing to release → a leftover release PR is closed.
- **You release by merging the release PR.** The next run tags the 🔖 commit `vX.Y.Z` (with the token,
  so tag workflows such as a TestFlight upload start). Releases are batched: merge it when you want to ship.
- `release/next` belongs to the workflow: it is force-updated (with a lease) at every run. Don't push to it.
- `tdd-pr-title.yml` fails a PR whose title is not in the commit format or carries a lower tier than
  its commits: with squash merge the title is all that reaches the default branch.

## Merging and releasing

- The tier of future syncs is read from the commits on `main`. With **squash merge**, only the squash
  commit survives, so the **PR title must use the commit format with the PR's highest tier**
  (e.g. `✨ feat(menu): add category filter`). Rebase-merge and merge commits keep the original
  subjects and need nothing extra.
- Protect the default branch with "Require branches to be up to date before merging": when another
  branch merges first, GitHub blocks the PR until §4 runs again.
- A **release** is a tag: after merging, tag `vX.Y.Z` (from the version file) on the default branch.
  Only a new tag moves the baseline. With `"release": "ci"` the workflow tags it when the release PR merges.
