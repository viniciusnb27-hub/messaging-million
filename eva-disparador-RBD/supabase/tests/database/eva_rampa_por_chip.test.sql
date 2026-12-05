-- 20261117500000_eva_daily_dispatch_ramp_per_chip_steps: teto por chip vindo da config e rampa
-- automática por chip (50, 75, 100, 150, 200). Fixtures sintéticas, desfeitas no rollback;
-- nenhum provedor, mensagem ou fila real.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('c5000000-0000-4000-8000-0000000000c1', 'rampa-por-chip-dono@example.invalid');
insert into public.crm_empresas(id, name, slug, active) values
  ('c5100000-0000-4000-8000-000000000001', 'Rampa por chip', 'rampa-por-chip', true);
insert into public.devices(id, user_id, name, instance_name, provider, status, phone_number) values
  ('c5300000-0000-4000-8000-00000000000a', 'c5000000-0000-4000-8000-0000000000c1',
   'Chip config', 'rampachip-a', 'uazapi', 'connected', '5541900000021'),
  ('c5300000-0000-4000-8000-00000000000b', 'c5000000-0000-4000-8000-0000000000c1',
   'Chip patamares', 'rampachip-b', 'uazapi', 'connected', '5541900000022'),
  ('c5300000-0000-4000-8000-00000000000c', 'c5000000-0000-4000-8000-0000000000c1',
   'Chip pausado', 'rampachip-c', 'uazapi', 'connected', '5541900000023'),
  ('c5300000-0000-4000-8000-00000000000d', 'c5000000-0000-4000-8000-0000000000c1',
   'Chip vínculo', 'rampachip-d', 'uazapi', 'connected', '5541900000024'),
  ('c5300000-0000-4000-8000-00000000000e', 'c5000000-0000-4000-8000-0000000000c1',
   'Chip novo', 'rampachip-e', 'uazapi', 'connected', '5541900000025');
insert into public.device_empresa_assignments(device_id, empresa_id)
select device.id, 'c5100000-0000-4000-8000-000000000001'
  from public.devices device
 where device.id::text like 'c5300000-0000-4000-8000-00000000000%';
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled, config)
values ('c5100000-0000-4000-8000-000000000001', 'eva.daily_dispatch_ramp', true, '{}'::jsonb)
on conflict (empresa_id, flag_key) do update set enabled = true, config = '{}'::jsonb;

create function pg_temp.today() returns date language sql as $$
  select (now() at time zone 'America/Sao_Paulo')::date $$;
create function pg_temp.lim(p_device uuid) returns jsonb language sql as $$
  select private.eva_daily_dispatch_ramp_chip_limits(p_device, 'c5100000-0000-4000-8000-000000000001', now()) $$;
create function pg_temp.per_chip(p_config jsonb) returns void language sql as $$
  update private.eva_feature_flag_overrides
     set config = jsonb_build_object('perChip', p_config)
   where empresa_id = 'c5100000-0000-4000-8000-000000000001' and flag_key = 'eva.daily_dispatch_ramp' $$;
create function pg_temp.usage(p_device uuid, p_day date, p_sent integer) returns void language sql as $$
  insert into public.device_daily_usage(device_id, day, sent_count) values (p_device, p_day, p_sent)
  on conflict (device_id, day) do update set sent_count = excluded.sent_count $$;
create function pg_temp.outbox(p_device uuid, p_source text, p_n integer) returns void language sql as $$
  insert into public.message_delivery_outbox(device_id, source, status, created_at)
  select p_device, p_source, 'sent', now() from generate_series(1, p_n) $$;
create function pg_temp.allows(p_device uuid, p_kind text) returns boolean language sql as $$
  select private.eva_daily_dispatch_ramp_chip_allows(p_device, p_kind, now()) $$;

-- ── 1. Config da flag: chaves novas, rampa por chip nasce desligada ─────────────────────────
select extensions.is(
  (select config->'perChip'->>'coldStepsEnabled' from private.eva_feature_flag_defaults
    where flag_key = 'eva.daily_dispatch_ramp'),
  'false', 'a rampa por chip nasce desligada na config da flag');
