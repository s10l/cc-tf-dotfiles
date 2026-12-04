---
name: traefik
description: Reference for creating, changing and operating the group Traefik edge repositories (vps/<group>/traefik) - compose and entrypoints, distrib config, the letsencrypt-to-Infisical certificate flow, deploy, the daily certificate schedule, and troubleshooting expired certificates. Use when creating a new group edge, adding a router or certificate lineage, or when a certificate is expired or about to expire.
---

## What I do

1. Find the edge repository (`vps/<group>/traefik`) and its certificate
   policy before changing compose, routers or TLS material.
2. Keep the standard layout and the two hard guards (`CERT_LINEAGES` and
   `TRAEFIK_ADMIN`) intact.
3. Deploy through the git pipeline, never by hand-editing the host.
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

- `vps/lab-stefanbickel-com/traefik` - one lineage, `CERT_LINEAGES` guard.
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

## Certificate flow

1. `vps/vps-rapid-curie/letsencrypt` obtains certificates (DNS-01) and
   publishes them to Infisical under `/letsencrypt/<lineage>`, secrets
   `fullchain` and `privkey`. The environment slug is inherited from the
   `vps` group (`INFISICAL_ENV_SLUG`).
2. The Traefik `deploy` and `certificates` jobs fetch them with
   `infisical.sh pull-secret` into `distrib/certs/<lineage>/`.
3. `deploy` ships the whole `distrib/` tree to `/opt/volumes/traefik/` and
   runs `docker compose up -d --force-recreate`.
4. `certificates` compares the sha256 of each fetched `fullchain.pem` with the
   host. It installs only changed lineages and runs
   `docker compose restart traefik` once, or not at all when nothing changed.
5. A certificate schedule (GitLab pipeline schedule, not a host cron) runs the
   `certificates` job daily, after the letsencrypt schedule. Example:
   `0 14 * * *`, `Europe/Berlin`, branch `main`, active.
6. Both cert jobs check the fetched certificate with
   `openssl x509 -noout -checkend 1209600` (14 days). An unchanged but
   nearly-expired certificate fails the pipeline with a clear message. The
   sibling repos do not have this check yet; keep it where the edge matters.

## Dashboard auth

- Default: basic auth only (`admin-auth`).
- mTLS is opt-in later: add `mtls-forward-common-name@file` and
  `tls.options=mtls@file` to the dashboard router, and keep the `mtls` TLS
  option plus the tracked client CA.
- The `mtls` option and `mtls-forward-common-name` middleware stay in
  `distrib/conf/` even when the dashboard does not use them, because GitLab
  and chronograf do.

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
- Old hand-managed stack: `/opt/traefik`. After migration it is archived, not
  used. Do not start both: the container name `traefik` conflicts and Compose
  may recreate the live edge with the old config.
- The old `fetch-certs.sh` is obsolete. Certificates come from Infisical via
  the pipeline.
- Set `COMPOSE_PROJECT_NAME` in CI when replacing an existing manual stack, so
  the first deploy adopts/replaces the old container instead of failing on the
  name.

## Creating a new edge

1. Create the private project `vps/<group>/traefik`.
2. Copy the layout from a sibling repo; adapt `compose.yml` (hostname,
   entrypoints, dashboard host) and `CERT_LINEAGES`.
3. Set `TRAEFIK_ADMIN` before the first pipeline. Verify the variable exists,
   but do not print its value.
4. Set `resource_group: traefik-<group>` on every host-touching job
   (`deploy`, `certificates`, `docker-deploy-renovate`).
5. Push `main`; watch the first deploy.
6. Create the certificate schedule.
7. Verify served certificates, the private entrypoint if present, and that a
   second `certificates` run reports `unchanged` without restarting.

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
