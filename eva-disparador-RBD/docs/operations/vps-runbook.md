# VPS runbook

## Scope

This flow is only for the isolated EVA deployment on a shared VPS. The
application stack runs from `/opt/evadisparador/app`, while the public proxy
is reused from outside this repository. The deploy scripts never create or
expose a public proxy container.

## Current production profile: Traefik + CRM domain

The active VPS uses Traefik (not Caddy) as the public proxy. DNS for
`crm.yattatecnologia.com` points at the VPS and Traefik reads the route from
`/etc/easypanel/traefik/config/yatta-products.yaml`. That route must continue
to target the Docker name `disparador-freemobi-app:3000`.

Use the Traefik release script for this profile:

```bash
cd /opt/evadisparador/app
scripts/deploy-vps-traefik.sh
```

It builds from the isolated checkout, validates a non-public candidate, swaps
only after `/healthz` is ready, verifies HTTPS through the CRM domain, and
keeps the prior container under a timestamped rollback name. Do not use the
Caddy blue/green script on this VPS until its Caddy prerequisites are actually
provisioned.

## First access (P0)

Do not use the password stored in the local `.ENV.LOCAL` for application
deployment. Change that password in the provider panel, then create a unique,
passphrase-protected key locally:

```powershell
ssh-keygen -t ed25519 -a 100 -f "$env:USERPROFILE\.ssh\eva_vps_deploy_ed25519" -C "eva-vps-deploy"
Get-Content "$env:USERPROFILE\.ssh\eva_vps_deploy_ed25519.pub"
```

Log in as the existing privileged user only to run `scripts/bootstrap-vps.sh`,
paste the public key, and verify a fresh `deploy` login in a second terminal.
Then run `scripts/finalize-ssh.sh` from the still-open privileged session. Do
not close that session until the deploy login is reconfirmed.

After the key-based login works, delete `PASSWORD_VPS` from `.ENV.LOCAL`; its
ACL is already restricted to the current Windows user, Administrators and
SYSTEM. Never commit, mount or copy this file into Docker, CI or the VPS.

## Server layout

- `EVA_ROOT=/opt/evadisparador`
- Git clone: `/opt/evadisparador/app`
- Compose env: `/opt/evadisparador/compose.env`
- Runtime envs:
  - `/opt/evadisparador/staging/runtime.env`
  - `/opt/evadisparador/production/runtime.env`
- Scheduler envs:
  - `/opt/evadisparador/staging/scheduler.env`
  - `/opt/evadisparador/production/scheduler.env`
- Generated proxy route fragment:
  - `/opt/evadisparador/shared/proxy/evadisparador.routes.caddy`

## VPS configuration

1. Install Docker Engine and the Docker Compose plugin using the vendor's
   supported package repository.
2. Run `scripts/bootstrap-vps.sh` as `root`. It creates the `deploy` account,
   prepares `/opt/evadisparador`, and creates the shared Docker network if
   Docker is already installed.
3. Clone the private repository to `/opt/evadisparador/app` as `deploy`.
4. Create the following files with `chmod 600`; copy only the matching
   template and replace its placeholders:

   | VPS path                                      | Template                                    |
   | --------------------------------------------- | ------------------------------------------- |
   | `/opt/evadisparador/compose.env`              | `deploy/env/compose.env.example`            |
   | `/opt/evadisparador/staging/runtime.env`      | `deploy/env/runtime.staging.env.example`    |
   | `/opt/evadisparador/production/runtime.env`   | `deploy/env/runtime.production.env.example` |
   | `/opt/evadisparador/staging/scheduler.env`    | `deploy/env/scheduler.env.example`          |
   | `/opt/evadisparador/production/scheduler.env` | `deploy/env/scheduler.env.example`          |
   | `/opt/evadisparador/production/jobs.env`      | `deploy/env/jobs.env.example`               |

5. Keep staging and production on different Supabase projects and use separate
   publishable keys, provider secrets and Edge Function secrets. Staging keeps
   `OUTBOUND_MESSAGES_ENABLED=false`.
