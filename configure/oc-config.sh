#!/usr/bin/env bash
set -euo pipefail

MAIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/common.sh
. "${MAIN_DIR}/lib/common.sh"

if ! command -v jq >/dev/null 2>&1; then
  echo "[opencode] skipping: jq not found"
  exit 0
fi

OPENCODE_DIR="${HOME}/.config/opencode"
AGENTS_FILE="${OPENCODE_DIR}/DOTFILES-AGENTS.md"
AGENTS_MARKER="${OPENCODE_DIR}/DOTFILES-AGENTS.md"

mkdir -p "${OPENCODE_DIR}"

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

# Environment Notes

- The skills under `~/.config/opencode/skills/` are generated output: a
  dotfiles bootstrap copies them in. If a skill looks wrong, stale or missing,
  say so and let the user re-run the bootstrap — do not edit the installed
  copy, it is replaced on the next run.
- This file, the `instructions` and `model` entries in `opencode.json(c)`, the
  `permission` / `provider.omlx` entries and the `mcp.home-assistant` /
  `mcp.ha-mcp-admin` entries are generated the same way. The bootstrap script is
  the source of truth; these files are its output.
- `opencode.json(c)` is rewritten on every bootstrap run: JSONC comments and
  trailing commas are stripped. Keep notes in a separate file.
- The uber-tools CLI lives at `${HOME}/.config/uber-tools/uber-tools.sh`.
  Always call it by that full path — the `ut` alias does not exist in
  non-interactive shells.
- Commits use Conventional Commits without a scope: `feat: ...`, `fix: ...`,
  never `feat(scope): ...`.
- Bootstrap runs unattended: never prompt for input. A missing prerequisite is
  an error to report, not a question to ask the terminal.
EOF
echo "[opencode] installed DOTFILES-AGENTS.md"

CONFIG_FILE=""
for candidate in "${OPENCODE_DIR}/opencode.jsonc" "${OPENCODE_DIR}/opencode.json"; do
  if [ -f "${candidate}" ]; then
    CONFIG_FILE="${candidate}"
    break
  fi
done

if [ -z "${CONFIG_FILE}" ]; then
  CONFIG_FILE="${OPENCODE_DIR}/opencode.jsonc"
  printf '{\n  "$schema": "https://opencode.ai/config.json",\n  "instructions": ["%s"]\n}\n' "${AGENTS_MARKER}" > "${CONFIG_FILE}"
  echo "[opencode] created ${CONFIG_FILE}"
fi

if ! command -v node >/dev/null 2>&1; then
  echo "[opencode] skipping: node not found (needed to parse JSONC)"
  exit 0
fi

WORK_FILE=$(mktemp)
SANITIZER=$(mktemp --suffix=.cjs)
SNAP_FILE=$(mktemp)
trap 'rm -f "${SANITIZER}" "${WORK_FILE}" "${SNAP_FILE}"' EXIT

cat > "${SANITIZER}" << 'EOF'
const fs = require("fs");
const src = fs.readFileSync(process.argv[2], "utf8");
let out = "";
let inString = false;
let inLine = false;
let inBlock = false;
let pendingComma = false;
let wsBuf = "";
const n = src.length;
let i = 0;
while (i < n) {
  const c = src[i];
  const d = i + 1 < n ? src[i + 1] : "";
  if (inLine) {
    if (c === "\n") {
      out += c;
      inLine = false;
    }
    i++;
    continue;
  }
  if (inBlock) {
    if (c === "*" && d === "/") {
      inBlock = false;
      i += 2;
      continue;
    }
    if (c === "\n") out += c;
    i++;
    continue;
  }
  if (inString) {
    out += c;
    if (c === "\\" && d !== "") {
      out += d;
      i += 2;
      continue;
    }
    if (c === '"') inString = false;
    i++;
    continue;
  }
  if (pendingComma) {
    if (c === " " || c === "\t" || c === "\r" || c === "\n") {
      wsBuf += c;
      i++;
      continue;
    }
    if (c === "/" && d === "/") {
      i += 2;
      while (i < n && src[i] !== "\n") i++;
      if (i < n) {
        wsBuf += "\n";
        i++;
      }
      continue;
    }
    if (c === "/" && d === "*") {
      i += 2;
      while (i < n && !(src[i] === "*" && src[i + 1] === "/")) {
        if (src[i] === "\n") wsBuf += "\n";
        i++;
      }
      if (i < n) i += 2;
      continue;
    }
    if (c === "}" || c === "]") {
      pendingComma = false;
    } else {
      out += ",";
      pendingComma = false;
    }
    out += wsBuf;
    wsBuf = "";
  }
  if (c === '"') {
    inString = true;
    out += c;
    i++;
    continue;
  }
  if (c === "/" && d === "/") {
    inLine = true;
    i += 2;
    continue;
  }
  if (c === "/" && d === "*") {
    inBlock = true;
    i += 2;
    continue;
  }
  if (c === ",") {
    pendingComma = true;
    wsBuf = "";
    i++;
    continue;
  }
  out += c;
  i++;
}
fs.writeFileSync(process.argv[3], out);
EOF

