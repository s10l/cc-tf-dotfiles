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
AGENTS_MARKER="${HOME}/.agents/AGENTS.md"

mkdir -p "${OPENCODE_DIR}"

if [ ! -f "${AGENTS_MARKER}" ]; then
  echo "[opencode] note: ${AGENTS_MARKER} not found (installed by configure/agentic.sh from ai/agentic-framework); wiring the instructions pointer anyway"
fi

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

# Snapshot of everything this script must not touch. providers.omlx,
# providers.wonka, permission, instructions, the root model default, the default
# agent and the MCP entries below are the only keys it is allowed to change;
# anything else that moves between here and the final write is a bug, and the
# write is refused.
# Taken after sanitising, so stripped JSONC comments do not count as a change.
#
# .model is owned but only ever rewritten towards the wonka default below (or
# left alone when wonka is unavailable / a non-owned default is set by hand).
#
# Root .apiKey is also excluded, and only ever deleted: earlier versions of
# this script wrote the key there, which the config schema rejects. The key
# belongs in provider settings. Claiming the stray key is how a config damaged
# by an earlier run heals itself; the removal is logged.
#
# .provider.omlx (old singular v1-ish shape) is also owned so it can be
# migrated away to v2 .providers.omlx without tripping the safety guard.
# .provider/.providers are created by merges when the config had none, so they
# are dropped from the snapshot once owned entries are stripped: a bare object
# left behind by the merge is the script's own doing, not a hand-written key it
# lost. A provider object holding anything else is still compared in full.
# .mcp gets the same treatment for the home-assistant and ha-mcp-admin merges:
# a bare "mcp": {} is dropped, anything else is compared.
# .mcp["esphome"] is excluded and only ever deleted: the entry was retired, and
# configs from earlier script versions must lose it.
SNAP_FILTER='del(.providers.omlx, .providers.wonka, .provider.omlx, .permission, .instructions, .model, .default_agent, .apiKey, .mcp["home-assistant"], .mcp["esphome"], .mcp["ha-mcp-admin"]) | if (.provider // {}) == {} then del(.provider) else . end | if (.providers // {}) == {} then del(.providers) else . end | if (.mcp // {}) == {} then del(.mcp) else . end'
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

# Retired instructions entry. Earlier versions of this script (then
# configure/oc-config.sh) created ~/.config/opencode/DOTFILES-AGENTS.md and
# pointed instructions at it; the agent-agnostic instructions now live at
# ~/.agents/AGENTS.md, installed by ai/agentic-framework via
# configure/agentic.sh, and nothing writes DOTFILES-AGENTS.md any more.
# Configs from those versions still carry the stale entry - OpenCode skips the
# missing file, so it is harmless but misleading - and it is removed on every
# run. Like the retired esphome MCP entry below, this is only ever a removal,
# and the removal is logged.
STALE_INSTRUCTION="${OPENCODE_DIR}/DOTFILES-AGENTS.md"
if jq -e --arg stale "${STALE_INSTRUCTION}" '.instructions | index($stale) != null' "${WORK_FILE}" >/dev/null 2>&1; then
  TMPFILE=$(mktemp)
  jq --arg stale "${STALE_INSTRUCTION}" '.instructions |= map(select(. != $stale))' "${WORK_FILE}" > "${TMPFILE}" && mv "${TMPFILE}" "${WORK_FILE}"
  echo "[opencode] removed retired instructions entry ${STALE_INSTRUCTION} (the file is gone; superseded by ${AGENTS_MARKER})"
fi

if jq -e '.permission | type == "string"' "${WORK_FILE}" >/dev/null 2>&1; then
  echo "[opencode] skipping permissions: .permission is a flat string; convert to an object and rerun"
