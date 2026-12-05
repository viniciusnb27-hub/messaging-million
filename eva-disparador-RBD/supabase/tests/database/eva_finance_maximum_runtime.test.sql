begin;

create extension if not exists pgtap with schema extensions;

select plan(14);

insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values (
  'a1566000-0000-0000-0000-000000000001',
  '00000000-0000-0000-0000-000000000000',
  'authenticated', 'authenticated', 'finance-maximum-runtime@example.test', 'not-used', now(),
  '{"provider":"email"}', '{}'::jsonb, now(), now()
) on conflict (id) do nothing;

insert into public.profiles (id, name, email, active)
values (
  'a1566000-0000-0000-0000-000000000001',
  'Finance Maximum Runtime C-Level', 'finance-maximum-runtime@example.test', true
) on conflict (id) do update set active = true;

insert into public.crm_empresas (id, name, slug, active)
values
  ('a1566000-0000-0000-0000-000000000101', 'Finance Maximum Runtime A', 'finance-maximum-runtime-a', true),
  ('a1566000-0000-0000-0000-000000000102', 'Finance Maximum Runtime B', 'finance-maximum-runtime-b', true)
on conflict (id) do update set active = true;

insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active)
values
  ('a1566000-0000-0000-0000-000000000101', 'a1566000-0000-0000-0000-000000000001', 'admin', '{}'::jsonb, true),
  ('a1566000-0000-0000-0000-000000000102', 'a1566000-0000-0000-0000-000000000001', 'admin', '{}'::jsonb, true)
on conflict (empresa_id, user_id) do update set active = true;

insert into public.user_roles (user_id, role)
values ('a1566000-0000-0000-0000-000000000001', 'c_level')
on conflict do nothing;

insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (
  true,
  'a1566000-0000-0000-0000-000000000001',
  true,
  'a1566000-0000-0000-0000-000000000001',
  'isolated finance maximum runtime fixture owner'
)
on conflict (singleton) do update set
  user_id = excluded.user_id,
  active = true,
  appointed_by = excluded.appointed_by,
  appointment_reason = excluded.appointment_reason;

insert into private.eva_user_capability_overrides (
  empresa_id, user_id, capability, effect, scope, reason
) values
  ('a1566000-0000-0000-0000-000000000101', 'a1566000-0000-0000-0000-000000000001', 'finance.management.manage', 'grant', '{}'::jsonb, 'Finance Maximum runtime pgTAP proof'),
  ('a1566000-0000-0000-0000-000000000102', 'a1566000-0000-0000-0000-000000000001', 'finance.management.manage', 'grant', '{}'::jsonb, 'Finance Maximum runtime pgTAP proof'),
  ('a1566000-0000-0000-0000-000000000101', 'a1566000-0000-0000-0000-000000000001', 'finance.cash.read', 'grant', '{}'::jsonb, 'Finance Maximum runtime pgTAP proof'),
  ('a1566000-0000-0000-0000-000000000101', 'a1566000-0000-0000-0000-000000000001', 'finance.closing.manage', 'grant', '{}'::jsonb, 'Finance Maximum runtime pgTAP proof')
on conflict (empresa_id, user_id, capability) do update
  set effect = excluded.effect, scope = excluded.scope, reason = excluded.reason;

select ok(
  not has_table_privilege('authenticated', 'public.eva_finance_period_controls', 'UPDATE'),
  'browser cannot change a governed finance period directly'
);
select ok(
  not has_table_privilege('authenticated', 'public.eva_intercompany_controls', 'INSERT'),
  'browser cannot create an intercompany control directly'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"a1566000-0000-0000-0000-000000000001","role":"authenticated"}', true
);
set local role authenticated;

select is(
  (
    public.eva_command_submit(
      'a1566000-0000-0000-0000-000000000101', 'finance.treasury-control.upsert',
      'finance.treasury-control', 'a1566000-0000-0000-0000-000000000201', null,
      '{"title":"Liquidity and runway review"}'::jsonb, 'FINANCE_CONTROL',
      'finance-maximum-treasury', false
    ) ->> 'externalEffects'
  )::boolean,
  false,
  'treasury control executes internally through the Command Bus without a money effect'
);
select is(
  (select record_type from public.eva_operational_records where id = 'a1566000-0000-0000-0000-000000000201'),
  'TREASURY_CONTROL',
  'treasury control persists as a governed operational record rather than a payment'
);

