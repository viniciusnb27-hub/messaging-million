-- 20261023180000_eva_auditoria_banco_hardening: synthetic, rolled back, no provider effect.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- Seller with the chip of company A, and a portal patient (client) outside any company.
insert into auth.users(id, email) values
  ('18000000-0000-4000-8000-00000000000a', 'auditoria-seller@example.invalid'),
  ('18000000-0000-4000-8000-0000000000b1', 'auditoria-patient@example.invalid'),
  ('18000000-0000-4000-8000-0000000000c1', 'auditoria-owner@example.invalid');
insert into public.profiles(id, name, active) values
  ('18000000-0000-4000-8000-00000000000a', 'Vendedor', true),
  ('18000000-0000-4000-8000-0000000000b1', 'Paciente', true),
  ('18000000-0000-4000-8000-0000000000c1', 'Dono', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values
  ('18000000-0000-4000-8000-00000000000a', 'seller'::public.app_role),
  ('18000000-0000-4000-8000-0000000000b1', 'client'::public.app_role),
  ('18000000-0000-4000-8000-0000000000c1', 'c_level'::public.app_role);
insert into public.crm_empresas(id, name, slug, active) values
  ('28000000-0000-4000-8000-00000000000a', 'Auditoria A', 'auditoria-a', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('28000000-0000-4000-8000-00000000000a', '18000000-0000-4000-8000-00000000000a', 'seller', true);

set local session_replication_role = replica;
insert into public.devices(id, user_id, name, instance_name, phone_number, status, provider,
  api_url, api_token, admin_token, instance_token, evolution_api_url, evolution_api_key) values
  ('98000000-0000-4000-8000-000000000001', '18000000-0000-4000-8000-00000000000a', 'Chip auditoria',
   'auditoria-chip', '5541900000001', 'connected', 'uazapi',
   'https://provider.invalid', 'legacy-api', 'legacy-admin', 'legacy-instance',
   'https://evolution.invalid', 'legacy-evolution');
insert into public.device_empresa_assignments(device_id, empresa_id, assigned_by) values
  ('98000000-0000-4000-8000-000000000001', '28000000-0000-4000-8000-00000000000a', '18000000-0000-4000-8000-0000000000c1');
set local session_replication_role = origin;

-- ── A1. No browser role reads a provider credential of public.devices ─────────────────────
select extensions.ok(
  not exists (
    select 1
    from unnest(array['anon', 'authenticated']) as r(role_name)
    cross join unnest(array['api_url', 'api_token', 'admin_token', 'instance_token',
                            'evolution_api_url', 'evolution_api_key']) as c(column_name)
    where has_column_privilege(r.role_name, 'public.devices', c.column_name, 'SELECT')
       or has_column_privilege(r.role_name, 'public.devices', c.column_name, 'UPDATE')
       or has_column_privilege(r.role_name, 'public.devices', c.column_name, 'INSERT')
  ),
  'anon and authenticated have no select, insert or update on any device credential column'
);
select extensions.ok(
  not has_table_privilege('anon', 'public.devices', 'SELECT')
    and not has_table_privilege('authenticated', 'public.devices', 'SELECT'),
  'no table-wide select on public.devices (it would cover the credential columns)'
);
select extensions.ok(
  not has_table_privilege('authenticated', 'private.device_credentials', 'SELECT')
    and not has_table_privilege('anon', 'private.device_credentials', 'SELECT')
    and not has_function_privilege('authenticated', 'public.get_device_credentials_for_service(uuid)', 'EXECUTE')
    and not has_function_privilege('anon', 'public.get_device_credentials_for_service(uuid)', 'EXECUTE'),
  'the credential store and its resolver are service_role only'
);
select extensions.is(
  (
    select count(*)::integer
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and (has_function_privilege('authenticated', p.oid, 'EXECUTE')
           or has_function_privilege('anon', p.oid, 'EXECUTE'))
      and (p.prorettype in ('public.devices'::regtype, 'private.device_credentials'::regtype)
           or exists (
             select 1 from unnest(coalesce(p.proallargtypes, p.proargtypes::oid[])) as t(oid)
             where t.oid in ('public.devices'::regtype, 'private.device_credentials'::regtype)
           ))
  ),
  0,
  'no browser-callable function returns or takes a whole device or credential row'
);
select extensions.ok(
  not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'devices'
  ),
  'public.devices is not streamed by Realtime'
);

-- Chips screens (DevicesPage, Inbox, WizardStep1): status, name and number still load.
select set_config('request.jwt.claim.sub', '18000000-0000-4000-8000-00000000000a', true);
select set_config('request.jwt.claims', '{"sub":"18000000-0000-4000-8000-00000000000a","role":"authenticated"}', true);
set local role authenticated;

select extensions.results_eq(
  $$
    select name::text, phone_number::text, status::text
    from public.devices
    where id = '98000000-0000-4000-8000-000000000001'
  $$,
  $$ values ('Chip auditoria'::text, '5541900000001'::text, 'connected'::text) $$,
  'the seller with the chip reads its name, number and status'
);
select extensions.lives_ok(
  $$
    select id, name, provider, instance_name, phone_number, status, qr_code, pair_code,
      last_connected_at, provider_state, failure_streak, last_health_check_at,
      last_error_code, circuit_open_until, created_at
    from public.devices
  $$,
  'the DevicesPage projection still loads'
);
select extensions.throws_ok(
  $$ select api_token from public.devices where id = '98000000-0000-4000-8000-000000000001' $$,
  '42501', 'permission denied for table devices',
  'the seller cannot read the device api_token'
);
select extensions.throws_ok(
  $$ select instance_token, admin_token from public.devices $$,
  '42501', 'permission denied for table devices',
  'the seller cannot read instance or admin tokens'
);
select extensions.throws_ok(
  $$ select evolution_api_key from public.devices $$,
  '42501', 'permission denied for table devices',
  'the seller cannot read the legacy Evolution key'
);
select extensions.throws_ok(
  $$ select * from public.devices $$,
  '42501', 'permission denied for table devices',
  'select * of devices is denied, so no screen can pull the tokens by accident'
);

-- Portal patient: same denial, and no chip row at all.
reset role;
select set_config('request.jwt.claim.sub', '18000000-0000-4000-8000-0000000000b1', true);
select set_config('request.jwt.claims', '{"sub":"18000000-0000-4000-8000-0000000000b1","role":"authenticated"}', true);
set local role authenticated;

select extensions.throws_ok(
  $$ select api_token, instance_token from public.devices $$,
  '42501', 'permission denied for table devices',
  'a portal patient cannot read device tokens'
);
select extensions.is(
  (select count(*)::integer from public.devices),
  0,
  'a portal patient sees no chip'
);
reset role;

-- ── B4. Fixed search_path ──────────────────────────────────────────────────────────────────
select extensions.is(
  (
    select count(*)::integer
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where p.oid in (
        'private.eva_automind_error_code(text)'::regprocedure,
        'private.eva_warmup_ramp(integer, integer)'::regprocedure
      )
      and exists (select 1 from unnest(p.proconfig) as c(setting) where c.setting like 'search_path=%')
  ),
  2,
  'eva_automind_error_code and eva_warmup_ramp run with a fixed search_path'
);
select extensions.is(private.eva_automind_error_code(' Rate Limit-Hit '), 'rate_limit_hit',
  'eva_automind_error_code keeps its result');
select extensions.is(private.eva_warmup_ramp(9, 100), 40, 'eva_warmup_ramp keeps its result');
select extensions.ok(
  to_regprocedure('gestor_private.prevent_mutation()') is null
    or exists (
      select 1 from pg_proc p, unnest(p.proconfig) as c(setting)
      where p.oid = to_regprocedure('gestor_private.prevent_mutation()')
        and c.setting like 'search_path=%'
    ),
  'gestor_private.prevent_mutation runs with a fixed search_path'
);
select extensions.ok(
  (select public from storage.buckets where id = 'agent-media') is not false,
  'agent-media stays public: WhatsApp fetches the agent media by URL'
);

-- ── M1. The Academy login role expires ────────────────────────────────────────────────────
select extensions.ok(
  not exists (
    select 1 from pg_roles
    where rolname = 'academy_app' and rolcanlogin and rolvaliduntil is null
  ),
  'academy_app, when present, cannot log in without an expiry'
);

select * from extensions.finish();
rollback;
