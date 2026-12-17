# Agent Instructions

## What this repository is

A dotfiles repository for a development workstation. There is no application
here: nothing is built, packaged or served. The output of this repo is the
*state of someone's machine* — files written into `$HOME`, global `git config`
entries, and agent configuration.

Consequences:

- No build, no test suite, no lint config, no CI. Verification means running
  the scripts and looking at what they changed.
- Every change is a change to someone's `$HOME`. Ask before running
  `./bootstrap.sh`; never run it just to see what happens.
- Nothing may read, write or log a secret.

## Layout

| Path | Purpose |
| --- | --- |
| `bootstrap.sh` | The only entry point. |
| `lib/common.sh` | Shared helpers, sourced by the modules. |
| `configure/*.sh` | One module per file, applied on every run. |
| `bin/<tool>/` | Executables put on `PATH`. |

## How deployment works

`./bootstrap.sh` does three things:

1. Appends `bin/infisical` to `PATH` in `~/.bashrc` (guarded by `grep -qF`, so
   it happens once).
2. Discovers every `configure/*.sh` and runs it, in filename order.
3. Prints a summary and exits non-zero if any module failed.

There is no manifest and no file graph: **a module is registered by existing at
`configure/<name>.sh`.** Creating the file is the entire registration step.

Three rules follow:

- **A failing module must not stop the run.** Each module's exit status is
  collected and reported at the end, so an unreachable secret manager still
  leaves skills and agent config applied. Do not reintroduce a hard failure
  part-way through.
- **A module that skips exits 0** and says why with a `[tag] skipping:` line.
  Reserve a non-zero exit for "this should have worked and did not".
- **The run is unattended.** No module may prompt for input. Anything that
  could stop for input — git asking for a username above all — has to fail with
  an actionable message instead. `GIT_TERMINAL_PROMPT=0` is exported for this
  reason.

`./bootstrap.sh --dry-run` validates module order and lists what would run
without touching `$HOME`. Use it to check a change.

### Ordering

Modules run in filename order. A module that needs another to have run first
declares it in a header, and `bootstrap.sh` refuses to start if the resulting
order would be wrong:

```bash
# bootstrap-requires: gitlab.sh
```

Never rely on letters happening to sort correctly.

### PATH is a contract

The `PATH` entry points at the absolute path of the checkout, on purpose: the
tooling is expected at exactly that location. Do not make it relative, and do
not relocate the checkout without updating it.

## Writing a module

Follow the shape of an existing one:

```bash
#!/usr/bin/env bash
set -euo pipefail

MAIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/common.sh
. "${MAIN_DIR}/lib/common.sh"

tag=example
# ...
echo "[${tag}] installed ..."
```

- Prefix all output with `[tag]`.
- Skip with `[tag] skipping: <reason>` and `exit 0` when an optional
  prerequisite is missing (`command -v jq`, a config file only some machines
  have).
- Make writes idempotent: `grep -qF` before appending to a file, or write a
  temp file and `mv` it into place.
- Take secrets from `fetch_secret <name> <path> <tag>` in `lib/common.sh`,
  never from a secret file directly. It rejects a fetch that fails *and* one
  that returns empty — which is what stops an empty token being written out as
  `https://oauth2:@host`.

## Skills

Skills are no longer configured here. `configure/skills.d/` is retired: skills
live in `ai/agentic-framework` (the git-centric source of truth), and
`configure/agentic.sh` deploys them from there to `~/.agents/skills/<name>/`
(clone or fast-forward the repo to `~/.config/agentic-framework`, then run its
`deploy/install.sh`). The copy-never-symlink + `rm -rf` safety rationale — the
installed tree is loaded as agent instructions, so it must not be able to
change because something edited a working tree — lives in agentic-framework's
`deploy/install.sh`. To add or change a skill, edit it in that repo.

## Agent configuration is generated

Agent configuration is split by scope:

- `~/.agents/AGENTS.md`, the canonical, agent-agnostic instructions file, is
  installed by `ai/agentic-framework` via `configure/agentic.sh`: that repo is
  the git-centric source of truth (cloned or fast-forwarded to
  `~/.config/agentic-framework`), and its `deploy/install.sh` writes the file.
  This repo no longer carries it.
- `configure/opencode.sh` owns OpenCode-specific wiring: it patches
  `~/.config/opencode/opencode.json(c)` (instructions pointer to
  `~/.agents/AGENTS.md`, the default agent, permissions, provider/model
  defaults, MCP entries) and is the source of truth for that config.

The sources of truth are the `ai/agentic-framework` repo and
`configure/opencode.sh`; the deployed files are their output.

- Never edit a deployed file to make a change stick — it is overwritten on the
  next run. Change the source.
- Never read `opencode.json(c)`: it can hold provider API keys.
- Keep merges additive. Before overwriting, `opencode.sh` compares everything
  except the keys it owns and refuses to write if anything else moved, so a
  hand-written config survives a bootstrap. Keep it that way.
- Comments and trailing commas in `opencode.jsonc` do not survive a run — it
  is rewritten as plain JSON. The previous version, comments intact, is kept
  next to it as a `.bak`, which is exactly as sensitive: off-limits too.

## Secrets

- Never read, print or commit a secret: no `.env` files, no
  `~/.git-credentials`, no `~/.ssh`, no certificate or key files.
- If the shape of a secret is needed to finish a task, ask for it.
- Secrets come from Infisical at run time. Reference paths in code, never
  values.

## Before you commit

- `bash -n <script>` on every script you touched.
- `shellcheck` if installed — there is no enforced lint config, so this is on
  you.
- `./bootstrap.sh --dry-run`.
- Run the one module you changed (`bash configure/<name>.sh`) instead of the
  whole bootstrap, and say what it will touch first.
- Commits: Conventional Commits, no scope — `feat: ...`, `fix: ...`, never
  `feat(scope): ...`.
