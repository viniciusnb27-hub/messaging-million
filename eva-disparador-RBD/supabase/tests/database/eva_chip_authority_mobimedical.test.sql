begin;

create extension if not exists pgtap with schema extensions;
select plan(15);

select has_column('public', 'chip_warmups', 'empresa_id', 'chip history is explicitly tenant-scoped');
select hasnt_column('public', 'chip_warmups', 'token', 'legacy browser-readable token column is removed');
select hasnt_column('public', 'chip_warmups', 'api_url', 'legacy browser-readable endpoint column is removed');
select hasnt_column('public', 'chip_warmups', 'device_id', 'read-only history does not activate a legacy device effect path');

select ok(
  exists (
    select 1 from pg_catalog.pg_constraint constraint_row
    where constraint_row.conrelid = 'public.chip_warmups'::regclass
      and constraint_row.conname = 'chip_warmups_empresa_id_fkey'
      and constraint_row.confrelid = 'public.crm_empresas'::regclass
  ),
  'chip tenant reference is constrained to CRM company authority'
);
select ok(
  has_column_privilege('authenticated', 'public.chip_warmups', 'id', 'select')
    and has_column_privilege('authenticated', 'public.chip_warmups', 'empresa_id', 'select')
    and has_column_privilege('authenticated', 'public.chip_warmups', 'status', 'select')
    and not has_table_privilege('authenticated', 'public.chip_warmups', 'insert')
    and not has_table_privilege('authenticated', 'public.chip_warmups', 'update')
    and not has_table_privilege('authenticated', 'public.chip_warmups', 'delete'),
  'authenticated browser role has read-only chip history access'
);
select ok(not has_table_privilege('anon', 'public.chip_warmups', 'select'), 'anon cannot read chips');
select has_table('private', 'chip_warmup_credentials', 'private chip credential store remains canonical');
select ok(
  not has_table_privilege('authenticated', 'private.chip_warmup_credentials', 'select')
    and not has_table_privilege('anon', 'private.chip_warmup_credentials', 'select'),
  'browser roles cannot read chip credentials'
);

insert into auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
values
  ('c2300000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'chip-reader@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('c2300000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'chip-member@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;

insert into public.profiles (id, name, active)
values
  ('c2300000-0000-0000-0000-000000000001', 'Chip reader', true),
  ('c2300000-0000-0000-0000-000000000002', 'Chip member', true)
on conflict (id) do update set active = true;

insert into public.crm_empresas (id, name, slug, active)
values
  ('c2300000-0000-0000-0000-000000000101', 'Chip tenant A', 'chip-tenant-a', true),
  ('c2300000-0000-0000-0000-000000000102', 'Chip tenant B', 'chip-tenant-b', true)
on conflict (id) do update set active = true;

insert into public.crm_empresa_members (empresa_id, user_id, role, active)
values
  ('c2300000-0000-0000-0000-000000000101', 'c2300000-0000-0000-0000-000000000001', 'operator', true),
  ('c2300000-0000-0000-0000-000000000101', 'c2300000-0000-0000-0000-000000000002', 'operator', true)
on conflict (empresa_id, user_id) do update set active = true;

insert into private.eva_user_capability_overrides (empresa_id, user_id, capability, effect, reason)
values ('c2300000-0000-0000-0000-000000000101', 'c2300000-0000-0000-0000-000000000001', 'integrations.read', 'grant', 'pgtap governed chip read')
on conflict (empresa_id, user_id, capability) do update set effect = excluded.effect, reason = excluded.reason;

insert into public.chip_warmups (id, user_id, empresa_id, provider, instance_name, status)
values
  ('c2300000-0000-0000-0000-000000000201', 'c2300000-0000-0000-0000-000000000001', 'c2300000-0000-0000-0000-000000000101', 'uazapi', 'chip-a', 'connected'),
  ('c2300000-0000-0000-0000-000000000202', 'c2300000-0000-0000-0000-000000000002', 'c2300000-0000-0000-0000-000000000102', 'uazapi', 'chip-b', 'connected');

select set_config('request.jwt.claims', '{"sub":"c2300000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select is(
  (select count(*)::integer from public.chip_warmups),
  1,
  'integrations.read user sees exactly their tenant chip history'
);
select is(
  (select count(*)::integer from public.chip_warmups where empresa_id = 'c2300000-0000-0000-0000-000000000102'),
  0,
  'integrations.read user cannot read cross-tenant chip history'
);
reset role;

select set_config('request.jwt.claims', '{"sub":"c2300000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select is(
  (select count(*)::integer from public.chip_warmups where empresa_id = 'c2300000-0000-0000-0000-000000000101'),
  0,
  'tenant member without integrations.read cannot read chip history'
);
select throws_ok(
  $$ update public.chip_warmups set status = 'disconnected' where id = 'c2300000-0000-0000-0000-000000000201' $$,
  '42501',
  'permission denied for table chip_warmups',
  'browser client cannot mutate a chip record'
);
reset role;

select ok(
  exists (
    select 1 from pg_catalog.pg_policies policy_row
    where policy_row.schemaname = 'public'
      and policy_row.tablename = 'chip_warmups'
      and policy_row.policyname = 'eva_chip_warmups_integration_read'
      and policy_row.qual ilike '%integrations.read%'
  ),
  'read policy explicitly requires integrations.read'
);
select has_table('public', 'eva_event_ledger', 'chip reconciliation remains auditable in the Event Ledger');

select * from finish();
rollback;
