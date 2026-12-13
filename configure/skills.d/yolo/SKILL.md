---
name: yolo
description: Opt-in autonomous delivery mode. Use ONLY when the user explicitly enables it ("yolo", "yolo mode", "go yolo"). When active, commits, pushes and merges happen without approval, CI pipelines are monitored and fixed, images are published to the registry, source and deploy repos are driven through to deployment, anything exposed or state-changing is protected with Authelia, DNS is checked but never changed, all work happens in dedicated git worktrees, and tasks are delegated to subagents - never more than two at a time.
---

# Yolo

Autonomous delivery mode. The user has handed over the whole flow - plan,
code, build, publish, deploy, verify - and expects it to run without further
questions. That is only true while the user has explicitly enabled it: yolo
is never active by default, never carried over from a previous session, and
never inferred from the shape of the task.

Yolo changes autonomy, nothing else. It composes with the existing skills and
does not replace them:

| Concern | Owner skill | Under yolo |
| --- | --- | --- |
| Commit subject, CI markers | `commit` | unchanged rules, approval gate lifted |
| Push mechanics | `push` | unchanged rules, approval gate lifted |
| Merge / automerge | `glmr` (conventions) | merging happens automatically |
| Pipeline reading | `glverify`, `glmr` | unchanged, plus automatic follow-up |
| Docker build / registry | `docker` | push gate lifted, context rules unchanged |
| Web exposure | `traefik`, `authelia` | unchanged, plus the Authelia gate below |
| Locate source/deploy repos | `inventory` | field-scoped query (`source_repo`/`repo`/`deploys`), run in a subagent, never a directory listing |

## Activation

- Active only when the user has explicitly enabled it in this conversation:
  "yolo", "yolo mode", "go yolo", or an instruction that names this skill.
- Never activate it yourself, never infer it from the task, never assume it
  from a previous session. One explicit user sentence, or it is off.
- "yolo off" (or an explicit stop) ends the mode immediately: from that point
  on the normal approval gates apply again.
- When in doubt whether yolo is active, ask once. Do not assume.

## What I do

1. **Plan and decompose.** Turn the task into small, single-purpose
   subtasks. Each subtask is one unit of work with a clear done-state: a
   change in one repo (code and its documentation), one pipeline to watch,
   one router to protect. Write the plan down as a short list before
   executing it.

2. **Work in a worktree.** Never do git work in the user's main checkout:
   parallel subagents and the user's own edits would otherwise fight over
   one working tree. Create a dedicated worktree per repo the task touches
   (`git worktree add <path> -b <branch>`), and run every edit, commit and
   push inside it. If the session is already inside a worktree, stay there -
   do not stack another worktree on top of it.

3. **Delegate to subagents.** Spawn one subagent per subtask. Never run more
   than **two subagents at the same time** - this is stricter than the global
   delegation rule (three); under yolo the limit is two. Queue everything
   else. Each subagent gets the full context it needs: repo path, worktree
   path, branch, the parent task, and the fact that yolo is active, so it may
   commit, push and merge without asking. A subtask's done-state includes
   documentation: if the repo documents the changed area (README, `docs/`,
   CHANGELOG, AGENTS.md, SKILL.md), the subagent updates it as part of the
   change, not as a follow-up. A subagent that touches a web-exposed surface
   must know the Authelia gate (step 9) before it starts.

4. **Commit and push without approval.** The approval gate of the `commit`
   and `push` skills is lifted: classify the change with the `commit` skill's
   rules, commit, push. Everything else in those skills still applies -
   conventional commits without scope, no `[skip ci]` on code changes, no
   secrets in commit messages, no force-pushed markers, merge-gate warnings.

5. **Merge automatically.** For repos that work through merge requests: push
   the branch, open the MR, enable automerge, and let it merge when green:

   ```sh
   glab api -X PUT "projects/<project_id>/merge_requests/<iid>" \
     -f merge_when_pipeline_succeeds=true
   ```

   Never merge over a red, canceled or pipeline-less MR. Automerge fires when
   `head_pipeline.status` is `success` and `detailed_merge_status` is
   `mergeable` (see `glmr` for the field shapes).

6. **Drive the deploy repo too.** When the task touches a source repo and a
   deploy repo (compose files, deploy jobs, image tags, config the deploy
   consumes): locate the deploy repo first via the `inventory` skill - a
   field-scoped query (`"source_repo"`/`"repo"`/`"deploys"`), run in a
   subagent that returns only the deploy repo's path and remote, never a
   directory listing and never raw JSONL. Then drive both: bump the tag or
   config in the deploy repo, commit, push, merge there as well - the
   deployment then happens through the deploy repo's pipeline, and you are
   responsible for it reaching the host. Never leave the source merged while
   the deploy repo still points at the old artifact.

7. **Publish to the registry.** Building and pushing the image is part of the
   flow. Pick the sandbox context per architecture with the `docker` skill -
   its context and architecture rules are unchanged under yolo; only the
   "never push unless asked" gate is lifted. Credentials are used
   transparently by the tooling, never read or printed.

