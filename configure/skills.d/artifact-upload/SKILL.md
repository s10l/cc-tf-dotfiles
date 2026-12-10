---
name: artifact-upload
description: Upload files (build artifacts, binaries, archives) to the lab artifact server at artifacts.stefanbickel.com (vps-rapid-curie) via scp as the restricted artifact-upload user — SFTP-only, chrooted to the data directory, no shell, no host access. Use when a GitLab pipeline or a workstation needs to publish artifacts for the lab to browse, or when someone asks how to get a file onto the artifact server.
---

# Artifact upload

The artifact server (`https://artifacts.stefanbickel.com`, vps-rapid-curie) is
a read-only browser. Uploads go through the dedicated `artifact-upload` user:
`ForceCommand internal-sftp` + `ChrootDirectory /opt/volumes/artifacts` — no
shell, nothing outside the artifact volume is visible, and the only writable
area is the served `data/` directory. Host config: the `artifact-upload` role
in `vps/vps-rapid-curie/playbook`; deployment:
`vps/vps-rapid-curie/artifact-server` (README section *Upload*).

## What I do

1. Resolve the private key:
   - In CI: the instance-level GitLab CI/CD variables `ARTIFACT_UPLOAD_KEY`
     (private key), `ARTIFACT_UPLOAD_USER`, `ARTIFACT_UPLOAD_HOST`,
     `ARTIFACT_UPLOAD_HOSTKEY`. KEY and HOSTKEY are file variables: the
     variable holds a path, so read the content with `cat`.
   - On a workstation: ask the user where the key file lives — never guess and
     never read `~/.ssh` unprompted.
2. Write the key to a 0600 file and pin the host key:

   ```sh
   mkdir -p ~/.ssh
   cat "$ARTIFACT_UPLOAD_KEY" > ~/.ssh/artifact_upload     # CI: file variable
   # workstation: cp <keyfile> ~/.ssh/artifact_upload
   chmod 600 ~/.ssh/artifact_upload
   cat "$ARTIFACT_UPLOAD_HOSTKEY" >> ~/.ssh/known_hosts    # CI: file variable
   ```

3. Upload under the served root — one directory per project, flat in the UI.
   The `data/` prefix is required: the chroot root is root-owned and not
   writable.

   ```sh
   scp -r -i ~/.ssh/artifact_upload build-stuff/ \
     "$ARTIFACT_UPLOAD_USER@$ARTIFACT_UPLOAD_HOST:data/projektname/"
   ```

   `scp -r` creates the project directory remotely (via SFTP mkdir); plain
   `scp` adds files to an existing directory.
4. Verify — list remotely, or open the UI (Authelia-protected):

   ```sh
   sftp -i ~/.ssh/artifact_upload "$ARTIFACT_UPLOAD_USER@$ARTIFACT_UPLOAD_HOST" <<< "ls -R data/projektname"
   ```

## When to use me

- A pipeline should publish build artifacts (binaries, archives, images) for
  the lab to browse at https://artifacts.stefanbickel.com.
- Someone asks how to get a file onto the artifact server.

## Rules

- Never print, commit or log the private key. Public keys live in the
  playbook role's `vars/main.yml` (public keys are not secrets); the private
  key lives in `ARTIFACT_UPLOAD_KEY` or with the key owner.
- Uploads go under `data/<project>/` only — nothing else in the chroot is
  writable.
- Do not pass `scp -O`: the server speaks SFTP only (`internal-sftp`), so a
  modern scp client (OpenSSH ≥ 9.0, the default) is required.
- Do not try to run remote commands (`ssh user@host 'cmd'`): there is no
  shell, only SFTP.
- Deleting or overwriting existing artifacts is possible (the user owns
  `data/`) — never do it unasked.
- Server-side changes go through the playbook role and the deploy repo, never
  by hand-editing the host.
