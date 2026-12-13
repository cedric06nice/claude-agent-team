# tdd-team

An orchestrator plus 19 least-privilege agents that take a GitHub issue from a fresh branch to a pull request: requirements, Clean Architecture design by feature, strict TDD with separate test and code agents, a test review gate, parallel code, architecture, security and comment reviews, refactoring, docs, Gitmoji commits, a mergeability check, and a derived 🔖 release commit (semantic version from the latest tag, build = main + 1, release notes and `CHANGELOG.md` from commits), or with `"release": "ci"` a release PR that CI opens after each merge and tags when you merge it (`/tdd-team:init --release ci`). A PreToolUse guard hook limits every agent to its own files and commands, read from the project's `.claude/paths.json`, and those commands run inside Claude Code's Bash sandbox, which `/tdd-team:init` turns on and the guard never lets an agent leave.

Start it with `claude --agent orchestrator` and give it an issue number. To work a reviewer-team review, tell it `Address review on PR #12`: review-reader collects the open corrections and questions (threads, and findings on lines outside the diff that only live in the review body), corrections go through the same TDD loop, questions are answered from the issue, stories and contracts or left for you, and after your yes git-publisher pushes the branch and review-replier answers each item with its fixing commit. Nothing is resolved or merged: reviewer-team decides on its next run. Setup: follow the step-by-step guide in the [repository README](../../README.md).

## Install

```/plugin install tdd-team --marketplace cedric06nice/claude-agent-team```