else
  # ~/.agents (installed skills, AGENTS.md) is always readable: agents need it
  # in every workspace. The inventory file is always writable: the inventory
  # skill maintains it unattended. The entries merge over any existing map, so
  # they win even against a hand-written deny for the same path.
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
          "~/*.pfx": "deny",
          "~/.agents": "allow",
          "~/.agents/*": "allow"
        }
        end)
    | .permission.edit = (
        if ((.permission.edit // {}) | type) == "string" then .permission.edit
        else (.permission.edit // {}) + {
          "~/.agents/inventory.md": "allow"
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
          "~/.agents": "allow",
          "~/.agents/**": "allow",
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

# Fetch API keys/URLs from Infisical. Values are written into opencode.json,
# which is sensitive; never print them.
OMLX_API_KEY="$(fetch_secret omlx /ai-api-keys opencode)" || true
WONKA_API_KEY="$(fetch_secret wonka /ai-api-keys opencode)" || true
WONKA_URL="$(fetch_secret wonka_url /ai-api-keys opencode)" || true

# An unreachable secret manager must not break a working provider: empty values
# leave existing provider settings as they are, and fetch_secret already said
# why on stderr.
if [ -z "${OMLX_API_KEY}" ]; then
  echo "[opencode] skipping: omlx API key unavailable; keeping the one already in ${CONFIG_FILE}" >&2
fi
if [ -z "${WONKA_API_KEY}" ] || [ -z "${WONKA_URL}" ]; then
  echo "[opencode] skipping: wonka URL/API key unavailable; keeping the one already in ${CONFIG_FILE}" >&2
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
  echo "[opencode] removing stray root-level apiKey (the key belongs in provider settings)"
fi

# Migrate old v1-ish singular .provider.omlx shape to v2 .providers.omlx so the
# config doesn't carry both. Carry over options.apiKey/baseURL inside jq (never
# printed) so an unavailable Infisical fetch doesn't lose an existing key.
if jq -e '(.provider.omlx // null) != null' "${WORK_FILE}" >/dev/null 2>&1; then
  TMPFILE=$(mktemp)
  jq '
    .providers = (.providers // {})
    | .providers.omlx = (.providers.omlx // {})
    | .providers.omlx.settings = ((.providers.omlx.settings // {}) + ((.provider.omlx.options // {}) | {baseURL: .baseURL, apiKey: .apiKey} | with_entries(select(.value != null))))
    | del(.provider.omlx) | if (.provider // {}) == {} then del(.provider) else . end
  ' "${WORK_FILE}" > "${TMPFILE}" && mv "${TMPFILE}" "${WORK_FILE}"
  echo "[opencode] migrated old provider.omlx (v1 shape) -> providers.omlx (v2 shape)"
fi

# oMLX provider (v2 shape). The roster is owned by this script. Any other Qwen
# model currently under the provider is dropped so the picker only offers these;
# entries oMLX stops serving are pruned after the merge (with proof).
# Context limits reflect max_model_len reported by oMLX. Re-check with:
#   . lib/common.sh; key="$(fetch_secret omlx /ai-api-keys x)"
#   curl -s -H "Authorization: Bearer $key" http://127.0.0.1:11433/v1/models \
#     | jq -r '.data[] | [.id, .max_model_len] | @tsv'
TMPFILE=$(mktemp)
jq --arg omlx_key "${OMLX_API_KEY}" --argjson omlx '{
  "name": "oMLX",
  "package": "@ai-sdk/openai-compatible",
  "settings": {
    "baseURL": "http://localhost:11433/v1"
  },
  "models": {
    "Qwen3.8-27B-oQ4e-mtp": {
      "modelID": "Qwen3.8-27B-oQ4e-mtp",
      "name": "Qwen3.8-27B-oQ4e-mtp",
      "limit": { "context": 147456, "output": 32768 }
    }
  }
}' '.providers = (.providers // {})
  | .providers.omlx = ((.providers.omlx // {}) as $t | $omlx as $s
      | $t * $s
      | .models = ((($t.models // {}) | to_entries
          | map(. as $e | select((($e.value.modelID // $e.key) | ascii_downcase | startswith("qwen") | not) or ($s.models | has($e.key))))
          | from_entries) * $s.models)
      | .settings = ((.settings // {}) + (if $omlx_key == "" then {} else {apiKey: $omlx_key} end)))
  | del(.apiKey)' "${WORK_FILE}" > "${TMPFILE}" || {
  echo "[opencode] FAILED: merging omlx provider config into ${CONFIG_FILE}" >&2
  exit 1
}
mv "${TMPFILE}" "${WORK_FILE}"
echo "[opencode] configured omlx provider"

# Prune every omlx model entry whose upstream modelID is not served. A stale
# entry stays reachable in the picker and fails on first request. Pruning needs
# proof: no key, failed request, or empty answer => skip and remove nothing.
OMLX_MODELS_URL="$(jq -r '.providers.omlx.settings.baseURL // "http://localhost:11433/v1"' "${WORK_FILE}")"
SERVED_FILE=$(mktemp)
BEFORE_FILE=$(mktemp)
jq -r '(.providers.omlx.models // {}) | to_entries[] | "\(.key)\t\(.value.modelID // .key)"' "${WORK_FILE}" | sort > "${BEFORE_FILE}"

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
    | .providers.omlx.models |= with_entries(select((.value.modelID // .key) as $mid | ($served_ids | index($mid)) != null))
  ' "${WORK_FILE}" > "${TMPFILE}" || {
    echo "[opencode] FAILED: pruning unserved omlx models in ${CONFIG_FILE}" >&2
    exit 1
  }
  mv "${TMPFILE}" "${WORK_FILE}"

  AFTER_FILE=$(mktemp)
  jq -r '(.providers.omlx.models // {}) | to_entries[] | "\(.key)\t\(.value.modelID // .key)"' "${WORK_FILE}" | sort > "${AFTER_FILE}"
  while IFS= read -r removed; do
    if [ -n "${removed}" ]; then
      echo "[opencode] removed omlx model not served: ${removed%%$'\t'*}"
    fi
  done < <(comm -23 "${BEFORE_FILE}" "${AFTER_FILE}")
  rm -f "${AFTER_FILE}"
fi

rm -f "${SERVED_FILE}" "${BEFORE_FILE}"

# Wonka provider (v2 shape, OpenAI-compatible). baseURL and apiKey come from
# Infisical (/ai-api-keys: wonka_url, wonka) and are never printed. 8 model
# entries expose two upstream modelIDs (Qwen4-35B-A3B and its 5.2-bit QAT
# build), each with 64k/128k/256k/384k context limits, so the selected entry
# controls OpenCode compaction budget (not the engine).
TMPFILE=$(mktemp)
jq --arg wonka_key "${WONKA_API_KEY}" --arg wonka_url "${WONKA_URL}" --argjson wonka '{
  "name": "Wonka",
  "package": "@ai-sdk/openai-compatible",
  "settings": {},
  "models": {
    "qwen4-35b-a3b-64k":      { "modelID": "Qwen4-35B-A3B",            "name": "Wonka | Qwen4-35B-A3B | 64k",             "limit": { "context": 65536,  "output": 32768 } },
    "qwen4-35b-a3b-128k":     { "modelID": "Qwen4-35B-A3B",            "name": "Wonka | Qwen4-35B-A3B | 128k",            "limit": { "context": 131072, "output": 32768 } },
    "qwen4-35b-a3b-256k":     { "modelID": "Qwen4-35B-A3B",            "name": "Wonka | Qwen4-35B-A3B | 256k",            "limit": { "context": 262144, "output": 32768 } },
    "qwen4-35b-a3b-384k":     { "modelID": "Qwen4-35B-A3B",            "name": "Wonka | Qwen4-35B-A3B | 384k",            "limit": { "context": 393216, "output": 32768 } },
    "qwen4-35b-a3b-qat-64k":  { "modelID": "Qwen4-35B-A3B-QAT-5.2bit", "name": "Wonka | Qwen4-35B-A3B-QAT-5.2bit | 64k",  "limit": { "context": 65536,  "output": 32768 } },
    "qwen4-35b-a3b-qat-128k": { "modelID": "Qwen4-35B-A3B-QAT-5.2bit", "name": "Wonka | Qwen4-35B-A3B-QAT-5.2bit | 128k", "limit": { "context": 131072, "output": 32768 } },
    "qwen4-35b-a3b-qat-256k": { "modelID": "Qwen4-35B-A3B-QAT-5.2bit", "name": "Wonka | Qwen4-35B-A3B-QAT-5.2bit | 256k", "limit": { "context": 262144, "output": 32768 } },
    "qwen4-35b-a3b-qat-384k": { "modelID": "Qwen4-35B-A3B-QAT-5.2bit", "name": "Wonka | Qwen4-35B-A3B-QAT-5.2bit | 384k", "limit": { "context": 393216, "output": 32768 } }
  }
}' '.providers = (.providers // {})
  | .providers.wonka = ((.providers.wonka // {}) as $t | $wonka as $s
      | $t * $s
      | .models = ((($t.models // {}) | to_entries
          | map(. as $e | select((($e.value.modelID // $e.key) | ascii_downcase | startswith("qwen") | not) or ($s.models | has($e.key))))
          | from_entries) * $s.models)
      | .settings = ((.settings // {})
          + (if $wonka_url == "" then {} else {baseURL: $wonka_url} end)
          + (if $wonka_key == "" then {} else {apiKey: $wonka_key} end)))
  | del(.apiKey)' "${WORK_FILE}" > "${TMPFILE}" || {
  echo "[opencode] FAILED: merging wonka provider config into ${CONFIG_FILE}" >&2
  exit 1
}
mv "${TMPFILE}" "${WORK_FILE}"
echo "[opencode] configured wonka provider"

# Retired model entries. The roster merges above drop qwen-prefixed entries that
# are not in the roster, but these are removed outright on every run: retired
# builds that older script versions and hand-edits still leave behind. The
# Bill09219/... modelID does not match the qwen prefix filter, and the
# qwen4-splash entry is removed by key. Like the retired esphome MCP entry
# below, this is only ever a removal, and every removal is logged.
RETIRED_MODEL_IDS='["Qwen4-35B-A3B-oQ4e-mtp", "Bill09219/Qwen4-35B-A3B-QAT-5.2bit-MLX"]'
RETIRED_WONKA_KEYS='["qwen4-splash"]'
REMOVED=$(jq -r --argjson ids "${RETIRED_MODEL_IDS}" --argjson keys "${RETIRED_WONKA_KEYS}" '
  def retired($mid): $ids | any(. as $r | $mid | contains($r));
  ((.providers.omlx.models // {}) | to_entries[]
    | select(retired(.value.modelID // "")) | "omlx/\(.key)"),
  ((.providers.wonka.models // {}) | to_entries[]
    | select(retired(.value.modelID // "") or (.key as $k | $keys | index($k))) | "wonka/\(.key)")
' "${WORK_FILE}")
if [ -n "${REMOVED}" ]; then
  TMPFILE=$(mktemp)
  jq --argjson ids "${RETIRED_MODEL_IDS}" --argjson keys "${RETIRED_WONKA_KEYS}" '
    def retired($mid): $ids | any(. as $r | $mid | contains($r));
    if (.providers.omlx.models // null) != null then
      .providers.omlx.models |= with_entries(select(retired(.value.modelID // "") | not))
    else . end
    | if (.providers.wonka.models // null) != null then
      .providers.wonka.models |= with_entries(
        select((retired(.value.modelID // "") or (.key as $k | $keys | index($k))) | not))
    else . end
  ' "${WORK_FILE}" > "${TMPFILE}" || {
    echo "[opencode] FAILED: removing retired model entries from ${CONFIG_FILE}" >&2
    exit 1
  }
  mv "${TMPFILE}" "${WORK_FILE}"
  while IFS= read -r entry; do
    echo "[opencode] removed retired model entry ${entry}"
  done <<< "${REMOVED}"
fi

# Default model for new sessions (v2: provider/model, no #variant). The wonka
# Qwen4-35B-A3B 128k entry is the default; selecting another wonka entry changes
# the OpenCode compaction budget. Within one modelID family the upstream
# modelID stays the same; the qat-* entries point at the QAT build instead.
# Written when missing, or when the current default points at wonka/omlx (owned
# providers). A default pointing elsewhere is left alone.
set_default_model() {
  TMPFILE=$(mktemp)
  jq --arg model "${DEFAULT_MODEL}" '.model = $model' "${WORK_FILE}" > "${TMPFILE}" || {
    echo "[opencode] FAILED: writing the default model into ${CONFIG_FILE}" >&2
    exit 1
  }
  mv "${TMPFILE}" "${WORK_FILE}"
}

DEFAULT_MODEL="wonka/qwen4-35b-a3b-128k"
DEFAULT_PROVIDER="wonka"
DEFAULT_MODEL_ID="qwen4-35b-a3b-128k"
if ! jq -e --arg p "${DEFAULT_PROVIDER}" --arg id "${DEFAULT_MODEL_ID}" '(.providers[$p].models // {}) | has($id)' \
  "${WORK_FILE}" >/dev/null 2>&1; then
  echo "[opencode] skipping: default model, ${DEFAULT_PROVIDER} does not offer ${DEFAULT_MODEL_ID}" >&2
else
  current_model="$(jq -r '.model | if type == "string" then . elif . == null then "" else "a non-string value" end' "${WORK_FILE}")"
  case "${current_model}" in
    ""|omlx/*|wonka/*)
      if [ "${current_model}" != "${DEFAULT_MODEL}" ]; then
        set_default_model
        echo "[opencode] set default model ${DEFAULT_MODEL}${current_model:+ (was ${current_model})}"
      else
        echo "[opencode] default model already ${DEFAULT_MODEL}"
      fi
      ;;
    *)
      echo "[opencode] skipping: default model, keeping ${current_model}; the script only sets a missing or omlx/wonka default" >&2
      ;;
  esac
fi

# Default agent for new sessions. The coordinator agent is the lab-standard
# read-only primary orchestrator; ai/agentic-framework (deployed by
# configure/agentic.sh) installs it under ~/.config/opencode/agents. Written
# when missing, like the model default: a hand-set value is kept. OpenCode
# falls back to the built-in build agent when the named agent does not exist,
# so writing the pointer before the framework deploys is safe.
set_default_agent() {
  TMPFILE=$(mktemp)
  jq --arg agent "${DEFAULT_AGENT}" '.default_agent = $agent' "${WORK_FILE}" > "${TMPFILE}" || {
    echo "[opencode] FAILED: writing the default agent into ${CONFIG_FILE}" >&2
    exit 1
  }
  mv "${TMPFILE}" "${WORK_FILE}"
}

DEFAULT_AGENT="coordinator"
current_agent="$(jq -r '.default_agent | if type == "string" then . elif . == null then "" else "a non-string value" end' "${WORK_FILE}")"
case "${current_agent}" in
  "")
    set_default_agent
    echo "[opencode] set default agent ${DEFAULT_AGENT}"
    ;;
  "${DEFAULT_AGENT}")
    echo "[opencode] default agent already ${DEFAULT_AGENT}"
    ;;
  *)
    echo "[opencode] skipping: default agent, keeping ${current_agent}; the script only sets a missing default" >&2
    ;;
esac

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
  echo "[opencode] ABORT: the merge would change ${CONFIG_FILE} outside providers.omlx / providers.wonka / permission / instructions / the model default / the default agent / the MCP entries / a removed root apiKey" >&2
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