6. Provision a unique token per device through `check-webhook` before publishing
   either webhook. Evolution sends the token in `x-eva-webhook-token`; Uazapi
   uses a tokenized callback URL when custom headers are unavailable. Only the
   SHA-256 token hash is persisted, rotation keeps a 15-minute overlap, and a
   callback without the device token is rejected before its body is processed.
7. Leave `EVA_DATA_RETENTION_ENABLED=false` until a staging run proves the
   legal-hold and privacy-export workflow. When enabled, the scheduler runs
   `data-retention-worker` at most once every 24 hours. It only queues records
   past the 12-month window for review; legal holds block processing and the
   approved privacy workflow records the final action in its audit trail.

## Shared Caddy requirements

This section applies only to the planned isolated Caddy topology. It does not
describe the current Traefik production profile above.

The public Caddy proxy must already exist and be reachable as a Docker
container. The isolated EVA deploy expects:

- The proxy container name to match `EVA_PROXY_CONTAINER_NAME`.
- The proxy container to be attached to `EVA_SHARED_DOCKER_NETWORK`.
- The proxy's main config to import
  `EVA_PROXY_ROUTE_FRAGMENT_CONTAINER_PATH`.
- The host path in `EVA_PROXY_ROUTE_FRAGMENT_HOST_PATH` to be mounted into the
  proxy container at `EVA_PROXY_ROUTE_FRAGMENT_CONTAINER_PATH`.

Example import inside the shared proxy config:

```caddyfile
import /etc/caddy/fragments/*.caddy
```

The deploy script writes only the EVA route fragment, validates the full proxy
config with `caddy validate`, and reloads it with `caddy reload`. If validation
or reload fails, the previous fragment is restored immediately.

## Blue/green behavior

- Staging and production each keep `blue` and `green` web containers.
- Each release builds the inactive color, waits for `/healthz`, switches only
  the proxy fragment for that environment, and then recreates the matching
  scheduler with the new image.
- The previously active web container remains running for immediate rollback.

Service names expected on the shared Docker network:

- `evadisparador-staging-blue`
- `evadisparador-staging-green`
- `evadisparador-production-blue`
- `evadisparador-production-green`

## Deployment

Deploy staging first:

```bash
cd /opt/evadisparador/app
scripts/deploy-vps.sh staging
```

After staging is stable, deploy production:

```bash
cd /opt/evadisparador/app
scripts/deploy-vps.sh production
```

The compose file used on the VPS is `docker-compose.vps.yml`. It does not
publish ports and relies entirely on the shared external Docker network.

## Rollback

Rollback changes only the shared Caddy fragment after confirming the prior web
color is healthy, then recreates the scheduler with the prior image:

```bash
cd /opt/evadisparador/app
scripts/rollback-vps.sh production
```

If the scheduler rollback fails, the script restores the previous route
fragment and scheduler image automatically.

## Optional legacy jobs

`deploy/systemd/*.service` and `scripts/run-scheduled-job.sh` now also point to
`/opt/evadisparador`, but the isolated VPS flow prefers the Compose scheduler
containers. Use the legacy systemd jobs only if production follow-up workloads
still need them, and never enable outbound jobs in staging.

## Release order constraints

Before publishing an application revision that depends on new Supabase objects,
apply non-destructive database changes and deploy the required Edge Functions
to staging first, then promote the frontend revision. Do not combine a
destructive database migration with an application release.

## Required release checks and alerts

- Run `node scripts/validate-edge-functions.mjs` locally and in CI. Its
  inventory is the source of truth for every Function, callback and public
  exception.
- After staging deployment, CI compares the remote Function `verify_jwt`
  values with the inventory. Do not promote when this check fails.
- Test a timestamped webhook HMAC, an invalid HMAC, and an expired timestamp.
- Restore a production backup into a disposable branch before the first cut and
  record the restore timestamp in the release evidence.
- In Supabase Auth, enable leaked-password protection, require a minimum of 12
  characters with mixed case, number and symbol, and enable reauthentication
  for password changes. This is a dashboard-level setting and must be captured
  in the release checklist for each project.
- Alert on any 5xx spike, invalid webhook, worker failure, open device circuit,
  `delivery_unknown`, or provider/AI cost above the agreed daily budget. Logs
  must contain opaque IDs and categories only, never message text, phone,
  credential, CPF, email or provider body.
