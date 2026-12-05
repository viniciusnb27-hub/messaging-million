import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import path from "node:path";

// This verifier deliberately refuses a convenient developer database.  A
// caller must supply a pre-existing, isolated PostgreSQL fixture; it never
// creates containers, opens ports, mounts workspace files, calls a provider,
// or connects to Supabase.
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const docker = process.env.FINANCE_CLOSURE_DOCKER || "docker";
const container = process.env.FINANCE_CLOSURE_FIXTURE_DOCKER;
const run = (args, input) =>
  new Promise((resolve, reject) => {
    const child = spawn(docker, args, {
      stdio: [input === undefined ? "ignore" : "pipe", "pipe", "pipe"],
    });
    let out = "";
    let err = "";
    child.stdout.on("data", (part) => (out += part));
    child.stderr.on("data", (part) => (err += part));
    child.on("error", reject);
    if (input !== undefined) child.stdin.end(input);
    child.on("close", (code) =>
      code === 0 ? resolve(out.trim()) : reject(new Error(`docker exit ${code}: ${err}`)),
    );
  });

const migration = await readFile(
  path.join(root, "supabase/migrations/20260906161626_eva_closure_asaas_financial_integrity.sql"),
  "utf8",
);
// The migration is transaction-wrapped for Supabase. The fixture owns its
// transaction so that all bootstrap objects and test rows are rolled back.
const migrationBody = migration.replace(/^\s*begin;\s*/i, "").replace(/\s*commit;\s*$/i, "");
const managementSource = await readFile(
  path.join(root, "supabase/migrations/20260808160806_eva_v11_management_posting_final.sql"),
  "utf8",
);
const realReceivablePosting = managementSource.match(
  /create or replace function private\.eva_finance_post_receivable\(p_payment_id uuid\)[\s\S]*?\n\$\$;/,
)?.[0];
assert.ok(realReceivablePosting, "real management receivable posting is required");
const [commissionAuthority, franchiseAuthority] = await Promise.all([
  readFile(
    path.join(root, "supabase/migrations/20260808160915_eva_v11_sales_commission_engine.sql"),
    "utf8",
  ),
  readFile(
    path.join(root, "supabase/migrations/20260809201500_eva_finance_v11_p1_hardening.sql"),
    "utf8",
  ),
]);
const [unifiedSource, receiptSource] = await Promise.all([
  readFile(
    path.join(root, "supabase/migrations/20260809193000_eva_finance_v11_unified_core.sql"),
    "utf8",
  ),
  readFile(
    path.join(root, "supabase/migrations/20260809213000_eva_finance_v11_p1_receipt_integrity.sql"),
    "utf8",
  ),
]);
function realFunction(source, name) {
  const start = source.indexOf(`create or replace function private.${name}(`);
  assert.ok(start >= 0, `real function missing: ${name}`);
  const rest = source.slice(start);
  const body = /\bas\s+(\$\w*\$)/i.exec(rest);
  assert.ok(body, `function body missing: ${name}`);
  const end = rest.indexOf(`${body[1]};`, body.index + body[0].length);
  assert.ok(end > 0, `function body not terminated: ${name}`);
  return rest.slice(0, end + body[1].length + 1);
}
const realDistributionFunctions = [
  ...[
    "eva_sales_seller_of_record",
    "eva_sales_first_available_receivable",
    "eva_sales_payment_sequence",
    "eva_sales_reverse_settlement_for_payment",
  ].map((name) => realFunction(commissionAuthority, name)),
  realFunction(unifiedSource, "eva_sales_ensure_pj_entitlement_for_payment"),
  realFunction(receiptSource, "eva_sales_pj_receipt_release_amount"),
  realFunction(receiptSource, "eva_sales_accrue_settlement_for_payment"),
  realFunction(unifiedSource, "eva_franchise_accrue_share_for_payment"),
  realFunction(franchiseAuthority, "eva_franchise_reverse_share_for_payment"),
  realFunction(franchiseAuthority, "eva_franchise_receivable_share_trigger"),
  realFunction(managementSource, "eva_finance_post_franchise_share"),
].join("\n");
for (const invariant of [
  "source_contract_id",
  "provider_fee_amount_cents",
  "tax_rate_bps",
  "amount_exceeds_installment_balance",
  "for update skip locked",
  "commercial_correlation_not_receivable",
  "eva_finance_reverse_asaas_payment",
])
  assert.match(migration, new RegExp(invariant), `missing closure invariant: ${invariant}`);
