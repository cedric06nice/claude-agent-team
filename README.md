# claude-agent-team

A Claude Code plugin marketplace with one plugin, **tdd-team**: an orchestrator that takes a GitHub issue from branch to pull request through strict TDD, parallel reviews and derived semantic versioning, using 17 least-privilege agents.

```
claude-agent-team/
├── .claude-plugin/marketplace.json      marketplace "cedric06nice-tools"
├── plugins/tdd-team/
│   ├── .claude-plugin/plugin.json
│   ├── agents/                          orchestrator + 17 agents
│   ├── hooks/hooks.json                 PreToolUse → scripts/guard.sh
│   ├── scripts/guard.sh                 per-agent write paths and allowed commands
│   └── skills/application-versioning/   commit, version, release-notes workflow
└── templates/
    ├── global/CLAUDE.md                 → merge into ~/.claude/CLAUDE.md
    ├── global/settings.json             → merge into ~/.claude/settings.json
    └── project/                         → copy into each repository
        ├── CLAUDE.md
        ├── flutter/.claude/paths.json
        ├── swift/.claude/paths.json
        └── typescript/.claude/paths.json
```

## Install

```
/plugin install tdd-team --marketplace cedric06nice/claude-agent-team
```

Full setup: [INSTALL.md](INSTALL.md).

## Pipeline

| # | Stage | Agents (‖ = parallel) |
|---|---|---|
| 1 | Plan + branch | requirements-analyst ‖ branch-preparer → architect |
| 2 | RED | test-writer × 3 (domain ‖ data ‖ presentation) |
| 2b | Test review | test-reviewer (gaps → test-writer) |
| 3 | GREEN | implementer × 3 (domain ‖ data ‖ presentation) |
| 4 | Verify | verifier |
| 5 | Review | code-reviewer ‖ architecture-guard ‖ security-reviewer ‖ comment-cleaner |
| 6 | Refactor + docs | refactorer → verifier → doc-writer |
| 7 | Integrate | committer → merge-guard → version-manager |
| 8 | Ship | **you approve** → git-publisher (push branch + PR) |

## Least privilege

`tools` in each agent removes what it doesn't need. `scripts/guard.sh` runs before every Write/Edit/Bash call made inside a tdd-team agent and checks it against the project's `.claude/paths.json`:

| Agent | May write | May run |
|---|---|---|
| test-writer | `test` globs | git read, test, coverage |
| implementer, refactorer | `src`, `deps` globs — never `test` | git read, test, coverage, lint, format, deps_add |
| doc-writer | `docs` globs | — |
| version-manager | `version`, `notes` globs | git read, add, commit, test, coverage |
| committer | — | git read, add, commit, restore --staged, test, coverage |
| merge-guard | — | git read, rebase/reset only before first push, merge origin/*, test |
| git-publisher | — | git read, push (no force, never the default branch), gh pr create/view/edit |
| everyone else | — | git read (+ `gh issue view` for the analyst, test for test-reviewer and verifier) |

Pipes, `;`, `&&`, redirects and `$(…)` are blocked for every agent; `.claude/`, `.git/`, `.github/` and `CLAUDE.md` are never writable. The main session and other agents are not affected.

## Requirements

- Claude Code (recent version), `git`, `gh` (`gh auth login`), `jq` (`brew install jq`).
- Each repository: `.claude/paths.json` and a `vX.Y.Z` tag for the last release.

## Updating the plugin

Bump `version` in `plugins/tdd-team/.claude-plugin/plugin.json`, commit, push, then in Claude Code: `/plugin marketplace update cedric06nice-tools`.
