-- 20261027220000/220100: alerta de chip ao dono e limite diário aprendido. Fixtures sintéticas.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('c7000000-0000-4000-8000-0000000000c1', 'n7-chips-dono@example.invalid');
insert into public.crm_empresas(id, name, slug, active) values
  ('c7100000-0000-4000-8000-000000000001', 'N7 Chips', 'n7-chips', true);
insert into public.devices(id, user_id, name, instance_name, provider, status, phone_number, health_score) values
  ('c7300000-0000-4000-8000-00000000000a', 'c7000000-0000-4000-8000-0000000000c1',
   'N7 caido', 'n7chips-a', 'uazapi', 'disconnected', '5541900000071', 1),
  ('c7300000-0000-4000-8000-00000000000b', 'c7000000-0000-4000-8000-0000000000c1',
   'N7 saudavel', 'n7chips-b', 'uazapi', 'connected', '5541900000072', 1);
insert into public.device_empresa_assignments(device_id, empresa_id) values
  ('c7300000-0000-4000-8000-00000000000a', 'c7100000-0000-4000-8000-000000000001'),
  ('c7300000-0000-4000-8000-00000000000b', 'c7100000-0000-4000-8000-000000000001');

-- ── Alerta ───────────────────────────────────────────────────────────────────────────────
select extensions.ok(
  not has_function_privilege('authenticated', 'public.eva_chip_owner_alert_cycle()', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_chip_owner_alert_cycle()', 'EXECUTE')
  and has_function_privilege('service_role', 'public.eva_chip_owner_alert_cycle()', 'EXECUTE'),
  'só o serviço roda o ciclo de alerta de chips');
select extensions.is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.chip_owner_alerts'),
  false, 'alerta de chips nasce desligado');
select extensions.ok(
  (select private.eva_chip_alert_signals()::text) like '%chip_down:c7300000-0000-4000-8000-00000000000a%',
  'chip desconectado vira sinal crítico');
select extensions.ok(
  (select private.eva_chip_alert_signals()::text) not like '%c7300000-0000-4000-8000-00000000000b%',
  'chip conectado e sem falhas não alerta');

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  public.eva_chip_owner_alert_cycle()->'notify', '[]'::jsonb,
  'flag desligada: grava o estado e não manda avisar');
reset role;
select extensions.is(
  (select status from private.eva_chip_alert_state
    where alert_key = 'chip_down:c7300000-0000-4000-8000-00000000000a'),
  'critical', 'estado gravado mesmo com a flag desligada');

update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.chip_owner_alerts';
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  jsonb_array_length(public.eva_chip_owner_alert_cycle()->'notify'), 1,
  'flag ligada: avisa o chip que caiu');
select extensions.is(
  jsonb_array_length(public.eva_chip_owner_alert_cycle()->'notify'), 0,
  'não repete dentro do intervalo');
reset role;
update public.devices set status = 'connected' where id = 'c7300000-0000-4000-8000-00000000000a';
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  public.eva_chip_owner_alert_cycle()->'notify'->0->>'status', 'recovered',
  'chip voltou: aviso de normalizado');
reset role;

-- ── Limite aprendido (decisão pura) ──────────────────────────────────────────────────────
select extensions.is(private.eva_chip_learned_limit_next(null, 50, 200, 1, 0, 0),
  '{"limit": 50, "action": "start"}'::jsonb, 'começa no piso');
select extensions.is(private.eva_chip_learned_limit_next(50, 50, 200, 0.95, 1, 40),
  '{"limit": 63, "action": "up"}'::jsonb, 'saudável e usando: sobe 25%');
select extensions.is(private.eva_chip_learned_limit_next(180, 50, 200, 0.95, 1, 170),
  '{"limit": 200, "action": "up"}'::jsonb, 'nunca passa do teto');
select extensions.is(private.eva_chip_learned_limit_next(100, 50, 200, 0.95, 1, 10),
  '{"limit": 100, "action": "hold"}'::jsonb, 'pouco uso: mantém');
select extensions.is(private.eva_chip_learned_limit_next(100, 50, 200, 0.4, 0, 90),
  '{"limit": 50, "action": "down"}'::jsonb, 'saúde ruim: metade');
select extensions.is(private.eva_chip_learned_limit_next(60, 50, 200, 0.95, 20, 50),
  '{"limit": 50, "action": "down"}'::jsonb, 'muita falha: cai e respeita o piso');

-- ── Limite aprendido na cota ─────────────────────────────────────────────────────────────
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.ok((public.eva_chip_learned_limit_cycle()->>'updated')::integer >= 2,
  'ciclo grava os chips (modo sombra)');
select extensions.is((public.eva_chip_learned_limit_cycle()->>'updated')::integer, 0,
  'no máximo uma vez por dia');
reset role;
select extensions.is(
  (select learned_limit from private.eva_chip_learned_limits
    where device_id = 'c7300000-0000-4000-8000-00000000000b'),
  50, 'primeiro dia: limite de rampa (50)');
select extensions.is(
  (private.eva_chip_pool_capacity('c7300000-0000-4000-8000-00000000000b',
    timestamptz '2026-10-27 10:00-03')->>'limit')::integer,
  200, 'flag desligada: cota continua no limite da empresa');
insert into private.eva_feature_flag_defaults(flag_key, enabled)
  values ('eva.chips_limite_aprendido', true)
  on conflict (flag_key) do update set enabled = true;
select extensions.is(
  (private.eva_chip_pool_capacity('c7300000-0000-4000-8000-00000000000b',
    timestamptz '2026-10-27 10:00-03')->>'limit')::integer,
  50, 'flag ligada: cota respeita o limite aprendido');

select * from extensions.finish();
rollback;
