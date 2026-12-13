---
name: commit
description: Choose the commit subject and whether this commit should trigger CI - docs-only or repo-maintenance changes become chore, code changes stay feat/fix, machine-generated write-backs get [skip ci], and a WIP push uses the ci.skip push option. Use before any git commit, amend or push, or when a push should not build artifacts or deploy because no code changed.
---

# Commit

Decides what a commit is called and whether the pipeline behind it should run.
The subject is a declaration to CI: `chore` says "nothing here can affect a
build or a deploy", and the pipeline's path filters act on that declaration.

## What I do

1. Look at what actually changed, not at what was intended:

   ```sh
   git status --porcelain
   git diff --name-only HEAD        # or --staged once everything is added
   ```

2. Classify the change:

   | Changed | Subject |
   | --- | --- |
   | code, config, CI, dependencies | `feat` / `fix` / `refactor` / `perf` |
   | documentation only (`*.md`, `docs/**`, comments) | `chore` |
   | build process, tooling, repo maintenance | `chore` |
   | written back into the repo by a tool or by CI itself | `chore` + `[skip ci]` |

3. **Check what the target repo really filters on before choosing a marker.**
   The path filter decides whether jobs run; the subject only declares it:

   ```sh
   grep -nE 'changes:|CI_COMMIT_TITLE|CI_COMMIT_MESSAGE|skip ci|workflow:' .gitlab-ci.yml
   ```

   If the repo has neither a `changes:` filter nor a chore bypass, say so — a
   `chore` subject will not skip anything there, and reaching for `[skip ci]`
   would hide the pipeline instead.

4. Write the subject in [Conventional Commits](https://www.conventionalcommits.org/)
   form `<type>: <description>`. Never include a scope.

5. Decide the CI outcome:

   | Situation | Outcome |
   | --- | --- |
   | code changed | nothing — the pipeline runs |
   | docs-only, repo has a chore bypass | nothing — the path filters skip the build |
   | commit written back by a tool or by CI | `[skip ci]` in the subject |
   | WIP push on a branch nobody reviews | `git push -o ci.skip` |

6. Show the user the subject, the CI decision and a one-line reason. Commit only
   after they approve.

## When to use me

Use this before any `git commit`, `git commit --amend` or push, and whenever a
push should not build artifacts or deploy because no code changed. The `push`
skill uses this to pick its message; it does not replace it.

## Rules

- **Never put `[skip ci]` or `[ci skip]` on a commit that changes code.** The
  pipeline is the gate: skipping it hides a failure, and with automerge a
  skipped pipeline can count as successful.
- `[skip ci]` only ever together with a `chore` subject, and only for commits a
  tool or CI wrote back into the repo.
- Only the **last commit of a push** is evaluated. Amending a marker into an
  already-pushed commit is not a workaround — it needs a force push. Use
  `git push -o ci.skip` instead.
- Neither `[skip ci]` nor `-o ci.skip` skips **merge request pipelines**. Since
  GitLab 19.5 the only way is `[skip ci]` in the MR title.
- **Merge gate.** With *Pipelines must succeed* enabled, a skipped pipeline
  blocks the merge unless *Skipped pipelines are considered successful* is
  enabled too, and a pipeline with no jobs at all blocks it outright — the MR
  hangs on "Checking pipeline status". Before skipping anything on a branch
  under review, establish which of the two settings the project has. Never
  assume.
- Never rewrite a pushed commit to add or remove a marker.
- Never include a scope (parentheses) in the subject.
- Never put a secret, token or host credential in a commit message.
- This skill decides the subject and creates the commit. It does not push — if
  the changes should reach the remote, the `push` skill is the one to use.
- When the `yolo` skill is active, the approval gate in step 6 is lifted:
  commit without asking. The subject and CI-marker rules above still apply.
  See `yolo`.

## Output format notes

`git status --porcelain` prints `<XY> <path>` per line. The two letters are the
staged and unstaged state; the path is what decides, so `M docs/README.md` is a
documentation change and `M src/api.go` is not.

The line that decides the pipeline is the `rules:` entry carrying `changes:`:

```yaml
rules:
  - if: $CI_COMMIT_BRANCH == "main"
    changes:
      paths: *firmware_paths   # <- jobs run only when one of these changed
  - when: never
```

Rules are evaluated top-down and the first match wins. A `chore` exclusion
placed *above* the `changes:` rule skips the job even when relevant files
changed; placed *below* it, the path rule wins and the job runs anyway.