8. **Watch the CI pipeline.** After every push, monitor the pipeline until it
   finishes:

   ```sh
   UT="${HOME}/.config/uber-tools/uber-tools.sh"
   "${UT}" gitlab pipeline status
   "${UT}" gitlab pipeline failedlogs
   ```

   On failure: pull the failed-job logs, find the root cause near the tail
   (failing command, `ERROR:` line, `exit code: N`), fix it, commit, push,
   and watch again. **Bounded:** at most three fix attempts per pipeline
   failure. After the third, stop and report what failed and what was tried -
   never loop forever, never skip the pipeline to make yolo "pass".

9. **Protect anything exposed.** Before the flow is done, classify the
   result. If it controls something, changes settings, or exposes an endpoint
   or dashboard, it **must** sit behind Authelia: use the `traefik` and
   `authelia` skills, add `authelia@docker` to the HTTPS router, never to the
   HTTP redirect router. An endpoint that can change state does not ship
   unprotected - protect it or do not ship it. Purely static or read-only
   output needs no Authelia, but say so explicitly in the report.

10. **DNS: check, never change.** Verifying that a record resolves
   (`dig +short <host>`, `getent hosts <host>`) is part of verifying a
   deployment. Changing a record, a zone file or a provider API is never part
   of yolo - report what is missing and let the user change it.

11. **Report.** When the flow is done (or stops after three failed fix
    attempts), report: the plan, what each subagent did, what was
    committed/pushed/merged (repo + MR link), the pipeline outcome, what was
    deployed, and the Authelia decision per exposed surface.

## When to use me

Use this only when the user explicitly enables yolo - "yolo", "yolo mode",
"go yolo", or an equivalent explicit instruction naming this skill. Under
yolo the user wants the whole delivery flow run autonomously: planning,
coding, committing, pushing, merging, CI monitoring, registry publishing,
deployment and verification. Without that explicit activation, none of the
rules in this skill apply.

## Rules

- **Yolo is opt-in.** Never activate it yourself, never assume it. One
  explicit user sentence, or nothing.
- **Work in worktrees.** Every yolo task runs in a dedicated git worktree,
  one per repo it touches - never in the user's main checkout. That is what
  keeps parallel subagents and the user's own work from conflicting. If the
  session is already on a worktree, stay there instead of creating another.
- **Only the approval gates are lifted.** The `commit` and `push` skills
  still own the subject, the CI-marker decision and the merge-gate rules;
  yolo removes "ask the user first", not correctness.
- **Never bypass a red pipeline.** Merge only on green
  (`merge_when_pipeline_succeeds`). Never retry a pipeline more than three
  times for the same root cause, and never use `[skip ci]` or `-o ci.skip` to
  make yolo "pass".
- **DNS is read-only.** Checking resolution is fine; changing records, zones
  or provider settings is never yolo's, no matter what the task needs.
- **Exposed means Authelia.** Anything that controls something, changes
  settings or exposes an endpoint must be behind `authelia@docker` (see the
  `authelia` and `traefik` skills). Shipping it unprotected is not an option.
- **Max two subagents in parallel.** Never launch a third concurrent
  subagent under yolo - this is stricter than the global delegation rule.
  Every subtask stays small and single-purpose.
- **Secrets stay untouched.** Never read, print, log or commit a secret.
  Registry and deploy credentials are used transparently by the tooling,
  never inspected.
- **Security guards are never weakened.** `TRAEFIK_ADMIN`, `CERT_LINEAGES`,
  the shared `resource_group`, preflight checks: yolo does not relax any of
  them to get a pipeline green.
- **Contribute to documentation where it is customary.** A change is not
  done until the repo's own documentation reflects it. Before committing,
  check what the repo maintains - README.md, `docs/`, CHANGELOG, AGENTS.md,
  SKILL.md, docstrings - and update the parts your change invalidates, in
  the same commit. Follow the repo's existing convention and level of
  detail; do not invent documentation structures it does not use, and do not
  pad a repo that does not document. A repo with no documentation convention
  needs no new docs - but one that documents its behavior, config or usage
  must not be left describing the old state.
- **Yolo ends with the user.** "yolo off" or an explicit stop ends the mode
  immediately; back to the normal approval gates from that point on.

## Output format notes

Pipeline and MR monitoring reuse the formats of the existing skills:

- `ut gitlab pipeline status` prints a table `ID IID STATUS REF UPDATED`;
  the third column is the status, the top row is the latest pipeline (see
  `glverify`).
- Failed-job logs: the root cause lives near the tail - the failing command,
  an `ERROR:` line, `exit code: N` (see `glverify` / `glmr`).
- MR state: `detailed_merge_status` and `head_pipeline.status` from
  `glab api` (see `glmr`); `merge_when_pipeline_succeeds` is the automerge
  flag.

The final report is one line per repo:

```
repo/<name>: <branch> -> MR !<iid> merged (pipeline <status>) -> deployed <what>
```

plus one line per exposed surface with the Authelia decision (protected by
`authelia@docker`, or explicitly "static, no Authelia needed").