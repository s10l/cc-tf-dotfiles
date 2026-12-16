#!/usr/bin/env bash
set -euo pipefail

MAIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/common.sh
. "${MAIN_DIR}/lib/common.sh"

# Deploys the agent assets - the standard AGENTS.md, skills and agents - from
# https://gitlab.stefanbickel.com/ai/agentic-framework.git, the git-centric
# source of truth for them. Replaces the retired skills.sh and agents.sh
# modules: skills and ~/.agents/AGENTS.md are authored and owned in that
# repo; this repo only deploys them.
#
# Path contract (like the bin/infisical PATH contract in bootstrap.sh): the
# framework lives at exactly ${HOME}/.config/agentic-framework. It is cloned
# there once and then fast-forwarded; do not relocate it.
#
# The run is unattended: bootstrap.sh exports GIT_TERMINAL_PROMPT=0, so a
# missing credential fails instead of prompting. The probe assumes Linux (this
# module only ever runs in coder.com containers). An unreachable or
# inaccessible repo is a skip (exit 0, module contract); anything failing
# after a successful probe is a real error: fail loud with an actionable
# message, never prompt.

tag=agentic
REPO_URL="https://gitlab.stefanbickel.com/ai/agentic-framework.git"
CHECKOUT_DIR="${HOME}/.config/agentic-framework"

# --- Probe: reachable and accessible? ---
if ! timeout 20 git ls-remote --exit-code "${REPO_URL}" HEAD >/dev/null 2>&1; then
  echo "[${tag}] skipping: agentic-framework repo not reachable"
  exit 0
fi

# --- Checkout: fixed path, clone once, then fast-forward only ---
if [ -d "${CHECKOUT_DIR}/.git" ]; then
  if ! git -C "${CHECKOUT_DIR}" pull --ff-only; then
    echo "[${tag}] FAILED: could not fast-forward ${CHECKOUT_DIR}" >&2
    echo "[${tag}]   the repo is reachable but the checkout could not be updated (diverged or dirty?); fix it and re-run bootstrap.sh" >&2
    exit 1
  fi
  echo "[${tag}] updated ${CHECKOUT_DIR}"
else
  mkdir -p "${HOME}/.config"
  if ! git clone "${REPO_URL}" "${CHECKOUT_DIR}"; then
    echo "[${tag}] FAILED: could not clone ${REPO_URL} into ${CHECKOUT_DIR}" >&2
    echo "[${tag}]   the repo is reachable but the clone failed; if ${CHECKOUT_DIR} exists and is not a git checkout, remove it and re-run" >&2
    exit 1
  fi
  echo "[${tag}] cloned ${REPO_URL} -> ${CHECKOUT_DIR}"
fi

# --- Install: the framework's own installer; its [install] output passes through ---
if ! bash "${CHECKOUT_DIR}/deploy/install.sh"; then
  echo "[${tag}] FAILED: ${CHECKOUT_DIR}/deploy/install.sh exited non-zero" >&2
  exit 1
fi