assert.match(
  commissionAuthority,
  /eva_sales_reverse_settlement_for_payment/,
  "commission reversal authority missing",
);
assert.match(
  franchiseAuthority,
  /eva_franchise_reverse_share_for_payment/,
  "franchise compensation authority missing",
);

if (!container) {
  console.log(
    JSON.stringify(
      {
        ok: true,
        mode: "static-contract",
        externalEffects: false,
        skipped:
          "Set FINANCE_CLOSURE_FIXTURE_DOCKER to an existing isolated PostgreSQL fixture for transactional execution.",
      },
      null,
      2,
    ),
  );
  process.exit(0);
}
const [inspection] = JSON.parse(await run(["inspect", container]));
assert.equal(inspection.State.Running, true, "fixture must be running");
assert.equal(inspection.HostConfig.NetworkMode, "none", "fixture must have no network");
assert.equal(inspection.HostConfig.Privileged, false, "fixture must not be privileged");
assert.equal(
  Object.keys(inspection.HostConfig.PortBindings || {}).length,
  0,
  "fixture must expose no ports",
);
assert.equal(
  (inspection.Mounts || []).some((mount) => mount.Type === "bind"),
  false,
  "fixture must have no bind mounts",
);

// The fixture is deliberately constructed inside the already-isolated server
// and is rolled back at the end. It models only the existing dependencies of
// this forward migration; no workspace files are mounted or copied into it.
const fixture = String.raw`
begin;
drop schema if exists public cascade; create schema public;
drop schema if exists private cascade; create schema private;
drop schema if exists auth cascade; create schema auth;
create extension if not exists pgcrypto;
create or replace function auth.role() returns text language sql stable as $$ select coalesce(current_setting('request.jwt.claim.role',true),'anon') $$;
create table public.eva_finance_customers(id uuid primary key, empresa_id uuid not null, source_lead_id uuid);
create table public.eva_finance_contracts(id uuid primary key, empresa_id uuid not null, customer_id uuid references public.eva_finance_customers(id), source_lead_id uuid, seller_user_id uuid, status text not null, cancelled_at timestamptz, gross_amount_cents bigint default 10000, commercial_snapshot jsonb default '{"remunerationKind":"pj_gross_revenue","rateBps":10000,"payoutCompetencies":3}');
create table public.eva_finance_installments(id uuid primary key, empresa_id uuid not null, contract_id uuid not null references public.eva_finance_contracts(id), amount_cents bigint not null, status text not null, external_charge_id text, updated_at timestamptz default now());
create table public.eva_products(id uuid primary key, status text not null);
create table public.crm_leads(id uuid primary key, empresa_id uuid not null);
create table public.eva_commands(id uuid primary key default gen_random_uuid(), empresa_id uuid, product_id uuid, command_type text, aggregate_type text, aggregate_id uuid, idempotency_key text, payload jsonb, status text, required_capability text, risk_class text, external_effect boolean, dry_run boolean, reason_code text, actor_user_id uuid);
create table public.eva_finance_payments(id uuid primary key default gen_random_uuid(), empresa_id uuid not null, installment_id uuid not null references public.eva_finance_installments(id), provider text not null, provider_payment_id text not null, status text not null, amount_cents bigint not null, paid_at timestamptz, raw_event_id text, reversed_at timestamptz, reversal_reason text, updated_at timestamptz default now(), unique(empresa_id,provider,provider_payment_id));
create table public.eva_finance_receivables(id uuid primary key default gen_random_uuid(), empresa_id uuid not null, payment_id uuid not null unique references public.eva_finance_payments(id), source_contract_id uuid, gross_amount_cents bigint not null, tax_amount_cents bigint not null, net_amount_cents bigint not null, status text not null, available_at timestamptz, created_at timestamptz default now(), reversed_at timestamptz, reversal_reason text, updated_at timestamptz default now());
create table public.eva_finance_settings(empresa_id uuid primary key, tax_rate_bps integer not null);
create table public.eva_clinic_entitlements(id uuid primary key default gen_random_uuid(), empresa_id uuid not null, product_id uuid not null, client_id uuid not null, entitlement_type text not null, status text not null, remaining_uses integer not null, valid_until timestamptz, source_ref text not null, metadata jsonb not null default '{}'::jsonb, updated_at timestamptz default now(), unique(empresa_id,source_ref));
create table private.eva_clinic_received_entitlements(entitlement_id uuid primary key references public.eva_clinic_entitlements(id), payment_id uuid not null, inbox_id uuid not null);
create table public.eva_event_ledger(id uuid primary key default gen_random_uuid(), empresa_id uuid not null, product_id uuid, aggregate_type text not null, aggregate_id uuid not null, event_type text not null, reason_code text not null, payload jsonb not null);
create table private.eva_finance_management_entries(id uuid primary key default gen_random_uuid(), empresa_id uuid not null,event_key text not null,line_key text not null,entry_date date not null,competence_month date not null,account_code text not null,direction text not null,amount_cents bigint not null,ledger_scope text not null,business_unit_id uuid,customer_id uuid,contract_id uuid,seller_user_id uuid,source_entity_type text not null,source_entity_id uuid not null,trust_level text not null,metadata jsonb default '{}'::jsonb,unique(empresa_id,event_key,line_key));
create or replace function private.eva_management_business_unit_for_contract(uuid) returns uuid language sql stable as $$ select '00000000-0000-0000-0000-000000000030'::uuid $$;
create function private.eva_v11_runtime_gate_enabled(uuid,text) returns boolean language sql stable as $$ select coalesce(current_setting('fixture.gates',true),'on')<>'off' $$;
create table public.eva_finance_sales_allocations(id uuid primary key default gen_random_uuid(),contract_id uuid,beneficiary_user_id uuid,active boolean,beneficiary_role text,created_at timestamptz default now());
create table private.eva_sales_commission_entitlements(id uuid primary key default gen_random_uuid(),empresa_id uuid,seller_user_id uuid,period_month date,plan_id uuid,plan_version integer,production_cents bigint,excess_cents bigint,multiplier_bps integer,entitlement_cents bigint,settlement_receivable_count integer,status text,snapshot jsonb,created_at timestamptz default now(),contract_id uuid,source_first_payment_id uuid,first_payment_at timestamptz,contract_production_cents bigint,contract_excess_cents bigint,production_sequence integer);
create table private.eva_sales_commission_settlements(id uuid primary key default gen_random_uuid(),entitlement_id uuid references private.eva_sales_commission_entitlements(id),payment_id uuid,sequence_number smallint,amount_cents bigint,status text,created_at timestamptz default now(),reversed_at timestamptz,reversal_reason text,unique(entitlement_id,payment_id),unique(entitlement_id,sequence_number));
create table private.eva_sales_commission_adjustments(id uuid primary key default gen_random_uuid(),empresa_id uuid,seller_user_id uuid,entitlement_id uuid,settlement_id uuid,amount_cents bigint,adjustment_type text,reason text,status text,unique(settlement_id,adjustment_type));
create table private.eva_business_units(id uuid primary key,empresa_id uuid,active boolean,unit_type text,external_share_bps integer);
create table private.eva_franchise_customer_assignments(id uuid primary key default gen_random_uuid(),empresa_id uuid,business_unit_id uuid,customer_id uuid,contract_id uuid,assigned_at timestamptz default now(),active boolean);
create table private.eva_franchise_share_entries(id uuid primary key default gen_random_uuid(),empresa_id uuid,business_unit_id uuid,payment_id uuid,gross_received_cents bigint,tax_cents bigint,eligible_base_cents bigint,share_bps integer,share_cents bigint,status text,created_at timestamptz default now(),unique(business_unit_id,payment_id));
create table private.eva_franchise_monthly_closings(id uuid primary key default gen_random_uuid(),empresa_id uuid,business_unit_id uuid,period_month date,status text);
create table private.eva_franchise_share_adjustments(id uuid primary key default gen_random_uuid(),empresa_id uuid,business_unit_id uuid,share_entry_id uuid,payment_id uuid,amount_cents bigint,adjustment_type text,reason text,status text,unique(share_entry_id,adjustment_type));
create table private.fixture_finance_audits(id uuid primary key default gen_random_uuid(),event text,before_data jsonb,after_data jsonb);
create function private.eva_finance_audit(uuid,text,text,uuid,text,jsonb,jsonb) returns uuid language plpgsql as $$ declare v_id uuid; begin insert into private.fixture_finance_audits(event,before_data,after_data) values($2,$6,$7) returning id into v_id; return v_id; end $$;
create table private.eva_finance_asaas_payment_correlations(id uuid primary key default gen_random_uuid(), empresa_id uuid not null, account_ref text not null, provider_payment_id text not null, external_reference text, installment_id uuid not null, product_id uuid not null, beneficiary_client_id uuid not null, entitlement_type text not null, remaining_uses integer not null, valid_until timestamptz, unique(empresa_id,account_ref,provider_payment_id));
create table private.eva_finance_asaas_event_inbox(id uuid primary key default gen_random_uuid(), empresa_id uuid not null, account_ref text not null, event_id text not null, normalized_event jsonb not null, status text not null, received_at timestamptz default now(), processing_attempts integer not null default 0, processed_at timestamptz, hold_reason text);
create unique index fixture_inbox_event_uq on private.eva_finance_asaas_event_inbox(account_ref,event_id);
create unique index eva_finance_asaas_processed_payment_uq on private.eva_finance_asaas_event_inbox(empresa_id,(normalized_event->>'paymentId')) where status='PROCESSED';
alter table private.eva_finance_asaas_payment_correlations add unique(installment_id);
create or replace function private.eva_is_member(uuid,uuid) returns boolean language sql stable as $$ select true $$;
create or replace function private.eva_has_capability(uuid,text,uuid) returns boolean language sql stable as $$ select true $$;
create or replace function private.eva_has_capability(p_empresa uuid,p_actor uuid,p_capability text) returns boolean language sql stable as $$ select p_actor='00000000-0000-0000-0000-000000000005'::uuid $$;
${realDistributionFunctions}
${migrationBody}
${realReceivablePosting}
create trigger trg_eva_finance_management_receivable after insert or update on public.eva_finance_receivables for each row execute function private.eva_finance_management_receivable_trigger();
create trigger trg_eva_sales_receivable_commission after insert or update on public.eva_finance_receivables for each row execute function private.eva_sales_receivable_commission_trigger();
create trigger trg_eva_franchise_receivable_share after insert or update on public.eva_finance_receivables for each row execute function private.eva_franchise_receivable_share_trigger();
create function private.fixture_inbox(p_event text,p_account text default 'acct-1',p_patch jsonb default '{}'::jsonb) returns uuid language plpgsql as $$ declare v_id uuid; begin
 insert into private.eva_finance_asaas_event_inbox(empresa_id,account_ref,event_id,normalized_event,status) values ('00000000-0000-0000-0000-000000000010',p_account,p_event,'{"category":"RECEIVED","eventType":"PAYMENT_RECEIVED","paymentStatus":"RECEIVED","paymentId":"pay-1","externalReference":"ref-1","grossAmountCents":"10000","netAmountCents":"9500","paymentDate":"2026-09-06"}'::jsonb || p_patch,'PENDING_PROCESSING') returning id into v_id; return v_id;
end $$;
create function private.fixture_assert_held(p_event text,p_reason text) returns void language plpgsql as $$ declare r jsonb; begin
 r:=public.eva_finance_asaas_payment_inbox_process(10);
 if r->>'processed'<>'0' or not exists(select 1 from private.eva_finance_asaas_event_inbox where event_id=p_event and status='HELD' and hold_reason=p_reason) then raise exception 'expected hold % for %: %',p_reason,p_event,r; end if;
end $$;
select set_config('request.jwt.claim.role','service_role',false);
insert into public.eva_finance_customers values('00000000-0000-0000-0000-000000000006','00000000-0000-0000-0000-000000000010','00000000-0000-0000-0000-000000000004');
insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,seller_user_id,status,cancelled_at) values('00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000010','00000000-0000-0000-0000-000000000006',null,'00000000-0000-0000-0000-000000000005','active',null);
insert into private.eva_business_units values('00000000-0000-0000-0000-000000000030','00000000-0000-0000-0000-000000000010',true,'franchise_external',3000);
insert into private.eva_franchise_customer_assignments(empresa_id,business_unit_id,customer_id,contract_id,active) values('00000000-0000-0000-0000-000000000010','00000000-0000-0000-0000-000000000030','00000000-0000-0000-0000-000000000006','00000000-0000-0000-0000-000000000001',true);
insert into public.eva_finance_installments(id,empresa_id,contract_id,amount_cents,status,external_charge_id) values('00000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000010','00000000-0000-0000-0000-000000000001',10000,'pending','pay-1');
insert into public.eva_products values('00000000-0000-0000-0000-000000000003','active');
insert into public.crm_leads values('00000000-0000-0000-0000-000000000004','00000000-0000-0000-0000-000000000010');
insert into public.eva_finance_settings values('00000000-0000-0000-0000-000000000010',1000);
select public.eva_finance_register_asaas_payment_correlation('00000000-0000-0000-0000-000000000010'::uuid,'acct-1','pay-1','00000000-0000-0000-0000-000000000001'::uuid,'00000000-0000-0000-0000-000000000002'::uuid,'00000000-0000-0000-0000-000000000003'::uuid,'00000000-0000-0000-0000-000000000004'::uuid,'consultation',10000::bigint,'ref-1',1,null::timestamptz,'idem-1','fixture','00000000-0000-0000-0000-000000000005'::uuid);
do $$ begin perform public.eva_finance_register_asaas_payment_correlation('00000000-0000-0000-0000-000000000010'::uuid,'a','x','00000000-0000-0000-0000-000000000001'::uuid,'00000000-0000-0000-0000-000000000002'::uuid,'00000000-0000-0000-0000-000000000003'::uuid,'00000000-0000-0000-0000-000000000004'::uuid,'x',1::bigint,null::text,1::integer,null::timestamptz,'x','x','00000000-0000-0000-0000-000000000007'::uuid); raise exception 'actor without cap accepted'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.eva_finance_register_asaas_payment_correlation('00000000-0000-0000-0000-000000000010'::uuid,'acct-1','pay-1','00000000-0000-0000-0000-000000000001'::uuid,'00000000-0000-0000-0000-000000000002'::uuid,'00000000-0000-0000-0000-000000000003'::uuid,'00000000-0000-0000-0000-000000000009'::uuid,'consultation',10000::bigint,'ref-1',1::integer,null::timestamptz,'other-idem','fixture','00000000-0000-0000-0000-000000000005'::uuid); raise exception 'wrong beneficiary accepted'; exception when unique_violation then null; end $$;
insert into public.eva_finance_payments(empresa_id,installment_id,provider,provider_payment_id,status,amount_cents) values('00000000-0000-0000-0000-000000000010','00000000-0000-0000-0000-000000000002','manual','prior-partial','confirmed',1);
update public.eva_finance_installments set external_charge_id='pay-partial' where id='00000000-0000-0000-0000-000000000002';
do $$ begin perform public.eva_finance_register_asaas_payment_correlation('00000000-0000-0000-0000-000000000010','a','pay-partial','00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000003','00000000-0000-0000-0000-000000000004','x',10000,null,1,null,'x','x','00000000-0000-0000-0000-000000000005'); raise exception 'over-balance correlation accepted'; exception when invalid_parameter_value then null; end $$;
update public.eva_finance_installments set external_charge_id='pay-1' where id='00000000-0000-0000-0000-000000000002';
select private.fixture_inbox('evt-prior-partial');
select private.fixture_assert_held('evt-prior-partial','amount_exceeds_installment_balance');
delete from public.eva_finance_payments where provider_payment_id='prior-partial';
update public.eva_finance_contracts set status='cancelled' where id='00000000-0000-0000-0000-000000000001';
update public.eva_finance_installments set external_charge_id='pay-cancel';
do $$ begin perform public.eva_finance_register_asaas_payment_correlation('00000000-0000-0000-0000-000000000010','a','pay-cancel','00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000003','00000000-0000-0000-0000-000000000004','x',1::bigint,null,1,null::timestamptz,'x','x','00000000-0000-0000-0000-000000000005'); raise exception 'cancelled contract accepted'; exception when invalid_parameter_value then null; end $$;
update public.eva_finance_installments set external_charge_id='pay-1';
select private.fixture_inbox('evt-cancelled');
select private.fixture_assert_held('evt-cancelled','commercial_correlation_not_receivable');
update public.eva_finance_contracts set status='active' where id='00000000-0000-0000-0000-000000000001';
select private.fixture_inbox('evt-account-mismatch','other-account');
select private.fixture_assert_held('evt-account-mismatch','canonical_correlation_missing_or_mismatched');
select private.fixture_inbox('evt-net-missing','acct-1','{"netAmountCents":null}');
select private.fixture_assert_held('evt-net-missing','tax_policy_or_provider_net_missing');
update private.eva_finance_asaas_payment_correlations set expected_amount_cents=5000;
select private.fixture_inbox('evt-underpaid','acct-1','{"grossAmountCents":"5000","netAmountCents":"4500"}');
select private.fixture_assert_held('evt-underpaid','partial_receipt_requires_reconciliation');
update private.eva_finance_asaas_payment_correlations set expected_amount_cents=10000;
-- SUCCESS_RECEIPT_START: the same prepared database is reused for the two-connection race below.
insert into private.eva_finance_asaas_event_inbox(empresa_id,account_ref,event_id,normalized_event,status) values ('00000000-0000-0000-0000-000000000010','acct-1','evt-1','{"category":"RECEIVED","eventType":"PAYMENT_RECEIVED","paymentStatus":"RECEIVED","paymentId":"pay-1","externalReference":"ref-1","grossAmountCents":"10000","netAmountCents":"9500","paymentDate":"2026-09-06"}','PENDING_PROCESSING');
do $$ declare result jsonb; begin result:=public.eva_finance_asaas_payment_inbox_process(10); if result->>'processed'<>'1' then raise exception 'receipt not processed: %',result; end if; end $$;
do $$ declare gross bigint; tax bigint; fee bigint; net bigint; begin select gross_amount_cents,tax_amount_cents,provider_fee_amount_cents,net_amount_cents into gross,tax,fee,net from public.eva_finance_receivables; if gross<>10000 or tax<>1000 or fee<>500 or net<>8500 then raise exception 'fee/tax integrity failed: %,%,%,%',gross,tax,fee,net; end if; end $$;
do $$ begin if not exists(select 1 from private.eva_finance_management_entries where account_code='5.03' and direction='debit' and amount_cents=500 and line_key='provider_fee') then raise exception 'provider fee ledger entry missing'; end if; end $$;
do $$ begin
 if not exists(select 1 from private.eva_sales_commission_settlements where amount_cents=3333 and status='earned') then raise exception 'real PJ receipt proportional commission missing'; end if;
 if not exists(select 1 from private.eva_franchise_share_entries where eligible_base_cents=8500 and tax_cents=1000 and share_cents=2550 and status='accrued') then raise exception 'real franchise share did not deduct provider fee separately from tax'; end if;
end $$;
select private.fixture_inbox('evt-duplicate-receipt');
select private.fixture_assert_held('evt-duplicate-receipt','payment_already_processed');
do $$ declare result jsonb; begin
 result:=public.eva_finance_register_asaas_payment_correlation('00000000-0000-0000-0000-000000000010'::uuid,'acct-1','pay-1','00000000-0000-0000-0000-000000000001'::uuid,'00000000-0000-0000-0000-000000000002'::uuid,'00000000-0000-0000-0000-000000000003'::uuid,'00000000-0000-0000-0000-000000000004'::uuid,'consultation',10000::bigint,'ref-1',1,null::timestamptz,'idem-1','fixture','00000000-0000-0000-0000-000000000005'::uuid);
 if result->>'replayed'<>'true' or (select count(*) from public.eva_finance_payments)<>1 or (select count(*) from public.eva_clinic_entitlements)<>1 then raise exception 'paid replay duplicated authority'; end if;
end $$;
select private.fixture_inbox('evt-refund-wrong-account','other-account','{"category":"REVIEW_REQUIRED","eventType":"PAYMENT_REFUNDED","paymentStatus":"REFUNDED"}');
select private.fixture_assert_held('evt-refund-wrong-account','refund_requires_verified_full_receipt');
insert into private.eva_franchise_monthly_closings(empresa_id,business_unit_id,period_month,status) values('00000000-0000-0000-0000-000000000010','00000000-0000-0000-0000-000000000030','2026-09-01','closed');
select set_config('fixture.gates','off',false);
insert into private.eva_finance_asaas_event_inbox(empresa_id,account_ref,event_id,normalized_event,status) values ('00000000-0000-0000-0000-000000000010','acct-1','evt-2','{"category":"REVIEW_REQUIRED","eventType":"PAYMENT_REFUNDED","paymentStatus":"REFUNDED","paymentId":"pay-1","grossAmountCents":"10000"}','PENDING_PROCESSING');
do $$ declare result jsonb; begin result:=public.eva_finance_asaas_payment_inbox_process(10); if result->>'processed'<>'1' then raise exception 'reversal not processed: %',result; end if; end $$;
do $$ begin if (select status from public.eva_finance_payments limit 1)<>'refunded' or (select status from public.eva_finance_receivables limit 1)<>'reversed' or (select status from public.eva_clinic_entitlements limit 1)<>'SUSPENDED' then raise exception 'compensating reversal failed'; end if; end $$;
do $$ declare result jsonb; begin result:=public.eva_finance_asaas_payment_inbox_process(10); if result->>'claimed'<>'0' then raise exception 'refund replay must be idempotent: %',result; end if; end $$;
select private.fixture_inbox('evt-refund-replay','acct-1','{"category":"REVIEW_REQUIRED","eventType":"PAYMENT_REFUNDED","paymentStatus":"REFUNDED"}');
do $$ declare result jsonb; begin result:=public.eva_finance_asaas_payment_inbox_process(10); if result->>'processed'<>'1' or (select count(*) from public.eva_event_ledger where event_type='finance.asaas_payment.reversed')<>1 then raise exception 'duplicate refund changed ledger: %',result; end if; end $$;
do $$ begin if (select count(*) from private.eva_finance_management_entries where account_code='5.03' and line_key='provider_fee')<>1 then raise exception 'fee must not auto-reverse without PAYMENT_FEE_REVERSAL'; end if; end $$;
do $$ begin
  if (select count(*) from private.eva_finance_management_entries)<>11 then raise exception 'expected real gross/tax/commission/franchise postings plus reversals and retained provider fee'; end if;
  if (select sum(case when direction='credit' then amount_cents else -amount_cents end) from private.eva_finance_management_entries where account_code in ('1.01','2.01'))<>0 then raise exception 'gross/tax reversal not balanced'; end if;
  if not exists(select 1 from private.eva_sales_commission_settlements where status='reversed') or not exists(select 1 from private.eva_sales_commission_adjustments where amount_cents=-3333 and status='open') then raise exception 'real commission reversal missing while gate paused'; end if;
  if not exists(select 1 from private.eva_franchise_share_entries where status='reversed') or not exists(select 1 from private.eva_franchise_share_adjustments where amount_cents=-2550 and status='open') then raise exception 'real franchise reversal/post-close adjustment missing'; end if;
end $$;
rollback;
`;
await run(
  [
    "exec",
    "-i",
    container,
    "psql",
    "-X",
    "-v",
    "ON_ERROR_STOP=1",
    "-U",
    "postgres",
    "-d",
    "postgres",
  ],
  fixture,
);
// A separate disposable database makes the SKIP LOCKED test real: two psql
// connections process two inbox events for the same payment concurrently.
// It is never the caller's database and is removed after verification.
const raceDatabase = `finance_closure_race_${process.pid}`;
const psqlRace = (sql) =>
  run(
    [
      "exec",
      "-i",
      container,
      "psql",
      "-X",
      "-v",
      "ON_ERROR_STOP=1",
      "-U",
      "postgres",
      "-d",
      raceDatabase,
    ],
    sql,
  );
