---
name: glmr
description: List all open GitLab merge requests instance-wide, filter the ones that are automerge-ready (automerge on + green pipeline), rate the remaining ones by risk with an action recommendation, run a root-cause analysis on failed pipelines (quickfix + regression hardening), and suggest how to reach automerge for MRs without a pipeline
---

## What I do

The `glab` CLI is installed and authenticated against the lab GitLab host by `configure/glab.sh`. Use `glab api` for everything; never read or print the token. All calls are read-only — see *Rules*.

1. **Collect all open MRs instance-wide.** `glab` needs no repo context for this:

   ```
   glab api "merge_requests?state=opened&scope=all&per_page=100&page=1"
   ```

   Page with `page=2`, `page=3`, ... until a page returns `[]`. From each MR record:

   - `project_id`, `web_url` (the `web_url` embeds the project path), `iid`, `title`, `target_branch`
   - `merge_when_pipeline_succeeds` — the automerge flag (`true`/`false`)
   - `head_pipeline` — may be `null` (no pipeline ran yet); when present, `head_pipeline.status` is the pipeline status of the MR's latest commit
   - `detailed_merge_status` — why the MR can or cannot merge (`mergeable`, `ci_still_running`, `ci_must succeed`, `not_approved`, `conflict`, ...)
   - `created_at` — age of the MR
   - `sha` — the head commit the pipeline belongs to

2. **Filter the automerge-ready ones.** An MR is automerge-ready when ALL hold:
   - `merge_when_pipeline_succeeds == true`,
   - `head_pipeline.status == "success"`,
   - `detailed_merge_status` is `mergeable` (or `mergeable`-equivalent, e.g. not blocked by approvals/conflicts).

   Collect them as a short list only (`iid`, project, title, link). No risk analysis, no log pulls for these. If automerge is on but the pipeline is still running, say so and exclude it from the ready list — re-check later.

3. **Build the risk table for every remaining open MR.** Rate each one **high / medium / low** from these factors (a worse factor wins):

   - **Pipeline failed** (`head_pipeline.status == "failed"`) → **high**.
   - **No MR pipeline at all** (`head_pipeline == null`) → **medium**; the recommendation must say how automerge can be reached (see step 5).
   - **Pipeline running/pending** → **low–medium**; wait it out, automerge fires on green.
   - **Not approved** (`detailed_merge_status == "not_approved"`, or `approvals` shows no approver where the project requires them) → raises by one level.
   - **Risky files/diff**: MR touches `.gitlab-ci.yml`, compose files, deploy jobs, or anything secret-adjacent → raises by one level; check the changed files with:

     ```
     glab api "projects/<project_id>/merge_requests/<iid>/changes"
     ```

     (read `changes[].new_path` only — never the diff content of secret-like files).
   - **Stale MR** (older than ~2 weeks) → raises by one level: it has likely drifted from `target_branch`; recommend rebase/refresh.
   - **Merge conflict** (`detailed_merge_status == "conflict"`) → **high**; recommend rebase.

   For each MR write one concrete **action recommendation** (imperative, e.g. "pin the failing image version and push", "enable automerge once the MR pipeline is green", "ask for approval").

4. **Root-cause analysis for every MR with a failed pipeline.** For each such MR:

   ```
   glab api "projects/<project_id>/merge_requests/<iid>/pipelines"
   ```

   Take the newest pipeline `id` whose `sha` matches the MR head, then its failed jobs:

   ```
   glab api "projects/<project_id>/pipelines/<pipeline_id>/jobs?per_page=100"
   ```

   Jobs with `"status": "failed"` → pull the log tail:

   ```
   glab api "projects/<project_id>/jobs/<job_id>/trace"
   ```

   The root cause lives near the tail of the log: the failing command, an `ERROR:`/`error` line, `exit code: N`. Classify it (version drift / missing or expired credential / failing build step / flaky network / config error). Then propose, for each failed MR:

   - **Quickfix**: the smallest change that makes this MR mergeable now (e.g. retry once if transient, pin the version, fix the typo).
   - **Regression hardening**: the change that stops it recurring (e.g. Renovate `packageRules` pin, `retry:` on the job, `workflow:` rule so the failure surfaces earlier, a lint/validate job in the MR pipeline). For pipeline-structure suggestions, `glph` is the reference.

