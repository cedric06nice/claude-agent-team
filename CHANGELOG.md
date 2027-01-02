# Changelog

All notable changes to this project. Generated from commit history at each release commit: do not edit by hand.
Format: Keep a Changelog 1.1.0. Versions follow Semantic Versioning.

## [3.23.1] - 2027-01-02

### Fixed

- **daily:** Ask the limits first, explain a full run
- **ready:** Closing, waiting or by hand is not ready
- **campaign:** Close one with stopped units, free issues
- **publish:** Accept a branch without a release commit

## [3.23.0] - 2027-01-01

### Added

- **daily:** Work ready issues one by one alone
- **mutation:** Setting to turn it off

### Fixed

- **ready:** Read closed issues, extra criteria
- **campaign:** Name reversed decisions, half fixes
- **gate:** Run UI tests only when they changed
- **mutation:** Stop early, count only changed lines

## [3.22.0] - 2027-01-01

### Added

- **ready:** Get issues ready before a campaign

## [3.21.0] - 2027-01-01

### Added

- **campaign:** Answer questions, check units first
- **drop-file:** Delete images a failed test left

### Fixed

- **merge-guard:** Solve conflicts while rebasing

## [3.20.1] - 2026-12-31

### Fixed

- **refs:** Read shortened Swift file names
- **preflight:** Warn on battery power
- **devices:** Tell old records from leftovers
- **device-run:** Make no unneeded simulators
- **unit:** Check PR text before approval
- **guard:** Accept both kinds of quotes in answers
- **gate:** Run only checks a change can affect

## [3.20.0] - 2026-12-31

### Added

- **agents:** Ask open questions before approval
- **guard:** Refuse hidden comments in PR texts
- **guard:** Take reference images of Mac tests
- **device-run:** Run named tests of a suite
- **gate:** Keep test proof when only docs change
- **unit:** Keep working while a question is open
- **devices:** Clean up after merged branches

### Fixed

- **audit:** Tell a property from its namesake

## [3.19.0] - 2026-12-29

### Added

- **dead-code:** Check stored properties, texts

### Fixed

- **devices:** Notice a run without tests
- **mutation:** Find the first type of a copied file
- **mutation:** Leave out what does not compile
- **branch:** Branch from a worktree, any type
- **report:** Count work before the branch exists
- **complexity:** Fewer needless tests and runs
- **complexity:** Score lists with texts right

## [3.18.0] - 2026-12-29

### Added

- **tdd-team:** Skip tests with nothing to mutate
- **tdd-team:** Clean a merged unit in one go
- **tdd-team:** Catch up before the full check

### Fixed

- **tdd-team:** Undo a move that git cannot finish

## [3.17.2] - 2026-12-29

### Fixed

- **tdd-team:** Never mark a unit as the lead
- **tdd-team:** Publish a campaign recorded again
- **tdd-team:** Read the new Xcode project file
- **tdd-team:** Keep parameters not used yet

## [3.17.1] - 2026-12-29

### Fixed

- **tdd-team:** Skip whole-statement mutants too
- **tdd-team:** Skip mutants that do not compile
- **tdd-team:** Accept tests of a known crash
- **tdd-team:** Keep answers when a plan changes
- **tdd-team:** Record changes asked at approval

## [3.17.0] - 2026-12-28

### Added

- **tdd-team:** Fix small older problems at once
- **tdd-team:** New tests fail on assertions

### Fixed

- **tdd-team:** Offer known small issues in plans
- **tdd-team:** Stubs return objects, not nil
- **tdd-team:** Name swift test ids with a dot
- **tdd-team:** List the open campaigns

## [3.16.1] - 2026-12-28

### Fixed

- **tdd-team:** No retest when main stood still
- **tdd-team:** Docs before the last check
- **tdd-team:** Let agents search gate logs

## [3.16.0] - 2026-12-28

### Added

- **tdd-team:** Split plans that are too large
- **tdd-team:** A project map for planners

### Fixed

- **tdd-team:** Truer, shorter links on the project map
- **tdd-team:** Refuse fewer harmless commands

## [3.15.2] - 2026-12-28

### Fixed

- **tdd-team:** Count sandboxed Mac test runs
- **tdd-team:** A run without tests is no pass

## [3.15.1] - 2026-12-28

### Fixed

- **tdd-team:** Find the bundle of a quick run
- **tdd-team:** Allow listing the app's note folder
- **tdd-team:** Agents read less of logs and data
- **tdd-team:** Name only the tests that failed
- **tdd-team:** The reviewer reads the same red run

## [3.15.0] - 2026-12-28

### Added

- **tdd-team:** A coverage minimum per folder
- **tdd-team:** Plan answers reach the unit

### Fixed

- **tdd-team:** No second run of passed tests

## [3.14.1] - 2026-12-28

### Fixed

