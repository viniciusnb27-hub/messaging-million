begin;

create extension if not exists pgtap with schema extensions;
select plan(12);

insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values
  ('c3000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'health-owner@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('c3000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'health-admin@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;

insert into public.profiles (id, name, email, active) values
  ('c3000000-0000-0000-0000-000000000001', 'Health owner', 'health-owner@example.test', true),
  ('c3000000-0000-0000-0000-000000000002', 'Health admin', 'health-admin@example.test', true)
on conflict (id) do update set active = true;

insert into public.user_roles (user_id, role) values
  ('c3000000-0000-0000-0000-000000000001', 'c_level'),
  ('c3000000-0000-0000-0000-000000000002', 'admin')
on conflict do nothing;

insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'c3000000-0000-0000-0000-000000000001', true, 'c3000000-0000-0000-0000-000000000001', 'pgTAP health owner fixture')
on conflict (singleton) do update
  set user_id = excluded.user_id,
      active = true,
      appointed_by = excluded.appointed_by,
      appointment_reason = excluded.appointment_reason;

select ok(
  has_function_privilege('authenticated', 'public.eva_c_level_system_health()', 'EXECUTE'),
  'the C-Level screen reads health through the governed RPC'
);
select ok(
  not has_function_privilege('anon', 'public.eva_c_level_system_health()', 'EXECUTE'),
  'anonymous clients cannot read system health'
);
select ok(
  not has_function_privilege('service_role', 'public.eva_c_level_system_health()', 'EXECUTE'),
  'the service role has no reason to call the owner screen RPC'
);
select is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.system_health_alerts'),
  false,
  'health alerts ship disabled'
);
select ok(
  position('eva_is_c_level_owner' in pg_get_functiondef('public.eva_c_level_system_health()'::regprocedure)) > 0,
  'the snapshot is restricted to the active C-Level owner'
);

select set_config('request.jwt.claims', '{"sub":"c3000000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  'select public.eva_c_level_system_health()',
  '42501',
  'eva_system_health_c_level_owner_required',
  'an admin who is not the C-Level owner is refused'
);
reset role;

select set_config('request.jwt.claims', '{"sub":"c3000000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select lives_ok(
  'select public.eva_c_level_system_health()',
  'the C-Level owner reads the snapshot'
);
select is(
  jsonb_array_length(public.eva_c_level_system_health() -> 'queues'),
  4,
  'four queues are reported'
);
select is(
  (
    select array_agg(q ->> 'key' order by q ->> 'key')
    from jsonb_array_elements(public.eva_c_level_system_health() -> 'queues') q
  ),
  array['agent_message_jobs', 'asaas_event_inbox', 'lsx_reconciliation_unknown', 'patient_otp_delivery'],
  'queues cover replies, Asaas, LSX and patient OTP'
);
select ok(
  public.eva_c_level_system_health() -> 'chips' ? 'devices'
    and public.eva_c_level_system_health() -> 'scheduler' ? 'leases',
  'chips and scheduler leases are part of the snapshot'
);
select is(
  public.eva_c_level_system_health() #>> '{alerts,enabled}',
  'false',
  'the snapshot reports that alerts are off'
);
select ok(
  position('phone' in public.eva_c_level_system_health()::text) = 0
    and position('token' in public.eva_c_level_system_health()::text) = 0,
  'no phone number or token field leaves the snapshot'
);
reset role;

select * from finish();

rollback;