node "${SANITIZER}" "${CONFIG_FILE}" "${WORK_FILE}"

if ! jq -e . "${WORK_FILE}" >/dev/null 2>&1; then
  echo "[opencode] skipping: cannot parse ${CONFIG_FILE} (invalid JSON/JSONC)"
  exit 0
fi

# Snapshot of everything this script must not touch. provider.omlx, permission,
# instructions, the root model default and the MCP entries below are the only
# keys it is allowed to change; anything else that moves between here and the
# final write is a bug, and the write is refused. Taken after sanitising, so
# stripped JSONC comments do not count as a change.
#
# .model is owned but only ever rewritten towards the omlx default below: a
# default pointing at another provider is a hand-written choice and stays.
#
# Root .apiKey is also excluded, and only ever deleted: earlier versions of
# this script wrote the key there, which the config schema rejects (both the
# root and ProviderConfig are additionalProperties: false). The key belongs in
# provider.omlx.options next to baseURL, and the merge puts it there. Claiming
# the stray key is how a config damaged by an earlier run heals itself; the
# removal is logged.
#
# .provider is created by the omlx merge when the config had none, so it is
# dropped from the snapshot once omlx is stripped from it: a bare
# "provider": {} left behind by the merge is the script's own doing, not a
# hand-written key it lost. A provider object holding anything else is still
# compared in full. .mcp gets the same treatment for the home-assistant and
# ha-mcp-admin merges: a bare "mcp": {} is dropped, anything else is compared.
# .mcp["esphome"] is excluded and only ever deleted: the entry was retired, and
# configs from earlier script versions must lose it.
SNAP_FILTER='del(.provider.omlx, .permission, .instructions, .model, .apiKey, .mcp["home-assistant"], .mcp["esphome"], .mcp["ha-mcp-admin"]) | if (.provider // {}) == {} then del(.provider) else . end | if (.mcp // {}) == {} then del(.mcp) else . end'
jq -S "${SNAP_FILTER}" "${WORK_FILE}" > "${SNAP_FILE}"

if jq -e ".instructions" "${WORK_FILE}" >/dev/null 2>&1; then
  if ! jq -e ".instructions | index(\"${AGENTS_MARKER}\")" "${WORK_FILE}" >/dev/null 2>&1; then
    TMPFILE=$(mktemp)
    jq ".instructions += [\"${AGENTS_MARKER}\"]" "${WORK_FILE}" > "${TMPFILE}" && mv "${TMPFILE}" "${WORK_FILE}"
    echo "[opencode] updated instructions"
  else
    echo "[opencode] instructions already configured"
  fi
else
  TMPFILE=$(mktemp)
  jq ". + { \"instructions\": [\"${AGENTS_MARKER}\"] }" "${WORK_FILE}" > "${TMPFILE}" && mv "${TMPFILE}" "${WORK_FILE}"
  echo "[opencode] added instructions"
fi

if jq -e '.permission | type == "string"' "${WORK_FILE}" >/dev/null 2>&1; then
  echo "[opencode] skipping permissions: .permission is a flat string; convert to an object and rerun"