- **tdd-team:** Run no simulator for Mac-only tests
- **tdd-team:** Allow more read-only commands
- **tdd-team:** Compare settings inside the sandbox

## [3.14.0] - 2026-12-27

### Added

- **tdd-team:** Run related tests first on mutants

## [3.13.1] - 2026-12-27

### Fixed

- **tdd-team:** Leave no build folder per mutant

## [3.13.0] - 2026-12-27

### Added

- **tdd-team:** Mutate only changed lines on Swift

### Fixed

- **tdd-team:** Skip fetched and linked files

## [3.12.0] - 2026-12-27

### Added

- **tdd-team:** Run and wait for tests in one call

### Fixed

- **tdd-team:** No false stop, no mutation twice

## [3.11.1] - 2026-12-27

### Fixed

- **tdd-team:** Stop a check that hangs
- **tdd-team:** Mutate out of Documents

## [3.11.0] - 2026-12-27

### Added

- **tdd-team:** Skip notes of other projects
- **tdd-team:** Count requests that did nothing
- Wait for agents, not wake for each

## [3.10.0] - 2026-12-26

### Added

- **tdd-team:** Unknown is an answer, not a guess
- **tdd-team:** Look up the code a plan names

### Fixed

- **tdd-team:** Full paths in a plan on Mac bash
- **tdd-team:** Mutation tests before the commit

## [3.9.1] - 2026-12-26

### Fixed

- **tdd-team:** Count sources, not tests
- **tdd-team:** Check the same files only once

## [3.9.0] - 2026-12-26

### Added

- Review mutants, layers, races, dead code
- Add project-review, all quick scans at once

## [3.8.0] - 2026-12-26

### Added

- **tdd-team:** One gate, reports checked
- **tdd-team:** Cost of every session per branch

## [3.7.0] - 2026-12-26

### Added

- Add review commands for existing projects
- Limit function complexity to 8, per project

## [3.6.0] - 2026-12-25

### Added

- Mutate app files with their tests on the Mac

### Fixed

- **tdd-team:** Copy no build folders on Linux

## [3.5.0] - 2026-12-24

### Added

- Ask for unit tests first, in Swift Testing
- **tdd-team:** Run UI tests once, as the last step

### Fixed

- **tdd-team:** Run every Swift Testing suite

## [3.4.0] - 2026-12-24

### Added

- Mutate Swift packages without a simulator
- Choose the simulator for mutation runs

## [3.3.1] - 2026-12-23

### Fixed

- **reviewer-team:** Check long reviews in full

## [3.3.0] - 2026-12-23

### Added

- **tdd-team:** Require a recorded mutation run

## [3.2.0] - 2026-12-23

### Added

- **tdd-team:** Add optional small clean-ups

## [3.1.2] - 2026-12-23

### Fixed

- **tdd-team:** Forgive harmless read slips

## [3.1.1] - 2026-12-23

### Fixed

- **tdd-team:** Forgive a misspelled plugin path
- **tdd-team:** Let a unit pass a lint refusal

## [3.1.0] - 2026-12-23

### Added

- **tdd-team:** Ready new worktrees for tests

## [3.0.1] - 2026-12-22

### Fixed

- **tdd-team:** Keep locks across Linux sandboxes
- **reviewer-team:** Let one nightly pass run
- **tdd-team:** Clear a left takeover once

## [3.0.0] - 2026-12-22

### Changed

- **BREAKING:** **tdd-team:** Campaigns in app worktrees

### Added

- **tdd-team:** Units report through files
- **tdd-team:** One simulator set per worktree
- **tdd-team:** Guard works in unit worktrees
- **tdd-team:** Shared, local, calculated settings

### Fixed

- **tdd-team:** Stop two sessions sharing a lock
- **tdd-team:** Close gaps found in live campaigns

## [2.3.1] - 2026-12-21

### Fixed

- **tdd-team:** Report splits verify retries
- **tdd-team:** Agent count in description

## [2.3.0] - 2026-12-21

### Added

- **tdd-team:** Campaigns, one worktree per unit
- **reviewer-team:** Needs-owner label

## [2.2.0] - 2026-12-21

### Added

- **tdd-team:** Per-branch simulators, slots

## [2.1.0] - 2026-12-21

### Added

- **tdd-team:** Targeted inner loops, full verify

## [2.0.0] - 2026-12-21

### Changed

- **BREAKING:** **plugins:** Run scripts by path, drop bin/

## [1.24.0] - 2026-12-20

### Added

- **guard:** Add optional extra test suites

## [1.23.1] - 2026-12-20

### Fixed

- **init:** Run swiftlint outside the sandbox

## [1.23.0] - 2026-12-20

### Added

- **guard:** Let simulator-runner switch dark or light mode

## [1.22.1] - 2026-12-20

### Fixed

- **init:** Print the one command to finish outside the sandbox

## [1.22.0] - 2026-12-20

### Added

- **init:** Pin the simulator's iOS version automatically

