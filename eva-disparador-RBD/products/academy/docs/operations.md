# YATTA Academy Operations

## Daily Backup

Production keeps the app in `/opt/yatta-academy/current` and Postgres in the
`yatta-academy-postgres` container.

Manual backup:

```bash
cd /opt/yatta-academy/current
BACKUP_DIR=/opt/yatta-academy/backups/postgres bash scripts/backup-academy-postgres.sh
```

Cron, 03:20 UTC, with 14-day retention handled by the backup script:

```cron
20 3 * * * cd /opt/yatta-academy/current && BACKUP_DIR=/opt/yatta-academy/backups/postgres bash scripts/backup-academy-postgres.sh >> /opt/yatta-academy/backups/backup.log 2>&1
```

## Rate Limit Cleanup

Expired rate-limit buckets older than 24 hours can be removed safely after the
backup window:

```bash
cd /opt/yatta-academy/current
bash scripts/cleanup-rate-limit-buckets.sh
```

Suggested cron, 03:40 UTC:

```cron
40 3 * * * cd /opt/yatta-academy/current && bash scripts/cleanup-rate-limit-buckets.sh >> /opt/yatta-academy/backups/maintenance.log 2>&1
```

## Restore Test Without Touching Production

Use a temporary Postgres container/database. Do not restore into
`yatta-academy-postgres` during the test.

```bash
DUMP=/opt/yatta-academy/backups/postgres/academy-YYYYMMDDTHHMMSSZ.dump
docker run --rm --name yatta-academy-restore-test \
  -e POSTGRES_USER=yatta_academy \
  -e POSTGRES_PASSWORD=restore_test \
  -e POSTGRES_DB=yatta_academy \
  -d postgres:16-alpine

sleep 8
docker exec -i yatta-academy-restore-test pg_restore \
  -U yatta_academy \
  -d yatta_academy \
  --clean --if-exists < "$DUMP"

docker exec yatta-academy-restore-test psql \
  -U yatta_academy \
  -d yatta_academy \
  -c "select 'profiles' as table_name, count(*) from profiles union all select 'sellers', count(*) from sellers union all select 'simulation_sessions', count(*) from simulation_sessions;"

docker stop yatta-academy-restore-test
```

## Health Checks

Local app container:

```bash
curl -fsS http://127.0.0.1:3000/login >/dev/null
docker ps --filter name=yatta-academy
docker logs --tail=120 yatta-academy
```

Public domain:

```bash
curl -I https://academy.yattatecnologia.com/login
ACADEMY_PUBLIC_URL=https://academy.yattatecnologia.com bash scripts/smoke-academy-production.sh
```

`GET /api/auth/me` without a session may return 401 or a redirect. It must not
return 500.

## EVA Integration Contract

Endpoint:

```http
GET https://academy.yattatecnologia.com/api/integrations/eva/approved-sellers
x-eva-api-key: <EVA_API_TOKEN>
```

Optional allowlist:

```env
EVA_ALLOWED_IPS=203.0.113.10,198.51.100.10
```

The endpoint returns only sellers approved for EVA, active, unblocked and
eligible by Academy rules. It never returns passwords, central auth tokens or
training transcripts.

## Root Admin

The root admin comes from the Gestor Central grant for `yatta_academy`:

```json
{
  "academyRole": "root_admin",
  "academyRoot": true,
  "canAccessAdmin": true,
  "canManageUsers": true
}
```

Critical root actions write to `admin_audit_logs`.

## Seller Self-Registration

The public Academy form sends credentials only to the Academy server. The
Academy forwards them to `GestorUsuarios` and never stores the password.

Required production configuration:

```env
CENTRAL_AUTH_URL=http://gestor-usuarios:4100
CENTRAL_API_KEY=<academy-registration-only service credential>
CENTRAL_API_KEY_HEADER=x-academy-registration-key
CENTRAL_REGISTRATION_PATH=/api/server/academy-seller-registration
CENTRAL_REGISTRATION_REVOKE_PATH=/api/server/academy-seller-registration/{id}/revoke
CENTRAL_PRODUCT_ID=yatta_academy
ACADEMY_ALLOWED_ORIGINS=https://academy.yattatecnologia.com
ACADEMY_TRUST_PROXY=true
```

`CENTRAL_API_KEY` maps to `ACADEMY_REGISTRATION_API_KEY` in GestorUsuarios. It
is accepted only by the dedicated Academy registration and revocation routes,
which ignore browser-supplied products and roles, create an `operator`, and
assign exactly the `yatta_academy` seller grant. The create response returns
the central user identity. The Academy validates the session after creation and
asks the dedicated route to revoke it if local provisioning fails.

The reverse proxy must be the only public path to the app container when
`ACADEMY_TRUST_PROXY=true`; the application port must remain private.
