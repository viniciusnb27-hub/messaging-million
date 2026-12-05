# Commercial attribution scope — local verification receipt

Task: `EVA_COMMERCIAL_SCOPE_20260905`. Base: `ae38e97017e0a6a437a603d1c7dca9c1c4abbc1d`. Capsule: `6cf350a758495b56371e6f2ed4791991976b3ba3a061bfa92898c71d9d0f8549`. Authority hash and capsule/base validation passed in LAB; superior Business OS gate passed. Root integrated the migration; Terra implemented the initial pgTAP fixture; Astra independently investigated and reviewed the candidate. No production or provider effects.

## Completed certification of the previous checkpoint

[CI 33980957891](https://github.com/yattatecnologia-stack/eva-disparador/actions/runs/33980957891) completed successfully at the exact base SHA. This closes the previously failing fast-uri high-severity audit gate. It does not certify this new SQL candidate or demonstrate production activation. Staging was disabled.

## Boundary and implementation

Finding `csf_24f92bdd9f2bef714c431c81`: company membership plus `sales.pipeline.manage` allowed a seller to mutate another seller's commercial attribution via `eva_crm_set_commercial_authority`. The direct Command Bus could also materialize or overwrite corresponding operational records without checking the current portfolio.

The forward migration adds a private, row-locking scope assertion: current assigned seller with existing membership/capability, or canonical C-Level owner with company membership. Existing trusted service-role Command Bus behavior is preserved; the specialized RPC still requires an authenticated actor. Supervisor team-read authority does not become commercial write authority.

The assertion is enforced in the specialized RPC, before commercial command replay, on the stored replay target, and at the typed operational-record write boundary. Conflicting payload/aggregate/customer identifiers are rejected. A narrowly conditioned CRM trigger prevents direct legacy admin UPDATE of the commercial fields from bypassing that same authority; unrelated admin CRM edits remain available.

Independent review found two additional routes, both addressed in this candidate:

- A pre-existing PARTNER record could occupy the lead UUID and retain its old type during commercial UPSERT. The executor now checks the commercial record type atomically in its conflict-update predicate. It does not globally redesign other command types.
- Legacy admin DML could update the three commercial fields without the RPC. The new column-change trigger closes this UPDATE path. Ordinary admin contact-name changes have a positive control.

The original migrations, global capabilities, supervisor read model, command signature, CRM identity and external-effect gates are unchanged. No existing records are rewritten or deleted by the migration. Historical wrongly typed records are rejected for future commercial mutation, not silently retyped.

## Verification and reproducibility

- PostgreSQL 17 isolated container `eva-commercial-scope-20260905`, network `none`, no published ports or host bind mounts; only schema was copied from the existing local Lead Vault database. No client rows, credentials or runtime configuration data were copied.
- The filtered schema restore initially failed on existing schemas/missing extensions; full schema restore required the image's `supabase_admin` role and two missing NOLOGIN role names. These were fixture setup failures, not a migration pass. Final restore completed with `ON_ERROR_STOP=1`, preserving grants; only `CREATE SCHEMA` statements were made idempotent.
- The source schema snapshot's migration history ended at `20260829194424`. The real seller/supervisor forward authority and original commercial migration were loaded locally; the canonical `BUSINESS_RULE` reason row was seeded from source. This is a focused real-schema test, not certification of every pending migration.
- `COMMERCIAL_SCOPE_DOCKER=<docker-path> node scripts/verify-commercial-scope-local.mjs`: PASS. The runner restores the old RPC/submit/executor and disables only the new guards **inside a rolled-back test transaction** for the baseline, then executes the candidate. **19 baseline assertion failures; 35/35 candidate assertions passed**. Baseline and candidate use the same final fixture and real auth/membership/capability functions, with authenticated-role calls. No mocks granting unconditional access.
- The pgTAP test lives in `supabase/tests/database/eva_commercial_authority_scope.test.sql`, so the existing complete database CI includes it. The standalone differential runner additionally requires the documented isolated fixture; it fails on any candidate TAP failure, not merely a successful psql exit.
- Controls cover cross-seller/unassigned/company mismatch, canonical owner and assigned seller, supervisor denial, direct Command Bus, alternate command overwrite, current-scope replay, borrowed replay key, wrong-type UUID collision, direct noncanonical admin commercial UPDATE and ordinary admin CRM update.
- `node --test tests/mobimedical-manifest-repair.test.mjs`: 19 PASS. Static release preflight: PASS, 116 migrations / 29 Edge Functions packaged, effects disabled.
- `vitest run tests/unit/commercial-authority-human-control-contract.test.ts --maxWorkers=2`: 3 PASS. Node syntax check and `git diff --check`: PASS.

## Remaining gates

New exact-SHA full CI and integrated migration/pgTAP certification are required. No full-schema release reset, remote migration, database advisor pass, authenticated browser journey or production deploy is claimed for this candidate. Concurrent portfolio transfer is protected by the row lock and tested after transfer, but a simultaneous two-session race was not executed in this wave. Existing generic command behavior outside commercial attribution and initial legacy CRM INSERT policy are not a platform-wide authorization audit.

The wider clinical identity/finite entitlement, dispatch, official plan/Academy/LSX inputs, complete financial reconciliation and governed release gates remain open as described in `eva-fast-uri-audit-receipt-20260905.md`. This patch does not mark the platform complete. Campaigns remain paused.
