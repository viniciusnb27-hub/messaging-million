# EVA production release runbook

## Audited baseline

Snapshot captured on 2026-07-31 before any production mutation:

- `crm.yattatecnologia.com` reaches Traefik, then the stable Caddy container, then `eva-session-r7`.
- The active web image is `eva-web:3b1707a3bb9596e36620ff64bb18a63c8bb5a9ed` and is healthy.
- The active scheduler still uses `evadisparador-app:release-30f90b8bd895`, so web and jobs are not from the same release.
- `/opt/evadisparador/app` is on `agent/platform-account-agent-observability`, not the public release, and has 24 working-tree changes. It must never be used directly as a Docker build context.
- `/opt/evadisparador/release-source` is the clean, read-only release checkout used by the production workflow. Its repository-only deploy key is stored on the VPS and cannot write to GitHub.
- `20260729184000_supabase_only_platform_access.sql` remains ordered before the recovered identity policies so clean database rebuilds have their authorization helper. Production records the same reviewed SQL as `20260731073934_supabase_only_platform_access`; do not push it blindly a second time.
- Traefik has an overlapping `/erp` compatibility router in addition to the main CRM router. Both currently reach the same stable Caddy service.
- Supabase is the only authentication and profile authority. The retired bridge container, its environment files and its dedicated Traefik route were removed after the Supabase-only cut passed production validation.
- `erp.yattatecnologia.com` redirects (302) to `crm.yattatecnologia.com/erp`: the ERP is the EVA itself. Paglog One no longer exists.
- The VPS contains multiple manual release directories and more than 30 historical EVA/Paglog image tags. Cleanup is deliberately excluded from the first cut.

## Release invariants

Every managed release must satisfy all of these conditions:

1. A full 40-character Git SHA from `main` identifies the release.
2. The Docker image tag and OCI release label both equal that SHA.
3. The source comes from a detached Git worktree for that SHA, never from the dirty persistent checkout.
4. Web and scheduler use the same image.
5. The candidate passes `/readyz`, including Supabase connectivity, before Caddy is changed.
6. Caddy is validated before reload and its previous file is retained.
7. The public response exposes `X-EVA-Release` and must match the requested SHA.
8. The previous web and scheduler containers stay on the host, but there is no rollback: production is forward-fix only (see Rollback).
9. A frontend-only release does not deploy, delete, or rewrite Edge Functions.
10. Edge Functions are deployed only when the explicit workflow input is enabled. Unexpected remote Functions are reported and preserved, never pruned automatically.

## First controlled cut

1. Merge the consolidated application into `main` and wait for `quality-and-staging` to pass for the exact SHA.
2. Confirm the GitHub `production` environment has `VPS_HOST`, `VPS_PORT`, `VPS_DEPLOY_KEY`, `VPS_KNOWN_HOSTS`, and, when Supabase changes are included, `SUPABASE_ACCESS_TOKEN`. The deploy key must be authorized for the fixed deployment account `ederson.junior`; the nonexistent legacy account `deploy` and the stale `VPS_USER` secret are not used.
3. Run **Deploy EVA production release** with the full validated SHA.
   - Leave `apply_migrations` and `deploy_edge_functions` disabled for an infrastructure-only release.
   - Enable them only when that exact schema and Function inventory already passed staging.
4. Confirm the workflow reports one healthy managed web container and one matching scheduler.
5. Install the consolidated Traefik route from the same detached release:

   ```bash
   release_sha=<validated-40-character-sha>
   EVA_REPO_DIR="/opt/evadisparador/releases/${release_sha}" \
     "/opt/evadisparador/releases/${release_sha}/scripts/install-production-routing.sh" --apply
   ```

   This archives the two overlapping CRM frontend route files outside Traefik's watched directory. It does not alter ERP, Cofre, Academy, Fruto, clinical, or Edge Function routes.

6. Observe health, login, CRM navigation, session persistence and scheduler activity for at least 30 minutes.
7. Keep the immediately previous release for 14 days. Only after that window may unused source directories, stopped containers and unreferenced images be removed from an audited allowlist.

## Verification commands

Run on the VPS after the cut:

```bash
release_sha=<validated-40-character-sha>
release_dir="/opt/evadisparador/releases/${release_sha}"
"${release_dir}/scripts/verify-production-vps.sh" "$release_sha"

curl --fail --silent --show-error --dump-header - --output /dev/null \
  https://crm.yattatecnologia.com/readyz

docker ps --filter label=com.yatta.eva.role=web \
  --format '{{.Names}} {{.Image}} {{.Status}}'
docker ps --filter label=com.yatta.eva.role=scheduler \
  --format '{{.Names}} {{.Image}} {{.Status}}'

traefik_container="$(docker ps --filter ancestor=traefik:3.6.7 --format '{{.Names}}' | head -n 1)"
docker exec "$traefik_container" wget -qO- \
  http://127.0.0.1:8080/api/http/routers | grep -o 'eva-production-[^" ]*@file'
```

Expected results:

- `X-EVA-Release` equals the requested SHA.
- Exactly one running managed web and one running managed scheduler are shown.
- Both containers use `eva-web:<same-sha>` and are healthy.
- Traefik shows only the `eva-production-http@file` and `eva-production-https@file` frontend route pair for EVA. No retired authentication bridge route may remain.

## Rollback

There is no production rollback. Production is forward-fix only: fix the problem with a new commit, validate it, deploy the newer immutable validated SHA, and confirm with `/readyz` and the `X-EVA-Release` header. The `rollback-production.yml` workflow is disabled by policy: it only prints this notice and changes no production state. Never redeploy an older SHA.

Do not roll back Supabase migrations automatically. Migrations are additive or compensating only. Destructive schema cleanup is a later, separately approved migration.
