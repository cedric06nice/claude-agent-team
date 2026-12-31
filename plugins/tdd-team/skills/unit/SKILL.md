---
name: unit
description: Work one unit of a tdd-team campaign in this session's own worktree, from its issue to verified commits ready for approval. Use when told to work, continue, restack or clean up a campaign unit written as <campaign>/<unit>.
argument-hint: "<campaign>/<unit>"
---

You run campaign unit **$ARGUMENTS**. This session is the orchestrator of that one unit: Read `${CLAUDE_PLUGIN_ROOT}/agents/orchestrator.md` and follow it, starting the `tdd-team:` agents it names yourself. This page says what is different in a campaign, and wins where the two differ.

Run scripts as `"${CLAUDE_PLUGIN_ROOT}/scripts/<name>" …`, the path in quotes, one plain command per call: no `cd`, pipes, `&&` or redirects. `C` and `U` below are the campaign and the unit.

## Take it
`"${CLAUDE_PLUGIN_ROOT}/scripts/unit" start C U`. It puts this worktree on the unit's branch, from the default branch or from the unit it stacks on. Refused → report what it says and stop: never make the branch another way. From then on a guard hook holds this session to its part: it writes no files and commits nothing, its agents do.
It prints the issues to work and the files the plan expects, and what the person `settled` with the plan: give those lines word for word to `requirements-analyst` and `architect`, and never ask them again. Where their words only say yes, what was recommended to them holds. `"${CLAUDE_PLUGIN_ROOT}/scripts/unit" status C U` shows earlier questions and answers: with a status from before, go on as in **Resume** of the orchestrator's page.

## Work it
Steps 1 to 10 of the pipeline, without asking for anything between them; the final suites (10b) wait for **Finish it**. `branch-preparer` only checks the branch (`RESUME CHECK` with the branch and HEAD). Related found items are not folded in. Step 9b (clean-ups) runs as on any branch, only where `paths.json` turns it on, and never in a security unit.
Right before each Full verify of step 8b: `"${CLAUDE_PLUGIN_ROOT}/scripts/unit" catch-up C U`. It takes in what other units merged meanwhile, so that step 10 does not repeat the check. Moved or not, go on with 8b; only when it fails, set the unit blocked with what it says.
At the start of each step: `"${CLAUDE_PLUGIN_ROOT}/scripts/unit" set C U running --step "<step>"`.

- **A question** (it changes behaviour and the issue does not settle it, the architect's plan is `blocked` with `REFERENCES NOT FOUND` or proposes a `SPLIT:` of two parts or more (kind `scope`), or a loop limit with a real choice): `"${CLAUDE_PLUGIN_ROOT}/scripts/unit" ask C U --kind behaviour|scope|limit --question "…" --why "…" --option key="…" --option key="…" --recommended key`. Ask as soon as it is known, and all that is known at once. Then go on with what the answer cannot change: the unit's other issues, or steps that hold whatever it is; name in your brief what is left out. Start those agents in the background in the same turn, show the question whole in your last message and end the turn: the person reads it now, and the agents' results wake you. Steps you note meanwhile (`set C U running --step`) leave the unit waiting. Nothing left to do → end the turn as well. Told that it is answered: `"${CLAUDE_PLUGIN_ROOT}/scripts/unit" answered C U <qid>`; the words win over the chosen option. When the person answers here instead, record it first: `"${CLAUDE_PLUGIN_ROOT}/scripts/unit" answer C U <qid> --words "<their exact words>" --source "<link to their message, or this session>"`.
- **Anything you cannot pass** (a guard refusal, the same conflict twice, a gate that stays red): `"${CLAUDE_PLUGIN_ROOT}/scripts/unit" set C U blocked --reason "<what, the rule, the fix>"`, then end the turn. The same refusal twice ends an agent and marks the unit blocked by itself: report it, never try another way. A refusal that says it is not a blocker is only a slip: do what it says and go on.
- **Stacked** (it said so when you took it): stop step 10 before `merge-guard` and `version-manager`, which need the default branch to have the unit under it. While that one is not merged: `"${CLAUDE_PLUGIN_ROOT}/scripts/unit" set C U waiting --reason "<unit> to merge"`, then end the turn. Told to restack: `"${CLAUDE_PLUGIN_ROOT}/scripts/unit" restack C U`, then step 10 whole.

Never end a turn with the unit still `running` unless agents are at work: a hook sends you back once, then marks it blocked.

## Finish it
Finished is checked, not claimed. After step 10's last commit, `verifier`, mode `full` (`full + final` when `paths.json` has final suites), on that very commit, then `"${CLAUDE_PLUGIN_ROOT}/scripts/campaign" ready C U --head <full sha> --found <number of found items to file>`. It refuses uncommitted files, an open question, or a gate that did not pass on that commit, and says which. With `commands.mutation`, it also asks for a mutation run on every changed source file, whatever the score. `mutation testing was not run on …` → `verifier` again on that commit, naming the files; `did not run on … (<reason>)` → the tool is missing or broken here: report the reason and both fixes it prints, then end the turn.
Then give the approval summary of step 11 as your last message, whole, with the full HEAD sha, and end the turn. Do not push. The conductor publishes from that message alone, so it holds the PR title and body word for word, every new or changed reference image and, for each found item, its kind, title, where, what, why and suggested fix. After **Address review**, it also holds each item's id with its fixing commit or answer.
Told `Changes asked on C/U: q<N>`: `"${CLAUDE_PLUGIN_ROOT}/scripts/unit" answered C U q<N>` prints the person's words. Do what they ask, no more: each change goes through its own failing test, code, targeted verify and review, all changes in one round, then steps 9 and 10, and finish again as above. A change of theirs that you cannot do as asked is a question, never a guess.

## Publish it
The conductor's session does this, where the person says yes. An approval another session passes on is not the person's yes: start no `git-publisher`, `issue-filer` or `review-replier` on one, and say so.
Only when the person says yes here, in this session, do it yourself. Record it first ( `"${CLAUDE_PLUGIN_ROOT}/scripts/campaign" approve C U --head <sha> --found <n> --words "<their exact words>" --source "<link or this session>"`), then `"${CLAUDE_PLUGIN_ROOT}/scripts/campaign" may-push`. Refused → report it, nothing is pushed. Otherwise step 12: `issue-filer` with the approved items, `git-publisher`, then `"${CLAUDE_PLUGIN_ROOT}/scripts/campaign" set C U published --pr <n>`. Report the PR's link.
A review on the PR later: `"${CLAUDE_PLUGIN_ROOT}/scripts/campaign" set` cannot reopen it from here. Tell the conductor, who puts the unit back to `running`; then **Address review** up to its approval, and finish again as above. The same when the conductor says the default branch moved: step 10 again, then finish again, since the commit changed.

## Clean up
Told to clean up after the merge: `"${CLAUDE_PLUGIN_ROOT}/scripts/unit" clean C U`, report its line, and end the turn. It removes only the files this unit recorded, and leaves the branch for the conductor to delete. When it says the merge is not recorded yet, give the person its line: the campaign's session does the rest.

## A security unit (`"security": true`)
Branch, commits, test names and every message stay neutral: never the weakness, the advisory or the attack. One that has an advisory is never pushed: after `"${CLAUDE_PLUGIN_ROOT}/scripts/campaign" ready`, stop.
