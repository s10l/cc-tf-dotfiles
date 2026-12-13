---
name: inventory
description: Build and query a local checkout inventory (~/.agents/inventory.md) - detect group/repo layout under a base directory, identify GitHub/GitLab ownership with gh/glab, and record per-repo purpose, artifacts, and deploy targets as grep-friendly one-line JSONL records. Use when locating related repos or creating/updating/looking up the inventory, or when a task touches deployment (compose files, image tags, host deploys) and a source/deploy repo must be located across many checkouts - e.g. under yolo/push workflows.
---

## What I do

Manage a global, grep-friendly inventory of checked-out repositories. The inventory file is `~/.agents/inventory.md` (global, under `$HOME`; create `~/.agents/` if missing). It records one repository per line as a JSON object (JSONL).

### Common: resolve the base directory

The "base directory" is the local folder that contains checked-out repos/groups.

1. If the user already pointed to a base directory in this conversation, use it.
2. Otherwise, if `~/.agents/inventory.md` exists, read its `<!-- inventory-base: ... -->` header and use that path.
3. Otherwise, ask the user: "Which base directory contains your checked-out repos?" Require an absolute path. Do not guess.
4. Confirm the resolved base directory (and for create/update, confirm the output path `~/.agents/inventory.md`) before writing anything.

### 1) Create the inventory

1. Resolve the base directory (see above). Verify it exists: `test -d "<base>"`.
2. Discover repositories under the base (read-only):
   - `find "<base>" -type d -name .git -print | sort`
   - Treat each parent of a `.git` directory as one repo root. Skip nested repos inside another repo's working tree unless the user asks to include them.
3. Detect the local folder pattern from the observed repo paths relative to `<base>` (e.g. `<base>/<host>/<owner>/<repo>`, `<base>/<group>/<subgroup>/<repo>`, or `<base>/<owner>/<repo>`). State the detected pattern and confirm it if ambiguous.
4. For each repo, collect evidence (read-only, never read secrets/credentials):
   - Identity/path: `git -C "<repo>" rev-parse --show-toplevel` and `git -C "<repo>" remote get-url origin` (if no origin, record `remote` as empty string and `vcs` as `git`).
   - Host/ownership from the remote URL: `github.com` => `vcs:"github"`; a GitLab host => `vcs:"gitlab"` (confirm with `glab` when available); otherwise `vcs:"git"`.
   - GitHub enrichment (optional, only if `gh` is available): `gh repo view "<owner>/<repo>" --json name,description,owner,url --hostname github.com`. Use it to confirm owner/group and description; if it fails (not installed/unauthenticated/not found), fall back to remote URL + local inspection.
   - GitLab enrichment (optional, only if `glab` is available): `glab repo view --repo "<group>/<repo>"` or `glab api "projects/<url-encoded-path>"` against the detected host. Use it to confirm group/repo and description; if it fails, fall back to remote URL + local inspection.
   - `groups`: parent groups/owners in path order (outer -> inner). GitHub: owner is the group (e.g. `["s10l"]`). GitLab: nested subgroups in path order (e.g. `["infra","platform"]`).
   - `desc`: one short sentence. Prefer host description, else README/manifests (`package.json`, `go.mod`, `Cargo.toml`, `pyproject.toml`, compose, chart) — summarize only what is evidenced.
   - `artifacts`: concrete outputs evidenced by the repo (examples: `docker-image`, `binary`, `npm-package`, `helm-chart`, `terraform-module`, `esphome-firmware`, `shell-scripts`, `agent-skills`, `docs`, `none`). Do not guess.
   - `deploys`: evidence-based deploy/run targets (examples: `registry:ghcr`, `registry:gitlab`, `server:<name>`, `k8s:<cluster/ns>`, `device:<name>`, `local:$HOME`, `none`). Look for compose/deploy CI/helm/terraform/esphome/installer evidence. Do not guess; use `["unknown"]` only when there is a deploy signal but the target cannot be identified.
   - `role`: one primary purpose - `source` (builds an artifact other repos deploy), `deploy` (composes/runs an existing artifact on a host), `tooling`, `library`, or `infra`. Evidence-based from artifacts + deploys + groups; never guess.
   - `source_repo` (deploy records only): canonical `path` of the first-party source repo this deploy repo deploys. Derive in this order and stop at the first confident match: (1) **short-name match** - a source repo (`docker-image`/`binary`/`esphome-firmware` artifact) whose `repo` equals this record's `repo`; (2) **explicit `desc`** that names the source repo; (3) **compose/CI image-reference inspection** - read the deploy repo's compose file or `.gitlab-ci.yml`, find the image it runs from our registry (`registry.../<name>`), and match `<name>` to a source repo. Step 3 is the most robust and the authoritative fallback when name/desc are inconclusive - prefer it over guessing. If none match, it is a third-party deploy: use `"none"`. Never guess.
5. Build the inventory content (see "Output format notes") with the header and one JSON object per repo, sorted by `path`.
6. Show a summary (count, base, detected pattern, sample lines) and ask for confirmation, then write `~/.agents/inventory.md` (create `~/.agents/` first: `mkdir -p ~/.agents`).