select extensions.is(
  (select config->'perChip'->'coldSteps' from private.eva_feature_flag_defaults
    where flag_key = 'eva.daily_dispatch_ramp'),
  '[50, 75, 100, 150, 200]'::jsonb, 'os patamares padrão ficam visíveis na config');
select extensions.is(
  (select config->'perChip'->>'dispatches' from private.eva_feature_flag_defaults
    where flag_key = 'eva.daily_dispatch_ramp'),
  '140', 'o teto que já estava na config é mantido');

-- ── 2. Fallback: sem perChip ou com valor inválido, vale o comportamento de hoje ──────────
create temp table rampa_por_chip_backup as
  select config from private.eva_feature_flag_defaults where flag_key = 'eva.daily_dispatch_ramp';
update private.eva_feature_flag_defaults set config = config - 'perChip'
 where flag_key = 'eva.daily_dispatch_ramp';
select extensions.is(
  pg_temp.lim('c5300000-0000-4000-8000-00000000000a'),
  jsonb_build_object('stepsEnabled', false, 'coldLimit', 140, 'totalLimit', 140,
    'replyLimit', 40, 'otpLimit', 20, 'hotReserve', 42, 'buffer', 14),
  'sem perChip na config, os limites são os de hoje (140, 40, 20, 42, 14)');
update private.eva_feature_flag_defaults set config = (select config from rampa_por_chip_backup)
 where flag_key = 'eva.daily_dispatch_ramp';
select pg_temp.per_chip('{"dispatches": "abc", "replies": -5, "otps": 20.5, "hotReservePct": 95}');
select extensions.is(
  pg_temp.lim('c5300000-0000-4000-8000-00000000000a'),
  jsonb_build_object('stepsEnabled', false, 'coldLimit', 140, 'totalLimit', 140,
    'replyLimit', 40, 'otpLimit', 20, 'hotReserve', 42, 'buffer', 14),
  'valores inválidos na config caem no fallback');
select pg_temp.per_chip('{}');
set local session_replication_role = replica;
select pg_temp.usage('c5300000-0000-4000-8000-00000000000a', pg_temp.today(), 83);
set local session_replication_role = origin;
select extensions.ok(pg_temp.allows('c5300000-0000-4000-8000-00000000000a', 'blast'),
  'fallback: o 84º frio do dia ainda passa, como hoje');
set local session_replication_role = replica;
select pg_temp.usage('c5300000-0000-4000-8000-00000000000a', pg_temp.today(), 84);
set local session_replication_role = origin;
select extensions.ok(not pg_temp.allows('c5300000-0000-4000-8000-00000000000a', 'blast'),
  'fallback: o 85º frio do dia é negado, como hoje');

-- ── 3. Constantes vindas da config ─────────────────────────────────────────────────────────
select pg_temp.per_chip('{"dispatches": 200, "replies": 50, "otps": 30}');
select extensions.is(
  pg_temp.lim('c5300000-0000-4000-8000-00000000000a'),
  jsonb_build_object('stepsEnabled', false, 'coldLimit', 200, 'totalLimit', 200,
    'replyLimit', 50, 'otpLimit', 30, 'hotReserve', 60, 'buffer', 20),
  'dispatches/replies/otps vêm da config e a reserva acompanha (30% e 10%)');
set local session_replication_role = replica;
select pg_temp.usage('c5300000-0000-4000-8000-00000000000a', pg_temp.today(), 119);
set local session_replication_role = origin;
select extensions.ok(pg_temp.allows('c5300000-0000-4000-8000-00000000000a', 'blast'),
  'com dispatches 200, o 120º frio passa (antes parava no 84º)');
set local session_replication_role = replica;
select pg_temp.usage('c5300000-0000-4000-8000-00000000000a', pg_temp.today(), 120);
set local session_replication_role = origin;
select extensions.ok(not pg_temp.allows('c5300000-0000-4000-8000-00000000000a', 'blast'),
  'com dispatches 200, o 121º frio é negado pela reserva de respostas e OTP');

