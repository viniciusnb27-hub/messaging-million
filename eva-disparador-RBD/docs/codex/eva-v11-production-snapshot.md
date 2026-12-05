# EVA V11 — Production reconciliation snapshot

Observed 2026-08-07. Read-only inventory only.

## Repository

- Authorized repo: `yattatecnologia-stack/eva-disparador`.
- Observed `main`: `0d77c0ba10ee7d275a746a639dda6209dd599191`.
- Repository source-of-truth document explicitly says production Supabase is ahead of main; remote migrations/functions must be reconciled, never pruned/reapplied by filename.

## Supabase

- Project: `cuzhggjtfamlhdvbzafj`.
- Latest observed remote migration: `20260805002451_erp_wallet_payout_governance`.
- Other recent remote-only/advanced migrations include Asaas receivables, finance gateway, external-effect controls, tenant hardening and operation-scoped reporting.

## V11 namespace availability

No observed production tables yet for the new V11 domains such as:

- `private.eva_org_units`
- `private.eva_org_positions`
- `private.eva_business_units`
- `private.eva_finance_management_entries`
- `private.eva_sales_compensation_plans`
- `private.eva_hr_employee_records`
- `private.eva_franchise_share_entries`
- `private.eva_kpi_definitions`
- `private.eva_legal_tenders`

This is useful: new V11 objects can be introduced without renaming an existing parallel subsystem, but DB-ORCH must still re-run the recheck query immediately before migration creation.

## Existing authorities to preserve

### CRM

`crm_leads` already owns:

- `assigned_seller_id`
- `lead_queue_id`
- `claimed_from_queue_id`
- `claimed_at`
- `routing_status`
- `routing_source`
- `routing_due_at`
- `source_campaign_id`
- `lifecycle_status`
- tenant `empresa_id`

V11 should EXTEND this row with sales-ready/SLA/credit-lock timestamps rather than create another lead table.

### Pipeline

`pipeline_stages` currently has `id`, `pipeline_id`, `name`, `position`, `color`, `empresa_id`; V11 stage semantics (`stage_kind`, `seller_visible`, `sales_ready`) are additive.

### Commercial team

`commercial_teams` already owns supervisor/manager/franchise linkage and must be preserved. Existing `Equipe Home Office MobiMedical` is active, Juliana is its supervisor, and it must be promoted into a business unit rather than duplicated. No current `franchise_user_id` was observed on that team.

### Finance

Existing production authorities include:

- `eva_finance_contracts`
- `eva_finance_payments`
- `eva_finance_receivables`
- `eva_finance_payables`
- `eva_finance_sales_allocations`
- `eva_finance_commission_rules`
- `eva_finance_franchise_programs`

Key useful existing facts:

- receivables already store gross, tax and net amounts plus reversal metadata;
- contracts already store seller, source lead, recurring billing/payment terms and cancellation/activation state;
- sales allocations already snapshot beneficiary, calculation basis, rate, payout installments and entitlement;
- payables are currently intentionally small and are the table V11 should extend with competence/center/unit/account dimensions.

## Access model

`user_roles` currently includes roles such as `admin`, `seller`, `supervisor`, `c_level`, `sales_manager`, `franchise_manager`.
`crm_empresa_members.permissions` is already used for operation-scoped permissions.
V11 must add organizational positions/capabilities without removing current admin grants until negative tests pass.

## MobiMedical initial organizational scope

MobiMedical tenant slug: `mobimedical-67043320000108`.

Observed active memberships:

- Ederson Junior — admin.
- Daniel Elias Ferreira — admin with financial governance permission.
- Michael Anderson Dias da Silva — admin with financial governance permission.
- Juliana Gonzaga de Oliveira Dias — operator with commercial-management permission.

Resolve all identities by current e-mail/slug in the seed candidate; do not hardcode generated UUIDs into real migrations.

## Holding observation

`Yatta Tecnologia` exists as a separate tenant, but Ederson's observed holding membership is inactive and Daniel/Michael were not observed as holding members. Therefore V11 initial corporate-management delivery stays anchored to MobiMedical instead of adding cross-tenant holding federation to the critical path.

A later group-level read model can aggregate multiple operations without changing the V11 business-unit model.

## Provider and worker observation

- PGMQ is available for installation.
- Existing `supabase/functions/_shared/whatsappProvider.ts` is reusable from Bun: it relies on web runtime primitives and only reads `Deno.env` optionally for timeout configuration.
- `blast-processor` currently owns suppression, device pool/health, message rendering, provider send, unknown-delivery handling and post-send persistence. V11 extraction map preserves these invariants.
- `process-message-worker` already uses `agent_message_jobs`; V11 can migrate AI compatibility-first to `eva_ai` while current `process-message` remains the domain authority during initial canary.

## Commission caution

Existing commission-rule basis points are legacy/current production configuration and must not be silently translated into the new entitlement model. V11 uses new versioned plans and 3-receivable settlement; historical allocations remain intact.

## Fast DB recommendation

Use four serialized migration slices:

1. Access / organization / feature flags / business-unit identity foundation + runtime scope + idempotent Mobi seed.
2. PGMQ + queue registry + secure queue API.
3. Finance + sales + HR + franchise + legal domain storage and additive extensions.
4. Commands + read models + KPI/BI + authorization tests.

Do not split each screen into its own migration.

Immediately before DB1, run `docs/codex/sql-candidates/v11_preflight_schema_contract.sql`. Any structural divergence stops materialization until reconciled.