await run(["exec", container, "createdb", "-U", "postgres", raceDatabase]);
try {
  const setup = fixture.slice(0, fixture.indexOf("-- SUCCESS_RECEIPT_START"));
  assert.ok(setup.length > 1000, "race must use the full isolated bootstrap");
  await psqlRace(`${setup}
    select private.fixture_inbox('race-a');
    select private.fixture_inbox('race-b');
    create function private.fixture_delay_receipt() returns trigger language plpgsql as $$ begin perform pg_sleep(0.25); return new; end $$;
    create trigger fixture_delay_receipt before insert on public.eva_finance_receivables for each row execute function private.fixture_delay_receipt();
    commit;`);
  const claim =
    "select set_config('request.jwt.claim.role','service_role',false); select public.eva_finance_asaas_payment_inbox_process(1);";
  await Promise.all([psqlRace(claim), psqlRace(claim)]);
  await psqlRace(`do $$ begin
    if (select count(*) from public.eva_finance_payments)<>1 or (select count(*) from public.eva_finance_receivables)<>1 or (select count(*) from public.eva_clinic_entitlements)<>1 then raise exception 'concurrent receipt duplicated payment, receivable or entitlement'; end if;
    if (select count(*) from private.eva_finance_asaas_event_inbox where event_id in ('race-a','race-b') and status='PROCESSED')<>1 or (select count(*) from private.eva_finance_asaas_event_inbox where event_id in ('race-a','race-b') and status='HELD')<>1 then raise exception 'concurrent inbox decisions not exactly one processed/one held'; end if;
  end $$;`);
} finally {
  await run(["exec", container, "dropdb", "-U", "postgres", raceDatabase]);
}
console.log(
  JSON.stringify(
    {
      ok: true,
      mode: "transactional-fixture",
      container,
      externalEffects: false,
      assertions: [
        "service-only correlation",
        "actor capability denial despite service JWT",
        "beneficiary conflict denial",
        "cancelled contract denied at producer and worker",
        "prior partial payment blocks double liquidation",
        "wrong account and missing provider net held",
        "correlation replay after paid and duplicate receipt",
        "two-connection receipt race: one payment and entitlement",
        "receipt tax/provider-fee separation",
        "real management, commission and franchise trigger integration",
        "PJ gross-based commission 3333 and fee-adjusted franchise share 2550",
        "post-close franchise clawback and commission reversal with accrual gates paused",
        "provider fee retained pending a separate verified fee reversal",
        "terminal refund compensating reversal",
        "wrong-account refund held and refund replay idempotent",
      ],
      limits: [
        "Minimal schema, not all production RLS or migrations",
        "Membership/capability, runtime gate, business-unit selection and audit storage dependencies use explicit synthetic fixtures",
      ],
    },
    null,
    2,
  ),
);
