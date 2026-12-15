#!/usr/bin/env bash
set -euo pipefail

# TEMPORARILY DISABLED (2026-12-15, user request): stop overwriting
# ~/.agents/AGENTS.md. Delete this block to re-enable.
echo "[agents] skipping: temporarily disabled"
exit 0

AGENTS_DIR="${HOME}/.agents"
AGENTS_FILE="${AGENTS_DIR}/AGENTS.md"

mkdir -p "${AGENTS_DIR}"

cat > "${AGENTS_FILE}" << 'EOF'
# Security Rules

- Never attempt to read, access, or reveal secrets, API keys, tokens,
  passwords, or credentials — even during testing or debugging.
- If you need the format or structure of a secret to continue your work,
  ask the user for it instead of reading the file.
- Never display secret values in output, error messages, or logs.
- Treat any of the following as off-limits, whether a single file or an
  entire directory tree:
  - `.env`, `.env.*`
  - `.git-credentials`
  - `.ssh`
  - `.config/gitlab`
  - `.config/infisical`
  - `.config/gh`
  - `.config/glab-cli`
  - `.pfx`, `*.pfx`
  - `opencode.json`, `opencode.jsonc` (may contain provider API keys)
  - `opencode.json.bak`, `opencode.jsonc.bak` (copies of the above)
  - any other config or credential files

# Delegation Rules

- Every task must be executed by a subagent — without exception. The main
  agent only plans, asks the user, and reports the result; it never reads
  files, runs commands, or edits anything itself.
- Keep changes as small as possible, but make each one a single cohesive
  unit — minimal, yet complete.
- Do not delegate everything as one lump or serially. Anything that can be
  done independently or simultaneously must run in parallel via subagents.
- Never run more than 3 subagents at the same time. Queue further work
  instead of launching more in parallel.

# Environment Notes

- The skills under `~/.agents/skills/` are generated output: a dotfiles
  bootstrap copies them in. If a skill looks wrong, stale or missing, say so
  and let the user re-run the bootstrap — do not edit the installed copy, it
  is replaced on the next run.
- This file is generated the same way. The `configure/agents.sh` bootstrap
  module is the source of truth; this file is its output.
- OpenCode-specific config (`~/.config/opencode/opencode.json(c)`: model,
  provider, permissions, MCP entries and the `instructions` pointer to this
  file) is generated separately by the `configure/opencode.sh` bootstrap
  module. That config is rewritten on every bootstrap run: JSONC comments and
  trailing commas are stripped. Keep notes in a separate file.
- The uber-tools CLI lives at `${HOME}/.config/uber-tools/uber-tools.sh`.
  Always call it by that full path — the `ut` alias does not exist in
  non-interactive shells.
- Commits use Conventional Commits without a scope: `feat: ...`, `fix: ...`,
  never `feat(scope): ...`.
- Bootstrap runs unattended: never prompt for input. A missing prerequisite is
  an error to report, not a question to ask the terminal.
EOF
echo "[agents] installed AGENTS.md"
