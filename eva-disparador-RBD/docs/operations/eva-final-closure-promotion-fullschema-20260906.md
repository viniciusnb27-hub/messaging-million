# Full-schema local migration receipt — 2026-09-06

This is local, data-free DDL evidence only. It is not a remote migration,
production deployment, provider receipt, or release approval.

## Isolated target

- Source (read-only): `supabase_db_eva-local-full-20260906`.
- Target: `eva-closure-fullschema-verify-20260906`, PostgreSQL
  `public.ecr.aws/supabase/postgres:17.6.1.165`.
- Target network is `none`; it has no published ports or mounts.
- Database `fullschema_20260906` was created from `template0` in the target.
- The source schema-only dump was restored with `--no-owner --no-privileges`.
  The dump's `SET log_min_messages TO 'fatal'` line was omitted because the
  local target image rejects that setting; no schema object was omitted.

## DDL result

Applied with `psql -X -v ON_ERROR_STOP=1` in this order:

1. `20260906161624_eva_closure_dispatch_optout.sql`
2. `20260906161626_eva_closure_asaas_financial_integrity.sql`
3. `20260906161627_eva_closure_clinical_convergence.sql`
4. `20260906173514_eva_whatsapp_global_dispatch_prepared.sql`

All four completed successfully. The finance migration emitted only expected
`DROP ... IF EXISTS` notices for absent pre-existing objects.

## pgTAP result

`pgtap 1.3.3` was available and installed only in the target database as
`extensions.pgtap`. The existing
`supabase/tests/database/eva_finance_asaas_closure.test.sql` was executed
unchanged with `search_path=extensions,public,private`: 14 assertions passed,
then its transaction rolled back.

This receipt does not replace CI, remote dry-run/reconciliation, authenticated
route proof, or production release gates.

## Focused dispatch pgTAP follow-up

The isolated target was seeded only with synthetic `yatta-comercial` company
and disabled WhatsApp effect-control rows required by
`blast_agent_queue.test.sql`; the test transaction rolls back its own users,
campaigns, and contacts. Its updated delivery-unknown assertion passed as
test 16: the RPC returned SQLSTATE `22023`, the provider-reconciliation error
message, and the contact remained `delivery_unknown`.

The first stop after test 19 was caused by restore ACL omission, not a pgTAP
overload issue: `authenticated` had no `USAGE` on `extensions`, unlike the
source baseline. Target-only bootstrap grants restored source-equivalent
`USAGE` and pgTAP execute visibility, plus source-equivalent SELECT grants for
`blast_campaigns`, `agent_message_jobs`, and `agent_devices`. The file then
passed its integer `is(...)` assertion as test 20. It subsequently stopped at
`permission denied for table agents`; source inspection confirms `authenticated`
does not have SELECT on `public.agents`, so no broader target grant was invented.
