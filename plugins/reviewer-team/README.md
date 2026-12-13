# reviewer-team

A review lead plus 8 least-privilege agents that review every open pull request. Each PR is checked out at its exact head sha in a private shared clone inside the git dir, validated with the project's own gates as the default branch defines them, and reviewed in parallel for correctness, tests, security and conventions. The findings go on the PR as one comment review: `[correction R1-1]` comments for the tdd-team to fix, `[question R1-2]` comments for it (or you) to answer, and a hidden `<!-- reviewer-team:v1 … -->` block it can parse. A `reviewer-team/verdict` commit status and labels say where each PR stands. In this version a clean PR is marked `ready-to-merge` and you merge it.

Start it with `claude --agent reviewer-team:review-lead`, then ask "Review open PRs" or "Review PR #12". It shows every verdict and finding, and posts nothing until you say yes.

## Install

```
/plugin install reviewer-team --marketplace cedric06nice/claude-agent-team
```

It reads the same `.claude/paths.json` and runs inside the same Bash sandbox as tdd-team, so set the repository up with `/tdd-team:init` first. The release checks call tdd-team's `tdd-release`; without tdd-team installed they report "not configured".

## Pipeline

| # | Stage | Agents (‖ = parallel) |
|---|---|---|
| 1 | Scout | pr-scout: due, release (`release/next`, validate only) or skipped (draft, fork, `hold`, `needs-cedric`, already reviewed at this sha with no new reply) |
| 2 | Prepare | workspace-preparer → `<git dir>/reviewer-team/pr-N/` (worktree, diff, files, commits, threads) |
| 3 | Validate | validator: install, coverage, lint, format check, mutation on changed source, release preview, title check; claimed vs measured |
| 4 | Review | correctness-auditor ‖ test-auditor ‖ security-auditor ‖ conventions-auditor |
| 5 | Triage | review-lead: resolve fixed threads, new findings, verdict, labels; stop after round 3 or a repeated finding (`needs-cedric`) |
| 6 | Post | **you approve** → pr-commenter (review, resolves, status, labels) → worktree removed |

## Least privilege

No agent runs `git`, `gh` or a project command itself. `scripts/guard.sh` lets each role call only its own plugin commands, with arguments of a fixed shape:

| Role | May run | May write |
|---|---|---|
| review-lead, the four auditors | nothing | nothing |
| pr-scout | `review-gh prs`, `pr N`, `threads N` | nothing |
| workspace-preparer | `review-workspace prepare N SHA`, `remove N`, `list` | nothing |
| validator | `review-run N <gate> [files]` | nothing |
| pr-commenter | `review-gh review N`, `resolve PRRT_…`, `verdict N STATE TEXT`, `label N add\|remove LABEL`, `pr N`, `threads N` | `<git dir>/reviewer-team/pr-N/review.json` |

The commands keep their own rails: `review-gh` posts only COMMENT reviews pinned to the validated sha, refuses when the PR moved, moves comments on lines outside the diff into the body, resolves only threads reviewer-team opened, and refuses text that mentions an AI tool. `review-run` takes the commands from `.claude/paths.json` on origin's default branch (a PR cannot change what validates it) and runs them without a shell. Nothing can approve, request changes or merge.

Every agent run and refusal is logged under `<git dir>/reviewer-team/runs/`, and `<git dir>/reviewer-team/report.md` (verdicts, runs per role, refusals) is rewritten after each agent.

## Known limits

- Swift: `xcodebuild test` cannot run inside the Bash sandbox, and the sandbox exclusions `/tdd-team:init` writes cover only the bare `xcodebuild` commands, so the validator reports the Swift gates as failed. Use CI's result for Swift PRs until this is solved.
- Reviews and statuses are posted with your own gh, so GitHub never counts them as approvals: do not require approving reviews on a branch that reviewer-team should mark ready.
