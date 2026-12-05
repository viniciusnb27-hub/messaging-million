-- 20261031140300_eva_blast_meta_diaria: meta diária de disparos com rampa e contador atômico.
-- Fixtures sintéticas, desfeitas no rollback; nenhum provedor, mensagem ou fila real.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('c2800000-0000-4000-8000-0000000000c1', 'meta-diaria-dono@example.invalid'),
  ('c2800000-0000-4000-8000-000000000002', 'meta-diaria-vendedor@example.invalid');
insert into public.profiles(id, name, active) values
  ('c2800000-0000-4000-8000-0000000000c1', 'Dono', true),
  ('c2800000-0000-4000-8000-000000000002', 'Vendedor', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values
  ('c2800000-0000-4000-8000-0000000000c1', 'c_level'::public.app_role),
  ('c2800000-0000-4000-8000-000000000002', 'seller'::public.app_role);
delete from private.eva_c_level_owner;
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, 'c2800000-0000-4000-8000-0000000000c1', 'Synthetic blast target owner');
insert into public.crm_empresas(id, name, slug, active) values
  ('c2810000-0000-4000-8000-000000000001', 'Meta diaria', 'meta-diaria', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('c2810000-0000-4000-8000-000000000001', 'c2800000-0000-4000-8000-0000000000c1', 'admin', true),
  ('c2810000-0000-4000-8000-000000000001', 'c2800000-0000-4000-8000-000000000002', 'seller', true);
insert into public.devices(id, user_id, name, instance_name, provider, status, phone_number) values
  ('c2830000-0000-4000-8000-00000000000a', 'c2800000-0000-4000-8000-0000000000c1',
   'Chip 01', 'metadiaria-a', 'uazapi', 'connected', '5541900000281'),
  ('c2830000-0000-4000-8000-00000000000b', 'c2800000-0000-4000-8000-0000000000c1',
   'Chip 02', 'metadiaria-b', 'uazapi', 'disconnected', '5541900000282');
insert into public.device_empresa_assignments(device_id, empresa_id) values
  ('c2830000-0000-4000-8000-00000000000a', 'c2810000-0000-4000-8000-000000000001'),
  ('c2830000-0000-4000-8000-00000000000b', 'c2810000-0000-4000-8000-000000000001');
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('c2840000-0000-4000-8000-000000000001', 'c2800000-0000-4000-8000-0000000000c1',
   'c2810000-0000-4000-8000-000000000001', 'Meta prospecção', 'prospecting', 'active');
insert into public.blast_campaigns(id, user_id, empresa_id, agent_id, name, status, interval_seconds,
  send_window_start, send_window_end, send_weekdays, send_timezone) values
  ('c2850000-0000-4000-8000-000000000001', 'c2800000-0000-4000-8000-0000000000c1',
   'c2810000-0000-4000-8000-000000000001', 'c2840000-0000-4000-8000-000000000001',
   'Campanha A', 'pending', 45, '00:00', '23:59:59', array[1,2,3,4,5,6,7]::smallint[], 'America/Sao_Paulo'),
  ('c2850000-0000-4000-8000-000000000002', 'c2800000-0000-4000-8000-0000000000c1',
   'c2810000-0000-4000-8000-000000000001', 'c2840000-0000-4000-8000-000000000001',
   'Campanha B', 'pending', 45, '00:00', '23:59:59', array[1,2,3,4,5,6,7]::smallint[], 'America/Sao_Paulo');

-- ── Flag, privilégios e funções puras ───────────────────────────────────────────────────
select extensions.is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.blast_meta_diaria'),
  false, 'meta diária nasce desligada');
select extensions.ok(
  not has_function_privilege('authenticated', 'public.eva_blast_daily_target_reserve(uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_blast_daily_target_reserve(uuid)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.eva_blast_daily_target_reserve(uuid)', 'EXECUTE'),
  'só o serviço reserva da meta');
select extensions.ok(
  not has_function_privilege('authenticated', 'public.eva_blast_daily_target_release(uuid, date)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.eva_blast_daily_target_release(uuid, date)', 'EXECUTE'),
  'só o serviço devolve da meta');
select extensions.ok(
  not has_function_privilege('anon', 'public.eva_blast_daily_target_configure(uuid, integer, integer, date, integer, text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_blast_daily_target_overview(uuid)', 'EXECUTE'),
  'anônimo não lê nem configura a meta');
select extensions.ok(
  not has_table_privilege('authenticated', 'private.eva_blast_daily_target_usage', 'SELECT'),
  'contador não é legível pelo app');

