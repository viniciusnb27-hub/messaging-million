-- 20261023130200_eva_grupo_de_chips: grupo de chips da EVA, ciclo de vida e cota por tipo.
-- Fixtures sintéticas, desfeitas no rollback; nenhum provedor, mensagem ou fila real.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('c3000000-0000-4000-8000-0000000000c1', 'grupo-chips-dono@example.invalid'),
  ('c3000000-0000-4000-8000-000000000002', 'grupo-chips-vendedor@example.invalid');
insert into public.profiles(id, name, active) values
  ('c3000000-0000-4000-8000-0000000000c1', 'Dono', true),
  ('c3000000-0000-4000-8000-000000000002', 'Vendedor', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values
  ('c3000000-0000-4000-8000-0000000000c1', 'c_level'::public.app_role),
  ('c3000000-0000-4000-8000-000000000002', 'seller'::public.app_role);
delete from private.eva_c_level_owner;
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, 'c3000000-0000-4000-8000-0000000000c1', 'Synthetic chip pool owner');
insert into public.crm_empresas(id, name, slug, active) values
  ('c3100000-0000-4000-8000-000000000001', 'Grupo de chips', 'grupo-de-chips', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('c3100000-0000-4000-8000-000000000001', 'c3000000-0000-4000-8000-000000000002', 'seller', true);
insert into public.devices(id, user_id, name, instance_name, provider, status, phone_number) values
  ('c3300000-0000-4000-8000-00000000000a', 'c3000000-0000-4000-8000-0000000000c1',
   'Chip 01', 'grupochips-a', 'uazapi', 'connected', '5541900000011'),
  ('c3300000-0000-4000-8000-00000000000b', 'c3000000-0000-4000-8000-0000000000c1',
   'Chip 02', 'grupochips-b', 'uazapi', 'connected', '5541900000012'),
  ('c3300000-0000-4000-8000-00000000000f', 'c3000000-0000-4000-8000-0000000000c1',
   'Chip fora', 'grupochips-f', 'uazapi', 'connected', '5541900000019');
insert into public.device_empresa_assignments(device_id, empresa_id) values
  ('c3300000-0000-4000-8000-00000000000a', 'c3100000-0000-4000-8000-000000000001'),
  ('c3300000-0000-4000-8000-00000000000b', 'c3100000-0000-4000-8000-000000000001');

create function pg_temp.cap(p_device uuid, p_at timestamptz default now()) returns jsonb language sql as $$
  select private.eva_chip_pool_capacity(p_device, p_at) $$;
create function pg_temp.outbox(p_device uuid, p_source text, p_n integer, p_at timestamptz) returns void language sql as $$
  insert into public.message_delivery_outbox(device_id, source, status, created_at)
  select p_device, p_source, 'sent', p_at from generate_series(1, p_n) $$;

-- ── 1. Flag, tabelas fechadas e padrão ───────────────────────────────────────────────────
select extensions.is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.chips_pool'),
  false, 'a flag eva.chips_pool nasce desligada');
select extensions.ok(
  not has_table_privilege('authenticated', 'private.eva_chip_pool_settings', 'SELECT')
  and not has_table_privilege('authenticated', 'private.eva_chip_pool_members', 'UPDATE')
  and not has_table_privilege('authenticated', 'private.eva_chip_pool_audit', 'SELECT'),
  'o navegador não lê nem muda as tabelas do grupo');
select extensions.ok(
  (select bool_and(relrowsecurity) from pg_class
    where oid in ('private.eva_chip_pool_settings'::regclass, 'private.eva_chip_pool_members'::regclass,
                  'private.eva_chip_pool_audit'::regclass)),
  'as tabelas novas têm RLS ligada');

select extensions.is(
  pg_temp.cap('c3300000-0000-4000-8000-00000000000a') - 'deviceId' - 'empresaId' - 'day' - 'stageSince' - 'otpSpilledToReplies' - 'remaining' - 'used',
  jsonb_build_object('inPool', true, 'stage', 'ativo', 'connected', true, 'limit', 200,
    'caps', jsonb_build_object('otp', 40, 'replyMin', 60, 'blast', 100),
    'enabled', jsonb_build_object('otp', true, 'reply', true, 'blast', true)),
  'chip sem registro conta como ativo: 200 por dia, 40 de OTP, 60 garantidas de resposta, 100 de disparo');
select extensions.is(
  (pg_temp.cap('c3300000-0000-4000-8000-00000000000f')->>'inPool')::boolean,
  false, 'chip sem empresa não está no grupo');

