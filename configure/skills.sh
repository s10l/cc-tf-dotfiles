#!/usr/bin/env bash
set -euo pipefail

# TEMPORARILY DISABLED (2026-12-15, user request): stop copying skills to
# ~/.agents/skills. Delete this block to re-enable.
echo "[skills] skipping: temporarily disabled"
exit 0

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SKILLS_SRC="${SCRIPT_DIR}/skills.d"
SKILLS_DST="${HOME}/.agents/skills"

if [ ! -d "${SKILLS_SRC}" ]; then
  echo "[skills] skipping: ${SKILLS_SRC} not found"
  exit 0
fi

mkdir -p "${SKILLS_DST}"

for skill_dir in "${SKILLS_SRC}"/*/; do
  [ -d "${skill_dir}" ] || continue
  skill_name="$(basename "${skill_dir}")"

  if [ ! -f "${skill_dir}SKILL.md" ]; then
    echo "[skills] skipping ${skill_name}: SKILL.md not found"
    continue
  fi

  # Copy, never symlink. The installed tree under ~/.agents/skills is what
  # gets loaded as agent instructions, and it must not be able to change
  # through edits to a working tree (branch switch, an agent writing files, a
  # partial checkout). Symlinking is therefore a security regression, not an
  # optimisation - do not "improve" this. It also makes the rm -rf below safe:
  # it only ever deletes a copy this script is about to replace.
  rm -rf "${SKILLS_DST}/${skill_name}"
  cp -R "${skill_dir}" "${SKILLS_DST}/${skill_name}"
  echo "[skills] installed ${skill_name}"
done