## [1.21.0] - 2026-12-20

### Added

- **init:** Pin the simulator's iOS version for Swift

## [1.20.0] - 2026-12-20

### Added

- **agents:** Run targeted simulator tests in a background agent

## [1.19.0] - 2026-12-20

### Added

- **agents:** Split recording and approving snapshot references

## [1.18.0] - 2026-12-20

### Added

- **init:** Offer to install muter for Swift

## [1.17.0] - 2026-12-19

### Added

- **hooks:** Flag sandbox settings from an older plugin

## [1.16.1] - 2026-12-19

### Fixed

- **init:** Let xcresulttool write its cache in the sandbox

## [1.16.0] - 2026-12-19

### Added

- **guard:** Let test agents read xcresult failures

## [1.15.0] - 2026-12-19

### Added

- **orchestrator:** File found problems as issues

## [1.14.0] - 2026-12-19

### Added

- **hooks:** Prefer swiftformat given .swiftformat

## [1.13.1] - 2026-12-13

### Fixed

- **review-loop:** Review again after a merge
- **orchestrator:** Recheck the branch on resume
- **reviewer-team:** Scout, commenter hand back STATUS
- **review-loop:** Update a ready PR left behind
- **guard:** Keep work off the default branch

## [1.13.0] - 2026-12-13

### Added

- **orchestrator:** Address review when scheduled
- **reviewer-team:** Add the scheduled review-loop

## [1.12.1] - 2026-12-13

### Fixed

- **validator:** Always end with the hand-back block
- **review-workspace:** Move what the sandbox keeps to trash
- **reviewer-team:** Take finding lines from the file
- **run-log:** Log the refused command or path
- **templates:** Pin the Stryker package for bunx

## [1.12.0] - 2026-12-13

### Added

- **init:** Print the rulesets for reviewer-team merges
- **reviewer-team:** Merge opt-in PRs through review-merge

## [1.11.1] - 2026-12-13

### Fixed

- **init:** Open the 1Password signing socket

## [1.11.0] - 2026-12-13

### Added

- **orchestrator:** Address review on a PR
- **tdd-review:** Answer reviewer-team reviews

### Fixed

- **test-reviewer:** Run only test commands
- **tdd-review:** Print the reply link
- **reviewer-team:** Refuse lines past the file end
- **tdd-review:** Keep body-only items open
- **reviewer-team:** Count replies as answers

## [1.10.3] - 2026-12-13

### Fixed

- **run-log:** Read STATUS inside sentences

## [1.10.2] - 2026-12-13

### Fixed

- **reviewer-team:** Carry body-only findings over
- **reviewer-team:** Read STATUS inside sentences

## [1.10.1] - 2026-12-13

### Fixed

- **reviewer-team:** Count each agent's stop once
- **reviewer-team:** Quiet gh, skip absent labels
- **reviewer-team:** Clone PRs without .git/config
- **reviewer-team:** Check PRs out without git worktree

## [1.10.0] - 2026-12-13

### Added

- **reviewer-team:** Review open PRs

## [1.9.1] - 2026-12-13

### Fixed

- **guard:** Allow find and grep for Bash agents

## [1.9.0] - 2026-12-13

### Added

- **resume:** Resume a stopped run from the run log

## [1.8.0] - 2026-12-13

### Added

- **report:** Report per-run tokens and refusals

## [1.7.0] - 2026-12-13

### Added

- **verify:** Mutation-test the changed files

## [1.6.0] - 2026-12-12

### Added

- **sandbox:** Run team commands sandboxed

## [1.5.2] - 2026-12-12

### Fixed

- **changelog:** Keep hand-written sections
- **release:** Update an existing CHANGELOG.md

## [1.5.1] - 2026-12-12

### Fixed

- **templates:** Run release workflows on Node 24

## [1.5.0] - 2026-12-12

### Added

- **release:** Open release PRs and tag from CI

## [1.4.0] - 2026-12-12

### Added

- **skills:** Add /tdd-team:init and setup reminder

## [1.3.0] - 2026-12-12

### Added

- **skills:** Generate CHANGELOG.md from history

### Security

- **guard:** Limit conflict sides to derived files

## [1.2.2] - 2026-12-12

### Fixed

- **skills:** Spell guard-safe git commands in versioning skill
- **guard:** Accept spaced filter values on git tag

## [1.2.1] - 2026-12-12

### Fixed

- **agents:** State the guard's bash rules in agent prompts
- **hooks:** Stop formatting version, notes and deps files
- **guard:** Enforce commit format, allow amend and tag reads

## [1.2.0] - 2026-12-12

### Added

- **skills:** Add fix-build skill

## [1.1.1] - 2026-12-12

### Security

- **guard:** Close flag and refspec bypasses

## [1.1.0] - 2026-12-10

### Added

- **hooks:** Add xcode protection and multi-stack formatter