-- ── 4. Rampa por chip: um patamar por dia anterior com envio ───────────────────────────────
select pg_temp.per_chip('{"coldStepsEnabled": true}');
set local session_replication_role = replica;
select pg_temp.usage('c5300000-0000-4000-8000-00000000000b', pg_temp.today() - 10, 0);
select pg_temp.usage('c5300000-0000-4000-8000-00000000000b', pg_temp.today(), 30);
set local session_replication_role = origin;
select extensions.is(pg_temp.lim('c5300000-0000-4000-8000-00000000000b')->>'coldLimit', '50',
  'chip sem dia anterior com envio começa em 50 (dia sem envio e o dia de hoje não contam)');
set local session_replication_role = replica;
select pg_temp.usage('c5300000-0000-4000-8000-00000000000b', pg_temp.today() - 3, 40);
set local session_replication_role = origin;
select extensions.is(pg_temp.lim('c5300000-0000-4000-8000-00000000000b')->>'coldLimit', '75',
  'um dia de uso: 75');
set local session_replication_role = replica;
select pg_temp.usage('c5300000-0000-4000-8000-00000000000b', pg_temp.today() - 2, 60);
set local session_replication_role = origin;
select extensions.is(pg_temp.lim('c5300000-0000-4000-8000-00000000000b')->>'coldLimit', '100',
  'dois dias de uso: 100');
set local session_replication_role = replica;
select pg_temp.usage('c5300000-0000-4000-8000-00000000000b', pg_temp.today() - 1, 90);
set local session_replication_role = origin;
select extensions.is(pg_temp.lim('c5300000-0000-4000-8000-00000000000b')->>'coldLimit', '150',
  'três dias de uso: 150');
set local session_replication_role = replica;
select pg_temp.usage('c5300000-0000-4000-8000-00000000000b', pg_temp.today() - 7, 20);
set local session_replication_role = origin;
select extensions.is(pg_temp.lim('c5300000-0000-4000-8000-00000000000b')->>'coldLimit', '200',
  'quatro dias de uso: 200');
set local session_replication_role = replica;
select pg_temp.usage('c5300000-0000-4000-8000-00000000000b', pg_temp.today() - 8, 20);
set local session_replication_role = origin;
select extensions.is(pg_temp.lim('c5300000-0000-4000-8000-00000000000b')->>'coldLimit', '200',
  'depois do último patamar o chip fica em 200');
select extensions.is(
  pg_temp.lim('c5300000-0000-4000-8000-00000000000b')
    - 'steps' - 'stepNumber' - 'usedDays' - 'step' - 'stepsEnabled',
  jsonb_build_object('coldLimit', 200, 'totalLimit', 334, 'replyLimit', 96, 'otpLimit', 48,
    'hotReserve', 100, 'buffer', 34),
  'no patamar 200 a reserva de respostas e OTP cresce na mesma proporção');
select extensions.is(
  pg_temp.lim('c5300000-0000-4000-8000-00000000000e')
    - 'steps' - 'stepNumber' - 'usedDays' - 'step' - 'stepsEnabled',
  jsonb_build_object('coldLimit', 50, 'totalLimit', 140, 'replyLimit', 40, 'otpLimit', 20,
    'hotReserve', 42, 'buffer', 14),
  'chip novo, sem histórico, fica em 50 com a reserva de hoje (140, 40, 20)');

-- Patamares configuráveis.
select pg_temp.per_chip('{"coldStepsEnabled": true, "coldSteps": [20, 10]}');
select extensions.is(pg_temp.lim('c5300000-0000-4000-8000-00000000000b')->>'coldLimit', '20',
  'coldSteps da config vale (ordenado): quatro dias de uso no patamar final 20');
