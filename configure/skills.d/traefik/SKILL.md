---
name: traefik
description: Reference for creating, changing and operating the group Traefik edge repositories (vps/<group>/traefik) - compose and entrypoints, distrib config, the mandatory shared resource_group, the letsencrypt-to-Infisical certificate flow, deploy, the daily certificate schedule, local recovery on the host, and troubleshooting expired certificates. Use when creating a new group edge, adding a router or certificate lineage, editing the deploy or certificates job, when a certificate is expired or about to expire, or when the edge has to be restarted without GitLab.
---

## What I do

1. Find the edge repository (`vps/<group>/traefik`) and its certificate
   policy before changing compose, routers or TLS material.
2. Keep the standard layout and the three hard guards (`CERT_LINEAGES`,
   `TRAEFIK_ADMIN`, one shared `resource_group`) intact.
3. Deploy changes through the git pipeline, never by hand-editing the host —
   but keep the host able to start, restart and inspect the stack on its own
   (see *Local recovery*).
4. Make certificate installation automatic and observable, so an expiration
   cannot go unnoticed again.
5. When a certificate is expired, work from the served certificate back to
   Infisical and letsencrypt, not by copying files from another host.

## Repo layout

```text
traefik/
├── compose.yml
├── .gitlab-ci.yml
├── .gitignore
├── renovate.json
├── README.md
├── AGENTS.md
├── scripts/
│   └── preflight.sh
└── distrib/
    ├── conf/
    │   ├── middlewares.http-to-https-redirect.yml
    │   ├── middlewares.mtls-forward-common-name.yml
    │   ├── tls.certificates.yml
    │   ├── tls.options.default.yml
    │   └── tls.options.mtls.yml
    └── certs/
        ├── .placeholder
        └── stefanbickel-com_clients-cacert.pem
```

Reference implementations:

- `vps/lab-stefanbickel-com/traefik` - one lineage, `CERT_LINEAGES` guard,
  shared `resource_group` + retry, ships `compose.yml`/`.env`, expiry guard,
  local recovery runbook. The reference for the newer edges.
- `vps/vps-rapid-curie/traefik` - `resource_group`, retry, waits for
  Infisical when the edge itself serves it.
- `vps/tomato-goldfisch/traefik` - daily certificate schedule.
- `vps/vps-rapid-curie/letsencrypt` - the only certificate publisher.

## Hard rule 1: `TRAEFIK_ADMIN`

The dashboard uses basic auth. `TRAEFIK_ADMIN` is a project CI variable with
the value `user:htpasswd-hash`.

- The pipeline **must** fail early with a clear reason when it is unset or
  malformed. Put the validation in `scripts/preflight.sh` and run it from:
  - a `check-required-vars` job in the `validate` stage without rules, and
  - `.ssh_and_docker` as defense in depth.
- The preflight script must check for the `user:hash` shape and a non-empty
  hash part, not just non-empty. A value of `user:` would otherwise produce an
  empty dashboard password.
- The message must name the variable and the fix, for example:
  `ERROR: TRAEFIK_ADMIN is not set. Add it as a masked project CI variable (value: user:htpasswd-hash, raw=true) before building or deploying traefik.`
- Never default it to empty, never hard-code a hash in `compose.yml`, never
  print or log it.
- Do not weaken or remove the guard because a pipeline looks green otherwise.
  An empty `basicauth.users` is an unauthenticated dashboard, not a warning.

Set the variable with `raw=true` **and** `masked=true`. With `raw=false`,
GitLab expands the `$...` sequences in the htpasswd hash and the value
collapses to just `user:`; the preflight check catches this. If the GitLab
version still rejects `masked=true` for the hash, store it unmasked (or
protected where the Renovate path does not need it) and keep it out of logs.

## Hard rule 2: certificate lineages

- Every edge installs only the lineages it actually serves.
- `.com` edges (`stefanbickel.com`) install **only** `stefanbickel_com`.
  Never add `stefanbickel_de`, `richardbickel_de`, `lubik_org` or others.
- `CERT_LINEAGES` is the single list; both cert jobs loop over it.
- A guard in `.ssh_and_docker` must fail before anything is fetched or shipped
  when the list is not exactly the allowed value.
