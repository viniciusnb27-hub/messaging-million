-- 20261115730000: comissão semanal usa o vínculo do C-Level a partir do corte (semanas que começam em
-- 16/11/2026 ou depois); antes do corte e sem vínculo vale o tipo do perfil. Fixtures sintéticas.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select plan(17);

insert into auth.users(id, aud, role, email, created_at, updated_at) values
  ('cd000000-0000-4000-8000-000000000001', 'authenticated', 'authenticated', 'cd-u1@example.invalid', now(), now()),
  ('cd000000-0000-4000-8000-000000000002', 'authenticated', 'authenticated', 'cd-u2@example.invalid', now(), now()),
  ('cd000000-0000-4000-8000-000000000003', 'authenticated', 'authenticated', 'cd-u3@example.invalid', now(), now())
on conflict (id) do nothing;
set local session_replication_role = replica;
insert into public.crm_empresas(id, name, slug, active) values
  ('cd100000-0000-4000-8000-00000000000a', 'CD empresa A', 'cd-empresa-a', true);
insert into private.eva_user_employment_links(empresa_id, user_id, employment_type, started_at, updated_by) values
  ('cd100000-0000-4000-8000-00000000000a', 'cd000000-0000-4000-8000-000000000001', 'PJ', date '2026-01-01',
   'cd000000-0000-4000-8000-000000000001'),
  ('cd100000-0000-4000-8000-00000000000a', 'cd000000-0000-4000-8000-000000000002', 'MEI', date '2026-01-01',
   'cd000000-0000-4000-8000-000000000001');
set local session_replication_role = origin;

select is(private.eva_finance_employment_link_cutover(), date '2026-11-16',
  'data de corte do vínculo na comissão: 16/11/2026');

-- U1: perfil clt, vínculo PJ. U2: perfil pj, vínculo MEI. U3: perfil clt, sem vínculo.
select is(private.eva_finance_effective_employment_type('cd100000-0000-4000-8000-00000000000a',
    'cd000000-0000-4000-8000-000000000001', 'clt', date '2026-11-09'), 'CLT',
  'semana que começa antes do corte usa o perfil (mesmo com vínculo)');
select is(private.eva_finance_effective_employment_type('cd100000-0000-4000-8000-00000000000a',
    'cd000000-0000-4000-8000-000000000001', 'clt', date '2026-11-16'), 'PJ',
  'semana que começa no corte usa o vínculo');
select is(private.eva_finance_effective_employment_type('cd100000-0000-4000-8000-00000000000a',
    'cd000000-0000-4000-8000-000000000002', 'pj', date '2026-11-23'), 'MEI',
  'semana depois do corte usa o vínculo');
select is(private.eva_finance_effective_employment_type('cd100000-0000-4000-8000-00000000000a',
    'cd000000-0000-4000-8000-000000000003', 'clt', date '2026-11-23'), 'CLT',
  'depois do corte, sem vínculo marcado, cai no perfil');
select is(private.eva_finance_effective_employment_type('cd100000-0000-4000-8000-00000000000a',
    'cd000000-0000-4000-8000-000000000003', 'clt', date '2026-11-02'), 'CLT',
  'antes do corte, sem vínculo, usa o perfil');
select is(private.eva_finance_effective_employment_type('cd100000-0000-4000-8000-00000000000a',
    'cd000000-0000-4000-8000-000000000003', 'pj_home_office', date '2026-11-23'), 'PJ_HOME_OFFICE',
  'perfil legado PJ_HOME_OFFICE sem vínculo passa como está (o fechamento mapeia para PJ)');

select ok(
  position('upper(profile.employment_type)' in pg_get_functiondef(
    'private.eva_finance_weekly_commission_snapshot(uuid,uuid,date,date,jsonb)'::regprocedure))=0
  and position('eva_finance_effective_employment_type(profile.empresa_id,profile.seller_user_id,profile.employment_type,p_week_start)'
    in pg_get_functiondef('private.eva_finance_weekly_commission_snapshot(uuid,uuid,date,date,jsonb)'::regprocedure))>0
  and position('eva_finance_payment_is_contract_fine' in pg_get_functiondef(
    'private.eva_finance_weekly_commission_snapshot(uuid,uuid,date,date,jsonb)'::regprocedure))>0,
  'snapshot lê o tipo pelo helper e mantém o ajuste da multa de cancelamento');
select ok(not exists (
    select 1 from unnest(array['anon', 'authenticated', 'service_role']) r(role_name),
         unnest(array['private.eva_finance_effective_employment_type(uuid,uuid,text,date)',
                      'private.eva_finance_employment_link_cutover()']) f(sig)
     where has_function_privilege(r.role_name, f.sig, 'EXECUTE')),
  'helper e corte sem EXECUTE para os papéis da API');