select pg_temp.per_chip('{"coldStepsEnabled": true, "coldSteps": ["x", 0]}');
select extensions.is(pg_temp.lim('c5300000-0000-4000-8000-00000000000b')->'steps',
  '[50, 75, 100, 150, 200]'::jsonb, 'coldSteps inválido cai nos patamares padrão');
select pg_temp.per_chip('{"coldStepsEnabled": true}');

-- ── 5. Pausa de reputação no dia: não sobe de patamar ──────────────────────────────────────
set local session_replication_role = replica;
select pg_temp.usage('c5300000-0000-4000-8000-00000000000c', pg_temp.today() - 2, 50);
select pg_temp.usage('c5300000-0000-4000-8000-00000000000c', pg_temp.today() - 1, 50);
set local session_replication_role = origin;
select extensions.is(pg_temp.lim('c5300000-0000-4000-8000-00000000000c')->>'coldLimit', '100',
  'dois dias de uso sem pausa: 100');
insert into private.eva_chip_reputation_events(empresa_id, device_id, decision, reason, enforced, created_at)
values ('c5100000-0000-4000-8000-000000000001', 'c5300000-0000-4000-8000-00000000000c',
  'pause_shadow', 'low_reply_rate', false,
  ((pg_temp.today() - 2)::timestamp at time zone 'America/Sao_Paulo') + interval '15 hours');
select extensions.is(pg_temp.lim('c5300000-0000-4000-8000-00000000000c')->>'coldLimit', '100',
  'pausa só em modo sombra não segura o patamar');
insert into private.eva_chip_reputation_events(empresa_id, device_id, decision, reason, enforced, created_at)
values ('c5100000-0000-4000-8000-000000000001', 'c5300000-0000-4000-8000-00000000000c',
  'pause', 'low_reply_rate', true,
  ((pg_temp.today() - 1)::timestamp at time zone 'America/Sao_Paulo') + interval '15 hours');
select extensions.is(pg_temp.lim('c5300000-0000-4000-8000-00000000000c')->>'coldLimit', '75',
  'o dia com pausa de reputação aplicada não conta: o chip não sobe de patamar');

-- ── 6. OTP e resposta continuam com reserva ────────────────────────────────────────────────
set local session_replication_role = replica;
select pg_temp.usage('c5300000-0000-4000-8000-00000000000e', pg_temp.today(), 49);
set local session_replication_role = origin;
select extensions.ok(pg_temp.allows('c5300000-0000-4000-8000-00000000000e', 'blast'),
  'patamar 50: o 50º frio passa');
set local session_replication_role = replica;
select pg_temp.usage('c5300000-0000-4000-8000-00000000000e', pg_temp.today(), 50);
set local session_replication_role = origin;
select extensions.ok(
  not pg_temp.allows('c5300000-0000-4000-8000-00000000000e', 'blast')
  and pg_temp.allows('c5300000-0000-4000-8000-00000000000e', 'reply')
  and pg_temp.allows('c5300000-0000-4000-8000-00000000000e', 'otp'),
  'patamar 50 esgotado: frio negado, resposta e OTP liberados');
set local session_replication_role = replica;
select pg_temp.usage('c5300000-0000-4000-8000-00000000000b', pg_temp.today(), 199);
set local session_replication_role = origin;
select extensions.ok(pg_temp.allows('c5300000-0000-4000-8000-00000000000b', 'blast'),
  'patamar 200: o 200º frio passa');
set local session_replication_role = replica;
select pg_temp.usage('c5300000-0000-4000-8000-00000000000b', pg_temp.today(), 200);
set local session_replication_role = origin;
select extensions.ok(
  not pg_temp.allows('c5300000-0000-4000-8000-00000000000b', 'blast')
  and pg_temp.allows('c5300000-0000-4000-8000-00000000000b', 'reply')
  and pg_temp.allows('c5300000-0000-4000-8000-00000000000b', 'otp'),
  'patamar 200 esgotado: frio negado, resposta e OTP liberados');