select extensions.is(private.eva_blast_ramp_target(1000, 10000, '2026-11-01', 30, '2026-11-01'), 1000,
  'rampa: primeiro dia = meta inicial');
select extensions.is(private.eva_blast_ramp_target(1000, 10000, '2026-11-01', 30, '2026-10-20'), 1000,
  'rampa: antes do início = meta inicial');
select extensions.is(private.eva_blast_ramp_target(1000, 10000, '2026-11-01', 30, '2026-11-30'), 10000,
  'rampa: dia 30 = meta final');
select extensions.is(private.eva_blast_ramp_target(1000, 10000, '2026-11-01', 30, '2026-12-25'), 10000,
  'rampa: depois fica na meta final');
select extensions.is(private.eva_blast_ramp_target(1000, 10000, '2026-11-01', 30, '2026-11-15'), 5345,
  'rampa: dia 15 interpola (1000 + 9000 × 14/29)');
select extensions.is(private.eva_blast_ramp_target(500, 500, '2026-11-01', 1, '2026-11-09'), 500,
  'meta fixa (rampa de 1 dia)');

select extensions.is(
  private.eva_blast_window_seconds_left('America/Sao_Paulo', '09:00', '18:00', array[1,2,3,4,5]::smallint[],
    '2026-10-28 12:00:00-03'::timestamptz), 6 * 3600, 'janela: quarta ao meio-dia faltam 6 h');
select extensions.is(
  private.eva_blast_window_seconds_left('America/Sao_Paulo', '09:00', '18:00', array[1,2,3,4,5]::smallint[],
    '2026-10-28 07:00:00-03'::timestamptz), 9 * 3600, 'janela: antes de abrir conta a janela inteira');
select extensions.is(
  private.eva_blast_window_seconds_left('America/Sao_Paulo', '09:00', '18:00', array[1,2,3,4,5]::smallint[],
    '2026-10-28 19:00:00-03'::timestamptz), 0, 'janela: depois de fechar = 0');
select extensions.is(
  private.eva_blast_window_seconds_left('America/Sao_Paulo', '09:00', '18:00', array[1,2,3,4,5]::smallint[],
    '2026-11-01 12:00:00-03'::timestamptz), 0, 'janela: domingo sem envio = 0');

-- ── Configuração pela Diretoria ──────────────────────────────────────────────────────────
select set_config('request.jwt.claims', '{"sub":"c2800000-0000-4000-8000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select extensions.throws_ok(
  $$select public.eva_blast_daily_target_configure('c2810000-0000-4000-8000-000000000001', 1000, 10000, null, 30, 'teste')$$,
  '42501', null, 'vendedor não configura a meta');
reset role;

select set_config('request.jwt.claims', '{"sub":"c2800000-0000-4000-8000-0000000000c1","role":"authenticated"}', true);
set local role authenticated;
select extensions.throws_ok(
  $$select public.eva_blast_daily_target_configure('c2810000-0000-4000-8000-000000000001', 1000, 10000, null, 30, '  ')$$,
  '22023', null, 'motivo obrigatório');
select extensions.throws_ok(
  $$select public.eva_blast_daily_target_configure('c2810000-0000-4000-8000-000000000001', 0, 10000, null, 30, 'teste')$$,
  '22023', null, 'meta inválida recusada');
select extensions.is(
  (public.eva_blast_daily_target_configure('c2810000-0000-4000-8000-000000000001', 3, 10000,
    (now() at time zone 'America/Sao_Paulo')::date, 30, 'Começar com 3 por dia')->>'targetToday')::integer,
  3, 'dono configura: meta de hoje = meta inicial');
select extensions.is(
  (public.eva_blast_daily_target_overview('c2810000-0000-4000-8000-000000000001')->>'healthyChips')::integer,
  1, 'visão: conta só o chip conectado');
select extensions.lives_ok(
  $$select public.eva_blast_campaign_daily_target_set('c2850000-0000-4000-8000-000000000002', 1, 'Teto da B')$$,
  'dono põe teto numa campanha');
reset role;
select extensions.is(
  (select count(*)::integer from private.eva_chip_pool_audit
    where empresa_id = 'c2810000-0000-4000-8000-000000000001' and new_value->>'kind' like 'blast_%'),
  2, 'as duas mudanças ficam na auditoria');

-- ── Reserva atômica ──────────────────────────────────────────────────────────────────────
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select extensions.is(
  public.eva_blast_daily_target_reserve('c2850000-0000-4000-8000-000000000001'),
  '{"enforced": false, "allowed": true}'::jsonb, 'flag desligada: não freia nem grava');