select lives_ok($$ select private.eva_finance_weekly_commission_snapshot(
    'cd100000-0000-4000-8000-00000000000a', null, date '2026-11-16', date '2026-11-22', '[]'::jsonb) $$,
  'snapshot corrigido executa para semana depois do corte');
select is((private.eva_finance_weekly_commission_snapshot(
    'cd100000-0000-4000-8000-00000000000a', null, date '2026-11-09', date '2026-11-15', '[]'::jsonb)
    ->> 'receiptCount')::int, 0, 'snapshot de semana antes do corte executa e não acha recebimentos');

-- ── Vínculo que começa no futuro ─────────────────────────────────────────────────────────
insert into auth.users(id, aud, role, email, created_at, updated_at) values
  ('cd000000-0000-4000-8000-000000000004', 'authenticated', 'authenticated', 'cd-u4@example.invalid', now(), now())
on conflict (id) do nothing;
set local session_replication_role = replica;
insert into private.eva_user_employment_links(empresa_id, user_id, employment_type, started_at, updated_by) values
  ('cd100000-0000-4000-8000-00000000000a', 'cd000000-0000-4000-8000-000000000004', 'PJ', date '2026-12-30',
   'cd000000-0000-4000-8000-000000000001');
set local session_replication_role = origin;
select is(private.eva_finance_effective_employment_type('cd100000-0000-4000-8000-00000000000a',
    'cd000000-0000-4000-8000-000000000004', 'clt', date '2026-11-23'), 'CLT',
  'vínculo que começa no futuro não vale antes da hora');
select is(private.eva_finance_effective_employment_type('cd100000-0000-4000-8000-00000000000a',
    'cd000000-0000-4000-8000-000000000004', 'clt', date '2026-12-28'), 'PJ',
  'semana em que o vínculo começa (início até o domingo) já usa o vínculo');

-- ── Ponta a ponta: recebimento real, perfil clt e vínculo PJ ─────────────────────────────
-- Antes do corte a semana comissiona como CLT (10%); depois do corte como PJ (20%).
insert into auth.users(id, aud, role, created_at, updated_at) values
  ('cd000000-0000-4000-8000-000000000009', 'authenticated', 'authenticated', now(), now())
on conflict (id) do nothing;
insert into public.profiles(id, name, active) values ('cd000000-0000-4000-8000-000000000009', 'Vendedora E2E', true)
 on conflict (id) do update set active = true;
insert into public.crm_empresas(id, name, slug, active)
 values ('cd200000-0000-4000-8000-000000000001', 'CD comissao e2e', 'cd-comissao-e2e', true);
insert into public.eva_finance_settings(empresa_id, gateway_provider, gateway_mode, tax_rate_bps)
 values ('cd200000-0000-4000-8000-000000000001', 'asaas', 'live', 0)
 on conflict (empresa_id) do update set tax_rate_bps = 0;
insert into public.eva_products(code, name, status, sales_enabled, billing_enabled)
 values ('MOBIMEDICAL', 'MobiMedical', 'active', true, true) on conflict (code) do update set status = 'active';
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, document, legacy_source, legacy_id)
 values ('cd300000-0000-4000-8000-000000000001', 'cd200000-0000-4000-8000-000000000001', 'company',
  'E2E Ltda', '11222333000181', 'cd-fixture', 'company');
select set_config('request.jwt.claim.role', 'service_role', true);
insert into public.eva_product_catalog(product_key, name) values ('mobimedical', 'MobiMedical') on conflict do nothing;
insert into public.eva_finance_offers(id, empresa_id, product_key, name, billing_interval, amount_cents, active,
  legacy_source, legacy_id, sale_product_id)
 values ('cd400000-0000-4000-8000-000000000001', 'cd200000-0000-4000-8000-000000000001', 'mobimedical',
  'E2E monthly', 'monthly', 10000, true, 'cd-fixture', 'monthly',
  (select id from public.eva_products where code = 'MOBIMEDICAL'));
select set_config('request.jwt.claim.role', '', true);
insert into private.eva_business_units(id, empresa_id, code, name, unit_type)
 values ('cd800000-0000-4000-8000-000000000001', 'cd200000-0000-4000-8000-000000000001', 'e2e', 'E2E BU', 'corporate_owned');
insert into private.eva_sales_seller_profiles(empresa_id, seller_user_id, business_unit_id, employment_type, active)
 values ('cd200000-0000-4000-8000-000000000001', 'cd000000-0000-4000-8000-000000000009',
  'cd800000-0000-4000-8000-000000000001', 'clt', true);
insert into private.eva_user_employment_links(empresa_id, user_id, employment_type, started_at, updated_by)
 values ('cd200000-0000-4000-8000-000000000001', 'cd000000-0000-4000-8000-000000000009', 'PJ', date '2026-01-01',
  'cd000000-0000-4000-8000-000000000001');