select is(
  (
    public.eva_command_submit(
      'a1566000-0000-0000-0000-000000000101', 'finance.supplier.upsert',
      'finance.supplier', 'a1566000-0000-0000-0000-000000000202', null,
      '{"title":"Supplier commitment review"}'::jsonb, 'FINANCE_CONTROL',
      'finance-maximum-supplier', false
    ) ->> 'externalEffects'
  )::boolean,
  false,
  'supplier commitment can be prepared internally without payment execution'
);
select is(
  (select record_type from public.eva_operational_records where id = 'a1566000-0000-0000-0000-000000000202'),
  'SUPPLIER',
  'supplier preparation becomes a governed operational record'
);

select is(
  (
    public.eva_command_submit(
      'a1566000-0000-0000-0000-000000000101', 'finance.asset.upsert',
      'finance.asset', 'a1566000-0000-0000-0000-000000000203', null,
      '{"title":"CAPEX and depreciation control"}'::jsonb, 'FINANCE_CONTROL',
      'finance-maximum-asset', false
    ) ->> 'externalEffects'
  )::boolean,
  false,
  'asset and CAPEX control remains internal and does not create a money effect'
);
select is(
  (select record_type from public.eva_operational_records where id = 'a1566000-0000-0000-0000-000000000203'),
  'ASSET',
  'asset control persists through the governed record authority'
);

select is(
  (public.eva_finance_period_transition(
    'a1566000-0000-0000-0000-000000000101', date '2026-08-01', 'LOCKED',
    'Finance Maximum close control proof'
  ) ->> 'externalEffects')::boolean,
  false,
  'C-Level month close locks a period internally without settlement'
);
select is(
  (select status from public.eva_finance_period_controls
   where empresa_id = 'a1566000-0000-0000-0000-000000000101' and period_month = date '2026-08-01'),
  'LOCKED',
  'month close creates a governed lock state'
);
select is(
  ((public.eva_finance_period_transition(
    'a1566000-0000-0000-0000-000000000101', date '2026-08-01', 'REOPENED',
    'Finance Maximum governed reopen proof'
  ) -> 'period') ->> 'status'),
  'REOPENED',
  'month reopen remains a reasoned and auditable C-Level command'
);

select is(
  (public.eva_intercompany_pair_upsert(
    'a1566000-0000-0000-0000-000000000101', 'a1566000-0000-0000-0000-000000000102',
    date '2026-08-01', 'finance-maximum-intercompany-proof', 125000,
    'Bilateral internal reconciliation proof'
  ) ->> 'externalEffects')::boolean,
  false,
  'intercompany pairing creates bilateral internal controls without cash movement'
);
select is(
  (public.eva_intercompany_pair_reconcile(
    'a1566000-0000-0000-0000-000000000101',
    ((public.eva_intercompany_pair_upsert(
      'a1566000-0000-0000-0000-000000000101', 'a1566000-0000-0000-0000-000000000102',
      date '2026-08-01', 'finance-maximum-intercompany-proof', 125000,
      'Bilateral internal reconciliation proof'
    ) -> 'receivable') ->> 'id')::uuid,
    'Finance Maximum bilateral reconciliation proof'
  ) ->> 'status'),
  'RECONCILED',
  'intercompany reconciliation closes both sides without a settlement action'
);
reset role;

select is(
  (select count(*)::integer from public.eva_intercompany_controls
   where empresa_id in ('a1566000-0000-0000-0000-000000000101', 'a1566000-0000-0000-0000-000000000102')
     and source_reference = 'finance-maximum-intercompany-proof'
     and status = 'RECONCILED'),
  2,
  'the two-company reconciliation retains both governed sides'
);

select * from finish();
rollback;
