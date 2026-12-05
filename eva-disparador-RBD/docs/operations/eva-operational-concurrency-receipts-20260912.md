# EVA receipt concurrency proof — 2026-09-12

State: `LOCAL_ISOLATED_DOCKER_PASS`, not deployed and with no provider call.

## Scope and environment

- Container: `eva-closure-fullschema-verify-20260906` (isolated Docker PostgreSQL).
- Database: `eva_operational_receipts_v2_20260912`; role: `supabase_admin`.
- Authority under test: `public.eva_whatsapp_receipt_record(uuid, text, text)` from `20260912164008_eva_campaign_provider_receipts.sql`.
- Synthetic-only pair: device `c4100000-0000-4000-8000-000000000001`, message `concurrency-pair-20260912`.

## Reproducible concurrent proof

Two independent `psql` sessions set only the transaction-local service role claim and called the record function for the same synthetic `(device_id, provider_message_id)` pair:

1. Session A called `delivered`, held its transaction for two seconds, then committed at `2026-09-12 16:57:42.977319+00`.
2. Session B began while A still held the row (`2026-09-12 16:57:41.022634+00`), called `read`, and committed at `2026-09-12 16:57:43.017551+00`.

Both calls returned `persisted: true`, `new_observation: true`, zero contemporary matches, and `pending: true`. The resulting authority row count for the exact pair was `1`; both `delivered_observed_at` and `read_observed_at` were non-null.

The duplicate proof subsequently called `delivered` and `read` again for that same pair. Both returned `new_observation: false`; the one row and both original observation timestamps remained unchanged.

## Non-mutation proof

Before and after the fixture, the isolated database contained zero `blast_campaigns`, `blast_contacts`, `blast_delivery_attempts`, and `agent_message_jobs`. The receipt function did not create or modify campaign, contact, attempt, dispatch, lease, or provider state.

The synthetic receipt, device, and user fixture were removed after verification. No reset, production connection, provider request, migration edit, or product SQL change occurred.