### 2) Update the inventory

1. Resolve the base directory (prefer the user's pointer; else read `<!-- inventory-base: ... -->` from `~/.agents/inventory.md`). If neither exists, ask.
2. Read the existing `~/.agents/inventory.md` and parse the JSONL record lines (ignore the header/comment lines).
3. Rescan the base directory as in "Create" (steps 2-4).
4. Reconcile by `path` (the canonical key):
   - New repo: add a record.
   - Existing repo, still checked out: refresh fields when evidence changed (remote/path/desc/artifacts/deploys/role/source_repo/groups/host/vcs); keep stable, still-accurate fields unchanged. Bring the file to the current format (jsonl-v2): if the header says jsonl-v1, bump it and backfill `role` and `source_repo` for every record where evidence exists. For `source_repo`, use the derivation order from "Create" (short-name -> desc -> compose/CI image-reference inspection); the compose/CI step is the authoritative way to resolve a deploy whose source repo has a different name.
   - Existing repo, missing from disk: keep the record, set `status` to `"not-checked-out"`, and keep its `remote` (and `path`) so the URL/location where it lives is preserved. Do not silently drop it. Only remove a record if the user explicitly asks to prune.
5. Show a short diff/summary (added/updated/marked not-checked-out/unchanged) and ask for confirmation, then write `~/.agents/inventory.md`.

### 3) Lookup the inventory

1. Resolve the inventory file (`~/.agents/inventory.md`; if the user pointed to a base, also check `<base>/inventory.md` only if the global file is absent, but prefer the global file).
2. Do not read the whole file when a grep is enough. Use `rg` (or `grep`) to find matching lines, then inspect only the matched lines. Never pipe the query through `head`/`tail` to see a "sample": truncation hides records silently (a real failure: `head -10` hid the only deploy record because every record contains the `deploys` key). Count first (`rg -c`) or take the full match list, and refine the pattern (field-scoped) instead of cutting the output.
3. Useful patterns (absolute path shown; quote the pattern):
   - by repo name: `rg -n '"repo":"cc-tf-dotfiles"' ~/.agents/inventory.md`
   - by canonical path/host: `rg -n '"path":"github.com/s10l/' ~/.agents/inventory.md`
   - by group/owner: `rg -n '"groups":\[.*"s10l"' ~/.agents/inventory.md`
   - by vcs/host kind: `rg -n '"vcs":"gitlab"' ~/.agents/inventory.md`
   - by deploy target kind: `rg -n '"deploys":\[.*"(server|device|registry|k8s|local)"' ~/.agents/inventory.md`
   - by artifact: `rg -n '"artifacts":\[.*(docker-image|esphome-firmware|helm-chart)"' ~/.agents/inventory.md`
   - by keyword (desc/path): `rg -n -i 'traefik|certificate' ~/.agents/inventory.md`
   - not checked out: `rg -n '"status":"not-checked-out"' ~/.agents/inventory.md`
   Intent recipes (question -> query); prefer these over free-text:
   - "which repo deploys X / where is the deploy repo to X?" - by short name (returns source AND deploy only when the short names coincide):
     `rg -n '"repo":"chocolatery"' ~/.agents/inventory.md`
   - ...name-independent, once `source_repo` is populated:
     `rg -n '"source_repo":"gitlab.stefanbickel.com/apps/chocolatery"' ~/.agents/inventory.md`
   - "what runs on host Y?":
     `rg -n '"deploys":\[.*"server:vps-rapid-curie"' ~/.agents/inventory.md`
   - "which hit is the deploy repo?" (compose-stack signature):
     `rg -n '"repo":"chocolatery"' ~/.agents/inventory.md | rg '"compose-stack"'`
   - "all deploy repos" (once `role` is populated):
     `rg -n '"role":"deploy"' ~/.agents/inventory.md`
4. To read one matched record, use the line number: `sed -n '<line>p' ~/.agents/inventory.md`.
5. If `jq` is available and structured filtering helps, you may use it, but do not depend on it: `jq -R 'fromjson? | select(.vcs=="gitlab")' ~/.agents/inventory.md`.
6. Answer with the matching repo(s) and the fields relevant to the user's question (path, desc, artifacts, deploys, remote/status).

## When to use me

Use this when the user wants to build, refresh, or search a local inventory of their checked-out repositories; find which repo/group owns something; or locate where something is built/deployed across many repos. Reach for it before manually hunting through folders when an inventory exists (or can be created).

## Rules

- Never read, print, or commit secrets. Do not read `.env` files, credentials, tokens, `~/.git-credentials`, `~/.ssh`, or key/cert files. `gh`/`glab` are used for metadata only.
- Read-only toward remotes and git state. Do not clone, fetch, push, or mutate repositories. The only file this skill writes is `~/.agents/inventory.md` (after explicit user confirmation for create/update/prune).
- Do not guess the base directory. Ask when it is not already pointed to and not present in the inventory header.
- Persist and rediscover the base directory via the `<!-- inventory-base: /absolute/path -->` header line in `~/.agents/inventory.md`.
- Use absolute paths in commands; do not rely on aliases or profile-loaded environment variables.
- Prefer `rg`/`find`/`git -C` for discovery and lookup. Treat `gh`, `glab`, and `jq` as optional: detect availability and fall back to remote URL + local inspection when missing or failing.
- One repo = one JSONL line. Keep records stable-keyed by `path` so updates are deterministic.
- `desc`, `artifacts`, and `deploys` must be evidence-based (README, manifests, Dockerfile/compose, CI, Makefile, Helm/Terraform/ESPHome/install scripts). When unknown, say so (`"unknown"`/`[]`/`"none"` as appropriate) — never invent deploy targets or artifacts.
- On update, never silently drop missing repos. Mark them `"status":"not-checked-out"` and keep `remote`/`path` so the record still points to where the repo lives.
- The inventory may contain private repo names/paths; handle it as local user data and do not copy it into other repos.
- Prefer field-scoped patterns (`"repo":"X"`, `"path":"…"`, `"deploys":[…`, `"source_repo":"…"`) over free-text across the whole line. Free-text `deploy` matches every record via the `deploys` key - it selects nothing.
- Never pipe an inventory query through `head`/`tail` to see a "sample" - truncation hides records silently. Get the count (`rg -c`) or the full match list first, then refine the pattern instead of cutting the output.
- Never conclude a repo or deploy repo is missing from a directory listing (`ls <dir>`). The inventory is the map of checkouts; checkouts are scattered under the base (source under `<base>/apps/…`, deploy repos under `<base>/vps/<host>/…`). Query the inventory, do not infer from the filesystem.
- When a lookup may return many records, or when invoked from an automated flow (e.g. yolo), run it in a subagent and return only the distilled fields needed (path, repo, role, deploys, remote) - never dump raw JSONL into the conversation.

## Output format notes

The inventory file is `~/.agents/inventory.md`. It starts with a small header, then one JSON object per line (JSONL). The JSONL lines are the records; grep matches them directly.

```md
# Inventory
<!-- inventory-base: /absolute/path/to/checkouts -->
<!-- inventory-format: jsonl-v2; one JSON object per line; key=path -->

{"path":"github.com/s10l/cc-tf-dotfiles","host":"github.com","vcs":"github","groups":["s10l"],"repo":"cc-tf-dotfiles","role":"tooling","remote":"git@github.com:s10l/cc-tf-dotfiles.git","desc":"Dotfiles for a dev workstation; bootstraps $HOME config and agent skills.","artifacts":["shell-scripts","agent-skills"],"deploys":["local:$HOME"],"status":"active"}
{"path":"gitlab.example.com/infra/traefik","host":"gitlab.example.com","vcs":"gitlab","groups":["infra"],"repo":"traefik","role":"deploy","remote":"ssh://git@gitlab.example.com/infra/traefik.git","desc":"Traefik edge for the infra group.","artifacts":["docker-image","compose-stack"],"deploys":["server:edge-vps"],"source_repo":"none","status":"active"}
{"path":"github.com/acme/old-service","host":"github.com","vcs":"github","groups":["acme"],"repo":"old-service","role":"source","remote":"https://github.com/acme/old-service.git","desc":"Legacy service.","artifacts":["docker-image"],"deploys":["server:prod-1"],"status":"not-checked-out"}
```

### Line pattern (schema)

- One repo = one line = one JSON object. No pretty-printing, no embedded newlines.
- Required fields:
  - `path` (string): canonical id `<host>/<group...>/<repo>` (stable, unique key).
  - `host` (string): git host (e.g. `github.com`, `gitlab.example.com`).
  - `vcs` (string): `github` | `gitlab` | `git`.
  - `groups` (array of strings): parent groups/owners, outer -> inner.
  - `repo` (string): repository name.
  - `role` (string): `source` | `deploy` | `tooling` | `library` | `infra` - the record's primary purpose, evidence-based.
  - `remote` (string): clone/fetch URL where the repo lives (empty string only if truly unknown).
  - `desc` (string): one short sentence, evidenced.
  - `artifacts` (array of strings): what it builds/produces (`docker-image`, `binary`, `npm-package`, `helm-chart`, `terraform-module`, `esphome-firmware`, `shell-scripts`, `docs`, `none`, ...).
  - `deploys` (array of strings): where it deploys/runs as `kind:name` (`registry:<name>`, `server:<name>`, `k8s:<cluster/ns>`, `device:<name>`, `local:<path>`, `none`).
  - `source_repo` (string, deploy records only): canonical `path` of the first-party source repo this deploy repo deploys. Omit (or `"none"`) for third-party deploys - no first-party source. Never guess.
  - `status` (string): `active` | `not-checked-out`.
- Keep values grep-friendly (lowercase/kebab-case tokens where practical). Do not put secrets in any field.
- When a repo is not checked out locally, keep the line, set `"status":"not-checked-out"`, and retain `remote` so the repo can still be located.