-- ── 2. Cota por tipo ─────────────────────────────────────────────────────────────────────
set local session_replication_role = replica;
select pg_temp.outbox('c3300000-0000-4000-8000-00000000000a', 'clinic_self_registration_otp', 10, timestamptz '2026-10-22 10:00-03');
select pg_temp.outbox('c3300000-0000-4000-8000-00000000000a', 'agent', 20, timestamptz '2026-10-22 10:00-03');
select pg_temp.outbox('c3300000-0000-4000-8000-00000000000a', 'agent', 5, timestamptz '2026-10-21 10:00-03');
insert into public.device_daily_usage(device_id, day, sent_count)
values ('c3300000-0000-4000-8000-00000000000a', date '2026-10-22', 30);
set local session_replication_role = origin;

select extensions.is(
  pg_temp.cap('c3300000-0000-4000-8000-00000000000a', timestamptz '2026-10-22 15:00-03')->'used',
  '{"otp": 10, "reply": 20, "blast": 30, "total": 60}'::jsonb,
  'conta OTP, respostas e disparo do dia de São Paulo (ontem não entra)');
select extensions.is(
  pg_temp.cap('c3300000-0000-4000-8000-00000000000a', timestamptz '2026-10-22 15:00-03')->'remaining',
  '{"otp": 30, "reply": 110, "blast": 70}'::jsonb,
  'antes das 20h: respostas deixam livre a reserva de OTP (200-60-30); disparo até 50%');
select extensions.is(
  pg_temp.cap('c3300000-0000-4000-8000-00000000000a', timestamptz '2026-10-22 21:00-03')->'remaining',
  '{"otp": 30, "reply": 140, "blast": 70}'::jsonb,
  'depois das 20h a reserva de OTP não usada vai para respostas, nunca para disparo');

set local session_replication_role = replica;
update public.device_daily_usage set sent_count = 100
 where device_id = 'c3300000-0000-4000-8000-00000000000a' and day = date '2026-10-22';
set local session_replication_role = origin;
select extensions.is(
  (pg_temp.cap('c3300000-0000-4000-8000-00000000000a', timestamptz '2026-10-22 15:00-03')->'remaining'->>'blast')::int,
  0, 'disparo para em 50% da cota do chip');

set local session_replication_role = replica;
update public.device_daily_usage set sent_count = 80
 where device_id = 'c3300000-0000-4000-8000-00000000000a' and day = date '2026-10-22';
select pg_temp.outbox('c3300000-0000-4000-8000-00000000000a', 'agent', 30, timestamptz '2026-10-22 11:00-03');
set local session_replication_role = origin;
-- usados: OTP 10, respostas 50, disparo 80 = 140. Livre 60 = reserva OTP 30 + piso de respostas 10 + 20.
select extensions.is(
  (pg_temp.cap('c3300000-0000-4000-8000-00000000000a', timestamptz '2026-10-22 15:00-03')->'remaining'->>'blast')::int,
  20, 'o disparo nunca come o piso de 30% das respostas nem a reserva de OTP');

-- ── 3. Disparo só respeita o grupo com a flag ligada ─────────────────────────────────────
select extensions.is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.daily_dispatch_ramp'),
  false, 'a flag da rampa diária nasce desligada'
);
set local session_replication_role = replica;
insert into public.device_daily_usage(device_id, day, sent_count)
values ('c3300000-0000-4000-8000-00000000000b', (now() at time zone 'America/Sao_Paulo')::date, 100);
set local session_replication_role = origin;
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  (public.eva_reserve_device_send_capacity('c3300000-0000-4000-8000-00000000000b', 200)->>'reserved')::boolean,
  true, 'flag desligada: o disparo usa só o limite do chip, como hoje');
reset role;
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('c3100000-0000-4000-8000-000000000001', 'eva.chips_pool', true);
set local role service_role;
select extensions.ok(
  private.eva_chip_pool_allows('c3300000-0000-4000-8000-00000000000b', 'blast')
    = (not coalesce(private.eva_chip_blast_paused('c3300000-0000-4000-8000-00000000000b', now()), false)
       and coalesce((private.eva_chip_pool_capacity('c3300000-0000-4000-8000-00000000000b', now())
         ->'remaining'->>'blast')::integer, 0) > 0)
  and private.eva_chip_pool_allows('c3300000-0000-4000-8000-00000000000b', 'reply')
    = (coalesce((private.eva_chip_pool_capacity('c3300000-0000-4000-8000-00000000000b', now())
         ->'remaining'->>'reply')::integer, 0) > 0)
  and private.eva_chip_pool_allows('c3300000-0000-4000-8000-00000000000b', 'otp')
    = (coalesce((private.eva_chip_pool_capacity('c3300000-0000-4000-8000-00000000000b', now())
         ->'remaining'->>'otp')::integer, 0) > 0),
  'com a rampa desligada, eva_chip_pool_allows mantém a decisão anterior nos três tipos'
);
select extensions.is(
  public.eva_reserve_device_send_capacity('c3300000-0000-4000-8000-00000000000b', 200)->>'reason',
  'chip_pool_blast_quota', 'com a rampa desligada, a negativa do grupo conserva o motivo anterior');
