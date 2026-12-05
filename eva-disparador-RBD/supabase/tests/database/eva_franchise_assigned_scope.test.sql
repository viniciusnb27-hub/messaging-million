begin;

create extension if not exists pgtap with schema extensions;
select plan(21);

-- Two units in one tenant make an IDOR regression visible: the caller is the
-- franchise owner of A and has no relationship with B.
insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values (
  'a1700000-0000-0000-0000-000000000001',
  '00000000-0000-0000-0000-000000000000',
  'authenticated', 'authenticated', 'franchise-scope-owner@example.test', 'not-used', now(),
  '{"provider":"email"}', '{}'::jsonb, now(), now()
) on conflict (id) do nothing;

insert into public.profiles (id, name, email, active)
values ('a1700000-0000-0000-0000-000000000001', 'Franchise Scope Owner', 'franchise-scope-owner@example.test', true)
on conflict (id) do update set active = true;

insert into public.crm_empresas (id, name, slug, active)
values ('a1700000-0000-0000-0000-000000000010', 'Franchise Scope Tenant', 'franchise-scope-tenant', true)
on conflict (id) do update set active = true;

insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active)
values ('a1700000-0000-0000-0000-000000000010', 'a1700000-0000-0000-0000-000000000001', 'operator', '{}'::jsonb, true)
on conflict (empresa_id, user_id) do update set active = true;

insert into public.user_roles (user_id, role)
values ('a1700000-0000-0000-0000-000000000001', 'franchise_manager')
on conflict do nothing;

insert into private.eva_user_capability_overrides (empresa_id, user_id, capability, effect, scope, reason)
values
  ('a1700000-0000-0000-0000-000000000010', 'a1700000-0000-0000-0000-000000000001', 'franchise.finance.own.manage', 'grant', '{}'::jsonb, 'pgTAP assigned-scope fixture')
on conflict (empresa_id, user_id, capability) do update set effect = excluded.effect, reason = excluded.reason;

insert into private.eva_business_units (
  id, empresa_id, code, name, unit_type, consolidation_mode, ownership_percent,
  external_share_bps, franchise_owner_user_id, active
) values
  ('a1700000-0000-0000-0000-000000000101', 'a1700000-0000-0000-0000-000000000010', 'scope-a', 'Scope A', 'franchise_external', 'management_only', 0, 3000, 'a1700000-0000-0000-0000-000000000001', true),
  ('a1700000-0000-0000-0000-000000000102', 'a1700000-0000-0000-0000-000000000010', 'scope-b', 'Scope B', 'franchise_external', 'management_only', 0, 3000, null, true)
on conflict (id) do update set franchise_owner_user_id = excluded.franchise_owner_user_id, active = true;

insert into private.eva_franchise_monthly_closings (
  id, empresa_id, business_unit_id, period_month, share_cents, status, calculated_at
) values (
  'a1700000-0000-0000-0000-000000000201',
  'a1700000-0000-0000-0000-000000000010',
  'a1700000-0000-0000-0000-000000000102',
  '2026-08-01', 10000, 'awaiting_invoice', now()
) on conflict (id) do update set share_cents = excluded.share_cents, status = excluded.status;

select has_function('private', 'eva_business_unit_has_assigned_scope', array['uuid','uuid','uuid'], 'assigned unit scope helper exists');
select has_function('private', 'eva_business_unit_can_access_scoped', array['uuid','uuid','uuid','text','text'], 'scoped unit authorization helper exists');
select ok(not has_function_privilege('authenticated', 'private.eva_business_unit_has_assigned_scope(uuid,uuid,uuid)', 'EXECUTE'), 'browser cannot execute assigned scope helper');
select ok(not has_function_privilege('authenticated', 'private.eva_business_unit_can_access_scoped(uuid,uuid,uuid,text,text)', 'EXECUTE'), 'browser cannot execute scoped authorization helper');

