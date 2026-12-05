begin;

create extension if not exists pgtap with schema extensions;
select plan(22);

insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values
  ('c3100000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'failures-owner@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('c3100000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'failures-admin@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;

insert into public.profiles (id, name, email, active) values
  ('c3100000-0000-0000-0000-000000000001', 'Failures owner', 'failures-owner@example.test', true),
  ('c3100000-0000-0000-0000-000000000002', 'Failures admin', 'failures-admin@example.test', true)
on conflict (id) do update set active = true;

insert into public.user_roles (user_id, role) values
  ('c3100000-0000-0000-0000-000000000001', 'c_level'),
  ('c3100000-0000-0000-0000-000000000002', 'admin')
on conflict do nothing;

insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'c3100000-0000-0000-0000-000000000001', true, 'c3100000-0000-0000-0000-000000000001', 'pgTAP failures owner fixture')
on conflict (singleton) do update
  set user_id = excluded.user_id,
      active = true,
      appointed_by = excluded.appointed_by,
      appointment_reason = excluded.appointment_reason;

-- Grants ----------------------------------------------------------------------
select ok(
  has_function_privilege('service_role', 'public.eva_edge_failure_record(text,text,text,integer)', 'EXECUTE')
    and not has_function_privilege('authenticated', 'public.eva_edge_failure_record(text,text,text,integer)', 'EXECUTE')
    and not has_function_privilege('anon', 'public.eva_edge_failure_record(text,text,text,integer)', 'EXECUTE'),
  'only the Edge service role records failures'
);
select ok(
  has_function_privilege('authenticated', 'public.eva_c_level_system_failures()', 'EXECUTE')
    and not has_function_privilege('anon', 'public.eva_c_level_system_failures()', 'EXECUTE')
    and not has_function_privilege('service_role', 'public.eva_c_level_system_failures()', 'EXECUTE'),
  'the failure panel is an authenticated (owner-checked) RPC'
);
select ok(
  has_function_privilege('service_role', 'public.eva_system_health_alert_cycle()', 'EXECUTE')
    and not has_function_privilege('authenticated', 'public.eva_system_health_alert_cycle()', 'EXECUTE')
    and not has_function_privilege('anon', 'public.eva_system_health_alert_cycle()', 'EXECUTE'),
  'only the alert Edge (service role) runs the alert cycle'
);
select ok(
  not has_function_privilege('authenticated', 'private.eva_system_health_signals()', 'EXECUTE')
    and not has_function_privilege('service_role', 'private.eva_system_health_signals()', 'EXECUTE'),
  'the private signal reader is not callable directly'
);
select ok(
  (select relrowsecurity from pg_class where oid = 'private.eva_edge_failure_events'::regclass)
    and (select relrowsecurity from pg_class where oid = 'private.eva_system_health_alert_state'::regclass),
  'both new tables have RLS on'
);
select ok(
  exists (select 1 from pg_policies where schemaname = 'private' and tablename = 'eva_edge_failure_events')
    and exists (select 1 from pg_policies where schemaname = 'private' and tablename = 'eva_system_health_alert_state'),
  'both new tables carry a (deny) policy'
);
select is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.system_health_alerts'),
  false,
  'owner alerts ship disabled'
);

-- Recording -------------------------------------------------------------------
delete from private.eva_edge_failure_events;
delete from private.eva_system_health_alert_state;

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select lives_ok(
  $$select public.eva_edge_failure_record('asaas-webhook', 'asaas_webhook_receipt_unavailable', 'pgrst301', 503)$$,
  'the service role records a failure'
);
select public.eva_edge_failure_record('asaas-webhook', 'asaas_webhook_receipt_unavailable', 'pgrst301', 503);
select public.eva_edge_failure_record('asaas-webhook', 'asaas_webhook_receipt_unavailable', 'pgrst301', 503);
select public.eva_edge_failure_record('asaas-webhook', 'asaas_webhook_rejected', 'invalid_webhook_auth', 401);
select public.eva_edge_failure_record('Paciente 123.456.789-09', 'x y', 'CPF 52998224725', 999);
reset role;

select is(
  (select occurrences from private.eva_edge_failure_events
    where function_name = 'asaas-webhook' and reason_code = 'pgrst301'),
  3,
  'repeated failures increment one hourly row'
);
select is(
  (select function_name || '|' || event || '|' || reason_code || '|' || http_status
     from private.eva_edge_failure_events where function_name = 'unknown_function'),
  'unknown_function|edge_failure|unclassified|0',
  'free text (a name, a CPF) never reaches the ledger'
);

-- C-Level panel ---------------------------------------------------------------
select set_config('request.jwt.claims', '{"sub":"c3100000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  'select public.eva_c_level_system_failures()',
  '42501',
  'eva_system_health_c_level_owner_required',
  'an admin who is not the C-Level owner is refused'
);
reset role;

select set_config('request.jwt.claims', '{"sub":"c3100000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select is(
  (public.eva_c_level_system_failures() #>> '{failures,top,0,reasonCode}'),
  'pgrst301',
  'the most frequent failure code comes first'
);
select is(
  (public.eva_c_level_system_failures() #>> '{asaasWebhook,serverErrors24h}')::int,
  3,
  'Asaas webhook 5xx are counted'
);
select is(
  (public.eva_c_level_system_failures() #>> '{asaasWebhook,clientErrors24h}')::int,
  1,
  'Asaas webhook 4xx are counted'
);
select ok(
  public.eva_c_level_system_failures() ? 'queues'
    and public.eva_c_level_system_failures() ? 'chips'
    and public.eva_c_level_system_failures() ? 'clinicalSync',
  'queues, chips and LSX UNKNOWN are part of the panel'
);
select ok(
  exists (
    select 1 from jsonb_array_elements(public.eva_c_level_system_failures() -> 'critical') c
    where c ->> 'key' = 'asaas_webhook:5xx'
  ),
  'three webhook 5xx in the last hour are critical'
);
select ok(
  position('cpf' in lower(public.eva_c_level_system_failures()::text)) = 0
    and position('phone' in public.eva_c_level_system_failures()::text) = 0
    and position('token' in public.eva_c_level_system_failures()::text) = 0,
  'no CPF, phone or token leaves the panel'
);
reset role;

-- Alert cycle -----------------------------------------------------------------
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select is(
  public.eva_system_health_alert_cycle() -> 'notify',
  '[]'::jsonb,
  'with the flag off nothing is returned to send'
);
reset role;
select is(
  (select status from private.eva_system_health_alert_state where alert_key = 'asaas_webhook:5xx'),
  'critical',
  'the transition is still recorded while alerts are off'
);

update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.system_health_alerts';
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select ok(
  exists (
    select 1 from jsonb_array_elements(public.eva_system_health_alert_cycle() -> 'notify') n
    where n ->> 'key' = 'asaas_webhook:5xx' and n ->> 'status' = 'critical'
  ),
  'with the flag on the open critical item is returned once'
);
select is(
  public.eva_system_health_alert_cycle() -> 'notify',
  '[]'::jsonb,
  'the cooldown prevents a repeat on the next cycle'
);
reset role;

select set_config('request.jwt.claims', '{"sub":"c3100000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  'select public.eva_system_health_alert_cycle()',
  '42501',
  null,
  'a signed-in user cannot run the alert cycle'
);
reset role;

select * from finish();

rollback;
