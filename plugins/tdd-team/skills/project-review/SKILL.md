---
name: project-review
description: Run every quick scan of the tdd-team on an existing project (settings, function complexity, tests, mutation testing, layers, concurrency, dead code) and say which review command is worth running first. Changes nothing. Run it with /tdd-team:project-review.
disable-model-invocation: true
---

Tell me which review this project needs. Run this in a plain `claude` session, not under `claude --agent orchestrator` (`tdd`): that session may not run commands.

1. Run `"${CLAUDE_PLUGIN_ROOT}/scripts/project-review"` once. Exit 3 means it found something, not that it failed.
2. Show me one table: area, what it found with its numbers, and the command or fix it names. An area marked `??` was not scanned: say why, never call it fine.
3. Recommend **one** command to start with, in one sentence. The setup goes first when it has work, because the other scans read their folders from it. Then, among those with real work: concurrency when it lists shared state (those are bugs), dead code (less for the others to go through), tests, mutation, layers, functions. The last two change code, so they want good tests under them.
4. Stop there. I type the command myself. Read no source files, change nothing, and start no agent.

The scans name places to look, not faults: say so when a number looks alarming. A build that fails, coverage and surviving mutants are not part of this, since they mean running the project: `/tdd-team:fix-build` is for the first.