select set_config('request.jwt.claims', '{"sub":"a1700000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;

select lives_ok(
  $$select public.eva_unit_360('a1700000-0000-0000-0000-000000000010', 'a1700000-0000-0000-0000-000000000101')$$,
  'franchise owner can read own unit 360'
);
select throws_ok(
  $$select public.eva_unit_360('a1700000-0000-0000-0000-000000000010', 'a1700000-0000-0000-0000-000000000102')$$,
  '42501', 'Sem acesso a unidade', 'franchise owner cannot read another same-tenant unit 360'
);
select lives_ok(
  $$select public.eva_franchise_customers('a1700000-0000-0000-0000-000000000010', 'a1700000-0000-0000-0000-000000000101')$$,
  'franchise owner can read own customers'
);
select throws_ok(
  $$select public.eva_franchise_customers('a1700000-0000-0000-0000-000000000010', 'a1700000-0000-0000-0000-000000000102')$$,
  '42501', 'Sem acesso clientes da unidade', 'franchise owner cannot read another same-tenant customer list'
);
select lives_ok(
  $$select public.eva_management_dre_scoped('a1700000-0000-0000-0000-000000000010', '2026-08-01', '2026-08-31', 'a1700000-0000-0000-0000-000000000101', 'unit_internal')$$,
  'franchise owner can read own internal DRE'
);
select throws_ok(
  $$select public.eva_management_dre_scoped('a1700000-0000-0000-0000-000000000010', '2026-08-01', '2026-08-31', 'a1700000-0000-0000-0000-000000000102', 'unit_internal')$$,
  '42501', 'Sem acesso ao DRE interno da unidade', 'franchise owner cannot read another same-tenant internal DRE'
);
select lives_ok(
  $$select public.eva_franchise_finance_summary('a1700000-0000-0000-0000-000000000010', 'a1700000-0000-0000-0000-000000000101', '2026-08-01', '2026-08-31')$$,
  'franchise owner can read own finance summary'
);
select throws_ok(
  $$select public.eva_franchise_finance_summary('a1700000-0000-0000-0000-000000000010', 'a1700000-0000-0000-0000-000000000102', '2026-08-01', '2026-08-31')$$,
  '42501', 'Sem acesso a unidade', 'franchise owner cannot read another same-tenant finance summary'
);
select lives_ok(
  $$select public.eva_cash_forecast('a1700000-0000-0000-0000-000000000010', 30, 'a1700000-0000-0000-0000-000000000101')$$,
  'franchise BI capability can read own unit cash forecast'
);
select throws_ok(
  $$select public.eva_cash_forecast('a1700000-0000-0000-0000-000000000010', 30, 'a1700000-0000-0000-0000-000000000102')$$,
  '42501', 'Sem acesso fluxo de caixa', 'franchise BI capability cannot read another unit cash forecast'
);
select throws_ok(
  $$select public.eva_cash_forecast('a1700000-0000-0000-0000-000000000010', 30, null)$$,
  '42501', 'Sem acesso fluxo de caixa', 'franchise BI capability cannot use unscoped cash forecast'
);
select lives_ok(
  $$select public.eva_budget_vs_actual('a1700000-0000-0000-0000-000000000010', '2026-08-01', 'a1700000-0000-0000-0000-000000000101')$$,
  'franchise BI capability can read own unit budget'
);
select throws_ok(
  $$select public.eva_budget_vs_actual('a1700000-0000-0000-0000-000000000010', '2026-08-01', 'a1700000-0000-0000-0000-000000000102')$$,
  '42501', 'Sem acesso orcamento', 'franchise BI capability cannot read another unit budget'
);
select lives_ok(
  $$select public.eva_franchise_bi_summary('a1700000-0000-0000-0000-000000000010', 'a1700000-0000-0000-0000-000000000101', '2026-08-01', '2026-08-31')$$,
  'franchise owner can read own BI summary without corporate cash or budget capabilities'
);
select throws_ok(
  $$select public.eva_franchise_bi_summary('a1700000-0000-0000-0000-000000000010', 'a1700000-0000-0000-0000-000000000102', '2026-08-01', '2026-08-31')$$,
  '42501', 'Sem acesso BI da unidade', 'franchise owner cannot read another same-tenant BI summary'
);
select throws_ok(
  $$select public.eva_franchise_submit_invoice('a1700000-0000-0000-0000-000000000010', 'a1700000-0000-0000-0000-000000000201', 'scope-b-invoice', null, 10000, 'negative authorization test')$$,
  '42501', 'Sem acesso a unidade', 'franchise owner cannot submit invoice for another unit closing'
);

-- The denial above must run as the browser role. Inspect the private audit
-- table only after returning to the test owner; authenticated intentionally
-- has no USAGE on the private schema.
reset role;
select is(
  (select count(*)::integer from private.eva_franchise_invoice_documents where closing_id = 'a1700000-0000-0000-0000-000000000201'),
  0,
  'rejected cross-unit invoice writes no document'
);

select * from finish();
rollback;
