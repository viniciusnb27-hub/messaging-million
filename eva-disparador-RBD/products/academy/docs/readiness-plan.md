# YATTA Academy Readiness Plan

## Current Status

- Next.js app is deployed on the VPS with a dedicated Postgres database.
- GestorUsuarios remains the official source for login, password, session and grants.
- Runtime data comes from Postgres: students, modules, quiz attempts, simulations,
  evaluations, leads, CRM, conversation reviews and audit logs.
- Root admin has Command Center filters, CSV export, critical actions and audit logs.
- AI routes now require explicit `OPENAI_API_KEY` and `OPENAI_MODEL` when OpenAI is
  used; production returns a clear operational error instead of inventing a model.
- Simulation transcripts persist the seller messages and the final AI client answer
  before a stored evaluation can update score.
- EVA approved-sellers endpoint has token, optional IP allowlist and contract tests.

## Remaining Work For 100%

1. Configure production `OPENAI_API_KEY` and approved `OPENAI_MODEL`.
2. Run real OpenAI smoke: seller login, send simulation message, finish simulation,
   confirm `simulation_sessions`, `simulation_evaluations`, score event and AI log.
3. Create/confirm real GestorUsuarios fixtures: root admin, admin, seller and no-grant.
4. Run production/staging E2E with those real users.
5. Confirm EVA production envs on both sides and run the approve/revoke contract flow.
6. Activate the daily backup and rate-limit cleanup cron from `docs/operations.md`.
7. Run a restore test in a temporary Postgres container, never in production.
8. Add external uptime/5xx/container-unhealthy/backup-failure monitoring.
9. Expand executive reporting with cohorts, funnel, conversion by seller and module bottlenecks.
10. Define LGPD retention for pasted real conversations.
11. Keep real audio/oratory scoring for a later voice pipeline phase.

## Release Checklist

```bash
npm run lint
npm run typecheck
npm test
npm run build
npm run test:e2e -- --project=chromium-desktop
```

After deploy:

```bash
curl -fsS http://127.0.0.1:3000/login >/dev/null
curl -I https://academy.yattatecnologia.com/login
ACADEMY_PUBLIC_URL=https://academy.yattatecnologia.com bash scripts/smoke-academy-production.sh
docker ps --filter name=yatta-academy
docker logs --tail=120 yatta-academy
```