else
  TMPFILE=$(mktemp)
  jq '
    .permission = (.permission // {})
    | .permission.read = (
        if ((.permission.read // {}) | type) == "string" then .permission.read
        else (.permission.read // {}) + {
          "~/.git-credentials": "deny",
          "~/.ssh": "deny",
          "~/.ssh/*": "deny",
          "~/.config/gitlab": "deny",
          "~/.config/gitlab/*": "deny",
          "~/.config/infisical": "deny",
          "~/.config/infisical/*": "deny",
          "~/.config/gh": "deny",
          "~/.config/gh/*": "deny",
          "~/.config/glab-cli": "deny",
          "~/.config/glab-cli/*": "deny",
          "~/*.pfx": "deny"
        }
        end)
    | .permission.external_directory = (
        if ((.permission.external_directory // {}) | type) == "string" then .permission.external_directory
        else (.permission.external_directory // {}) + {
          "~/.git-credentials": "deny",
          "~/.ssh": "deny",
          "~/.ssh/**": "deny",
          "~/.config/gitlab/**": "deny",
          "~/.config/infisical/**": "deny",
          "~/.config/gh/**": "deny",
          "~/.config/glab-cli/**": "deny",
          "~/*.pfx": "deny",
          "/tmp": "allow",
          "/tmp/*": "allow",
          "/tmp/**": "allow"
        }
        end)
    | .permission.bash = (
        if ((.permission.bash // {}) | type) == "string" then .permission.bash
        else (.permission.bash // {}) + {
          "cat ~/.ssh*": "deny",
          "cat ~/.git-credentials": "deny",
          "cat ~/.config/gitlab*": "deny",
          "cat ~/.config/infisical*": "deny",
          "cat ~/.config/gh*": "deny",
          "cat ~/.config/glab-cli*": "deny",
          "cat ~/.pfx": "deny",
          "less ~/.ssh*": "deny",
          "less ~/.git-credentials": "deny",
          "less ~/.config/gitlab*": "deny",
          "less ~/.config/infisical*": "deny",
          "less ~/.config/gh*": "deny",
          "less ~/.config/glab-cli*": "deny",
          "less ~/.pfx": "deny",
          "head ~/.ssh*": "deny",
          "head ~/.git-credentials": "deny",
          "head ~/.config/gitlab*": "deny",
          "head ~/.config/infisical*": "deny",
          "head ~/.config/gh*": "deny",
          "head ~/.config/glab-cli*": "deny",
          "tail ~/.ssh*": "deny",
          "tail ~/.git-credentials": "deny",
          "tail ~/.config/gitlab*": "deny",
          "tail ~/.config/infisical*": "deny",
          "tail ~/.config/gh*": "deny",
          "tail ~/.config/glab-cli*": "deny"
        }
        end)
    ' "${WORK_FILE}" > "${TMPFILE}" && mv "${TMPFILE}" "${WORK_FILE}"
  echo "[opencode] configured hard-deny permissions"
fi

# Fetch API key from Infisical. The key is written into opencode.json, which
# is sensitive; never print it.
OMLX_API_KEY="$(fetch_secret omlx /ai-api-keys opencode)" || true

# An unreachable secret manager must not break a working provider: an empty key
# leaves provider.omlx.options.apiKey exactly as the config already has it, and
# fetch_secret has already said why on stderr.
if [ -z "${OMLX_API_KEY}" ]; then
  echo "[opencode] skipping: omlx API key unavailable; keeping the one already in ${CONFIG_FILE}" >&2
fi

# home-assistant MCPs: the host and the long-lived access token both come from
# Infisical /home. The host is not really a secret, but fetch_secret gives it the
# same non-empty guard and diagnostics. ha-workspace is the workspace directory
# for the admin server. Never printed.
HA_HOST="$(fetch_secret ha-host /home opencode)" || true
HA_PAT="$(fetch_secret ha-pat /home opencode)" || true
HA_WORKSPACE="$(fetch_secret ha-workspace /home opencode)" || true

# Say so before the merge removes it, so a stray key is never deleted quietly.
if jq -e 'has("apiKey")' "${WORK_FILE}" >/dev/null 2>&1; then
  echo "[opencode] removing stray root-level apiKey (the key belongs in provider.omlx.options)"
fi

# The omlx roster this run installs: the Qwen models oMLX serves and this config
# should offer. Any other Qwen model currently under the provider is dropped, so
# the picker only offers these; a roster entry oMLX stops serving is pruned after
# the merge, below. Context limits are the max_model_len oMLX reports for each
# model; re-check them with a read-only call
# (the key comes from Infisical and is never written here):
#   . lib/common.sh; key="$(fetch_secret omlx /ai-api-keys x)"
#   curl -s -H "Authorization: Bearer $key" http://127.0.0.1:11433/v1/models \
#     | jq -r '.data[] | [.id, .max_model_len] | @tsv'
# "variants" is used only where the roster wants a second window: Qwen4-35B-A3B
# runs 256k by default and offers 384k as a variant, the other entry stays on one
# window. The merge therefore takes its variants from the roster instead of
# deleting them, and erases them where the roster declares none: "*" merges
# objects recursively, so an entry that simply leaves "variants" out would keep
# whatever an earlier run wrote.
TMPFILE=$(mktemp)
jq --arg omlx_key "${OMLX_API_KEY}" --argjson omlx '{
  "npm": "@ai-sdk/openai-compatible",
  "name": "oMLX",
  "options": {
    "baseURL": "http://localhost:11433/v1"
  },
  "models": {
    "Qwen4-35B-A3B-oQ4e-mtp": {
      "name": "Qwen4-35B-A3B-oQ4e-mtp",
      "limit": {
        "context": 262144,
        "output": 32768
      },
      "variants": {
        "384k": {
          "limit": {
            "context": 393216
          }
        }
      }
    },
    "Qwen3.8-27B-oQ4e-mtp": {
      "name": "Qwen3.8-27B-oQ4e-mtp",
      "limit": {
        "context": 147456,
        "output": 32768
      }
    }
  }
}' '.provider.omlx = ((.provider.omlx // {}) as $t | $omlx as $s | $t * $s | del(.apiKey) | .models = ((($t.models // {}) | to_entries | map(. as $e | select(($e.key | ascii_downcase | startswith("qwen") | not) or ($s.models | has($e.key)))) | from_entries) * $s.models) | .models |= with_entries(.key as $k | if ($s.models | has($k)) then .value |= (if ($s.models[$k] | has("variants")) then .variants = $s.models[$k].variants else del(.variants) end) else . end) | .options = ((.options // {}) + (if $omlx_key == "" then {} else {apiKey: $omlx_key} end))) | del(.apiKey)' "${WORK_FILE}" > "${TMPFILE}" || {
  echo "[opencode] FAILED: merging omlx provider config into ${CONFIG_FILE}" >&2
  exit 1
}
mv "${TMPFILE}" "${WORK_FILE}"
echo "[opencode] configured omlx provider"

# Prune every model entry oMLX does not serve. A stale entry stays reachable in
# the picker and then fails on the first request, so the config must not keep
# one. The check is a read-only GET on the baseURL the merge above wrote, with
# the same key — nothing is printed or stored about that key.
#
# Pruning needs proof. Without it an unreachable server, a missing key or a
# rejected one would delete the whole provider, so: no key, a failed request or
# an empty answer each log a skip and remove nothing. Roster entries are pruned
# too — the roster states what is wanted, this states what can work.
OMLX_MODELS_URL="$(jq -r '.provider.omlx.options.baseURL // "http://localhost:11433/v1"' "${WORK_FILE}")"
SERVED_FILE=$(mktemp)
BEFORE_FILE=$(mktemp)
jq -r '(.provider.omlx.models // {}) | keys[]' "${WORK_FILE}" | sort > "${BEFORE_FILE}"

if [ -z "${OMLX_API_KEY}" ]; then
  echo "[opencode] skipping: pruning unserved omlx models, no API key" >&2
elif ! curl -sS -m 10 -H "Authorization: Bearer ${OMLX_API_KEY}" "${OMLX_MODELS_URL}/models" 2>/dev/null \
  | jq -r '.data[]?.id // empty' | sort > "${SERVED_FILE}"; then
  echo "[opencode] skipping: pruning unserved omlx models, ${OMLX_MODELS_URL} did not answer" >&2
elif [ ! -s "${SERVED_FILE}" ]; then
  echo "[opencode] skipping: pruning unserved omlx models, ${OMLX_MODELS_URL} returned no models" >&2
fi

if [ -s "${SERVED_FILE}" ]; then
  TMPFILE=$(mktemp)
  jq --rawfile served "${SERVED_FILE}" '
    ($served | split("\n") | map(select(length > 0))) as $served_ids
    | .provider.omlx.models |= with_entries(.key as $k | select(($served_ids | index($k)) != null))
  ' "${WORK_FILE}" > "${TMPFILE}" || {
    echo "[opencode] FAILED: pruning unserved omlx models in ${CONFIG_FILE}" >&2
    exit 1
  }
  mv "${TMPFILE}" "${WORK_FILE}"

  AFTER_FILE=$(mktemp)
  jq -r '(.provider.omlx.models // {}) | keys[]' "${WORK_FILE}" | sort > "${AFTER_FILE}"
  while IFS= read -r removed; do
    if [ -n "${removed}" ]; then
      echo "[opencode] removed omlx model not served: ${removed}"
    fi
  done < <(comm -23 "${BEFORE_FILE}" "${AFTER_FILE}")
  rm -f "${AFTER_FILE}"
fi

rm -f "${SERVED_FILE}" "${BEFORE_FILE}"

# Default model for new sessions. The root "model" keeps only provider and model
# and never a "#variant", so this names the Qwen4 entry at its base window
# (256k); the 384k window stays an opt-in variant. The script owns the key, so
# the snapshot filter above excludes it.
#
# Written when the config has no default, and normalised when that default
# already points at omlx: the roster decides which omlx model is the standard.
# A default pointing anywhere else is a hand-written choice and is left alone.
# The model has to survive the merge and the pruning above, or every new session
# would start on one that fails.
set_default_model() {
  TMPFILE=$(mktemp)
  jq --arg model "${DEFAULT_MODEL}" '.model = $model' "${WORK_FILE}" > "${TMPFILE}" || {
    echo "[opencode] FAILED: writing the default model into ${CONFIG_FILE}" >&2
    exit 1
  }
  mv "${TMPFILE}" "${WORK_FILE}"
}

DEFAULT_MODEL="omlx/Qwen4-35B-A3B-oQ4e-mtp"
DEFAULT_MODEL_ID="${DEFAULT_MODEL#omlx/}"
if ! jq -e --arg id "${DEFAULT_MODEL_ID}" '(.provider.omlx.models // {}) | has($id)' \
  "${WORK_FILE}" >/dev/null 2>&1; then
  echo "[opencode] skipping: default model, omlx does not offer ${DEFAULT_MODEL_ID}" >&2
else
  current_model="$(jq -r '.model | if type == "string" then . elif . == null then "" else "a non-string value" end' "${WORK_FILE}")"
  case "${current_model}" in
    ""|omlx/*)
      if [ "${current_model}" != "${DEFAULT_MODEL}" ]; then
        set_default_model
        echo "[opencode] set default model ${DEFAULT_MODEL}${current_model:+ (was ${current_model})}"
      else
        echo "[opencode] default model already ${DEFAULT_MODEL}"
      fi
      ;;
    *)
      echo "[opencode] skipping: default model, keeping ${current_model}; the script only sets a missing or omlx default" >&2
      ;;
  esac
fi

# home-assistant MCP. The script owns this one entry: it is replaced outright on
# every run, so hand-edits to it do not survive. Other MCP entries are untouched.
# Both values are passed in, so neither the host nor the token appears in the jq
# program or in any output.
if [ -n "${HA_HOST}" ] && [ -n "${HA_PAT}" ]; then
  TMPFILE=$(mktemp)
  jq --arg ha_host "${HA_HOST}" --arg ha_pat "${HA_PAT}" '
    .mcp = (.mcp // {})
    | .mcp["home-assistant"] = {
        "type": "remote",
        "url": ("http://" + $ha_host + ":8123/api/mcp"),
        "headers": { "Authorization": ("Bearer " + $ha_pat) },
        "enabled": true
      }
  ' "${WORK_FILE}" > "${TMPFILE}" || {
    echo "[opencode] FAILED: merging home-assistant MCP config into ${CONFIG_FILE}" >&2
    exit 1
  }
  mv "${TMPFILE}" "${WORK_FILE}"
  echo "[opencode] configured home-assistant MCP"
else
  echo "[opencode] skipping: home-assistant MCP unavailable; keeping the one already in ${CONFIG_FILE}" >&2
fi

# esphome MCP was retired: configs written by earlier versions of this script
# still carry the entry, so it is deleted on every run. Like the root apiKey
# below, this key is only ever removed, and the removal is logged.
if jq -e '(.mcp // {}) | has("esphome")' "${WORK_FILE}" >/dev/null 2>&1; then
  TMPFILE=$(mktemp)
  jq 'del(.mcp["esphome"]) | if (.mcp // {}) == {} then del(.mcp) else . end' "${WORK_FILE}" > "${TMPFILE}" && mv "${TMPFILE}" "${WORK_FILE}"
  echo "[opencode] removed retired esphome MCP entry"
fi

# ha-mcp-admin MCP. Same ownership rule, and it shares ha-host / ha-pat with the
# remote home-assistant entry, plus ha-workspace for its working directory. Needs
# all three: skip if any is missing, so a half-configured admin server is never
# written.
if [ -n "${HA_HOST}" ] && [ -n "${HA_PAT}" ] && [ -n "${HA_WORKSPACE}" ]; then
  TMPFILE=$(mktemp)
  jq --arg ha_host "${HA_HOST}" --arg ha_pat "${HA_PAT}" --arg ha_workspace "${HA_WORKSPACE}" '
    .mcp = (.mcp // {})
    | .mcp["ha-mcp-admin"] = {
        "type": "local",
        "command": ["npx", "-y", "@jasonsturges/homeassistant-mcp"],
        "environment": {
          "HASS_URL": ("http://" + $ha_host + ":8123"),
          "HASS_TOKEN": $ha_pat,
          "HASS_WORKSPACE": $ha_workspace
        },
        "enabled": true
      }
  ' "${WORK_FILE}" > "${TMPFILE}" || {
    echo "[opencode] FAILED: merging ha-mcp-admin MCP config into ${CONFIG_FILE}" >&2
    exit 1
  }
  mv "${TMPFILE}" "${WORK_FILE}"
  echo "[opencode] configured ha-mcp-admin MCP"
else
  echo "[opencode] skipping: ha-mcp-admin MCP unavailable; keeping the one already in ${CONFIG_FILE}" >&2
fi

# --- Never destroy the user's config ---
# Everything above is additive (jq +, *, +=), so a well-behaved merge leaves
# every other key byte-identical. Prove it before overwriting; if it does not
# hold, leave the original in place instead of writing a broken config.
TMPFILE=$(mktemp)
jq -S "${SNAP_FILTER}" "${WORK_FILE}" > "${TMPFILE}"
if ! diff -u "${SNAP_FILE}" "${TMPFILE}" >/dev/null 2>&1; then
  echo "[opencode] ABORT: the merge would change ${CONFIG_FILE} outside provider.omlx / permission / instructions / the model default / the MCP entries / a removed root apiKey" >&2
  diff -u "${SNAP_FILE}" "${TMPFILE}" >&2 || true
  echo "[opencode]   ${CONFIG_FILE} was left untouched; please report this" >&2
  rm -f "${TMPFILE}"
  exit 1
fi
rm -f "${TMPFILE}"

# The config can contain provider API keys, so the backup is exactly as
# sensitive as the original and stays off-limits to agents.
cp -p "${CONFIG_FILE}" "${CONFIG_FILE}.bak"
echo "[opencode] backed up ${CONFIG_FILE} to ${CONFIG_FILE}.bak (may hold provider keys: off-limits)"

mv "${WORK_FILE}" "${CONFIG_FILE}"
echo "[opencode] wrote ${CONFIG_FILE}"