reset role;
select extensions.is(
  (select count(*)::integer from private.eva_blast_daily_target_usage
    where scope_id in ('c2810000-0000-4000-8000-000000000001', 'c2850000-0000-4000-8000-000000000001',
      'c2850000-0000-4000-8000-000000000002')), 0, 'flag desligada não grava contador');

insert into private.eva_feature_flag_overrides(flag_key, empresa_id, enabled)
values ('eva.blast_meta_diaria', 'c2810000-0000-4000-8000-000000000001', true);

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select extensions.is(
  (public.eva_blast_daily_target_reserve('c2850000-0000-4000-8000-000000000001')->>'remaining')::integer,
  2, '1ª reserva: faltam 2');
select extensions.ok(
  (public.eva_blast_daily_target_reserve('c2850000-0000-4000-8000-000000000002')->>'allowed')::boolean,
  'campanha B usa o teto dela (1) e a meta da empresa');
select extensions.is(
  public.eva_blast_daily_target_reserve('c2850000-0000-4000-8000-000000000002')->>'scope',
  'campaign', 'campanha B bate o próprio teto');
select extensions.ok(
  (public.eva_blast_daily_target_reserve('c2850000-0000-4000-8000-000000000001')->>'allowed')::boolean,
  '3ª da empresa ainda cabe (a negativa da B devolveu a unidade da empresa)');
select extensions.is(
  public.eva_blast_daily_target_reserve('c2850000-0000-4000-8000-000000000001')->>'reason',
  'daily_target_reached', 'meta da empresa batida');
reset role;
select extensions.is(
  (select used from private.eva_blast_daily_target_usage where scope_kind = 'empresa'
    and scope_id = 'c2810000-0000-4000-8000-000000000001'),
  3, 'contador nunca passa da meta');

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select extensions.ok(
  public.eva_blast_daily_target_release('c2850000-0000-4000-8000-000000000001',
    (now() at time zone 'America/Sao_Paulo')::date),
  'devolve a unidade de um envio que não saiu');
select extensions.ok(
  (public.eva_blast_daily_target_reserve('c2850000-0000-4000-8000-000000000001')->>'allowed')::boolean,
  'depois da devolução cabe mais um');
reset role;

select set_config('request.jwt.claims', '{"sub":"c2800000-0000-4000-8000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select extensions.throws_ok(
  $$select public.eva_blast_daily_target_reserve('c2850000-0000-4000-8000-000000000001')$$,
  '42501', null, 'app não reserva da meta');
reset role;

-- Remover a meta: volta a valer só a cota dos chips.
select set_config('request.jwt.claims', '{"sub":"c2800000-0000-4000-8000-0000000000c1","role":"authenticated"}', true);
set local role authenticated;
select extensions.ok(
  (public.eva_blast_daily_target_configure('c2810000-0000-4000-8000-000000000001', null, null, null, null,
    'Sem meta')->>'targetToday') is null, 'dono remove a meta');
reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select extensions.ok(
  (public.eva_blast_daily_target_reserve('c2850000-0000-4000-8000-000000000001')->>'enforced')::boolean is false,
  'sem meta configurada a reserva não freia');
reset role;

-- ── Índices da fila ──────────────────────────────────────────────────────────────────────
select extensions.ok(
  exists(select 1 from pg_indexes where indexname = 'blast_campaigns_running_started_idx'),
  'índice das campanhas running');
select extensions.ok(
  exists(select 1 from pg_indexes where indexname = 'blast_delivery_attempts_device_created_idx'),
  'índice do último envio por chip');

-- ── Lease da campanha devolvido ao terminar o lote ───────────────────────────────────────
select extensions.ok(
  not has_function_privilege('authenticated', 'public.eva_release_job_lease(text, uuid)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.eva_release_job_lease(text, uuid)', 'EXECUTE'),
  'só o serviço devolve lease');
select set_config('s2.lease', public.acquire_job_lease('blast:s2-teste', 25)::text, true);
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select extensions.ok(not public.eva_release_job_lease('blast:s2-teste', gen_random_uuid()),
  'lease de outro dono não é devolvido');
select extensions.ok(public.eva_release_job_lease('blast:s2-teste', current_setting('s2.lease')::uuid),
  'quem tem o lease devolve');
reset role;
select extensions.ok(public.acquire_job_lease('blast:s2-teste', 25) is not null,
  'a chamada seguinte pega o lease na hora');

select * from extensions.finish();
rollback;