insert into private.eva_finance_weekly_compensation_versions(id, empresa_id, business_unit_id, employment_type,
  version, effective_from, source_reference, reason) values
 ('cd900000-0000-4000-8000-000000000001', 'cd200000-0000-4000-8000-000000000001',
  'cd800000-0000-4000-8000-000000000001', 'CLT', 1, date '2026-01-01', 'synthetic', 'e2e clt 10%'),
 ('cd900000-0000-4000-8000-000000000002', 'cd200000-0000-4000-8000-000000000001',
  'cd800000-0000-4000-8000-000000000001', 'PJ', 1, date '2026-01-01', 'synthetic', 'e2e pj 20%');
insert into private.eva_finance_weekly_compensation_tiers(plan_version_id, tier_number, lower_bound_cents, rate_bps) values
 ('cd900000-0000-4000-8000-000000000001', 1, 0, 1000),
 ('cd900000-0000-4000-8000-000000000002', 1, 0, 2000);
insert into public.eva_finance_contracts(id, empresa_id, customer_id, offer_id, contract_number, status,
  gross_amount_cents, seller_user_id, legacy_source, legacy_id)
 values ('cd500000-0000-4000-8000-000000000001', 'cd200000-0000-4000-8000-000000000001',
  'cd300000-0000-4000-8000-000000000001', 'cd400000-0000-4000-8000-000000000001', 'cd-fixture-1', 'active',
  10000, 'cd000000-0000-4000-8000-000000000009', 'cd-fixture', 'contract:1');
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents,
  status, legacy_source, legacy_id) values
 ('cd600000-0000-4000-8000-000000000001', 'cd200000-0000-4000-8000-000000000001', 'cd500000-0000-4000-8000-000000000001',
  1, date '2026-11-10', 10000, 'paid', 'cd-fixture', 'plan:1'),
 ('cd600000-0000-4000-8000-000000000002', 'cd200000-0000-4000-8000-000000000001', 'cd500000-0000-4000-8000-000000000001',
  2, date '2026-11-18', 10000, 'paid', 'cd-fixture', 'plan:2');
insert into public.eva_finance_payments(id, empresa_id, installment_id, provider, provider_payment_id, status,
  amount_cents, paid_at) values
 ('cd700000-0000-4000-8000-000000000001', 'cd200000-0000-4000-8000-000000000001', 'cd600000-0000-4000-8000-000000000001',
  'asaas', 'cd-fixture-pay-1', 'confirmed', 10000, timestamptz '2026-11-10 12:00+00'),
 ('cd700000-0000-4000-8000-000000000002', 'cd200000-0000-4000-8000-000000000001', 'cd600000-0000-4000-8000-000000000002',
  'asaas', 'cd-fixture-pay-2', 'confirmed', 10000, timestamptz '2026-11-18 12:00+00');
insert into public.eva_finance_receivables(empresa_id, payment_id, source_contract_id, gross_amount_cents,
  tax_amount_cents, provider_fee_amount_cents, net_amount_cents, status, available_at) values
 ('cd200000-0000-4000-8000-000000000001', 'cd700000-0000-4000-8000-000000000001', 'cd500000-0000-4000-8000-000000000001',
  10000, 0, 0, 10000, 'available', timestamptz '2026-11-10 12:00+00'),
 ('cd200000-0000-4000-8000-000000000001', 'cd700000-0000-4000-8000-000000000002', 'cd500000-0000-4000-8000-000000000001',
  10000, 0, 0, 10000, 'available', timestamptz '2026-11-18 12:00+00');

select is((private.eva_finance_weekly_commission_snapshot('cd200000-0000-4000-8000-000000000001', null,
    date '2026-11-09', date '2026-11-15', '[]'::jsonb) -> 'items' -> 0) ->> 'employmentType', 'CLT',
  'ponta a ponta: semana antes do corte comissiona como CLT (perfil)');
select is((private.eva_finance_weekly_commission_snapshot('cd200000-0000-4000-8000-000000000001', null,
    date '2026-11-09', date '2026-11-15', '[]'::jsonb) -> 'items' -> 0) ->> 'commissionCents', '1000',
  'ponta a ponta: 10% de R$ 100,00 na semana antes do corte');
select is((private.eva_finance_weekly_commission_snapshot('cd200000-0000-4000-8000-000000000001', null,
    date '2026-11-16', date '2026-11-22', '[]'::jsonb) -> 'items' -> 0) ->> 'employmentType', 'PJ',
  'ponta a ponta: semana depois do corte comissiona como PJ (vínculo)');
select is((private.eva_finance_weekly_commission_snapshot('cd200000-0000-4000-8000-000000000001', null,
    date '2026-11-16', date '2026-11-22', '[]'::jsonb) -> 'items' -> 0) ->> 'commissionCents', '2000',
  'ponta a ponta: 20% de R$ 100,00 na semana depois do corte');

select * from finish();
rollback;
