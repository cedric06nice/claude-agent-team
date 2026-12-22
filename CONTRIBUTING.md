# Contributing

Suggestions are welcome, small ones included. You do not need to write code to help.

## Suggest or report something

Open an issue. For a bug, include what you ran, what you expected, what happened, your operating system, and the output of `scripts/settings show` with anything private removed. For a refusal by the guard, quote the refused command and the message.

A security problem does not belong in a public issue: use **Security → Report a vulnerability** on the repository page.

## Change something

1. Open an issue first when the change is larger than a fix, so the approach is agreed before you spend time on it.
2. Branch from `main`. Write the failing test first, in `tests/<script>.test.sh`, then the smallest change that makes it pass.
3. Run the tests your change touches, on bash 3.2 too if you have a Mac: `tests/guard.test.sh /bin/bash`.
4. Run `shellcheck -x` on the scripts you changed and `claude plugin validate --strict .`.
5. Open a pull request. Say what changes for the person using the plugin, and why.

Commits read `<gitmoji> <type>[(scope)][!]: <summary> (coverage: XX.XX%)`, on one line of at most 72 characters. Leave version numbers and `CHANGELOG.md` alone: the release commit writes them.

## Rules the code keeps

- Scripts run on bash 3.2 (a stock Mac) and on Linux, and need only `git`, `gh` and `jq`.
- Nothing true on one computer only goes in the repository or a template: no personal paths, no fixed simulator or tool location. Use a [calculated or local value](plugins/tdd-team/README.md#settings-shared-local-and-calculated).
- An agent gets the fewest files and commands it needs. A change that widens the guard comes with tests for what must stay refused.
- No script pushes, merges or releases without the person's yes.

Contributions are published under the [MIT licence](LICENSE).
