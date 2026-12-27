# reviewer-team

A review lead plus 9 least-privilege agents that review every open pull request. Each PR is checked out at its exact head sha in a private shared clone inside the git dir, validated with the project's own gates as the default branch defines them, and reviewed in parallel for correctness, tests, security and conventions. The findings go on the PR as one comment review: `[correction R1-1]` comments for the tdd-team to fix, `[question R1-2]` comments for it (or you) to answer, and a hidden `<!-- reviewer-team:v1 … -->` block it can parse. A `reviewer-team/verdict` commit status and labels say where each PR stands. A clean PR is marked `ready-to-merge` and you merge it, unless the repository opted in to merges by reviewer-team (see Merging).

Start it with `claude --agent reviewer-team:review-lead`, then ask "Review open PRs" or "Review PR #12". It shows every verdict and finding, and posts or merges nothing until you say yes.

## Install

```
/plugin install reviewer-team --marketplace cedric06nice/claude-agent-team
```

It reads the same `.claude/paths.json` and runs inside the same Bash sandbox as tdd-team, so set the repository up with `/tdd-team:init` first. The release checks call tdd-team's `tdd-release`; without tdd-team installed they report "not configured".

## Pipeline

| # | Stage | Agents (‖ = parallel) |
|---|---|---|
| 1 | Scout | pr-scout: due, release (`release/next`, validate only) or skipped (draft, fork, `hold`, `needs-owner`, already reviewed at this sha with no new reply) |
| 2 | Prepare | workspace-preparer → `<git dir>/reviewer-team/pr-N/` (worktree, diff, files, commits, threads) |
| 3 | Validate | validator: install, coverage, lint, format check, mutation on changed source, release preview, title check; claimed vs measured |
| 4 | Review | correctness-auditor ‖ test-auditor ‖ security-auditor ‖ conventions-auditor |
| 5 | Triage | review-lead: resolve fixed threads, new findings, verdict, labels; stop after round 3 or a repeated finding (`needs-owner`) |
| 6 | Post | **you approve** → pr-commenter (review, resolves, status, labels) → merger (only with `"merge": "auto"` and your yes for that PR) → worktree removed |

## Least privilege

No agent runs `git`, `gh` or a project command itself. `scripts/guard.sh` lets each role call only its own plugin commands, with arguments of a fixed shape:

| Role | May run | May write |
|---|---|---|
| review-lead, the four auditors | nothing | nothing |
| pr-scout | `scripts/review-gh prs`, `pr N`, `threads N`, `scripts/review-merge mode` | nothing |
| workspace-preparer | `scripts/review-workspace prepare N SHA`, `remove N`, `list` | nothing |
| validator | `scripts/review-run N <gate> [files]` | nothing |
| pr-commenter | `scripts/review-gh review N`, `resolve PRRT_…`, `verdict N STATE TEXT`, `label N add\|remove LABEL`, `pr N`, `threads N` | `<git dir>/reviewer-team/pr-N/review.json` |
| merger | `scripts/review-merge N` | nothing |

The commands keep their own rails: `review-gh` posts only COMMENT reviews pinned to the validated sha, refuses when the PR moved, moves comments on lines outside the diff into the body, resolves only threads reviewer-team opened, and refuses text that mentions an AI tool. `review-run` takes the commands from `.claude/paths.json` on origin's default branch (a PR cannot change what validates it) and runs them without a shell. Nothing can approve or request changes, and only `review-merge` can merge (below).

Every agent run and refusal is logged under `<git dir>/reviewer-team/runs/`, and `<git dir>/reviewer-team/report.md` (verdicts, runs per role, refusals) is rewritten after each agent.

## Merging

Off by default: a clean PR gets `ready-to-merge` and you merge it. To let reviewer-team merge feature PRs in one repository:

1. Release with CI (`/tdd-team:init --release ci`), so a merge never leaves a tag to push by hand.
2. Add the two rulesets `/tdd-team:init` prints (it changes no GitHub settings itself): PRs only, squash only, no force-push or deletion, and the `reviewer-team/verdict` status required.
3. Commit `.claude/reviewer.json` on the default branch, through a PR:
   ```json
   {"merge": "auto", "protected": ["src/billing/"]}
   ```
   `merge` is `auto` or `ready` (the default). `protected` adds paths that always come to you.

`scripts/review-merge N` then merges with `gh pr merge N --squash --delete-branch --match-head-commit <validated sha>`, and only when every rail holds, all read from GitHub at merge time:

- `"merge": "auto"` and `"release": "ci"` on the default branch, never from the PR, so a PR cannot opt itself in;
- an active ruleset with the pull request, required status checks (including `reviewer-team/verdict`), no force-push and no deletion rules;
- no kill switch: `touch <git dir>/reviewer-team/STOP` stops every merge;
- open, not a draft, not a fork, targets the default branch, from a `feat/`, `fix/`, … branch, never `release/next`;
- the head is still the sha reviewer-team validated, its last verdict there is success, and nobody commented or reviewed after it;
- `ready-to-merge`, no `hold` or `needs-owner` (or `needs-cedric`, its name before 2.3.0), no review requesting changes, no open thread;
- GitHub says mergeable and clean, every check green, CI included;
- no change to `.github/`, `.claude/`, `CODEOWNERS`, `guard.sh` or a `protected` path, at most 400 changed lines, at most 3 merges a day.

The lead still asks you first: "Post these reviews and merge #12?", except in a scheduled run with `"loop_merge": "auto"` (Scheduled loop). Merges are logged in `<git dir>/reviewer-team/merges.jsonl`. Release PRs are validated and marked ready, never merged: merging one is the release.

## Scheduled loop

`review-loop` runs reviewer-team on its own from launchd on your Mac, over the local clones you name. `REV` is the plugin's installed folder:

```sh
REV=$(claude plugin list --json | jq -r '.[] | select(.id | startswith("reviewer-team@")) | .installPath')
"$REV/scripts/review-loop" install --at 02:00 ~/src/my-app ~/src/other-app   # add --at again for more runs a day
"$REV/scripts/review-loop" status
"$REV/scripts/review-loop" run --dry-run ~/src/my-app                                   # what a pass would start
"$REV/scripts/review-loop" uninstall
```

Call it by path as above, or link it onto your PATH once with `"$REV/scripts/install-commands"`. Install copies the script to `~/Library/Application Support/reviewer-team/`, so run `install` again after a plugin update. The output goes to `~/Library/Logs/reviewer-team/loop.log`, and each repository gets `<git dir>/reviewer-team/loop/report.md` plus every session's full output next to it. The Mac must be awake: launchd runs a missed time when it wakes.

Each pass, per repository, at most 3 rounds:

1. `claude -p --agent reviewer-team:review-lead "Scheduled run: Review open PRs"`. It posts without asking. It merges only with a second opt-in (below).
2. With `"loop": "address"`: for each open tdd-team PR labelled `reviewer:changes` or `reviewer:questions` (no `hold`, `needs-owner`, draft, fork or `release/next`), `claude -p --agent tdd-team:orchestrator "Scheduled run: Address review on PR #N"`. It pushes the PR branch and posts its replies without asking, and stops without pushing wherever it would otherwise ask you. At most 3 a day per PR; a PR it pushed nothing to is not tried again in that pass. It needs a clean working tree and puts your branch back afterwards.
   Also with `"loop": "address"`: a `ready-to-merge` tdd-team PR that GitHub says is behind its base (another PR merged first) gets `gh pr update-branch N`, so it is validated again and can merge instead of being refused every night. It counts toward the same 3 a day.
3. Back to 1 while step 2 pushed something, or step 1 merged a PR: after `REVIEW_LOOP_SETTLE` seconds (default 90), so the release PR CI opens after the merge gets its verdict in the same pass.

Opt in per repository in `.claude/reviewer.json` on the default branch, through a PR:

```json
{"merge": "auto", "loop": "address", "loop_merge": "auto"}
```