- `distrib/conf/tls.certificates.yml` references only
  `/distrib/certs/<lineage>/fullchain.pem` and `privkey.pem`.
- `.gitignore` must exclude `/distrib/certs/*/fullchain.pem` and
  `/distrib/certs/*/privkey.pem`. The tracked
  `stefanbickel-com_clients-cacert.pem` is the mTLS client CA, not a lineage.

## Hard rule 3: one `resource_group` for the whole host

Every job that touches the Docker host carries the **same** `resource_group`,
and the name describes the host, not the job or the pipeline — in these repos
`traefik-<group>`. That is `deploy`, `certificates` **and**
`docker-deploy-renovate`, all identical.

- A `certificates`-only group (`traefik-certs-<group>`) is a violation, not a
  refinement: it serializes nothing against the deploy, so a scheduled
  certificate install can recreate or restart the container in the middle of a
  deploy.
- A per-job or per-pipeline group (`$CI_PIPELINE_ID`) serializes nothing
  either.
- Why this is a hard rule: two scheduled pipelines for the same commit were
  created seven seconds apart, GitLab ran both deploys at the same time, both
  ran `docker compose up -d --force-recreate` against the same compose
  project, took the container name from each other and both failed:

  ```text
  Error response from daemon: No such container: <id>
  Error when allocating new name: Conflict. The container name "/traefik" is
  already in use by container <id>
  ```

  The edge stayed down until someone retried by hand minutes later. A
  duplicated schedule run — a second click on "Run", a retrigger — is enough
  to reproduce it; no merge is needed.
- Host-touching jobs must stay idempotent and carry
  `retry: {max: 2, when: script_failure}`. A run killed mid-recreate leaves a
  stale container behind; the retry clears it instead of leaving the edge down.
- A resource group is scoped to **one project**. Two repos that deploy to the
  same host need distinct compose project / container names; the group cannot
  protect across projects.
- The general pipeline skill (`glph`) calls the same thing `deploy-<target>`.
  Keep the repo's established spelling (`traefik-<group>`) as long as all
  host-touching jobs share it verbatim.

## Certificate flow

1. `vps/vps-rapid-curie/letsencrypt` obtains certificates (DNS-01) and
   publishes them to Infisical under `/letsencrypt/<lineage>`, secrets
   `fullchain` and `privkey`. The environment slug is inherited from the
   `vps` group (`INFISICAL_ENV_SLUG`).
2. The Traefik `deploy` and `certificates` jobs fetch them with
   `infisical.sh pull-secret` into `distrib/certs/<lineage>/`.
3. `deploy` ships `compose.yml`, the `.env` and the whole `distrib/` tree to
   `/opt/volumes/traefik/` and runs `docker compose up -d --force-recreate`.
   The host copy of `compose.yml` is written by the pipeline, never by hand;
   otherwise the container definition drifts from git.
4. `certificates` compares the sha256 of each fetched `fullchain.pem` with the
   host. It installs only changed lineages and runs
   `docker compose restart traefik` once, or not at all when nothing changed.
5. A certificate schedule is **part of the pipeline**, not an optional extra:
   a GitLab pipeline schedule (never a host cron) runs the `certificates` job,
   and it must exist, be `active` and point at the deploy branch. A commented
   intent in `.gitlab-ci.yml` is not a schedule.
   Interval: daily, shortly after the publisher's renewal run. House value
   `56 13 * * *` in `Europe/Berlin`, i.e. two hours after the publisher
   (`56 11 * * *`, `Europe/Berlin`), so a renewal is picked up the same day.
   Weekly schedules and "renews at 03:00" comments are stale — the publisher
   renews daily. Verify instead of trusting the comment:
   `glab api "projects/<url-encoded-path>/pipeline_schedules"` and check
   `cron`, `cron_timezone`, `active` and `next_run_at`.
