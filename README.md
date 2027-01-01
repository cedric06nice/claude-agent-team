# claude-agent-team

A Claude Code plugin marketplace (`cedric06nice-tools`) with two plugins:

- **tdd-team**: an orchestrator that takes a GitHub issue from branch to pull request through strict TDD, parallel reviews and derived semantic versioning, using 25 least-privilege agents.
- **reviewer-team**: a review lead and 9 least-privilege agents that validate every open pull request on its exact head sha, post questions and corrections for the tdd-team, and mark it ready to merge when nothing is open (or merge it, in repositories that opt in). Details: [plugins/reviewer-team/README.md](plugins/reviewer-team/README.md).

The setup guide below goes from a bare Mac to a repository where the tdd-team opens PRs, CI cuts releases, and reviewer-team reviews (and optionally merges) every night. Steps 1 to 3 are needed once per Mac; steps 4 to 9 once per repository. Every command is meant to be copied as is, after setting the variables in step 4.

- [Setup guide](#setup-guide)
  1. [Install the tools](#1-install-the-tools)
  2. [Install the plugins](#2-install-the-plugins)
  3. [Global CLAUDE.md, settings and alias](#3-global-claudemd-settings-and-alias)
  4. [Prepare the repository](#4-prepare-the-repository)
  5. [Run /tdd-team:init](#5-run-tdd-teaminit)
  6. [Fine-grained token for CI releases](#6-fine-grained-token-for-ci-releases)
  7. [Protect the default branch with a ruleset](#7-protect-the-default-branch-with-a-ruleset)
  8. [Merge the setup and cut the first CI release](#8-merge-the-setup-and-cut-the-first-ci-release)
  9. [reviewer-team: review, opt-in merge, nightly loop](#9-reviewer-team-review-opt-in-merge-nightly-loop)
  10. [Daily use](#10-daily-use)
  11. [Update the plugins](#11-update-the-plugins)
- [Reference](#reference): repository layout, pipeline, mutation testing, run report, releases, [small clean-ups](#small-clean-ups-the-boy-scout-rule), least privilege, tests, releasing this repository

# Setup guide

## 1. Install the tools

macOS with Homebrew. Claude Code itself must be recent (the `--marketplace` install form needs v2.1.292 or later; `claude --version`).

```sh
brew install gh jq git
gh auth login            # GitHub.com, HTTPS, log in with a browser
gh auth setup-git        # lets git (and Claude Code) clone the private marketplace with gh's credentials
claude --version
```

## 2. Install the plugins

From your shell (adds the marketplace on first use, user scope):

```sh
claude plugin install tdd-team --marketplace cedric06nice/claude-agent-team
claude plugin install reviewer-team --marketplace cedric06nice/claude-agent-team
claude plugin list       # both show Version 1.x.y, Scope user, Status enabled
```

The same from inside a `claude` session:

```
/plugin install tdd-team --marketplace cedric06nice/claude-agent-team
/plugin install reviewer-team --marketplace cedric06nice/claude-agent-team
/reload-plugins
```

Both plugins always carry the same version. Set two variables to their installed folders; the later steps use them. `claude plugin list --json` knows where each one is installed, so nothing here depends on the cache layout or a version number:

```sh
TDD=$(claude plugin list --json | jq -r '.[] | select(.id | startswith("tdd-team@")) | .installPath')
REV=$(claude plugin list --json | jq -r '.[] | select(.id | startswith("reviewer-team@")) | .installPath')
ls "$TDD/scripts" "$REV/scripts"   # tdd-init, tdd-release, … and review-loop, review-merge, …
```

Agents, hooks and skills call every plugin script by its full path, `"${CLAUDE_PLUGIN_ROOT}/scripts/<name>"`; nothing relies on `PATH`. In your own terminal use `"$TDD/scripts/…"` and `"$REV/scripts/…"`, or link the commands you type yourself into a folder on your `PATH` (optional):

```sh
"$TDD/scripts/install-commands"                 # links tdd-issue, tdd-report, … into ~/.local/bin
"$REV/scripts/install-commands"                 # links review-loop, review-merge, …
"$REV/scripts/install-commands" --dir ~/bin     # any folder inside your home folder; --dry-run shows what it would do
"$TDD/scripts/install-commands" --uninstall     # removes only the links it made
```

It never writes outside your home folder, prints each link it makes, and leaves an existing file of the same name alone. The links point at the installed version: run it again after a plugin update.

### Upgrading from 2.x (campaigns)

3.0.0 changes how a campaign runs. A project worked one issue at a time needs nothing new: its `paths.json` stays valid.

- **Finish or drop a running 2.x campaign first.** Its record has no list of files per unit, so 3.0.0 cannot take it over. Remove its worktrees with 2.x (`scripts/worktree remove`) before you update.
- **Start a campaign with `/tdd-team:campaign`**, in a normal session of the repository. The `campaign`, `worktree-manager` and `session-launcher` agents and the `worktree` and `launch-unit` scripts are gone: `claude --agent campaign` no longer works. The app now makes each unit's worktree and session.
- **`campaign.worktree_root` and `campaign.copy_untracked` are no longer read.** `campaign.max_parallel` and `campaign.max_simulators` are (`max_devices_running` still works as the latter's old name).
- **Values of one computer go in `.claude/paths.local.json`**, which git ignores, and `paths.json` keeps what everyone shares.
- **If you call `scripts/campaign` yourself:** a unit now needs `--files`, and an approval needs your words and where you wrote them.

### Upgrading from 1.x (`bin/` → `scripts/`)

2.0.0 moves every plugin command from `bin/` to `scripts/`, because claude.ai and the desktop app refuse a plugin with a `bin/` folder ("2 plugins failed validation"). Commands are no longer on the Bash `PATH` inside sessions; agents call them by path, so nothing changes for a pipeline run. Two things outside sessions need one step each:

- **The nightly loop.** launchd runs a copy that `scripts/review-loop install` made, so it keeps working, but frozen at the old version. Regenerate it from the new version with the same repositories and times (`status` lists them):
  ```sh
  "$REV/scripts/review-loop" status
  "$REV/scripts/review-loop" install --at 02:00 ~/path/to/repo …   # the times and folders status printed
  ```
  A cron line or script of your own that calls `…/bin/review-loop` or any other `…/bin/<name>` must point at `…/scripts/<name>` instead.
- **Your shell.** If you called `tdd-report`, `review-merge` etc. by name, run `install-commands` above, or use `"$TDD/scripts/<name>"`.

## 3. Global CLAUDE.md, settings and alias

Once per Mac. The global `CLAUDE.md` holds the hard rules every agent follows (no push without your yes, no force-push, never merge, commit format, no AI attribution).

```sh
mkdir -p ~/.claude

# CLAUDE.md: copy it if you have none, otherwise merge its sections into yours by hand
[ -f ~/.claude/CLAUDE.md ] || cp "$TDD/templates/global/CLAUDE.md" ~/.claude/CLAUDE.md
diff ~/.claude/CLAUDE.md "$TDD/templates/global/CLAUDE.md"

# settings.json: deep-merge the template (one env key: CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH=1)
[ -f ~/.claude/settings.json ] || echo '{}' > ~/.claude/settings.json
jq -s '.[0] * .[1]' ~/.claude/settings.json "$TDD/templates/global/settings.json" > /tmp/claude-settings.json \
  && mv /tmp/claude-settings.json ~/.claude/settings.json

# the tdd alias
echo "alias tdd='claude --agent tdd-team:orchestrator'" >> ~/.zshrc && source ~/.zshrc
```

Only if you will let reviewer-team merge or push on its own (step 9b/9c): the global rules say "never merge a PR" and "never push without my approval", and the agents obey them. Add this exception under **Hard rules** in `~/.claude/CLAUDE.md`, word for word or in your own words, but keep it this narrow:

```markdown
- Exception, reviewer-team only: in a repository whose `.claude/reviewer.json` on the default branch says `"merge": "auto"`, `scripts/review-merge N` may merge that PR after my yes in the session, and in a scheduled run (`REVIEWER_TEAM_LOOP` set) without me only when it also says `"loop_merge": "auto"`. Where it says `"loop": "address"`, a scheduled `Address review on PR #N` run may push that PR's own branch and post its replies without asking. Never the default branch, never `--force`.
```

## 4. Prepare the repository

Set these once in the terminal you use for the rest of the guide:

```sh
REPO=cedric06nice/my-app                 # owner/name on GitHub
DIR=~/Developer/my-app                   # local clone (keep it out of iCloud Drive)
cd "$DIR"
DEF=$(gh repo view "$REPO" --json defaultBranchRef --jq .defaultBranchRef.name); echo "$DEF"
```

The team computes versions from the latest `vX.Y.Z` tag. If the repository has none, tag the last release (or the current commit as `v0.1.0`) and push it:

```sh
git tag --list 'v[0-9]*' --sort=-v:refname | head -n 1     # empty → create one:
git tag v0.1.0 && git push origin v0.1.0
```

## 5. Run /tdd-team:init

Run it from a **plain** `claude` session in the repository, not from `tdd`: the guard blocks the orchestrator from writing these files.

```sh
cd "$DIR" && claude
```

Then, in the session, one of:

```
/tdd-team:init ci                  # detect the stack, CI releases (recommended, needed for reviewer-team merges)
/tdd-team:init typescript ci       # or name the stack: swift | flutter | typescript
/tdd-team:init                     # releases from the feature branch instead (🔖 commit on every branch)
```

It runs `scripts/tdd-init` (`--stack …`, `--release ci|branch`, `--force`; it never overwrites without `--force`, and asks you first) and writes:

| File | What | Committed |
|---|---|---|
| `.claude/paths.json` | the stack's folders and commands (test, extra test suites, coverage, lint, format, mutation, …), `coverage_min`, `release` | yes |
| `CLAUDE.md` | template sections merged in; existing sections are never rewritten | yes |
| `.claude/settings.local.json` | the Bash sandbox for this repository (per machine), and [waiting for agents](#waiting-for-agents) | no (git-ignored) |
| `.github/workflows/tdd-release.yml`, `tdd-pr-title.yml` | with `ci` only: the release PR and the PR title check | yes |
| `stryker.config.json` | TypeScript only: mutation testing config | yes |

Then finish what it asks for, in the same session:

- Check `.claude/paths.json`: `src` and `test` folders exist, every command runs, `coverage_min` ≥ 75. Swift: replace every `MyApp` init could not fill in, here and in `CLAUDE.md` (it lists them; scheme from `xcodebuild -list`, simulator from `xcrun simctl list devices available`). A SwiftPM package needs `--disable-sandbox` after `swift build` / `swift test`.
- Extra test runners (optional): `commands.test_suites` maps a suite name (`[a-z0-9_-]+`) to a command, for tests the main `test` command does not run, such as shell tests next to `xcodebuild`:
  ```json
  "commands": {
    "test": "xcodebuild test -scheme MyApp …",
    "test_suites": { "shell": "zsh -f tools/screenshots/tests/run.zsh" }
  }
  ```
  Every agent that may run `test` may run any suite (plain arguments may follow, nothing the shell would interpret). test-writer, implementer and refactorer run the suite that covers what they are changing instead of the full `test`; the verifier runs `test` plus every suite (one marked `"final": true` last, once), reports each as `SUITE <name>: passed|failed`, and a failing suite fails the gate. Coverage still comes only from `test`. Suites run inside the Bash sandbox like `test`, so pick a command that works there. Keep the suite's test files under the `test` globs (test-writer writes only there) and the code it tests under `src`. A malformed name or command is ignored, and the guard names it when it refuses the call.
- Targeted tests (2.1.0): the templates set `commands.test_targeted` (the test command with a `{tests}` placeholder), `coverage_changed_min` and, for Flutter and TypeScript, `coverage_file`. Inner loops then run only the tests a change touches, and the full suite runs once before approval. Projects set up before 2.1.0 keep working on the full suite: add these keys by hand (see [Targeted tests](plugins/tdd-team/README.md#targeted-tests)).
- UI tests (3.5.0): give them a suite marked `"final": true`, so they run whole only once, as the last step, and unit tests carry the coverage. Init writes it for a new project that has UI tests and points it out in an older one. See [Unit tests first](plugins/tdd-team/README.md#unit-tests-first).
- Small clean-ups (optional, off by default): `"boy_scout": true` lets a run also tidy a few old names, dead code and comments in the files it changes, in a commit of their own. See [Small clean-ups](#small-clean-ups-the-boy-scout-rule) before you turn it on.
- Fill in **Stack** and **Release notes** in `CLAUDE.md`.
- Install the mutation tool it prints yourself: `bun add -d @stryker-mutator/core` (TypeScript), `dart pub add dev:mutation_test` (Flutter), `brew install muter-mutation-testing/formulae/muter` (Swift; init offers to run it and `muter init` for you, with `--install-mutation`, after your yes). Leave `mutation_min` unset until a few runs show real scores.
- Restart `claude` once: the sandbox is on from the next session (`/sandbox` shows it).

Don't commit yet if you chose `ci`: steps 6 and 7 come first, then step 8 merges it all.

## 6. Fine-grained token for CI releases

Only with `ci`. The release workflow pushes `release/next`, opens the release PR and pushes the tag. A PR or tag made with the default `GITHUB_TOKEN` starts no workflow, so it needs your own token.

1. Open <https://github.com/settings/personal-access-tokens/new>.
2. **Token name**: `release token for my-app`. **Expiration**: your choice (a year is fine; you get an email before it expires). **Resource owner**: you.
3. **Repository access**: *Only select repositories* → this repository only.
4. **Permissions → Repository permissions**:
   - **Contents**: Read and write
   - **Pull requests**: Read and write
   - **Metadata**: Read-only (added automatically)
   
   Nothing else: no Workflows, no Administration, no account permissions.
5. **Generate token**, copy it, then store it as the repository secret (gh asks for the value, paste it):

```sh
gh secret set TDD_RELEASE_TOKEN --repo "$REPO"
gh secret list --repo "$REPO"             # TDD_RELEASE_TOKEN is listed
```

While `cedric06nice/claude-agent-team` is private, let your own repositories use its actions (`actions/release`, `actions/pr-title`). Once, for all of them:

```sh
gh api -X PUT repos/cedric06nice/claude-agent-team/actions/permissions/access -f access_level=user
gh api repos/cedric06nice/claude-agent-team/actions/permissions/access    # {"access_level":"user"}
```

When the token expires, create a new one the same way and run `gh secret set TDD_RELEASE_TOKEN --repo "$REPO"` again.

## 7. Protect the default branch with a ruleset

The `tdd-team` ruleset makes the default branch PR-only: squash merges only, open review threads resolved, the PR title check (`title`) and your CI green on a branch that is up to date, no force-push, no deletion. Repository admins (you) stay on the bypass list. On a private repository rulesets need a paid GitHub plan (Pro is enough).

Your CI's check names, once CI has run on the default branch (leave out `release`, which only runs after a merge):

```sh
gh api "repos/$REPO/commits/$DEF/check-runs" --jq '.check_runs[].name' | sort -u
```

Create the ruleset with `title` plus those checks:

```sh
CHECKS=$(gh api "repos/$REPO/commits/$DEF/check-runs" \
  --jq '[.check_runs[].name | select(. != "release")] + ["title"] | unique | map({context: .})')
echo "$CHECKS"

jq -n --argjson checks "$CHECKS" '{
  name: "tdd-team", target: "branch", enforcement: "active",
  conditions: {ref_name: {include: ["~DEFAULT_BRANCH"], exclude: []}},
  bypass_actors: [{actor_id: 5, actor_type: "RepositoryRole", bypass_mode: "always"}],
  rules: [
    {type: "deletion"}, {type: "non_fast_forward"},
    {type: "pull_request", parameters: {required_approving_review_count: 0,
      dismiss_stale_reviews_on_push: false, require_code_owner_review: false,
      require_last_push_approval: false, required_review_thread_resolution: true,
      allowed_merge_methods: ["squash"]}},
    {type: "required_status_checks", parameters: {strict_required_status_checks_policy: true,
      required_status_checks: $checks}}]}' \
| gh api -X POST "repos/$REPO/rulesets" --input -
```

This is the same ruleset `/tdd-team:init ci` prints, with your CI checks filled in. Keep `required_approving_review_count` at 0: reviews are posted with your own gh, so GitHub never counts them as approvals.

Check it:

```sh
gh api "repos/$REPO/rulesets" --jq '.[] | "\(.id) \(.name) \(.enforcement)"'
gh api "repos/$REPO/rules/branches/$DEF" --jq '.[].type' | sort -u
# deletion, non_fast_forward, pull_request, required_status_checks
```

To change a ruleset later (new CI job, say), delete it and run the create command again:

```sh
gh api -X DELETE "repos/$REPO/rulesets/<id>"
```

Also set the repository's merge options to match (squash only, delete merged branches):

```sh
gh repo edit "$REPO" --enable-squash-merge --enable-merge-commit=false --enable-rebase-merge=false --delete-branch-on-merge
```

## 8. Merge the setup and cut the first CI release

Commit the init files on a branch, open a PR and merge it. With the ruleset active this is the first PR it checks:

```sh
cd "$DIR"
COV=82.41                                   # your current coverage, from paths.json's coverage command
git switch -c chore/tdd-team-setup
git add .claude/paths.json CLAUDE.md
[ -d .github/workflows ] && git add .github/workflows
[ -f stryker.config.json ] && git add stryker.config.json
git status --short                          # .claude/settings.local.json must not be staged
git commit -m "🔧 chore: set up tdd-team (coverage: $COV%)"
git push -u origin chore/tdd-team-setup
gh pr create --title "🔧 chore: set up tdd-team (coverage: $COV%)" --body "tdd-team setup"
gh pr checks --watch && gh pr merge --squash --delete-branch
```

From then on, with `ci`:

- every merge to the default branch runs `tdd-release`: it opens or rebuilds the release PR `🔖 chore(release): X.Y.Z` on branch `release/next` (version files, build number, `CHANGELOG.md`). A merge with nothing to release (only `chore`, `docs`, …) opens none.
- you release by merging that PR; the workflow then pushes the `vX.Y.Z` tag.

```sh
gh pr list --repo "$REPO" --head release/next        # the release PR
gh run list --repo "$REPO" --workflow tdd-release     # the workflow runs
git fetch --tags && git tag --list 'v*' --sort=-v:refname | head -n 3
```

Without `ci` (release `branch`): each feature branch carries its own 🔖 release commit, and after you merge you tag it yourself: `git switch "$DEF" && git pull && git tag vX.Y.Z && git push origin vX.Y.Z`.

## 9. reviewer-team: review, opt-in merge, nightly loop

reviewer-team reads the same `.claude/paths.json` and runs in the same sandbox, so steps 4 to 8 must be done first.

### 9a. Review by hand

```sh
cd "$DIR" && claude --agent reviewer-team:review-lead
```

Then ask `Review open PRs` or `Review PR #12`. It shows every verdict and finding and posts nothing until you say yes. A clean PR gets the `reviewer-team/verdict` success status and the `ready-to-merge` label, and you merge it.

### 9b. Let reviewer-team merge (opt-in, per repository)

Needs release `ci` (step 5) and the `tdd-team` ruleset (step 7). Add a second ruleset that requires the verdict on every PR, yours included:

```sh
gh api -X POST "repos/$REPO/rulesets" --input - <<'JSON'
{"name": "reviewer-team", "target": "branch", "enforcement": "active",
 "conditions": {"ref_name": {"include": ["~DEFAULT_BRANCH"], "exclude": []}},
 "bypass_actors": [{"actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "always"}],
 "rules": [{"type": "required_status_checks", "parameters": {"strict_required_status_checks_policy": true,
   "required_status_checks": [{"context": "reviewer-team/verdict"}]}}]}
JSON
```

Then commit `.claude/reviewer.json` on the default branch, through a PR (reviewer-team reads it from the default branch only, so a PR can never opt itself in):

```json
{"merge": "auto", "loop": "address", "loop_merge": "auto", "protected": ["src/billing/"]}
```

| Key | Values | Effect |
|---|---|---|
| `merge` | `ready` (default), `auto` | `auto`: after your yes in a review session, `scripts/review-merge N` squash-merges a clean PR |
| `loop` | `review` (default), `address` | scheduled runs only: `address` lets the loop run the tdd-team on PRs with open findings and push their fixes and replies |
| `loop_merge` | `off` (default), `auto` | scheduled runs only: with `"merge": "auto"`, lets the loop merge with nobody at the keyboard |
| `protected` | list of paths | PRs touching them always come to you (on top of `.github/`, `.claude/`, `CODEOWNERS`, `guard.sh`) |

Start with `{"merge": "auto"}` alone and add the loop keys once you trust it.

```sh
cd "$DIR" && git switch "$DEF" && git pull
git switch -c chore/reviewer-merge
echo '{"merge": "auto"}' > .claude/reviewer.json
git add .claude/reviewer.json && git commit -m "🔧 chore: let reviewer-team merge (coverage: $COV%)"
git push -u origin chore/reviewer-merge
gh pr create --title "🔧 chore: let reviewer-team merge (coverage: $COV%)" --body "Opt in to reviewer-team merges"
# merge it yourself (gh pr merge --squash --delete-branch), then check what reviewer-team sees:
git switch "$DEF" && git pull
"$REV/scripts/review-merge" mode       # auto = merges allowed; ready = it only labels; otherwise the reason
```

Every merge still needs all the rails in [the reviewer-team README](plugins/reviewer-team/README.md#merging): the validated head sha, a success verdict with nothing said after it, green checks, no `hold` or `needs-owner`, no open thread, at most 400 changed lines and 3 merges a day, never `release/next`. Merges are logged in `.git/reviewer-team/merges.jsonl`. Add the global `CLAUDE.md` exception from step 3.

### 9c. The nightly loop

`review-loop` runs reviewer-team (and, with `"loop": "address"`, the tdd-team) from launchd on your Mac. Install it from a terminal where `claude`, `gh` and `jq` are on your `PATH`: install saves that `PATH` into the launchd job.

```sh
"$REV/scripts/review-loop" run --dry-run "$DIR"                  # what a pass would start; changes nothing
"$REV/scripts/review-loop" install --at 02:00 "$DIR"            # more repositories: list them all; more runs: another --at
"$REV/scripts/review-loop" status                               # schedule, repositories, loaded: yes, last log lines
```

`install` replaces the previous job, so always list every repository and time in one command. It copies the script to `~/Library/Application Support/reviewer-team/`: run `install` again after every plugin update. The Mac must be awake (launchd runs a missed time when it wakes); keep the clone's working tree clean, or the address step is skipped.

Each pass, per repository, at most 3 rounds: review all open PRs and post (merge only with `"loop_merge": "auto"`), address PRs labelled `reviewer:changes` / `reviewer:questions` (with `"loop": "address"`, at most 3 a day per PR), update clean PRs that fell behind, then review again if anything was pushed or merged.

Read what it did:

```sh
less "$DIR/.git/reviewer-team/loop/report.md"              # one section per pass: mode, PRs pushed/merged, skips, exit
ls -t "$DIR/.git/reviewer-team/loop/" | head                # each pass's folder holds every session's full output
tail -n 50 ~/Library/Logs/reviewer-team/loop.log            # the launchd log
cat "$DIR/.git/reviewer-team/report.md"                     # last review run: verdicts, runs per role, refusals
cat "$DIR/.git/reviewer-team/merges.jsonl"                  # merges, "by": "loop" for unattended ones
```

Stop it:

```sh
touch "$DIR/.git/reviewer-team/STOP"     # kill switch: the loop skips this repository and review-merge refuses every merge
rm "$DIR/.git/reviewer-team/STOP"        # back on
"$REV/scripts/review-loop" uninstall         # remove the launchd job entirely
gh pr edit 12 --add-label hold           # leave one PR alone (create the label once: gh label create hold)
```

## 10. Daily use

```sh
cd "$DIR" && tdd                         # = claude --agent tdd-team:orchestrator
```

- `42` or `Issue #42`: issue → branch → TDD → reviews → run report → **your yes** → push + PR.
- `/tdd-team:ready`, in a plain session: checks the open issues, asks you what they leave open, and labels the clear ones `ready` ([how](plugins/tdd-team/README.md#issues-ready-to-build)).
- `/tdd-team:daily`, once in a plain session and then on a schedule: works the ready issues one by one up to their pull requests, without asking ([how](plugins/tdd-team/README.md#the-daily-campaign-ready-issues-without-you)).
- `Address review on PR #12`: works reviewer-team's corrections and questions, then after your yes pushes and replies.
- `What's been found?` / `Work the next found item`: lists, or picks up, problems earlier runs recorded but did not fix.
- `Resume issue #42`: continues a run whose session ended (or use `claude --resume`).
- Run report of any branch: `"$TDD/scripts/tdd-report" --branch feat/my-branch` (also at `.git/tdd-team/report.md`). What each branch cost: `"$TDD/scripts/tdd-report" --all`.
- `/tdd-team:fix-build`: manual build-fix loop in a plain session.

## 11. Update the plugins

```sh
claude plugin marketplace update cedric06nice-tools
claude plugin update tdd-team@cedric06nice-tools
claude plugin update reviewer-team@cedric06nice-tools
claude plugin list                        # note the new version, then set V, TDD and REV again (step 2)
"$REV/scripts/review-loop" install --at 02:00 "$DIR"            # re-copy the loop script, same repos and times as before
```

Then, in each repository using CI releases, move the workflows to the new version: rerun `/tdd-team:init ci` in a plain `claude` session (it keeps your files and asks before `--force`), or replace the `@vX.Y.Z` in `.github/workflows/tdd-*.yml` by hand, and merge that through a PR. Restart open sessions, or run `/reload-plugins`.

# Reference

## Repository layout

```
claude-agent-team/
├── .claude-plugin/marketplace.json      marketplace "cedric06nice-tools"
├── actions/
│   ├── release/                         composite action behind tdd-release.yml (release PR + tag)
│   └── pr-title/                        composite action behind tdd-pr-title.yml (squash-title tier)
├── plugins/tdd-team/
│   ├── .claude-plugin/plugin.json       manifest: version, network hosts, icon
│   ├── .claude-plugin/icon.png          the directory listing icon
│   ├── agents/                          orchestrator, campaign planner, decider and unit checker, issue checker + 21 agents
│   ├── scripts/tdd-changelog            writes CHANGELOG.md from git history
│   ├── scripts/tdd-issue                files found problems as issues, or private security advisories on public repos
│   ├── scripts/issue-ready              which open issues can be built as written, and the questions of the others (/tdd-team:ready)
│   ├── scripts/daily                    the run that works ready issues without you: standing yes, next issue, limits (/tdd-team:daily)
│   ├── scripts/tdd-init                 writes .claude/paths.json + merges CLAUDE.md (/tdd-team:init)
│   ├── scripts/tdd-release              computes and writes the next release (CI; --dry-run for agents)
│   ├── scripts/tdd-report               the run report: time, tokens, cost, loops and refusals per role, and the cost per branch
│   ├── scripts/tdd-review               reads a reviewer-team review and posts replies ("Address review on PR #N")
│   ├── skills/campaign, skills/unit     the campaign conductor, and one unit of it, each a session of its own
│   ├── scripts/campaign                 the campaign record: units, order (wait or stack), states, approvals, clean-up
│   ├── scripts/unit                     what a unit reports: status, questions, answers, the finished check
│   ├── scripts/complexity               functions over the complexity limit, for a branch or the whole project
│   ├── scripts/test-audit               what in the tests is worth a look, and the slowest ones of a run
│   ├── scripts/project-review           every quick scan at once, and which review command to run
│   ├── scripts/code-audit               quick scans for mutation testing, layers, concurrency and dead code
│   ├── scripts/project-map, project_map.py  the modules of the project, their types and what uses what
│   ├── scripts/map-for-agent.sh         hook: hands that map to the agents that plan
│   ├── scripts/code_scan.py, code_audit.py, code_props.py  read Swift, Dart and TypeScript source for those
│   ├── scripts/gate                     every check of a verify in one call, with its summary, times and proof per commit
│   ├── scripts/handback.sh              hook: sends an agent back whose report has no status, says other than the gate, or names code that is not there
│   ├── scripts/wait-for-agents.sh       hook: the session waits for the agents it starts (the same file in reviewer-team)
│   ├── scripts/refs-lib.sh              looks up the files, lines and symbols a report names
│   ├── scripts/tests-lib.sh             reads how many tests a run really ran, and which named ones did not
│   ├── scripts/status-lib.sh            how a report's status is read (shared by two hooks)
│   ├── scripts/preflight                everything a campaign's units will need, tried before they start: one list of gaps
│   ├── scripts/worktree-copy            brings the ignored folders a project lists (worktree_copy) into a new worktree
│   ├── scripts/tidy                     the limits of the optional small clean-ups ("boy_scout")
│   ├── scripts/unit-stop.sh             hook: a unit's session never stops without saying how the unit stands
│   ├── scripts/outside.sh               starts the simulator scripts outside the sandbox, and the clean-up of a merged unit, for a call the guard allowed
│   ├── scripts/install-commands         optional: links the commands into a folder on your PATH
│   ├── hooks/hooks.json                 PreToolUse → guard.sh; Agent → handback.sh, wait-for-agents.sh; SessionStart → init-nudge.sh; Subagent* → run-log.sh
│   ├── scripts/guard.sh                 per-agent write paths and allowed commands
│   ├── scripts/run-log.sh               logs each agent run and refusal, rewrites the run report
│   ├── scripts/init-nudge.sh            suggests /tdd-team:init in repos without paths.json; says which names in CLAUDE.md are not true
│   ├── skills/
│   │   ├── daily/                       ready issues one by one, each up to its opened pull request (/tdd-team:daily)
│   │   ├── ready/                       get issues ready before anybody builds them (/tdd-team:ready)
│   │   ├── application-versioning/      commit, version, release-notes workflow
│   │   ├── fix-build/                   manual build-fix loop (/tdd-team:fix-build)
│   │   ├── cyclomatic-complexity-review/  existing functions under the limit (/tdd-team:cyclomatic-complexity-review)
│   │   ├── project-review/              which review is worth running (/tdd-team:project-review)
│   │   ├── mutation-review/, architecture-review/, concurrency-review/, dead-code-review/
│   │   ├── tests-review/                existing tests put in order (/tdd-team:tests-review)
│   │   └── init/                        set a repository up (/tdd-team:init)
│   └── templates/
│       ├── global/CLAUDE.md             → merge into ~/.claude/CLAUDE.md
│       ├── global/settings.json         → merge into ~/.claude/settings.json
│       └── project/                     → written into each repository by /tdd-team:init
│           ├── CLAUDE.md
│           ├── github/workflows/        tdd-release.yml, tdd-pr-title.yml (--release ci)
│           ├── flutter/.claude/paths.json
│           ├── swift/.claude/paths.json
│           └── typescript/.claude/paths.json
├── plugins/reviewer-team/
│   ├── .claude-plugin/plugin.json       manifest: version, network hosts, icon
│   ├── .claude-plugin/icon.png          the directory listing icon
│   ├── agents/                          review-lead + 9 agents
│   ├── scripts/review-gh                the only GitHub calls: PRs, threads, COMMENT review, status, labels
│   ├── scripts/review-workspace         a PR's worktree at its head sha, with diff, files, commits, threads
│   ├── scripts/review-run               runs a paths.json gate (from the default branch) in that worktree
│   ├── scripts/review-merge             squash-merges a validated PR, only where the repository opted in
│   ├── scripts/review-loop              the scheduled run from launchd: review, address, opt-in merge
│   ├── scripts/review-report            the run report: verdicts, runs per role, refusals
│   ├── scripts/install-commands         optional: links the commands into a folder on your PATH
│   ├── hooks/hooks.json                 PreToolUse → guard.sh; Agent → wait-for-agents.sh; Subagent* → run-log.sh
│   ├── lib/shell-words.sh               the guard's word splitter, shared with review-run
│   ├── scripts/guard.sh                 per-agent commands and the one writable file
│   └── scripts/run-log.sh               logs each agent run and refusal, rewrites the run report
```

## Pipeline

| # | Stage | Agents (‖ = parallel) |
|---|---|---|
| 1 | Plan + branch | requirements-analyst ‖ branch-preparer → architect |
| 2 | RED | test-writer × 3 (domain ‖ data ‖ presentation) ‖ implementer for the [stubs](plugins/tdd-team/README.md#red-every-new-test-fails-on-its-own-assertion), when the plan has a new type, function or file |
| 2b | Test review | test-reviewer (gaps → test-writer, stubs → implementer) |
| 3 | GREEN | implementer × 3 (domain ‖ data ‖ presentation) |
| 4 | Verify | verifier (tests, lint, [function complexity](plugins/tdd-team/README.md#function-complexity), coverage, then mutation testing on the changed files; survivors → test-writer when `mutation_min` is set) |
| 5 | Review | code-reviewer ‖ architecture-guard ‖ security-reviewer ‖ comment-cleaner |
| 6 | Refactor + docs | refactorer → verifier → doc-writer |
| 7 | Integrate | committer → (only with [`boy_scout`](#small-clean-ups-the-boy-scout-rule): refactorer → verifier → committer) → merge-guard → version-manager |
| 8 | Ship | **you approve** (with the run report and the found items) → issue-filer (found items) → git-publisher (push branch + PR) |

## Checked references

An agent that works on a large project sometimes names a file or function that is not there. In a plan that is expensive: tests and code get written on it. So what a report names is looked up by a script (`scripts/handback.sh` and `scripts/refs-lib.sh`), which costs no tokens unless something is wrong.

- **The architect's plan** ends with a REFERENCES list: `path:line symbol` for everything existing it relies on, `NEW path symbol` for what the change makes, `UNKNOWN: what` for what it could not find. The file must exist, have that line and hold that symbol. If not, the architect gets the list back once. Still wrong, the plan is handed over as `blocked`, a hook refuses to start `test-writer` and `implementer`, and you are asked what is meant.
- **Findings and stories**: a `file:line` cited by a reviewer, the test-reviewer or the analyst must exist (a file or line the branch removed counts). If not, it goes back once; what is still not there is marked `NOT FOUND` and the finding is dropped.
- **Unknown is an answer**: every agent may hand back `UNKNOWN: …`. The orchestrator has it looked up or asks you, and never fills it in.
- **Acceptance criteria** each quote the sentence of the issue they come from, or say `inferred`. An inferred one that changes what you see or what is stored is asked first.

The check knows that a symbol is in the file, not that it does what the plan says: tests and reviews are for that. A name in the plan's text without a line, and outside the list, is not checked.

**Language server (optional, recommended on large projects).** With a code intelligence plugin the agents look up definitions and uses instead of searching for text, and see type errors after each edit. In a terminal session: `/plugin install swift-lsp@claude-plugins-official` (`sourcekit-lsp` comes with Xcode), or `/plugin install typescript-lsp@claude-plugins-official` after `npm install -g typescript-language-server typescript`. There is no official one for Dart. It does not run in cloud sessions; without it the agents read files as before. See [Code intelligence plugins](https://code.claude.com/docs/en/plugins/code-intelligence).

## Found items

**Small older problems are fixed on the spot.** When a reviewer finds a bug, a missing test or a debt that was there before, in a file the branch changes anyway, and the fix takes about 15 lines and has one right answer, the run fixes it: at most five, a failing test first when behaviour changes, in a commit of its own unless it shares a file with the change. The approval summary and the pull request list them under "Older problems fixed here". Security problems, larger fixes, other files and anything that needs a decision of yours are never fixed that way.

The other problems the run sees are recorded instead of lost or fixed out of scope: reviewers report problems that predate the change as `[found]`, and the orchestrator adds `should` findings it dropped, mutants that survive without a `mutation_min` gate, questions you postponed and loop limits you stopped at. At approval it lists them; after your yes `issue-filer` files each through `scripts/tdd-issue`: a GitHub issue labelled `tdd-team:found` and `tdd-team:<kind>` (`bug`, `debt`, `test`, `docs`, `question`), with a hidden `<!-- tdd-team:found v1 {...} -->` block (kind, fingerprint, files) that tools can read back. The same item is never filed twice, and one closed as *not planned* is not filed again. A security problem is fixed on the branch when it is in the change's own lines; one that predates it becomes a **draft private security advisory** when the repository is public (it needs an admin or security-manager gh login, and is never downgraded to a public issue: a refusal stops and tells you), or an issue labelled `security` when the repository is private. The PR body links the filed issues and never names an advisory. At the start of each run the analyst runs `scripts/tdd-issue list` and the orchestrator asks whether related found items should be fixed on the same branch (`Closes #31`).

## Small clean-ups (the Boy Scout Rule)

The Boy Scout Rule says: leave the code a little cleaner than you found it. By default tdd-team does not follow it. A run changes what its issue asks for and fixes small older problems in the same files (see [found items](#found-items)), but leaves alone what is only untidy. The cost is that an outdated comment becomes an issue with a whole run of its own.

This setting is the middle way. When it is on, a run may also fix a few tiny older problems in the files it is already changing. **It is off unless you turn it on, and with it off nothing changes.**

**Turn it on** for a repository, in `.claude/paths.json` (commit it, so it holds for everyone):

```json
"boy_scout": true
```

Remove the line, or set it to `false`, to turn it off. It cannot be set for one computer only in `paths.local.json`.

**What it may tidy.** At most five problems per run, each one of these:

- a poor name that is used in that one file only;
- dead code: something nothing in the project refers to;
- a comment that is outdated, or only repeats what the code says.

**What it never touches:**

- a file the branch was not already changing, or one the branch itself added;
- tests, documents, version files, release notes and settings;
- code in a file that no test covers;
- bugs, security problems and public names: small bugs are fixed as older problems, with a test, and the rest stay found items for you to decide on;
- anything that would change what the program does.

It also never runs on a security unit, on a branch that is already pushed, or while addressing a review.

**What you see.** The clean-ups come after the feature's own commits, together in one commit that starts with "tidy". For an issue about a cart total:

```
✨ feat(cart): show the total with tax (coverage: 84.10%)
♻️ refactor(cart): tidy an old name and a stale comment (coverage: 84.10%)
```

They are listed when you are asked to approve the push, and again in the pull request:

```
Small clean-ups, in their own commit (3f2a91c):
- src/cart.ts: renamed the local `x2` to `taxRate`
- src/cart.ts: removed a comment about a discount that no longer exists
```

Don't want them in this pull request? Say so when you are asked to approve, or undo that one commit later with `git revert 3f2a91c`: the feature does not depend on it. A clean-up never changes the version number and does not appear in the changelog.

**How the limits are kept.** A script, not only instructions, checks these before the commit is allowed: which files changed, that none was added or deleted, at most 40 changed lines (added and removed together), and that the clean-up is one separate commit. That behaviour stays the same is not something a script can prove. For that, a second agent reads every change, the tests that cover those files run unchanged, and the full test suite runs again before you are asked. If any of it fails, the clean-up is dropped, the feature goes on without it, and the problem is listed as a found item.

**What it costs.** A few extra minutes per run that finds something to tidy, and one more run of your full test suite when the branch would not have needed one anyway. In a [campaign](plugins/tdd-team/README.md#campaigns) that last full run happens in any case. Units still never touch each other's files, because a clean-up stays inside the files its own unit changed.

## Simulator runs

`simulator-runner` runs one targeted `xcodebuild test` on a simulator so you don't have to type it on the Mac: a single test or class, a named simulator, a test plan, a result bundle you want to keep. Ask in any session where the plugin is on, including the plain `claude` session you reach through Remote Control from your phone: "run `SwiftQuestUITests/DuoPoseUITests/testLessonsInEveryPose` on iPhone Duo, bundle duo-dark-6". It checks the simulator exists (`xcrun simctl list devices available`), runs once with `-resultBundlePath build/<name>.xcresult` (a new name each run), reads the failures from the bundle, exports the failing tests' screenshots into `build/<name>-attachments/` and looks at them, then reports a verdict line, each failure with its message, `file:line` and what the screenshot shows, the bundle path and the exact command. Ask for dark or light mode and it sets that simulator's appearance first (`xcrun simctl ui <udid> appearance dark`, booting it by UDID if needed) and sets it back afterwards. simctl can't reach the simulator service inside the Bash sandbox, so init excludes `xcrun simctl ui *` and `xcrun simctl boot *` from it, as it does `simctl list`; in a repository set up before v1.23.0 rerun `/tdd-team:init` once (the session-start reminder names the missing entries). It runs in the background, so the session stays free while the simulator works, and it never edits anything. The orchestrator uses it too, instead of handing you a command.

Two settings decide whether it can finish without you at the keyboard:
- `xcodebuild test` runs outside the sandbox (xctest needs a pseudo-terminal), so Claude Code asks before each run; through Remote Control the prompt reaches your phone. To skip it, add `"permissions": {"allow": ["Bash(xcodebuild test *)"]}` to the project's `.claude/settings.local.json`. That rule also lets the main session run any `xcodebuild test` without asking; inside tdd-team agents the guard still holds them to the allowlist below.
- A Bash call stops after 10 minutes by default. For longer UI suites raise it with `"env": {"BASH_MAX_TIMEOUT_MS": "3600000"}` in the same file.

## Mutation testing

**Not wanted?** Put `"mutation": false` at the top level of `.claude/paths.json`. No step then runs, asks for, checks or reports mutation testing: not the verifier, a campaign's preflight or finished check, the project review, init or reviewer-team. The other mutation settings may stay; they are ignored until the line is gone. It is a choice for the whole project, so `paths.local.json` cannot make it. Leaving `commands.mutation` out skips the runs as well, but init and the project review then keep offering it.

`paths.json` → `commands.mutation` runs after the other checks, on the source files the branch changed: Stryker (command runner on `bun test`, `stryker.config.json` written by init) for TypeScript, `mutation_test` for Flutter, Muter for Swift (excluded from the sandbox like `xcodebuild test`, which it runs per mutant). The verifier runs it through `scripts/device-run`: one mutation job at a time on the computer, on the branch's own simulator whatever device `muter.conf.yml` names, and the project copies muter leaves are removed. So is what Xcode builds for the mutants: `xcodebuild` is started through `scripts/mutation-tools/xcodebuild`, which keeps it in the copy, because muter would leave a folder in `~/Library/Developer/Xcode/DerivedData` for every mutant. A Swift project without a `devices` list runs muter directly and keeps those folders. For a checkout in Documents, Desktop, Downloads or iCloud Drive those copies are made in `~/Library/Caches/tdd-team/mutation`, since macOS asks before an app may open one of these folders and a run nobody watches would wait for the answer (a package outside the repository, `../Shared`, is not found from there). A Swift project without a `devices` list runs `muter` directly. `scripts/mutation-files --runs` prints the commands to run. The verifier reports `MUTATION: XX.XX%` and every surviving mutant. In a Swift run on changed lines, a mutant that does not compile (`...` changed to `..<` where only a closed range fits) would stop all the others: it is taken out, the rest run, and the report names it as not tested. A campaign unit is ready only when a run on its commit covered every changed source file (`scripts/mutation-files` lists them), whatever the score; a missing or broken tool blocks it with the tool's error and the fix. Without `mutation_min` the run is report-only and the survivors appear in the approval summary; with it, a lower score sends the survivors to test-writer for tests that kill them. Init prints the command to add the tool (`bun add -d @stryker-mutator/core`, `dart pub add dev:mutation_test`, `brew install muter-mutation-testing/formulae/muter`) and installs nothing, except for Swift on your yes: the init skill then reruns `scripts/tdd-init --install-mutation`, which installs muter with Homebrew when it is missing and runs `muter init` when the repository has no `muter.conf.yml`. Homebrew cannot work inside the Bash sandbox, so in a session where it is already on, init says to run the brew command yourself.

**The related tests first (Swift).** Running every test for every mutant is where the time goes, and Muter also runs them all twice before the first mutant. So with a Muter configuration that runs `xcodebuild`, a run first uses only the test classes that belong to the files: those named after a type the file declares, and those that name such a type (`scripts/test-select --files`). Only a mutant they let through is tried against all the tests of the configuration, so none is reported as missed because of the shorter list. The run of a mutant ends at its first failing test, since the rest cannot change the answer (not when the configuration repeats failing tests, `-retry-tests-on-failure`). When another test then fails, all tests run once without a mutant, to be sure that the mutant is the cause; if they fail there too, the run gives no score and names the failing tests. All tests run every time when no class belongs to the files or those classes cannot be run, and the output says so. Code that no test reaches is now tested as well and counts as missed; Muter leaves it out when it can. `mutationTestTimeout` then holds for each of the two steps; without it a step may take three times what its tests take without a mutant, at least two minutes. UI tests do not belong in a mutation run: point `-testPlan` in `muter.conf.yml` at a plan without them, or add `-skip-testing:MyAppUITests` to its `arguments`.

**Only the lines you changed (Swift).** A run on a branch tests only the mutants that touch a line the branch changed, committed or not, and the score is shown as `MUTATION: XX.XX% (changed lines)`. A file you moved is not new: only the lines that changed on the way count, as long as git still recognises it. Muter lists the mutants of the changed files first, without testing them, and the rest are taken out of that list; when none is left, no mutant is tested. An edit of comments, imports or empty lines alone does not even start Muter. Nor does code without anything to mutate start a simulator: Muter first looks at those files alone, within a second. That look misses arithmetic and boundary mutants, so a file with such an operator always gets the real run. `mutation_min` then holds for those mutants. What you give up: a weak test of a line you did not touch no longer shows up on the branch. `/tdd-team:mutation-review` still mutates whole files, and a file counts as reviewed only after such a run. The whole files are also mutated, and the run says why, when `commands.mutation` has other options than `--files-to-mutate`, `-c`, `--skip-coverage` and `--skip-update-check`, or when the configuration cannot be rewritten. A Swift project without a `devices` list still mutates whole files, except those in `mutation_packages` and `mutation_mac`. So do Stryker and `mutation_test`.

**Swift packages without a simulator.** Muter runs the whole test command once per mutant, so an app test plan on a simulator is paid again for each one, also when a package's own tests already catch the mutant. List the packages whose tests run on the Mac, and their files are mutated with `swift test` instead:

```json
"mutation_packages": ["Packages/Core"]
```

Each package needs its own committed `muter.conf.yml`, with `swift` as the executable and `test` as the first argument:

```yaml
executable: /usr/bin/swift
arguments:
- test
- --disable-sandbox
exclude:
- /Tests/
- Package.swift
excludeCalls: []
coverageThreshold: 0
mutationTestTimeout: 120
mutationTestWorkers: 4
```

- `mutationTestWorkers` runs several mutants at once, which Muter only does with `swift`. `mutationTestTimeout` (seconds) must leave room for a mutant that makes the tests slow.
- Files of a package and files of the app are mutated in separate runs, and the score counts all their mutants together. Package runs use no simulator slot, and one goes at a time on the computer.
- What you give up: only the package's own tests count. A mutant that only an app test would catch survives, and code inside `#if os(iOS)` is not compiled on the Mac, so it is not mutated. Leave a package out of the list when that matters more than the time.
- One mutant that does not compile stops a Muter run, which happens with SwiftUI code. A run on changed lines leaves such mutants out by itself, or all of the function around them when Swift does not say which one it is, and lists them as not tested. When it cannot, or in a run on whole files, put `// muter:disable` and `// muter:enable` around that code. `exclude` does not help here, because Muter ignores it for files named on the command line, as these are.
- The setting belongs in `paths.json`, not in `paths.local.json`, so everyone measures the same score. Preflight reports a package whose folder or configuration is missing. reviewer-team follows the setting too, and needs tdd-team installed for it.

**App files on the Mac.** When the app also runs on macOS, its logic files can be mutated there with the app's own tests, which often takes seconds per mutant instead of minutes. List the folders or files:

```json
"mutation_mac": ["MyApp/Services", "MyApp/Features/Cart/CartMath.swift"]
```

They need a committed `muter.mac.conf.yml` beside `muter.conf.yml`:

```yaml
executable: /usr/bin/xcodebuild
arguments:
- test
- -scheme
- MyApp
- -destination
- platform=macOS
- -only-testing:MyAppTests
- CODE_SIGN_STYLE=Manual
- CODE_SIGN_IDENTITY=-
- DEVELOPMENT_TEAM=
- CODE_SIGN_ENTITLEMENTS=
- PRODUCT_BUNDLE_IDENTIFIER=mutation.$(MUTATION_ID_$(TARGET_NAME):default=$(TARGET_NAME:rfc1034identifier))
- MUTATION_ID_MyWidgets=MyApp.Widgets
exclude: []
excludeCalls: []
coverageThreshold: 0
```

- **Your own data.** The app hosts its tests, so on the Mac it would open the data and the iCloud account you use it with. The run is refused unless the file passes `PRODUCT_BUNDLE_IDENTIFIER=` and `CODE_SIGN_ENTITLEMENTS=`. This checks that they are there, not what they say: give a name no installed app has, and no iCloud or app group. Keep the app sandbox on (`ENABLE_APP_SANDBOX` in the project, or an entitlements file with only that); without it, files are not kept apart by the name.
- The identifier reaches every target, the resource bundles of Swift packages too, so keep the target's name in it as above: with one name for all, colours and images of a package are not found and tests fail. An extension's identifier must start with the app's, which is what a `MUTATION_ID_<target>` line is for, one for each extension.
- List logic files, not views. Tests inside `#if os(iOS)` do not exist on the Mac, so a mutant only they would catch survives there. Leave out snapshot tests that have no reference for the Mac with `-skip-testing:`.
- These runs use no simulator slot and take turns with package runs. Each one starts the app on your Mac, so its window may appear, and its container stays in `~/Library/Containers` under the name you gave.
- Files of a listed package go with `mutation_packages`, also inside a `mutation_mac` folder. What is said above about code that does not compile, `paths.json` and preflight holds here too.

## Waiting for agents

The session that leads the agents is the dearest one: every request it makes reads all it has seen so far. Since version 2.1.302 Claude Code starts agents in the background and, with its default settings, a session cannot wait for them. It ends its turn, and each agent that finishes wakes it again, only for it to say what it still waits for. On one large issue 44 of 99 requests were of that kind, 35% of that session's cost.

Two things change that:

- `/tdd-team:init` sets `CLAUDE_CODE_FORK_SUBAGENT` to `0` in `.claude/settings.local.json`, which turns fork mode off, unless one of your settings files already has a value for it. It holds for every session in the repository and starts with the next one. What you lose there: Claude no longer starts forks of a conversation by itself (`/subtask` still works).
- A hook (`scripts/wait-for-agents.sh`) then has the session wait for the plugins' agents. Agents started together still run side by side and come back in one request. `simulator-runner` stays in the background.

While the session waits, what you type is read when the agents are back; press Esc to interrupt. An agent that is sent a second message (`SendMessage`) is never waited for: Claude Code has no way to. That is why each check gets a new verifier, which costs less than one that reads its whole history again.

The run report shows the effect: `Main session: 40 requests, 9 of them without a tool call ($0.40)`.

**Instructions of another project.** A `CLAUDE.md` in a folder above the repository loads in every session and most agents. Init names such files with their size; `--skip-parent-memory` leaves them out of this repository's sessions (`claudeMdExcludes`).

What a session has read is paid for again with every later request, and once more in full when it has been idle for longer than its cache lasts (an hour for the leading session, five minutes for an agent). So the leading session reads reports, not source files or logs; an agent hands over one block and nothing around it; work that comes back later goes to a new agent with a short brief; and the agents that write tests and code run them with `scripts/gate tests`, one call that waits and returns only what failed.

## Run report

Every tdd-team agent run is logged by `scripts/run-log.sh` (SubagentStart hook, and on SubagentStop once `scripts/handback.sh` has checked the report) and every guard refusal by the guard itself, one JSON line each, in `<git-dir>/tdd-team/runs/<session>/events.jsonl`. Each line carries the role, agent id, branch, HEAD sha and time; a stop adds the agent's STATUS and transcript path, and its whole hand-back block is kept beside the log as `<agent-id>.handback`. After each agent stops, `scripts/tdd-report` rewrites `<git-dir>/tdd-team/report.md` for the current branch: runs, model, time, tokens and cost per role, loop counts (test-review, verify, refactor rounds), the time each check of the gate took, and refusals grouped by reason. The session that leads the agents has a line of its own, `main session`: each of its requests counts for the branch it was working towards. The orchestrator shows it at the approval step. Run `scripts/tdd-report [--branch NAME]` yourself to see any branch's run, across sessions when a run was resumed, and `scripts/tdd-report --all` to compare branches: what each one took, its main session and its agents, in every worktree, kept after a worktree is gone. Cost is the tokens at list price, there to compare runs with: it is not your bill, and on a subscription you pay nothing per token. Beside it, `<git-dir>/tdd-team/resume.md` (`scripts/tdd-report --resume`) lists every agent run of the branch in order with its pipeline step, status, HEAD and saved hand-back, the loop rounds used and the files the agents touched. Tell a new orchestrator session `Resume issue #42`: it reads that file, has branch-preparer check (without changing anything) that the branch and HEAD are as the run left them and that only the files the agents reported are uncommitted, rebuilds its context from the hand-backs and goes on at the first step that did not finish, with loop limits counting the rounds already run. When the old session can still be continued, `claude --resume` is simpler. Nothing in it is committed, and no agent can write there. Hook and transcript formats are not a stable contract, so anything missing shows as `unknown`.

## Releases

Two modes, set by `release` in `.claude/paths.json`:

- **`branch`** (default): version-manager adds a 🔖 release commit (version, build, `CHANGELOG.md`) to every feature branch and rebuilds it at each sync; you tag `vX.Y.Z` after merging.
- **`ci`** (`/tdd-team:init --release ci`): branches carry no 🔖 commit; version-manager only predicts the version with `scripts/tdd-release --dry-run`. After each merge the `tdd-release` workflow opens or rebuilds one release PR (`release/next`). Merging it releases: the workflow tags `vX.Y.Z`. Init writes the workflows and prints the GitHub settings (a fine-grained token as `TDD_RELEASE_TOKEN`, access to this repository's actions while it is private, branch protection); it never changes them itself. The workflows pin `actions/release` and `actions/pr-title` to the plugin's version tag.

## Least privilege

`tools` in each agent removes what it doesn't need. `scripts/guard.sh` runs before every Write/Edit/Bash call made inside a tdd-team agent and checks it against the project's `.claude/paths.json`:

| Agent | May write | May run |
|---|---|---|
| test-writer | `test` globs | git read, `scripts/gate tests`, test, test_targeted, test_suites, coverage, format_check, `scripts/test-select`, `scripts/test-audit`, `scripts/artifact add`, `scripts/drop-file` on `test` files, `scripts/take-reference` |
| implementer, refactorer | `src`, `deps` globs — never `test` | git read, `scripts/gate tests`, test, test_targeted, test_suites, coverage, lint, format, format_check, deps_add, `scripts/test-select`, `scripts/complexity`, `scripts/artifact add`, `scripts/drop-file` on `src` and `deps` files; refactorer also `scripts/tidy start / check / drop`, and while a clean-up is open it writes only the files that script listed |
| doc-writer | `docs` globs | — |
| version-manager | `version`, `notes` globs (none with release `ci`) | git read, add, commit (🔖 format checked), test, test_suites, coverage, `scripts/tdd-changelog [--check]`, `scripts/tdd-release --dry-run`; with release `ci` no add, commit or changelog write |
| committer | — | git read, add, commit (format and ≤ 72 chars checked), `commit --amend -m` on an unpushed feature branch whose HEAD is not 🔖, restore --staged, test, test_suites, coverage, `scripts/tidy check`; while a clean-up is open, only its one `refactor: tidy …` commit within the limits |
| merge-guard | — | git read, rebase/reset only before first push, merge origin/*, `checkout --theirs/--ours` on version and notes files only, test, test_suites |
| issue-filer | its issue file (`.tdd-team/issue.md`, never committed) | git read, `scripts/tdd-issue list`, `scripts/tdd-issue file <kind> [<severity>]` |
| simulator-runner | — | `xcodebuild test` with an option allowlist (one `-scheme`, simulator `-destination`s only, `-only-testing`/`-skip-testing`, `-testPlan`, derived data and a new `-resultBundlePath` under `build/`; no build settings, `-xcconfig`, `-toolchain` or archives), `xcrun simctl list`, `xcrun simctl ui <udid|booted> appearance [dark|light]`, `xcrun simctl boot <udid>`, the xcresulttool reads plus `export attachments` into `build/`, `scripts/wait-result`, `scripts/artifact add` |
| a session leading a campaign (`/tdd-team:campaign`) | nothing in the repository | git read, `gh issue view/list`, `scripts/campaign`, `scripts/preflight`, `scripts/unit status / answered / answer`, `scripts/settings`, and three fixed steps: `scripts/campaign pull` (the main checkout, forward only), `scripts/campaign close-issue` (an issue the approved plan calls done), `scripts/devices clean` (the plugin's own simulators of finished branches); answers and approvals in your name only in words you wrote to it, after the question or the finished commit. Started from it, git-publisher, issue-filer and review-replier act only for an approved unit of its campaign, at the approved commit |
| campaign-planner | — | git read, `gh issue view/list`, `scripts/campaign check / status / doctor`, `scripts/tdd-issue list`, `scripts/issue-ready list` |
| issue-checker | its draft of an issue (`.tdd-team/ready/<n>.json`, never committed) | git read, `gh issue view/list` without comments, `scripts/issue-ready read`, which leaves out comments by people without write access |
| campaign-decider | its one answer, through `scripts/unit settle`, which looks the source up | git read, `gh issue view/list`, `scripts/unit status`, `scripts/campaign status`, `scripts/settings` |
| unit-checker | its one result for a commit, through `scripts/unit checked` | git read, `gh issue view/list`, `scripts/unit status`, `scripts/campaign status` |
| a session working a unit (`/tdd-team:unit`) | — | git read, `scripts/unit`, `scripts/campaign ready / may-push / approve / set <id> <unit> published --pr <n>`; answers and approvals as above. In a daily run also `scripts/daily` (not `propose`), `scripts/issue-ready list / save` |
| git-publisher | its PR body file (`.tdd-team/pr-body.md`, never committed) | git read, `git push origin <current-branch>`, or an approved unit's branch in a session leading a campaign (never the default branch), gh pr create/view/edit/list |
| everyone else | — | git read, including `git tag --list` (+ `gh issue view` for the analyst and branch-preparer, `scripts/tdd-issue list` for the analyst, test, test_targeted, test_suites, `scripts/test-select` and `scripts/test-audit` for test-reviewer, and for the verifier `scripts/gate`, test, test_targeted, test_suites, coverage, lint, format_check, mutation, `scripts/test-select`, `scripts/diff-coverage`, `scripts/mutation-files`, `scripts/complexity`, `scripts/test-audit`, `scripts/tidy check`, `scripts/wait-result` and `scripts/artifact add`). Any agent may run `scripts/artifact list`; none may run its clean mode |

With a `devices` list in `paths.json` (see [Simulator pool](plugins/tdd-team/README.md#simulator-pool)), every agent above that may run tests runs them only through `scripts/device-run`, and `xcodebuild` run directly is refused for all but simulator-runner. Agents may read the pool with the devices script's `list`, `destinations`, `udid` and `doctor`; creating and deleting them stays with you, `device-run` and the campaign's clean-up.

Every agent that has Bash may also search: on native macOS and Linux builds Claude Code gives such an agent no Glob or Grep tool (it searches with `find` and `grep`, run as embedded bfs and ugrep), so the guard allows read-only `find`, `grep` and `ls` inside the project. `find` takes only tests such as `-name`, `-path`, `-type` and `-maxdepth` (never `-exec`, `-ok`, `-delete`, `-fprint`, `-L`); `grep` takes the usual read flags but not `-R`, `-f` or `-z`; any path, and any symlink on the way to it, must stay in the project. Agents without Bash (architect, the four reviewers, doc-writer, the orchestrator) keep the Glob and Grep tools and get no shell.

On Swift, test-writer, test-reviewer, implementer, refactorer and the verifier may also read why a test failed from its result bundle, without asking you: `xcrun xcresulttool get test-results summary|tests|test-details [--test-id <id>] --path build/<name>.xcresult [--compact]`. Only those three read-only queries (never `export`, `merge`, `compare` or `metadata`, which write), and only on a bundle under `build/` in the project, symlinks included. The Swift template's test command passes `-derivedDataPath build/DerivedData`, so every run leaves its bundle in `build/DerivedData/Logs/Test/`, and `/tdd-team:init` adds `/build/` to `.git/info/exclude` unless git already ignores it.

Every command is split into words the way the shell would; anything the shell would interpret (pipes, `;`, `&&`, redirects, `$`, backticks, globs, braces, `~` expansion, newlines) is refused. Each allowed git and gh subcommand has its own flag allowlist, so unknown or abbreviated flags (`--upload-pack`, `--output`, `--exec`, `--force`, `-n` on commit, …) are refused too, and pushes must name exactly the current branch. `.claude/`, `.git/`, `.github/`, `CLAUDE.md` and writes through symlinks are never allowed. An internal error blocks the call instead of letting it through. In a linked worktree of the repository, that worktree is the project: an agent working there cannot write to the main checkout or to another unit's worktree. Outside the project an agent may read two things only: the output the app saved for its own session, and the Xcode DerivedData folder built from its own checkout. The second refusal of the same rule for the same agent (or of a call already refused to another agent of its role) ends that agent, with the refused call, the rule and the fix as its last words. Slips are refused every time, with what to do instead, but do not end an agent or block a campaign unit: a lint command from test-writer, since the verifier runs lint anyway; a plugin script called without quotes around its path or without its path; and one command that could only have read what the agent may read another way (`cat`, `head`, `tail`, `wc`, `sed -n '1,20p'`, `git grep`, a read-only `find`, `grep` or `ls` option it may not use, a search pattern with the wrong quotes); and a refused [clean-up](#small-clean-ups-the-boy-scout-rule), which is optional work. Apart from that, a command that writes, runs something, chains, redirects, follows links or names a file elsewhere is never a slip. The tenth slip of one agent is a loop and ends it like a repeated refusal; slips sent together count once. The guard compares against the final commands, after [calculated values](plugins/tdd-team/README.md#settings-shared-local-and-calculated) are filled in. The main session and other agents are not affected, except a session that took a campaign unit or leads a campaign, and one call in any session: `scripts/issue-ready answer` takes only words you wrote there after the question. A branch that belongs to a campaign is pushed only at the exact commit you approved.

The guard is a policy layer. The hard boundary is Claude Code's Bash sandbox (Seatbelt on macOS), which `/tdd-team:init` turns on in the project's `.claude/settings.local.json` (kept out of git: its paths are per machine): `enabled`, `failIfUnavailable`, `allowUnsandboxedCommands: false`, the stack's package hosts plus GitHub under `network.allowedDomains`, its package cache under `filesystem.allowWrite`, and `enableWeakerNetworkIsolation` so `gh` can verify GitHub's certificate. On Swift with a `devices` list, the guard itself starts two of the plugin's scripts outside the sandbox, because a script cannot be excluded by its path: `device-run`, which runs only `xcodebuild test`, `xcodebuild build` and `muter run` as `paths.json` has them, and `devices`, which lists simulators and makes and deletes the campaign's own. In every project it also starts the `campaign` script's `clean` there: after a merge, that deletes the unit's simulators and the files the unit recorded in its own worktree under `.claude/worktrees`, and nothing elsewhere. It does so only for a call every rule has allowed, once per call, and the run ends when the call does. On Swift it also lists under `excludedCommands` the commands that cannot work inside Seatbelt: `xcodebuild test`/`build` and `muter run` (xctest needs a pseudo-terminal), `xcrun simctl list`/`ui`/`boot` (the simulator service is out of reach) and `swiftlint` (it fails there, so lint never exited 0); the guard still holds each agent to its own commands. When the repository's commits are signed through 1Password (`commit.gpgsign`, `gpg.format ssh`, `gpg.ssh.program` = `op-ssh-sign`), init also adds the 1Password agent socket, by its real path and nothing else, to `network.allowUnixSockets`, so committer can sign inside the sandbox; 1Password still asks you to approve signatures as it is set to. Other signers are not opened: init says so, and those commits have to be made outside the sandbox. The guard refuses any agent call that sets `dangerouslyDisableSandbox`, and the SessionStart hook warns when a repo with `paths.json` has the sandbox off, or has it on but lacks entries the installed init would add (settings written by an older plugin): it runs `scripts/tdd-init --check-sandbox`, which writes nothing, and names the missing entries so you know to rerun `/tdd-team:init`. Swift is the exception: `xcodebuild test` cannot run sandboxed (xctest needs a pseudo-terminal), so init excludes `xcodebuild test *` and `xcodebuild build *` and the guard's bare-command rule is the only control on them; it also allows writes to the per-user temp and cache folders (`getconf DARWIN_USER_TEMP_DIR`, `DARWIN_USER_CACHE_DIR`) for xccov and SwiftPM, and to `~/Library/Caches/com.apple.dt.Xcode/TestReport`, where `xcresulttool` leaves an empty folder per read (it finds that cache through `~/Library`, not `TMPDIR`). Rerun init in an existing Swift repo to pick up a new entry: it merges into the settings already there. A SwiftPM package's own `swift build` / `swift test` need `--disable-sandbox` in `paths.json`, since SwiftPM's sandbox cannot nest. The sandbox is not a full security boundary either: sandboxed commands can still read most files, so add `sandbox.credentials` entries for anything sensitive.

## Tests

```
tests/guard.test.sh            # 690+ allow/deny cases across every role
tests/guard.test.sh /bin/bash  # the same cases on macOS bash 3.2
tests/guard-worktree.test.sh   # guard in a linked worktree, corrected commands, drop-file, stop after a repeated refusal
tests/complexity.test.sh       # what counts as a decision per language, new against old functions, the limit, and the test audit
tests/code-audit.test.sh       # layers, concurrency, dead code and files without a mutation run, on small projects of each stack
tests/project-map.test.sh      # modules, what uses what, how much of it fits, and the hook that hands it over
tests/project-review.test.sh   # one block per area, the command it names, nothing changed, nothing unscanned passed as fine
tests/tidy.test.sh             # small clean-ups: off by default, which files, how many lines, one commit of their own
tests/settings.test.sh         # paths.json with paths.local.json: calculated values, gates the local file cannot lower
tests/tdd-changelog.test.sh    # changelog format, frozen sections, --check, --backfill
tests/tdd-init.test.sh         # stack detection, paths.json kept without --force, CLAUDE.md merge, --check-facts, --release ci, sandbox block, mutation config, hints and the muter install
tests/tdd-release.test.sh      # version, build and files per stack, --pending-tag, --check-title
tests/release-action.test.sh   # the release workflow script against a local origin and a stub gh
tests/init-nudge.test.sh       # SessionStart reminder: a git repo without paths.json, with the sandbox off, with stale sandbox entries, or with a wrong name in CLAUDE.md
tests/run-log.test.sh          # run log lines, hand-back capture, never blocks or prints
tests/tdd-report.test.sh       # report per branch across sessions, token dedup, unknown fields, resume summary
tests/tdd-issue.test.sh        # found items: issues, dedupe, private advisories on public repos
tests/daily.test.sh            # the standing yes, which issue comes next, what is pushed, kept back or parked, when a run ends
tests/issue-ready.test.sh      # when an issue is ready, what ends that, what reaches GitHub, whose answers count
tests/preflight.test.sh        # every gap in one list, each with its fix, and nothing left behind
tests/worktree-copy.test.sh    # ignored folders for a new worktree: only listed, only ignored, never settings, never through a link
tests/lock.test.sh             # locks between sessions: one holder at a time, a dead holder's lock taken over once
tests/unit.test.sh             # a unit's status, questions, answers, evidence per commit, who may write each, and a silent stop
tests/campaign.test.sh         # campaign record: wait or stack, what may start, approvals, restack, clean-up after a merge
tests/gate.test.sh             # the gate: what each mode runs, figures, proof per commit, waiting, what leaves the sandbox
tests/handback.test.sh         # reports without a status, against the gate, or naming code that is not there go back; no test starts on such a plan
tests/outside.test.sh          # simulator scripts started outside the sandbox: only for an allowed call, once, stopped with it
```


reviewer-team suites, same `[bash-binary]` argument:

```
tests/reviewer-guard.test.sh     # reviewer-team guard: each role's commands and argument shapes
tests/reviewer-run-log.test.sh   # reviewer-team run log and refusal logger
tests/review-gh.test.sh          # GitHub calls against a stub gh
tests/review-workspace.test.sh   # PR workspaces against a local origin
tests/review-run.test.sh         # paths.json gates run without a shell
tests/review-merge.test.sh       # every merge rail against a stub gh
tests/review-loop.test.sh        # the scheduled pass against stub claude, gh and launchctl
tests/review-report.test.sh      # the review run report
tests/tdd-review.test.sh         # tdd-team's side of a review: read and reply
tests/format-on-edit.test.sh     # the format-on-edit hook
tests/protect-xcode-files.test.sh  # the hook that keeps Xcode project files from hand edits
```

CI runs shellcheck, `claude plugin validate` and the suites on Linux (bash 5) and macOS (bash 3.2).

## Releasing this repository

All plugins in the marketplace share one version: every release sets the same `vX.Y.Z` in `plugins/tdd-team/.claude-plugin/plugin.json` and `plugins/reviewer-team/.claude-plugin/plugin.json`, with its section in `CHANGELOG.md`, in one `🔖 chore(release): X.Y.Z (coverage: XX.XX%)` commit. The version follows the tiers: a breaking change → major, `feat` → minor, `fix` → patch, anything else (`docs`, `chore`, `test`, …) → no release. `tdd-changelog` computes the version from the latest tag and the highest tier since it:

```sh
plugins/tdd-team/scripts/tdd-changelog --file CHANGELOG.md    # writes the new section; read the version from it
# set that version in both plugin.json files, then:
claude plugin validate .
claude plugin validate plugins/tdd-team
claude plugin validate plugins/reviewer-team
```

After the PR is merged, tag the merge commit and push the tag (the repositories' workflows pin the actions to it): `git switch main && git pull && git tag vX.Y.Z && git push origin vX.Y.Z`. Users then follow [step 11](#11-update-the-plugins).

## Licence and contributing

[MIT](LICENSE). Suggestions, bug reports and pull requests are welcome: see [CONTRIBUTING.md](CONTRIBUTING.md).