| Key | Values | Effect in a scheduled run |
|---|---|---|
| `loop` | `review` (default), `address` | `address` lets the loop push fixes and replies to PR branches |
| `loop_merge` | `off` (default), `auto` | with `"merge": "auto"`, lets the loop merge with nobody at the keyboard |

Without `"loop_merge": "auto"`, `scripts/review-merge mode` says `ready` and `scripts/review-merge N` refuses whenever `REVIEWER_TEAM_LOOP` is set (the loop sets it), so a clean PR waits for you. With it, every rail in Merging still holds, the 3-a-day cap included, and the merge is logged with `"by": "loop"`. `touch <git dir>/reviewer-team/STOP` skips the repository entirely. Sessions run with `--permission-mode acceptEdits` (`REVIEW_LOOP_PERMISSION_MODE` to change it): a tool that would ask for permission is refused, and the report shows it.

## Known limits

- Swift: `xcodebuild test` cannot run inside the Bash sandbox, and the sandbox exclusions `/tdd-team:init` writes cover only the bare `xcodebuild` commands, so the validator reports the Swift gates as failed. Use CI's result for Swift PRs until this is solved.
- Reviews and statuses are posted with your own gh, so GitHub never counts them as approvals: do not require approving reviews on a branch that reviewer-team should mark ready.

## What it runs and what it reaches

Every script is plain bash (written for bash 3.2) in `scripts/`, readable as committed. Agents and hooks call them by full path, `"${CLAUDE_PLUGIN_ROOT}/scripts/<name>"`; nothing is put on `PATH`.

| Script | Run by | What it does | Network | Writes |
| --- | --- | --- | --- | --- |
| `guard.sh` | PreToolUse hook | allows or refuses each agent's command or file write | none | the run log in `<git dir>/reviewer-team/` |
| `run-log.sh` | SubagentStart/Stop hooks | logs each agent run, rewrites the run report | none | `<git dir>/reviewer-team/` |
| `wait-for-agents.sh` | PreToolUse hook | has the session wait for the agents it starts, where fork mode is off (`/tdd-team:init` turns it off) | none | nothing |
| `review-gh` | pr-scout, pr-commenter | the only GitHub calls: PRs, threads, COMMENT reviews, commit status, labels | GitHub API | `<git dir>/reviewer-team/pr-N/` |
| `review-workspace` | workspace-preparer | fetches a PR and checks it out in a worktree at its head sha | github.com (git fetch) | `<git dir>/reviewer-team/pr-N/` |
| `review-run` | validator | runs one gate command from `.claude/paths.json` on the default branch in that worktree; the release checks call tdd-team's `tdd-release` by path | whatever the project's own command reaches (inside the sandbox) | the worktree |
| `review-merge` | merger, you | squash-merges a validated PR, only where the repository opted in | GitHub API | `<git dir>/reviewer-team/merges.jsonl` |
| `review-report` | run-log.sh, you | builds the run report | none | `<git dir>/reviewer-team/` |
| `review-loop` | you, then launchd | **background job, opt-in:** `install` writes a launchd agent that starts headless `claude` sessions on a schedule; `uninstall` removes it | GitHub (through `claude`, `gh`, `git`) | `~/Library/LaunchAgents/<label>.plist`, `~/Library/Application Support/reviewer-team/`, `~/Library/Logs/reviewer-team/`, `<git dir>/reviewer-team/loop/` |
| `install-commands` | you, optional | links the commands into a folder inside your home folder (default `~/.local/bin`), `--uninstall` removes them | none | symlinks in that folder |

Nothing downloads or installs code. **Hosts:** `plugin.json` declares `github.com` and `api.github.com`; the declaration is informational and neither allows nor blocks anything. **GitHub Enterprise:** the manifest cannot name a host that varies per user, so it keeps github.com; log `gh` in to your host and set `GH_HOST` (every call goes through `gh` and `git`, which follow it), and add the host to the sandbox's `allowedDomains`.
