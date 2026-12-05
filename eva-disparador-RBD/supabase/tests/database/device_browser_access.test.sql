begin;

create extension if not exists pgtap with schema extensions;

select plan(5);

insert into public.devices (
  id,
  user_id,
  name,
  instance_name,
  status,
  provider_state,
  failure_streak,
  last_health_check_at,
  last_error_code,
  circuit_open_until
)
values (
  '90000000-0000-0000-0000-000000000001',
  '90000000-0000-0000-0000-000000000002',
  'Dispositivo de acesso do navegador',
  'browser-device',
  'connected',
  'open',
  0,
  now(),
  null,
  null
);

select set_config(
  'request.jwt.claims',
  '{"sub":"90000000-0000-0000-0000-000000000002","role":"authenticated"}',
  true
);
set local role authenticated;

select lives_ok(
  $$
    select
      id, name, provider, instance_name, phone_number, status, qr_code, pair_code,
      last_connected_at, provider_state, failure_streak, last_health_check_at,
      last_error_code, circuit_open_until, created_at
    from public.devices
    where id = '90000000-0000-0000-0000-000000000001'
  $$,
  'the browser can read the complete sanitized DevicesPage projection'
);

select throws_ok(
  $$
    select api_token
    from public.devices
    where id = '90000000-0000-0000-0000-000000000001'
  $$,
  '42501',
  'permission denied for table devices',
  'the browser cannot read a device credential'
);

select throws_ok(
  $$
    select evolution_api_url, evolution_api_key
    from public.devices
    where id = '90000000-0000-0000-0000-000000000001'
  $$,
  '42501',
  'permission denied for table devices',
  'the browser cannot read legacy provider credentials'
);

select ok(
  has_column_privilege('authenticated', 'public.devices', 'provider_state', 'select')
    and has_column_privilege('authenticated', 'public.devices', 'failure_streak', 'select')
    and has_column_privilege('authenticated', 'public.devices', 'last_health_check_at', 'select')
    and has_column_privilege('authenticated', 'public.devices', 'last_error_code', 'select')
    and has_column_privilege('authenticated', 'public.devices', 'circuit_open_until', 'select'),
  'authenticated has select privileges for every displayed health field'
);

select ok(
  not has_column_privilege('authenticated', 'public.devices', 'api_url', 'select')
    and not has_column_privilege('authenticated', 'public.devices', 'api_token', 'select')
    and not has_column_privilege('authenticated', 'public.devices', 'admin_token', 'select')
    and not has_column_privilege('authenticated', 'public.devices', 'instance_token', 'select')
    and not has_column_privilege('authenticated', 'public.devices', 'evolution_api_url', 'select')
    and not has_column_privilege('authenticated', 'public.devices', 'evolution_api_key', 'select'),
  'authenticated has no select privilege on provider credential columns'
);

reset role;
select * from finish();
rollback;