select extensions.is(
  private.eva_chip_pool_allows('c3300000-0000-4000-8000-00000000000b', 'reply'),
  true, 'respostas continuam liberadas no mesmo chip');
select extensions.lives_ok(
  $insert$insert into public.message_delivery_outbox(id, device_id, source, idempotency_key, content, status, created_at)
    values ('7f400000-0000-4000-8000-000000000001', 'c3300000-0000-4000-8000-00000000000b',
      'agent', 'trem40-ramp-off-outbox', 'synthetic legacy body', 'pending', timestamptz '2026-10-22 11:00-03')$insert$,
  'com a rampa desligada, o trigger do outbox deixa passar a escrita atual'
);
reset role;
select extensions.is(
  (select jsonb_build_object('device_id', device_id, 'source', source, 'idempotency_key', idempotency_key,
      'content', content, 'status', status, 'created_at', created_at)
     from public.message_delivery_outbox where id = '7f400000-0000-4000-8000-000000000001'),
  jsonb_build_object('device_id', 'c3300000-0000-4000-8000-00000000000b'::uuid, 'source', 'agent',
    'idempotency_key', 'trem40-ramp-off-outbox', 'content', 'synthetic legacy body', 'status', 'pending',
    'created_at', timestamptz '2026-10-22 11:00-03'),
  'flag OFF preserva exatamente os campos enviados ao outbox'
);
select extensions.is(
  (select count(*)::integer from private.eva_daily_dispatch_ramp_state
    where empresa_id = 'c3100000-0000-4000-8000-000000000001'),
  0,
  'flag OFF não cria estado da rampa ao inserir no outbox'
);
update private.eva_feature_flag_overrides set enabled = false
 where empresa_id = 'c3100000-0000-4000-8000-000000000001' and flag_key = 'eva.chips_pool';
set local session_replication_role = replica;
update public.device_daily_usage set sent_count = 100
 where device_id = 'c3300000-0000-4000-8000-00000000000b'
   and day = (now() at time zone 'America/Sao_Paulo')::date;
set local session_replication_role = origin;
set local role service_role;
select extensions.ok(
  (select not (result.value ? 'reason')
    and (result.value->>'reserved')::boolean = false
    and (result.value->>'limit')::integer = 100
   from (select public.eva_reserve_device_send_capacity(
     'c3300000-0000-4000-8000-00000000000b', 100) as value) result),
  'com a rampa desligada, o limite diário mantém o JSON legado sem campo reason'
);
reset role;
update private.eva_feature_flag_overrides set enabled = true
 where empresa_id = 'c3100000-0000-4000-8000-000000000001' and flag_key = 'eva.chips_pool';

-- When PR #988 is installed, the lower company target remains an additional ceiling.
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('c3100000-0000-4000-8000-000000000001', 'eva.daily_dispatch_ramp', true)
on conflict (empresa_id, flag_key) do update set enabled = excluded.enabled;
do $$
begin
  if to_regclass('private.eva_blast_daily_targets') is not null then
    insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
    values ('c3100000-0000-4000-8000-000000000001', 'eva.blast_meta_diaria', true)
    on conflict (empresa_id, flag_key) do update set enabled = excluded.enabled;
    execute 'insert into private.eva_blast_daily_targets
      (empresa_id, start_target, final_target, start_day, ramp_days)
      values ($1, 5, 5, $2, 1)
      on conflict (empresa_id) do update set
        start_target = excluded.start_target,
        final_target = excluded.final_target,
        start_day = excluded.start_day,
        ramp_days = excluded.ramp_days'
      using 'c3100000-0000-4000-8000-000000000001'::uuid,
        (now() at time zone 'America/Sao_Paulo')::date;
  end if;
end;
$$;
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.ok(
  to_regprocedure('private.eva_blast_daily_target_for(uuid,date)') is null
  or (private.eva_daily_dispatch_ramp_reserve_company(
        'c3100000-0000-4000-8000-000000000001', now())->>'target')::integer = 5,
  'quando #988 está instalado e habilitado, a rampa diária respeita a menor meta da empresa'
);
reset role;
update private.eva_feature_flag_overrides set enabled = false
 where empresa_id = 'c3100000-0000-4000-8000-000000000001'
   and flag_key in ('eva.daily_dispatch_ramp', 'eva.blast_meta_diaria');