5. **For MRs without a pipeline, propose how to reach automerge.** Read `.gitlab-ci.yml` of the MR's source branch (`glab api "projects/<project_id>/repository/files/.gitlab-ci.yml?ref=<source_branch>"`, base64-decode `content`) and diagnose why no MR pipeline exists, then recommend concretely:

   - no `merge_request_event` rule in `workflow:`/job `rules:` → add one;
   - pipeline exists but has no real test/validation job → propose a minimal test or validate job so a green pipeline means something (automerge on a pipeline that tests nothing is risk, not safety);
   - MR pipeline filtered out by `changes:` or branch regex → widen the rules.

   Offer to draft the `.gitlab-ci.yml` change — but only apply it if the user explicitly asks.

6. **Output.** Present two sections:

   **Automerge-ready** — short list (MR, project, link). One line each; these need nothing.

   **Needs attention** — a Markdown table:

   ```
   | MR | Project | Pipeline | Automerge | Risk | Recommendation |
   |----|---------|----------|-----------|------|----------------|
   ```

   - *Pipeline* cell: `failed`, `none`, `running`, `success` (success without automerge flag → the fix is just enabling automerge).
   - Below the table, one **RCA block per failed-pipeline MR**: failing job, root cause (the `ERROR:` line), Quickfix, Regression hardening.

   Close with a one-line summary: how many MRs are automerge-ready, how many are blocked and by what (failed pipelines / missing pipelines / approvals / conflicts).

## Rules

- **Read-only.** Never merge, enable/disable automerge, retry or cancel pipelines, post comments, or approve — propose these as actions and wait to be asked. Even when asked, act on one MR at a time and name the MR before acting.
- Never read, print or log a secret. The `glab api` calls carry credentials transparently; do not inspect `~/.config/glab-cli`, tokens, or `.env` files. When reading MR changes or CI files, look at paths and structure, not at values of secret-like files.
- Do not guess why an MR is blocked — read `detailed_merge_status` and report it verbatim.
- `glab api` project paths must be URL-encoded (`group%2Frepo`) when using the path form; prefer numeric `project_id` from the MR listing to avoid encoding bugs.
- Paginate the MR listing to the end; a silent single-page truncation hides MRs.

## Output format notes

### `glab api "merge_requests?state=opened&scope=all"`

A JSON array. The fields that matter:

- `merge_when_pipeline_succeeds` (bool) — automerge on/off. The GitLab UI shows this as the "Merge when pipeline succeeds" checkbox.
- `head_pipeline` (object or `null`) — `.status` is one of `success`, `failed`, `running`, `pending`, `canceled`, `manual`, `skipped`. `null` means no pipeline ever ran for this MR — that is the "no test pipeline" case.
- `detailed_merge_status` — the authoritative merge-blocked reason. Values seen in the lab: `mergeable`, `ci_still_running`, `ci_must succeed`, `not_approved`, `conflict`, `requested_changes`, `discussions_not_resolved`.
- `web_url` — link the MR; use it in the table.
- `project_id` — numeric; use it for all follow-up calls.

### Failed-job trace

`glab api ".../jobs/<id>/trace"` returns the raw log. Scan the **last ~50 lines** for `ERROR`, `error`, `exit code`, and the last shell command before it — that is the root cause. A log ending in `WARNING: ... canceled` or a runner infrastructure message means the failure is not the code's fault; say so and mark it transient.

## When to use me

Use this when the user asks which merge requests are open and which of them can go to automerge, wants a risk-rated MR backlog with action recommendations, asks why an MR's pipeline is failing, or wants to know what it would take to make an untested MR safe to automerge. For deep pipeline restructuring, `glph` is the companion skill; for a single repo's latest pipeline, `glverify` is enough.