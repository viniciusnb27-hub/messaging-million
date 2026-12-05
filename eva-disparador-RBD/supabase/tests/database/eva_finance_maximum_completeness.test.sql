begin;

create extension if not exists pgtap with schema extensions;

select plan(14);

insert into auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
values
  ('a1560000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'finance-maximum-clevel@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('a1560000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'finance-maximum-outsider@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;

insert into public.profiles (id, name, email, active)
values
  ('a1560000-0000-0000-0000-000000000001', 'Finance Maximum C-Level', 'finance-maximum-clevel@example.test', true),
  ('a1560000-0000-0000-0000-000000000002', 'Finance Maximum Outsider', 'finance-maximum-outsider@example.test', true)
on conflict (id) do update set active = true;

insert into public.crm_empresas (id, name, slug, active)
values
  ('a1560000-0000-0000-0000-000000000101', 'Yatta Consolidada', 'yatta-consolidada-proof', true),
  ('a1560000-0000-0000-0000-000000000102', 'MobiMedical Proof', 'mobimedical-proof', true),
  ('a1560000-0000-0000-0000-000000000103', 'Freemobi Proof', 'freemobi-proof', true),
  ('a1560000-0000-0000-0000-000000000104', 'Unidade Produto Proof', 'unidade-produto-proof', true)
on conflict (id) do update set active = true;

insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active)
values
  ('a1560000-0000-0000-0000-000000000101', 'a1560000-0000-0000-0000-000000000001', 'admin', '{}'::jsonb, true),
  ('a1560000-0000-0000-0000-000000000102', 'a1560000-0000-0000-0000-000000000001', 'admin', '{}'::jsonb, true),
  ('a1560000-0000-0000-0000-000000000103', 'a1560000-0000-0000-0000-000000000001', 'admin', '{}'::jsonb, true),
  ('a1560000-0000-0000-0000-000000000104', 'a1560000-0000-0000-0000-000000000001', 'admin', '{}'::jsonb, true),
  ('a1560000-0000-0000-0000-000000000102', 'a1560000-0000-0000-0000-000000000002', 'operator', '{}'::jsonb, true)
on conflict (empresa_id, user_id) do update set active = true;

insert into public.user_roles (user_id, role)
values ('a1560000-0000-0000-0000-000000000001', 'c_level')
on conflict do nothing;

insert into private.eva_user_capability_overrides (empresa_id, user_id, capability, effect, reason)
values
  ('a1560000-0000-0000-0000-000000000101', 'a1560000-0000-0000-0000-000000000001', 'finance.management.manage', 'grant', 'isolated Finance Maximum Completeness proof fixture')
on conflict (empresa_id, user_id, capability) do update set effect = excluded.effect, reason = excluded.reason;

insert into private.eva_business_units (id, empresa_id, code, name, unit_type, consolidation_mode, active)
values
  ('a1560000-0000-0000-0000-000000000201', 'a1560000-0000-0000-0000-000000000101', 'YATTA-CONSOLIDATED', 'Yatta consolidado', 'corporate_owned', 'full', true),
  ('a1560000-0000-0000-0000-000000000202', 'a1560000-0000-0000-0000-000000000102', 'MOBIMEDICAL', 'MobiMedical', 'corporate_owned', 'full', true),
  ('a1560000-0000-0000-0000-000000000203', 'a1560000-0000-0000-0000-000000000103', 'FREEMOBI', 'Freemobi', 'corporate_owned', 'management_only', true),
  ('a1560000-0000-0000-0000-000000000204', 'a1560000-0000-0000-0000-000000000104', 'SUPPORTED-UNIT', 'Unidade de produto suportada', 'project', 'full', true)
on conflict (id) do update set active = true;

select is((select external_effect from public.eva_command_catalog where command_type = 'finance.accounting-bridge.upsert'), false, '[HIGH_RISK:finance_posting_real_off] accounting bridge is internal only');
select is((select record_type from public.eva_command_catalog where command_type = 'finance.accounting-bridge.upsert'), 'ACCOUNTING_BRIDGE', 'accounting bridge uses the governed record type');
select is((select required_capability from public.eva_command_catalog where command_type = 'finance.accounting-bridge.upsert'), 'finance.management.manage', 'accounting bridge requires finance management capability');
select is((select count(*) from private.eva_business_units where id in ('a1560000-0000-0000-0000-000000000201','a1560000-0000-0000-0000-000000000202','a1560000-0000-0000-0000-000000000203','a1560000-0000-0000-0000-000000000204') and active)::integer, 4, 'all four corporate scopes are represented by active company-scoped units');
select is((select count(distinct empresa_id) from private.eva_business_units where id in ('a1560000-0000-0000-0000-000000000201','a1560000-0000-0000-0000-000000000202','a1560000-0000-0000-0000-000000000203','a1560000-0000-0000-0000-000000000204'))::integer, 4, 'four scopes retain distinct company contexts');
select is((select count(*) from private.eva_business_units where id = 'a1560000-0000-0000-0000-000000000203' and consolidation_mode = 'management_only')::integer, 1, 'Freemobi retains its explicit management consolidation mode');

select set_config('request.jwt.claims', '{"sub":"a1560000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select is(
  (public.eva_command_submit('a1560000-0000-0000-0000-000000000101', 'finance.accounting-bridge.upsert', 'finance.accounting-bridge', 'a1560000-0000-0000-0000-000000000301', null, '{"title":"Fiscal accounting bridge proof"}'::jsonb, 'USER_REQUEST', 'finance-maximum-bridge', false) ->> 'externalEffects')::boolean,
  false,
  '[HIGH_RISK:finance_posting_real_off] C-Level executes the accounting bridge through the Command Bus without external effects'
);
reset role;

select is((select count(*) from public.eva_operational_records where id = 'a1560000-0000-0000-0000-000000000301' and empresa_id = 'a1560000-0000-0000-0000-000000000101' and record_type = 'ACCOUNTING_BRIDGE')::integer, 1, 'accounting bridge persists only as a governed operational record');
select is((select count(*) from public.eva_event_ledger where empresa_id = 'a1560000-0000-0000-0000-000000000101' and event_type = 'finance.accounting-bridge.upsert.executed')::integer, 1, '[HIGH_RISK:financial_unknown_reserve_and_reconcile_no_blind_retry] accounting bridge emits an internal audit event');
select ok(not exists(select 1 from information_schema.tables where table_schema = 'public' and table_name in ('eva_finance_ledger','eva_parallel_ledger','eva_second_ledger')), '[HIGH_RISK:finance_v11_single_ledger] accounting bridge creates no second finance ledger');

select set_config('request.jwt.claims', '{"sub":"a1560000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.eva_command_submit('a1560000-0000-0000-0000-000000000101', 'finance.accounting-bridge.upsert', 'finance.accounting-bridge', 'a1560000-0000-0000-0000-000000000302', null, '{"title":"Denied cross-company bridge"}'::jsonb, 'USER_REQUEST', 'finance-maximum-denied', false)$$,
  '42501',
  'Missing EVA capability: finance.management.manage',
  'member of another company cannot execute an accounting bridge command'
);
reset role;

select is((select count(*) from public.eva_operational_records where id = 'a1560000-0000-0000-0000-000000000302')::integer, 0, 'denied cross-company command creates no bridge record');
select ok(not has_table_privilege('authenticated', 'public.eva_operational_records', 'INSERT'), 'browser role cannot bypass the Command Bus for accounting records');
select ok(not has_table_privilege('authenticated', 'private.eva_business_units', 'SELECT'), 'browser role cannot read private consolidation units directly');

select * from finish();
rollback;