-- ── 4. C-Level: leitura, configuração e etapas ───────────────────────────────────────────
select set_config('request.jwt.claim.sub', 'c3000000-0000-4000-8000-000000000002', true);
select set_config('request.jwt.claims', '{"sub":"c3000000-0000-4000-8000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select extensions.throws_ok(
  $$select public.eva_chip_pool_configure('c3100000-0000-4000-8000-000000000001', '{"blastEnabled": false}', 'teste')$$,
  '42501', null, 'vendedor não configura o grupo');
reset role;

select set_config('request.jwt.claim.sub', 'c3000000-0000-4000-8000-0000000000c1', true);
select set_config('request.jwt.claims', '{"sub":"c3000000-0000-4000-8000-0000000000c1","role":"authenticated"}', true);
set local role authenticated;
select extensions.is(
  (public.eva_chip_pool_overview('c3100000-0000-4000-8000-000000000001')->>'enabled')::boolean,
  true, 'o dono vê o grupo e a flag ligada');
select extensions.is(
  jsonb_array_length(public.eva_chip_pool_overview('c3100000-0000-4000-8000-000000000001')->'chips'),
  2, 'o grupo tem os dois chips da empresa');
select extensions.throws_ok(
  $$select public.eva_chip_pool_configure('c3100000-0000-4000-8000-000000000001', '{"otpPct": 60, "blastMaxPct": 50}', 'teste')$$,
  '23514', null, 'OTP + disparo acima de 100% é recusado');
select extensions.lives_ok(
  $$select public.eva_chip_pool_configure('c3100000-0000-4000-8000-000000000001', '{"blastEnabled": false, "dailyLimit": 300}', 'Pausar disparo')$$,
  'o dono desliga o disparo do grupo (kill switch) e muda a cota');
select extensions.is(
  (public.eva_chip_pool_overview('c3100000-0000-4000-8000-000000000001')->'settings'->>'dailyLimit')::int,
  300, 'a cota nova vale para o grupo');
select extensions.throws_ok(
  $$select public.eva_chip_pool_set_stage('c3100000-0000-4000-8000-000000000001', 'c3300000-0000-4000-8000-00000000000f', 'rampa', null, 'teste')$$,
  '42501', 'chip_pool_device_not_in_company', 'chip de fora não entra no grupo');
select extensions.lives_ok(
  $$select public.eva_chip_pool_set_stage('c3100000-0000-4000-8000-000000000001', 'c3300000-0000-4000-8000-00000000000a', 'quarentena', null, 'Bloqueio do WhatsApp')$$,
  'o dono põe o chip 01 em quarentena');
select extensions.throws_ok(
  $$select public.eva_chip_pool_set_stage('c3100000-0000-4000-8000-000000000001', 'c3300000-0000-4000-8000-00000000000a', 'aquecimento', null, 'voltar')$$,
  '22023', 'chip_pool_stage_transition_invalid', 'quarentena não volta para aquecimento');
select extensions.throws_ok(
  $$select public.eva_chip_pool_set_stage('c3100000-0000-4000-8000-000000000001', 'c3300000-0000-4000-8000-00000000000a', 'rampa', null, '  ')$$,
  '22023', 'chip_pool_reason_required', 'trocar de etapa exige motivo');
reset role;

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  (pg_temp.cap('c3300000-0000-4000-8000-00000000000a')->>'limit')::int,
  0, 'chip em quarentena tem cota zero');
select extensions.ok(
  not private.eva_chip_pool_allows('c3300000-0000-4000-8000-00000000000a', 'reply')
  and not private.eva_chip_pool_allows('c3300000-0000-4000-8000-00000000000a', 'otp'),
  'chip em quarentena não responde nem manda OTP');
select extensions.is(
  (pg_temp.cap('c3300000-0000-4000-8000-00000000000b')->'remaining'->>'blast')::int,
  0, 'com o kill switch de disparo ligado nenhum chip dispara');
reset role;
select extensions.is(
  (select count(*)::int from private.eva_chip_pool_audit where empresa_id = 'c3100000-0000-4000-8000-000000000001'),
  2, 'configuração e etapa ficam registradas');

select extensions.ok(
  not has_function_privilege('authenticated', 'private.eva_chip_pool_capacity(uuid,timestamptz)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_reserve_device_send_capacity(uuid,integer)', 'EXECUTE'),
  'cota e reserva de disparo seguem só do servidor');

select * from extensions.finish();
rollback;
