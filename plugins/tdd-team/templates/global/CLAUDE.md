# Global instructions

## How to answer me
- Direct, opinionated, copy-pasteable. No padding, no recap of what I just said.
- Ask a question only when the answer changes what you build.

## Hard rules — git and quality (always, in every project)
- **Never** push without my explicit approval in the current session. **Never** push to the default branch: push the feature branch and open a PR. **Never** `--force` / `--force-with-lease`. **Never** merge a PR: I merge.
- **Never** `git commit --no-verify`; respect pre-commit hooks. If a hook fails → halt and report it.
- **Never** rewrite a commit that exists on the remote. The only rewriting allowed without asking is on a feature branch **not yet pushed**: rebasing it onto `origin/<default>` and dropping / recreating its 🔖 release commit (application-versioning §4). Any other amend, rebase, reset or force-update needs my explicit request in the current conversation.
- **Never** lower a coverage threshold (e.g. 75%), even by 0.01%. Never disable analyzer rules or skip tests to make the pipeline pass.
- **Never** mention Claude / Anthropic / AI / LLM anywhere — commit messages, bodies, trailers, PRs, code comments. No `Co-Authored-By`, no session links.
- If a repair pass touches more than 10 files, pause and report before continuing.

## Commits and versioning
- Follow the `application-versioning` skill (from the tdd-team plugin) for every commit, version bump, sync and release note.
- Commit format: `<gitmoji> <type>[(scope)][!]: <imperative summary> (coverage: XX.XX%)`, single line, ≤ 72 chars.
- Feature commits **never** touch version fields, build numbers or release notes. Only the 🔖 release commit writes them, recalculated from the latest release tag (application-versioning §2–§4).

## Code
- Clean Architecture structured by feature: `features/<feature>/{domain,data,presentation}`, shared code in `core/`. Domain depends on nothing outside itself.
- DRY, with the rule of three: extract shared code on the third repeat, not before. Entity/DTO similarity across layers is intentional.
- TDD: a failing test first, then the minimum code, then refactor with tests green.
- Comments explain *why*, never *what*.
- Each project's own `CLAUDE.md` and `.claude/paths.json` override these defaults for stack-specific details.

## Agent team
- Start it with `claude --agent orchestrator` (alias `tdd`) and give it a GitHub issue number.
- A project needs `.claude/paths.json` (templates in the claude-agent-team repo) before the team can write anything.
