begin;

create extension if not exists pgtap with schema extensions;
select plan(15);

insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values
  ('c6000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'canais-owner@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('c6000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'canais-admin@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;

insert into public.profiles (id, name, email, active) values
  ('c6000000-0000-0000-0000-000000000001', 'Canais owner', 'canais-owner@example.test', true),
  ('c6000000-0000-0000-0000-000000000002', 'Canais admin', 'canais-admin@example.test', true)
on conflict (id) do update set active = true;

insert into public.user_roles (user_id, role) values
  ('c6000000-0000-0000-0000-000000000001', 'c_level'),
  ('c6000000-0000-0000-0000-000000000002', 'admin')
on conflict do nothing;

insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'c6000000-0000-0000-0000-000000000001', true, 'c6000000-0000-0000-0000-000000000001', 'pgTAP canais owner fixture')
on conflict (singleton) do update
  set user_id = excluded.user_id, active = true,
      appointed_by = excluded.appointed_by, appointment_reason = excluded.appointment_reason;

insert into public.crm_empresas (id, name, slug)
values ('c6000000-0000-4000-8000-000000000010', 'Canais Test', 'canais-test');
insert into public.devices (id, user_id, name, instance_name, status, provider, phone_number)
values ('c6000000-0000-4000-8000-000000000030', 'c6000000-0000-0000-0000-000000000001',
        'Chip Canais', 'canais-chip', 'disconnected', 'uazapi', '5541999990101');
insert into public.device_empresa_assignments (device_id, empresa_id)
values ('c6000000-0000-4000-8000-000000000030', 'c6000000-0000-4000-8000-000000000010');

select is(
  (select count(*)::int from private.eva_feature_flag_defaults
    where flag_key in ('eva.observability_channel_health', 'eva.observability_channel_health_notify') and not enabled),
  2, 'as duas flags nascem desligadas'
);
select ok(
  has_function_privilege('service_role', 'public.eva_channel_health_tick(integer)', 'EXECUTE')
    and not has_function_privilege('authenticated', 'public.eva_channel_health_tick(integer)', 'EXECUTE')
    and not has_function_privilege('anon', 'public.eva_channel_health_tick(integer)', 'EXECUTE'),
  'só service_role executa a checagem'
);
select ok(
  has_function_privilege('authenticated', 'public.eva_channel_health_status()', 'EXECUTE')
    and not has_function_privilege('anon', 'public.eva_channel_health_status()', 'EXECUTE')
    and not has_function_privilege('service_role', 'public.eva_channel_health_status()', 'EXECUTE'),
  'só authenticated lê a Saúde dos canais'
);
select ok(
  (select relrowsecurity from pg_class where oid = 'private.eva_channel_health'::regclass),
  'tabela de estado com RLS ligada'
);

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select is(
  public.eva_channel_health_tick(50) ->> 'ran', 'false',
  'com a flag desligada a checagem não faz nada'
);
reset role;

update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.observability_channel_health';

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select is(public.eva_channel_health_tick(50) ->> 'ran', 'true', 'com a flag ligada a checagem roda');
reset role;

select is(
  (select status || '/' || reason from private.eva_channel_health
    where channel_kind = 'whatsapp' and channel_ref = 'c6000000-0000-4000-8000-000000000030'
      and empresa_id = 'c6000000-0000-4000-8000-000000000010'),
  'caido/desconectado', 'aparelho desconectado vira caído com o motivo'
);

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select public.eva_channel_health_tick(50);
reset role;
select is(
  (select count(*)::int from private.eva_channel_health_events
    where channel_ref = 'c6000000-0000-4000-8000-000000000030'),
  1, 'rodar de novo não repete o registro de mudança'
);

update public.devices set status = 'connected', last_health_check_at = now()
 where id = 'c6000000-0000-4000-8000-000000000030';
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select public.eva_channel_health_tick(50);
reset role;
select is(
  (select status from private.eva_channel_health where channel_ref = 'c6000000-0000-4000-8000-000000000030'),
  'ok', 'aparelho reconectado volta para ok'
);

-- Webhook Asaas: HELD é revisão (não conta como fila parada); só PENDING_PROCESSING antigo derruba.
insert into private.eva_finance_asaas_event_inbox
  (empresa_id, account_ref, event_id, normalized_event, status, hold_reason, received_at)
values ('c6000000-0000-4000-8000-000000000010', 'acc-teste', 'evt_teste_held',
        '{"eventId":"evt_teste_held","eventType":"PAYMENT_OVERDUE"}', 'HELD',
        'event_not_payment_received', now() - interval '3 hours');
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select public.eva_channel_health_tick(50);
reset role;
select is(
  (select status from private.eva_channel_health
    where channel_kind = 'webhook' and channel_ref = 'asaas'
      and empresa_id = 'c6000000-0000-4000-8000-000000000010'),
  'ok', 'evento HELD antigo não marca o webhook Asaas como caído'
);

insert into private.eva_finance_asaas_event_inbox
  (empresa_id, account_ref, event_id, normalized_event, status, received_at)
values ('c6000000-0000-4000-8000-000000000010', 'acc-teste', 'evt_teste_pend',
        '{"eventId":"evt_teste_pend","eventType":"PAYMENT_RECEIVED"}', 'PENDING_PROCESSING',
        now() - interval '3 hours');
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select public.eva_channel_health_tick(50);
reset role;
select is(
  (select status || '/' || reason from private.eva_channel_health
    where channel_kind = 'webhook' and channel_ref = 'asaas'
      and empresa_id = 'c6000000-0000-4000-8000-000000000010'),
  'caido/inbox_parada', 'evento PENDING_PROCESSING há mais de 2 h marca o webhook Asaas como caído'
);

select set_config('request.jwt.claims', '{"sub":"c6000000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  'select public.eva_channel_health_status()', '42501', 'eva_channel_health_c_level_owner_required',
  'admin que não é o dono C-Level é recusado'
);
select throws_ok(
  'select public.eva_channel_health_tick(5)', '42501', null,
  'authenticated não roda a checagem'
);
reset role;

select set_config('request.jwt.claims', '{"sub":"c6000000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select is(
  jsonb_typeof(public.eva_channel_health_status() -> 'canais'), 'array',
  'o dono C-Level lê a lista de canais'
);
select throws_ok(
  'select count(*) from private.eva_channel_health', '42501', null,
  'sem acesso direto à tabela de estado'
);
reset role;

select * from finish();

rollback;
