begin;

create extension if not exists pgtap with schema extensions;
select plan(10);

insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values
  ('d7213000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'single-owner@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('d7213000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'second-clevel@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('d7213000-0000-0000-0000-000000000003', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'seller@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('d7213000-0000-0000-0000-000000000004', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'admin@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;

insert into public.profiles(id, name, email, active) values
  ('d7213000-0000-0000-0000-000000000001', 'Single Owner', 'single-owner@example.test', true),
  ('d7213000-0000-0000-0000-000000000002', 'Second C-Level', 'second-clevel@example.test', true),
  ('d7213000-0000-0000-0000-000000000003', 'Seller', 'seller@example.test', true),
  ('d7213000-0000-0000-0000-000000000004', 'Administrator', 'admin@example.test', true)
on conflict (id) do update set active = true;

insert into public.user_roles(user_id, role) values
  ('d7213000-0000-0000-0000-000000000001', 'c_level'),
  ('d7213000-0000-0000-0000-000000000002', 'c_level'),
  ('d7213000-0000-0000-0000-000000000003', 'seller'),
  ('d7213000-0000-0000-0000-000000000004', 'admin')
on conflict do nothing;

insert into public.crm_empresas(id, name, slug, active) values
  ('d7213000-0000-0000-0000-000000000010', 'Owner visible A', 'owner-visible-a', true),
  ('d7213000-0000-0000-0000-000000000011', 'Owner visible B', 'owner-visible-b', true),
  ('d7213000-0000-0000-0000-000000000012', 'Owner inactive', 'owner-inactive', false),
  ('d7213000-0000-0000-0000-000000000013', 'Seller only', 'seller-only', true)
on conflict (id) do update set active = excluded.active;

insert into public.crm_empresa_members(empresa_id, user_id, role, permissions, active) values
  ('d7213000-0000-0000-0000-000000000010', 'd7213000-0000-0000-0000-000000000002', 'admin', '{}'::jsonb, true),
  ('d7213000-0000-0000-0000-000000000013', 'd7213000-0000-0000-0000-000000000003', 'seller', '{}'::jsonb, true)
on conflict (empresa_id, user_id) do update set active = excluded.active;

insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'd7213000-0000-0000-0000-000000000001', true, 'd7213000-0000-0000-0000-000000000001', 'single EVA context fixture')
on conflict (singleton) do update set
  user_id = excluded.user_id,
  active = true,
  appointed_by = excluded.appointed_by,
  appointment_reason = excluded.appointment_reason,
  revoked_at = null,
  revoked_by = null,
  revocation_reason = null;

select set_config('request.jwt.claims', '{"sub":"d7213000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select results_eq(
  $$select id from public.eva_list_available_empresas() where id::text like 'd7213000-%' order by id$$,
  $$values ('d7213000-0000-0000-0000-000000000010'::uuid), ('d7213000-0000-0000-0000-000000000011'::uuid), ('d7213000-0000-0000-0000-000000000013'::uuid)$$,
  'audited owner discovers active units without per-unit membership'
);
reset role;

select ok(private.eva_can_access_single_eva_context('d7213000-0000-0000-0000-000000000010', 'd7213000-0000-0000-0000-000000000001'), 'owner can access an active unit');
select ok(not private.eva_can_access_single_eva_context('d7213000-0000-0000-0000-000000000012', 'd7213000-0000-0000-0000-000000000001'), 'owner cannot access inactive unit');
select ok(private.eva_has_capability('d7213000-0000-0000-0000-000000000011'::uuid, 'finance.management.read'::text, 'd7213000-0000-0000-0000-000000000001'::uuid), 'owner capability remains bound to an active company ID');

select set_config('request.jwt.claims', '{"sub":"d7213000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select results_eq(
  $$select id from public.eva_list_available_empresas() where id::text like 'd7213000-%' order by id$$,
  $$values ('d7213000-0000-0000-0000-000000000010'::uuid)$$,
  'another C-Level retains only its active membership'
);
reset role;

select ok(not private.eva_can_access_single_eva_context('d7213000-0000-0000-0000-000000000011', 'd7213000-0000-0000-0000-000000000002'), 'non-owner C-Level cannot cross into an unassigned unit');

select set_config('request.jwt.claims', '{"sub":"d7213000-0000-0000-0000-000000000003","role":"authenticated"}', true);
set local role authenticated;
select results_eq(
  $$select id from public.eva_list_available_empresas() where id::text like 'd7213000-%' order by id$$,
  $$values ('d7213000-0000-0000-0000-000000000013'::uuid)$$,
  'seller remains limited to its active membership'
);
reset role;

select set_config('request.jwt.claims', '{"sub":"d7213000-0000-0000-0000-000000000004","role":"authenticated"}', true);
select ok(
  private.crm_has_empresa_access('d7213000-0000-0000-0000-000000000011'),
  'existing administrator semantics remain available to legacy callers'
);
select ok(
  not private.eva_can_access_single_eva_context('d7213000-0000-0000-0000-000000000011', 'd7213000-0000-0000-0000-000000000003'),
  'seller cannot use the owner context helper outside membership'
);
select ok(
  not has_function_privilege('anon', 'public.eva_list_available_empresas()', 'EXECUTE'),
  'anonymous callers cannot enumerate companies'
);

select * from finish();
rollback;
