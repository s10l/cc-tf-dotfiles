---
name: push
description: Stage all changes, commit with a conventional commit message, and push to upstream. Takes the subject and the CI-skip decision from the commit skill; use when the user wants their changes committed and pushed.
---

## What I do

1. Stage all changes with `git add -A`
2. Determine the commit type and write the message with the `commit` skill. It owns the subject, the `[skip ci]` decision and the merge-gate warning — do not pick a type or a marker here.
3. Commit with the approved message
4. Push to the current branch, adding `-o ci.skip` when the `commit` skill decided the pipeline should be skipped for this push. If push fails because no upstream is set, run the command git suggests (typically `git push --set-upstream origin <branch>`)

## When to use me

Use this when the user wants to commit **and** push their changes. To only decide the message, or to commit without pushing, the `commit` skill is the one to use.

## Rules

- Always confirm the commit message with the user before committing
- Only commit if the user approves the message
- When the `yolo` skill is active, the two confirmation rules above are
  lifted: commit and push without asking. The subject rules and the
  `-o ci.skip` rules still apply. See `yolo`.
- If there are no staged or unstaged changes, do nothing
- Keep the description concise and imperative
- Never include a scope (parentheses) in the commit message
- Never add `-o ci.skip` on your own — only when the `commit` skill's decision says so and the user approved it
- Never push a commit whose marker was added by amending an already-pushed commit; that needs a force push
