begin;

create extension if not exists pgtap with schema extensions;

select plan(12);

insert into auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
values (
  'f2300000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000000',
  'authenticated', 'authenticated', 'michael-reporting@example.test', 'not-used', now(),
  '{"provider":"email"}', '{}'::jsonb, now(), now()
) on conflict (id) do nothing;

insert into public.profiles (id, name, email, active)
values ('f2300000-0000-0000-0000-000000000001', 'Michael Reporting', 'michael-reporting@example.test', true)
on conflict (id) do update set active = true;

insert into public.crm_empresas (id, name, slug, active)
values
  ('f2300000-0000-0000-0000-000000000101', 'Reporting Tenant A', 'reporting-tenant-a', true),
  ('f2300000-0000-0000-0000-000000000102', 'Reporting Tenant B', 'reporting-tenant-b', true)
on conflict (id) do update set active = true;

insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active)
values ('f2300000-0000-0000-0000-000000000101', 'f2300000-0000-0000-0000-000000000001', 'operator', '{}'::jsonb, true)
on conflict (empresa_id, user_id) do update set active = true;

insert into private.eva_org_units (id, empresa_id, unit_type, code, name, active)
values ('f2300000-0000-0000-0000-000000000111', 'f2300000-0000-0000-0000-000000000101', 'department', 'MCC', 'Marketing', true)
on conflict (id) do update set active = true;

insert into private.eva_org_positions (id, empresa_id, unit_id, user_id, position_key, title, capability_template_key, active)
values ('f2300000-0000-0000-0000-000000000121', 'f2300000-0000-0000-0000-000000000101', 'f2300000-0000-0000-0000-000000000111', 'f2300000-0000-0000-0000-000000000001', 'mcc_manager', 'Marketing manager', 'mcc_manager_finance_reporting_readonly', true)
on conflict (id) do update set active = true, capability_template_key = excluded.capability_template_key;

insert into public.eva_finance_payables (id, empresa_id, description, due_date, amount_cents, status, legacy_source, legacy_id)
values
  ('f2300000-0000-0000-0000-000000000201', 'f2300000-0000-0000-0000-000000000101', 'Tenant A report', current_date, 100, 'pending', 'pgtap', 'reporting-a'),
  ('f2300000-0000-0000-0000-000000000202', 'f2300000-0000-0000-0000-000000000102', 'Tenant B report', current_date, 200, 'pending', 'pgtap', 'reporting-b')
on conflict (id) do nothing;

select ok(
  'finance.reporting.read' = any(private.eva_effective_capabilities('f2300000-0000-0000-0000-000000000101', 'f2300000-0000-0000-0000-000000000001')),
  'marketing reporting position receives only the dedicated financial reporting capability'
);
select ok(
  not ('finance.cash.read' = any(private.eva_effective_capabilities('f2300000-0000-0000-0000-000000000101', 'f2300000-0000-0000-0000-000000000001'))),
  'marketing reporting position does not inherit collision-prone cash read capability'
);
select ok(
  not exists (select 1 from public.eva_command_catalog where required_capability = 'finance.reporting.read'),
  'reporting capability never authorizes a Command Bus command'
);
select ok(
  not has_table_privilege('authenticated', 'public.eva_finance_payables', 'INSERT')
  and not has_table_privilege('authenticated', 'public.eva_finance_payables', 'UPDATE')
  and not has_table_privilege('authenticated', 'public.eva_finance_payables', 'DELETE'),
  'authenticated browser retains no direct payable mutation privilege'
);

select set_config('request.jwt.claims', '{"sub":"f2300000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;

select is(
  (select count(*)::integer from public.eva_finance_payables where empresa_id = 'f2300000-0000-0000-0000-000000000101'),
  1,
  'marketing manager can read Finance V11 data in the active company'
);
select is(
  (select count(*)::integer from public.eva_finance_payables where empresa_id = 'f2300000-0000-0000-0000-000000000102'),
  0,
  'marketing manager cannot read cross-tenant finance data'
);
select throws_ok(
  $$ select public.eva_command_submit('f2300000-0000-0000-0000-000000000101', 'finance.collection.upsert', 'finance.collection', gen_random_uuid(), null, '{}'::jsonb, 'TEST', 'mcc-reporting-collection', false) $$,
  '42501',
  'Missing EVA capability: finance.management.manage',
  'reporting persona cannot create collection controls through Command Bus'
);
select throws_ok(
  $$ select public.eva_command_submit('f2300000-0000-0000-0000-000000000101', 'finance.treasury-control.upsert', 'finance.treasury', gen_random_uuid(), null, '{}'::jsonb, 'TEST', 'mcc-reporting-treasury', false) $$,
  '42501',
  'Missing EVA capability: finance.management.manage',
  'reporting persona cannot create treasury controls through Command Bus'
);
select throws_ok(
  $$ select public.eva_command_submit('f2300000-0000-0000-0000-000000000101', 'finance.planning-note.upsert', 'finance.planning', gen_random_uuid(), null, '{}'::jsonb, 'TEST', 'mcc-reporting-planning', false) $$,
  '42501',
  'Missing EVA capability: finance.planning.manage',
  'reporting persona cannot create planning records through Command Bus'
);
select throws_ok(
  $$ update public.eva_finance_payables set description = 'denied' where id = 'f2300000-0000-0000-0000-000000000201' $$,
  '42501',
  'permission denied for table eva_finance_payables',
  'reporting persona cannot mutate Finance V11 tables directly'
);
reset role;

select ok(
  exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'eva_finance_payables' and policyname = 'finance_c_level_or_reporting_read'),
  'payables read policy is reporting-scoped while write policy remains separate'
);
select ok(
  exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'eva_finance_payables' and policyname = 'finance_c_level_write'),
  'payables write policy remains C-Level only'
);

select * from finish();
rollback;
