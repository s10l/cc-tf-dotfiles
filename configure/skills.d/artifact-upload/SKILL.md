# Artifact upload

The artifact server (`https://artifacts.stefanbickel.com`, vps-rapid-curie) is
a read-only browser. Uploads go through the dedicated `artifact-upload` user:
`ForceCommand internal-sftp` + `ChrootDirectory /opt/volumes/artifacts` — no
shell, nothing outside the artifact volume is visible, and the only writable
area is the served `data/` directory. Host config: the `artifact-upload` role
in `vps/vps-rapid-curie/playbook`; deployment:
`vps/vps-rapid-curie/artifact-server` (README section *Upload*).

**The upload itself never runs here.** It is a step in a GitLab pipeline:
write the `upload-artifacts` job, let the pipeline run it, verify through the
UI. Never scp/sftp from a workstation and never handle the private key.

## What I do

1. Credentials — already set up, nothing to register. Four instance-level
   GitLab CI/CD variables (Admin Area → Settings → CI/CD → Variables):

   | Variable | Type | Content |
   | --- | --- | --- |
   | `ARTIFACT_UPLOAD_USER` | env_var | `artifact-upload` |
   | `ARTIFACT_UPLOAD_HOST` | env_var | artifact-server host |
   | `ARTIFACT_UPLOAD_KEY` | file | private SSH key |
   | `ARTIFACT_UPLOAD_HOSTKEY` | file | known_hosts line (same as `HOSTKEY_VPS_RAPID_CURIE`) |

   KEY and HOSTKEY are file variables: inside a job the variable holds the
   path to a temporary file, so read the content with `cat`.

2. Add the `upload-artifacts` job to the repo's pipeline — release stage,
   `needs:` the build jobs that produce the artifacts, `rules:` where the
   artifacts should land (main branch or release tags):

   ```yaml
   upload-artifacts:
     stage: release
     image: alpine:3.25
     needs: [<build jobs>]
     before_script:
       - apk add --no-cache openssh-client
     script:
       - mkdir -p ~/.ssh
       - cat "$ARTIFACT_UPLOAD_KEY" > ~/.ssh/artifact_upload
       - chmod 600 ~/.ssh/artifact_upload
       - cat "$ARTIFACT_UPLOAD_HOSTKEY" >> ~/.ssh/known_hosts
       # data/ is the served root and always exists; mkdir works one level at
       # a time and fails when a directory already exists — that is expected
       # on re-runs and non-fatal.
       - |
         printf 'mkdir data/<project>\nmkdir data/<project>/%s\n' "$(date +%F)" |
           sftp -i ~/.ssh/artifact_upload "$ARTIFACT_UPLOAD_USER@$ARTIFACT_UPLOAD_HOST" || true
       # One line on purpose — see the folding rule below. The glob keeps the
       # files flat: a directory argument creates a subdirectory named after it.
       - scp -r -i ~/.ssh/artifact_upload <artifacts-dir>/* "$ARTIFACT_UPLOAD_USER@$ARTIFACT_UPLOAD_HOST:data/<project>/$(date +%F)/"
     rules:
       - if: $CI_COMMIT_BRANCH == "main"
   ```

   `scp -r` fills an existing remote directory; the `data/` prefix is
   required — the chroot root is root-owned and not writable. One directory
   per project, artifacts in a per-day date folder, files flat inside.

3. Land the job (MR, per repo convention) and let the pipeline run; a
   release-tag pipeline uploads the release artifacts.

4. Verify through the UI (Authelia-protected). The agent holds no key, so
   there is no remote `ls` — ask the user to confirm if needed.

## When to use me

- A pipeline should publish build artifacts (binaries, archives, images) for
  the lab to browse at https://artifacts.stefanbickel.com.
- Someone asks how to get a file onto the artifact server.

## Rules

- **Never write a backslash line continuation in a plain YAML scalar**: YAML
  folds the newline into a space, so `\` + newline becomes `\ ` — an escaped
  space that corrupts the next argument. This is what broke the first upload:
  the remote username arrived as `" artifact-upload"` (leading space) and
  sshd answered `Invalid user`. Use one line or a `|` block scalar.
- The upload is a pipeline step — never run scp/sftp yourself, and never
  resolve, read or print the private key outside a CI job.
- Never print, commit or log the private key. Public keys live in the
  playbook role's `vars/main.yml` (public keys are not secrets); the private
  key lives in the instance-level CI/CD variable `ARTIFACT_UPLOAD_KEY`.
- Uploads go under `data/<project>/<date>/` only — nothing else in the chroot
  is writable.
- Do not pass `scp -O`: the server speaks SFTP only (`internal-sftp`), so a
  modern scp client (OpenSSH ≥ 9.0, the default) is required.
- Do not try to run remote commands (`ssh user@host 'cmd'`): there is no
  shell, only SFTP.
- Deleting or overwriting existing artifacts is possible (the user owns
  `data/`) — never do it unasked; a CI re-upload into the same day's folder
  overwriting that day's files is expected.
- Server-side changes go through the playbook role and the deploy repo, never
  by hand-editing the host.