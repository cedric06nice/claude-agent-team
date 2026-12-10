# Commit format — gitmoji + Conventional Commits

The single source of truth for choosing a commit prefix and shaping the message. Combines
[gitmoji](https://gitmoji.dev) with [Conventional Commits v1.0.0](https://www.conventionalcommits.org/en/v1.0.0/).

## Combined single-line message

```
<emoji> <type>[(scope)][!]: <imperative summary> (coverage: XX.XX%)
```

Example: `✨ feat(home): add menu category filter (coverage: 82.41%)`

- One emoji + one type, both from the same row of the table below.
- `scope` is optional, in parentheses, naming the area touched: `feat(parser):`.
- `!` after the type/scope marks a breaking change: `feat(api)!:`.
- Imperative mood ("add", not "added"); lowercase after the type; no trailing period.
- Single line, no body, no trailers (the `(coverage: XX.XX%)` suffix is this user's house rule —
  keep it; shorten the summary to stay ≤ 72 chars rather than dropping it).
- **Never** mention Claude / Anthropic / AI / LLM anywhere — message, body, PR, trailers, comments.

## Unified table — gitmoji ↔ Conventional type ↔ SemVer tier

The SemVer column is what the type contributes to the **greatest-tier** version bump computed over all
commits since the latest release tag (see `SKILL.md` §2). Most types contribute nothing; only
feat/fix/breaking move the version.

| Gitmoji | Conventional type | Use for | SemVer tier |
| --- | --- | --- | --- |
| ✨ | `feat` | new feature | MINOR |
| 🐛 | `fix` | bug fix | PATCH |
| 🔒 | `fix` (security) | security fix | PATCH |
| ♻️ | `refactor` | refactor, no behavior change | — |
| ⚡ | `perf` | performance | — |
| 🎨 | `style` | code style / structure | — |
| 💄 | `style` | UI / styling | — |
| 📝 | `docs` | docs | — |
| ✅ | `test` | tests | — |
| 🔧 | `chore` | config | — |
| ⬆️ | `chore` (or `build`) | dependency upgrade | — |
| 🔥 | `refactor` / `chore` | remove code / files | — |
| 🏗️ | `refactor` | architectural change | — |
| 🚀 | `feat` / release | deploy / release | (release cut) |
| 🔖 | `chore(release)` | the release commit — made by `SKILL.md` §4 only | — (ignored) |
| _any_ + `!` or `BREAKING CHANGE:` footer | `<type>!` | breaking change | **MAJOR** |

Conventional Commits also defines `build`, `ci`, and `revert` types — use them (with the closest
gitmoji, typically 🔧/⬆️/⏪) when they fit; none of them bump the version.

## Conventional Commits structure (verbatim)

```
<type>[optional scope]: <description>

[optional body]

[optional footer(s)]
```

- **type** — `feat`, `fix`, or any of `build`, `chore`, `ci`, `docs`, `style`, `refactor`, `perf`,
  `test`, `revert`.
- **breaking change** — signalled either by `!` immediately before the colon (`feat!:`,
  `feat(scope)!:`) **and/or** a `BREAKING CHANGE: <description>` footer. A breaking change can ride on
  any type and always maps to MAJOR.
- **footer(s)** — git-trailer style: a token (hyphenate spaces, e.g. `BREAKING-CHANGE`) then `: ` or
  ` #`, then the value. `BREAKING CHANGE` is the one footer allowed to keep its space.

SemVer mapping (the spec): `fix` → PATCH, `feat` → MINOR, `BREAKING CHANGE` → MAJOR.

Squash merges: only the squash commit's subject reaches `main`, so the PR title must follow this
format with the PR's highest tier — otherwise later version calculations miss it.

Note: the house style here is a **single-line** message with the coverage suffix, so body/footers are
normally omitted. When a breaking change needs a footer, that is the one case to add a footer block.