6. Both cert jobs check the fetched certificate with
   `openssl x509 -noout -checkend 1209600` (14 days) *before* they ship or
   install it, and fail with a pointer to the publisher. The digest comparison
   cannot catch this on its own: a stopped renewal leaves the fetched file
   identical, so the edge would keep serving an almost-dead certificate while
   every job reports `unchanged, nothing installed`.
   Most edges terminate exactly one lineage; the check still loops over
   `CERT_LINEAGES` so it stays correct if a second one ever appears. Add the
   check wherever a sibling repo lacks it.
7. `scripts/preflight.sh` asserts that `openssl` exists in the pipeline image.
   The expiry guard does not run on MR pipelines, so a missing binary would
   otherwise only surface on a main deploy.

## Dashboard auth

- Basic auth (`admin-auth`) is the minimum; every edge has it.
- The newer edges also put mTLS in front of the dashboard: the router carries
  `mtls-forward-common-name@file` and `tls.options=mtls@file`.
  `vps/lab-stefanbickel-com/traefik` is the reference — read the repo's
  `compose.yml` before assuming which of the two applies.
- A plain `curl https://<dashboard>/` then ends with the TLS alert
  `certificate required`. That is the gate working, not a broken edge.
- The `mtls` TLS option and the `mtls-forward-common-name` middleware stay in
  `distrib/conf/` even when the dashboard does not use them, because other
  services behind the same edge do.

## Private entrypoint (host-specific)

Some hosts serve internal GitLab/registry on a second entrypoint:

- `private` on `:8443`.
- The host DNATs `10.254.128.2:443` to `:8443`; the local GitLab runner and
  Docker clients use that path.
- The containers keep `gitlab-private` / `registry-private` routers on
  `entrypoints=private`.
- Do not remove the `private` entrypoint, its port mapping, or those labels.
  A public `:443` router with mTLS is not a replacement for the internal path.

## Deploy path and migration

- Git-managed stack: `/opt/volumes/traefik` (the `distrib` directory is
  mounted at `/distrib`).
- What the pipeline ships to that directory on every deploy:
  - `compose.yml` — the host copy is written by CI, so the running definition
    is always the one in git;
  - `.env` — `0600`, holds every value `compose.yml` interpolates
    (`TRAEFIK_ADMIN`), so a manual `docker compose up` on the host produces the
    same container as CI;
  - `distrib/` — dynamic config, tracked mTLS CA and the fetched lineages.
- `scp` never deletes: a file removed from `distrib/` stays on the host until
  it is removed by hand. Check for stale routers/certificates after a rename.
- Old hand-managed stack: `/opt/traefik`. After migration it is archived, not
  used. Do not start both: the container name `traefik` conflicts and Compose
  may recreate the live edge with the old config.
- The old `fetch-certs.sh` is obsolete. Certificates come from Infisical via
  the pipeline.
- Pin the project in `compose.yml` with `name: traefik`. Without it the project
  name comes from the directory the file is run in, so CI (checkout dir) and the
  host (`/opt/volumes/traefik`) would have to agree by accident — and a manual
  `docker compose up` from any other path would start a second stack fighting
  the live edge for `container_name: traefik`. A CI variable cannot do this: the
  host has no CI variables, only the `.env`.
- When replacing an existing manual stack, adopt it once with an explicit
  project name (`docker compose -p traefik up -d`) instead of letting the first
  deploy fail on the container name.

## Local recovery (no GitLab)

The host must be able to start, restart and inspect the edge **without
GitLab** — recovery cannot depend on the service the edge is fronting, and it
must work when the pipeline is unavailable, rate-limited or failing.

- One directory per edge is the recovery anchor: `/opt/volumes/traefik`, with
  `compose.yml`, `.env` and `distrib/` in it. If any of the three only exists
  inside CI, recovery is not possible; treat that as a defect.
- Certificates sit in `distrib/certs/<lineage>/` on the host, so a restart or
  recreate works offline, without Infisical, as long as they have not expired.
  Only a missing or expired certificate needs the pipeline (or the publisher).
- Runbook, on the host, as the user that owns the directory:

  ```sh
  cd /opt/volumes/traefik
  docker compose config --quiet            # validates compose.yml + .env
  docker compose ps
  docker compose logs --tail=100 traefik
  docker compose up -d --force-recreate    # same command the pipeline runs
  docker compose restart traefik           # config-only reload (no recreate)
  ```