set local session_replication_role = replica;
select pg_temp.outbox('c5300000-0000-4000-8000-00000000000b', 'agent', 96);
set local session_replication_role = origin;
select extensions.ok(
  not pg_temp.allows('c5300000-0000-4000-8000-00000000000b', 'reply')
  and pg_temp.allows('c5300000-0000-4000-8000-00000000000b', 'otp'),
  'patamar 200: 96 respostas esgotam a cota de resposta e o OTP continua reservado');
set local session_replication_role = replica;
select pg_temp.outbox('c5300000-0000-4000-8000-00000000000b', 'clinic_first_access_otp', 48);
set local session_replication_role = origin;
select extensions.ok(not pg_temp.allows('c5300000-0000-4000-8000-00000000000b', 'otp'),
  'patamar 200: 48 OTPs esgotam a cota de OTP');

-- ── 7. Nunca acima do daily_limit do vínculo ───────────────────────────────────────────────
set local session_replication_role = replica;
select pg_temp.usage('c5300000-0000-4000-8000-00000000000d', pg_temp.today() - 1, 50);
select pg_temp.usage('c5300000-0000-4000-8000-00000000000d', pg_temp.today(), 59);
set local session_replication_role = origin;
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.ok(
  (select (r.v->>'reserved')::boolean and (r.v->>'limit')::integer = 60 and (r.v->>'sentCount')::integer = 60
     from (select public.eva_reserve_device_send_capacity('c5300000-0000-4000-8000-00000000000d', 60) as v) r),
  'patamar 75 com daily_limit 60: reserva até 60');
select extensions.ok(
  (select not (r.v->>'reserved')::boolean and (r.v->>'limit')::integer = 60
      and r.v->>'reason' = 'daily_ramp_chip_capacity_exhausted'
     from (select public.eva_reserve_device_send_capacity('c5300000-0000-4000-8000-00000000000d', 60) as v) r),
  'patamar 75 com daily_limit 60: o 61º frio é negado');
reset role;
set local session_replication_role = replica;
select pg_temp.usage('c5300000-0000-4000-8000-00000000000d', pg_temp.today(), 74);
set local session_replication_role = origin;
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.ok(
  (select (r.v->>'reserved')::boolean and (r.v->>'limit')::integer = 75
     from (select public.eva_reserve_device_send_capacity('c5300000-0000-4000-8000-00000000000d', 200) as v) r),
  'patamar 75 com daily_limit 200: o 75º frio passa e o limite é o patamar');
select extensions.ok(
  (select not (r.v->>'reserved')::boolean and r.v->>'reason' = 'daily_ramp_chip_capacity_exhausted'
     from (select public.eva_reserve_device_send_capacity('c5300000-0000-4000-8000-00000000000d', 200) as v) r),
  'patamar 75 com daily_limit 200: o 76º frio é negado');
reset role;

-- Rampa por chip desligada: corte volta a least(daily_limit, dispatches) = 140, como hoje.
select pg_temp.per_chip('{}');
set local session_replication_role = replica;
select pg_temp.usage('c5300000-0000-4000-8000-00000000000d', pg_temp.today(), 10);
set local session_replication_role = origin;
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.ok(
  (select (r.v->>'reserved')::boolean and (r.v->>'limit')::integer = 140
     from (select public.eva_reserve_device_send_capacity('c5300000-0000-4000-8000-00000000000d', 200) as v) r),
  'rampa por chip desligada: o corte continua least(daily_limit, 140)');
reset role;

-- ── 8. Grants ──────────────────────────────────────────────────────────────────────────────
select extensions.ok(
  not has_function_privilege('service_role',
    'private.eva_daily_dispatch_ramp_chip_limits(uuid, uuid, timestamptz)', 'execute')
  and not has_function_privilege('authenticated',
    'private.eva_daily_dispatch_ramp_chip_allows(uuid, text, timestamptz)', 'execute')
  and not has_function_privilege('anon',
    'public.eva_reserve_device_send_capacity(uuid, integer)', 'execute'),
  'helpers novos sem EXECUTE para as roles de API; DEFINER continuam só com service_role');

select * from extensions.finish();
rollback;