- Never start the stack from a second directory or with a second project name:
  `container_name: traefik` is unique on the host, and a stray compose project
  fights the live edge for that name.
- A hand edit that fixes an outage is a stopgap. Put it into git immediately
  afterwards, or the next deploy overwrites it and the fix is gone.
- Do not disable or work around the guards to get a broken host running; if
  the host config and git disagree, git wins once the edge is up.

## Creating a new edge

1. Create the private project `vps/<group>/traefik`.
2. Copy the layout from a sibling repo; adapt `compose.yml` (hostname,
   entrypoints, dashboard host) and `CERT_LINEAGES`.
3. Set `TRAEFIK_ADMIN` before the first pipeline. Verify the variable exists,
   but do not print its value.
4. Give every host-touching job the same `resource_group: traefik-<group>`
   (`deploy`, `certificates`, `docker-deploy-renovate`) — see hard rule 3.
5. Push `main`; watch the first deploy. Confirm `compose.yml` and `.env`
   arrived on the host and that `docker compose config --quiet` passes there.
6. Create the certificate schedule: daily, after the publisher, active.
7. Verify served certificates, the private entrypoint if present, that a
   second `certificates` run reports `unchanged` without restarting, and that a
   manual `docker compose ps` on the host sees the same container.

## Troubleshooting an expired certificate

1. Check what is actually served, not what is on disk:
   ```sh
   openssl s_client -connect <host>:443 -servername <host> </dev/null 2>/dev/null \
     | openssl x509 -noout -subject -dates
   ```
2. Check the installed file and the container mount:
   ```sh
   openssl x509 -in /opt/volumes/traefik/distrib/certs/<lineage>/fullchain.pem -noout -dates
   docker exec traefik ls -la /distrib/certs/<lineage>/
   ```
3. Check the Traefik `certificates` job: run the schedule, or run the job
   manually from a `web` pipeline. If it reports `unchanged`, the fetched cert
   is the same expired one.
4. Check Infisical at `/letsencrypt/<lineage>` (correct environment) and the
   letsencrypt pipeline. A broken renewal is fixed there, not by copying a
   certificate from another host.
5. If the fetched certificate fails `-checkend`, the edge must not deploy it.
   Fix the renewal, then re-run `deploy`/`certificates`.
6. Check `docker logs traefik` for certificate loading errors, and confirm the
   `tls.certificates.yml` path matches the lineage directory.
7. Do not "fix" it by disabling the guard or by committing certificates.

## Secrets

Never print, echo or log a secret value: Infisical credentials, SSH keys,
registry passwords, `TRAEFIK_ADMIN`. Certificates and private keys are runtime
artifacts in `distrib/certs/<lineage>/` and must never be committed.

- The host `.env` carries `TRAEFIK_ADMIN` because `compose.yml` interpolates it
  and a manual `docker compose` run has no CI variables. Keep it `0600`, owned
  by the deploy user, gitignored, and never copy it anywhere else.
- Write it without echoing the value (`umask 077`, redirect into the file), so
  the secret never appears in a job log.
- Write it single-quoted: `printf "TRAEFIK_ADMIN='%s'\n" "$TRAEFIK_ADMIN" > .env`.
  Compose uses single-quoted `.env` values literally; unquoted or double-quoted
  values are `$`-expanded and the htpasswd hash collapses. Confirm once on the
  host after the first deploy:
  `docker inspect traefik --format '{{json .Config.Labels}}' | tr ',' '\n' | grep basicauth`
  must show single `$` characters, never `$$` and never an empty value.
- The tracked `distrib/certs/*_clients-cacert.pem` is a CA certificate, not a
  lineage and not a private key; it stays committed on purpose.

## When to use me

The user asks to create, change or operate a Traefik edge — "why did the
deploy fail with a container conflict", "the edge is down, restart it",
"the certificate is expired", "add a lineage", "create the edge for a new
group" — or asks for a review of a `traefik` repo's `.gitlab-ci.yml`,
`compose.yml` or certificate setup.
