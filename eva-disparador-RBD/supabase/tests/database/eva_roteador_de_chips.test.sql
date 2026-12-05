-- 20261023130300_eva_roteador_de_chips: qualquer chip do grupo responde e manda OTP, com
-- troca de chip. Fixtures sintéticas, desfeitas no rollback; nenhum provedor real.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- Colunas de campanha que existem em produção e não no histórico do repositório.
alter table public.conversations
  add column if not exists campaign_id uuid,
  add column if not exists blast_contact_id uuid;

insert into auth.users(id, email) values
  ('c4000000-0000-4000-8000-0000000000c1', 'roteador-dono@example.invalid');
insert into public.profiles(id, name, active) values
  ('c4000000-0000-4000-8000-0000000000c1', 'Dono', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values
  ('c4000000-0000-4000-8000-0000000000c1', 'c_level'::public.app_role);
delete from private.eva_c_level_owner;
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, 'c4000000-0000-4000-8000-0000000000c1', 'Synthetic chip router owner');
insert into public.crm_empresas(id, name, slug, active) values
  ('c4100000-0000-4000-8000-000000000001', 'Roteador de chips', 'roteador-de-chips', true);
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('c4100000-0000-4000-8000-000000000001', 'c4000000-0000-4000-8000-0000000000c1', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('c4200000-0000-4000-8000-000000000001', 'c4000000-0000-4000-8000-0000000000c1',
   'c4100000-0000-4000-8000-000000000001', 'Agente SPIN', 'receptive', 'active');
insert into public.devices(id, user_id, name, instance_name, provider, status, phone_number) values
  ('c4300000-0000-4000-8000-00000000000a', 'c4000000-0000-4000-8000-0000000000c1',
   'Chip 01', 'roteador-a', 'uazapi', 'connected', '5541900000021'),
  ('c4300000-0000-4000-8000-00000000000b', 'c4000000-0000-4000-8000-0000000000c1',
   'Chip 02', 'roteador-b', 'uazapi', 'connected', '5541900000022'),
  ('c4300000-0000-4000-8000-00000000000c', 'c4000000-0000-4000-8000-0000000000c1',
   'Chip 03', 'roteador-c', 'uazapi', 'connected', '5541900000023');
insert into public.device_empresa_assignments(device_id, empresa_id) values
  ('c4300000-0000-4000-8000-00000000000a', 'c4100000-0000-4000-8000-000000000001'),
  ('c4300000-0000-4000-8000-00000000000b', 'c4100000-0000-4000-8000-000000000001'),
  ('c4300000-0000-4000-8000-00000000000c', 'c4100000-0000-4000-8000-000000000001');

update private.eva_external_effect_controls
   set mode = 'allowlist', global_allowed = false, updated_reason = 'pgTAP fixture'
 where effect = 'whatsapp_agent_reply';
insert into private.eva_external_effect_empresa_allowlist(effect, empresa_id, reason)
values ('whatsapp_agent_reply', 'c4100000-0000-4000-8000-000000000001', 'pgTAP fixture')
on conflict (effect, empresa_id) do update set reason = excluded.reason;

-- O dono autorizou o agente SPIN só no chip 01.
insert into private.eva_whatsapp_agent_reply_scopes(
  empresa_id, device_id, agent_id, route_kind, active, starts_at, expires_at, max_attempts, reason)
values ('c4100000-0000-4000-8000-000000000001', 'c4300000-0000-4000-8000-00000000000a',
  'c4200000-0000-4000-8000-000000000001', 'spontaneous_inbound', true, now() - interval '1 hour',
  now() + interval '1 day', 100, 'Escopo do chip 01 para o SPIN');

-- O cliente escreveu no chip 02.
insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status) values
  ('c4400000-0000-4000-8000-000000000001', 'c4200000-0000-4000-8000-000000000001',
   'c4300000-0000-4000-8000-00000000000b', 'c4100000-0000-4000-8000-000000000001',
   '5541988880021', 'active');
insert into public.messages(id, conversation_id, role, content) values
  ('c4500000-0000-4000-8000-000000000001', 'c4400000-0000-4000-8000-000000000001', 'user', 'Oi');
insert into public.agent_message_jobs(id, incoming_message_id, conversation_id, agent_id, device_id, route_kind) values
  ('c4600000-0000-4000-8000-000000000001', 'c4500000-0000-4000-8000-000000000001',
   'c4400000-0000-4000-8000-000000000001', 'c4200000-0000-4000-8000-000000000001',
   'c4300000-0000-4000-8000-00000000000b', 'spontaneous_inbound');

-- ── 1. Flag desligada: tudo como hoje ────────────────────────────────────────────────────
select extensions.is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.chips_roteador'),
  false, 'a flag eva.chips_roteador nasce desligada');
select extensions.ok(
  private.eva_chip_router_same_pool('c4100000-0000-4000-8000-000000000001',
    'c4300000-0000-4000-8000-00000000000a', 'c4300000-0000-4000-8000-00000000000a')
  and not private.eva_chip_router_same_pool('c4100000-0000-4000-8000-000000000001',
    'c4300000-0000-4000-8000-00000000000a', 'c4300000-0000-4000-8000-00000000000b'),
  'flag desligada: só o mesmo chip conta como igual');

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  (select count(*)::int from public.claim_agent_message_job(
    'c4600000-0000-4000-8000-000000000001', 'c4700000-0000-4000-8000-000000000001')),
  0, 'flag desligada: o escopo do chip 01 não autoriza responder pelo chip 02');
select extensions.is(
  public.eva_chip_router_reply_device('c4400000-0000-4000-8000-000000000001',
    'c4300000-0000-4000-8000-00000000000b', true)->>'reason',
  'router_disabled', 'flag desligada: a resposta não troca de chip');
select extensions.is(
  private.eva_chip_router_otp_device('c4100000-0000-4000-8000-000000000001',
    'c4300000-0000-4000-8000-00000000000a'),
  'c4300000-0000-4000-8000-00000000000a'::uuid, 'flag desligada: o OTP sai do chip configurado');
select extensions.is(
  (select route_reason from public.resolve_inbound_route('c4300000-0000-4000-8000-00000000000c', '5541988880029')),
  'inactive_conversation_no_product_agent', 'flag desligada: chip sem agente não atende (como hoje)');
reset role;

-- ── 2. Flag ligada: escopo vale para o grupo ─────────────────────────────────────────────
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('c4100000-0000-4000-8000-000000000001', 'eva.chips_roteador', true);
insert into private.eva_chip_router_settings(empresa_id, default_agent_id)
values ('c4100000-0000-4000-8000-000000000001', 'c4200000-0000-4000-8000-000000000001');

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  (select count(*)::int from public.claim_agent_message_job(
    'c4600000-0000-4000-8000-000000000001', 'c4700000-0000-4000-8000-000000000001')),
  1, 'flag ligada: o escopo do agente no grupo autoriza responder pelo chip 02');
select extensions.is(
  (select route_reason || '|' || agent_id::text
     from public.resolve_inbound_route('c4300000-0000-4000-8000-00000000000c', '5541988880029')),
  'chip_pool_router|c4200000-0000-4000-8000-000000000001',
  'flag ligada: chip sem agente entrega a mensagem para o agente do roteador');

-- ── 3. Troca de chip na resposta ─────────────────────────────────────────────────────────
select extensions.is(
  public.eva_chip_router_reply_device('c4400000-0000-4000-8000-000000000001',
    'c4300000-0000-4000-8000-00000000000b', false)->>'reason',
  'current_chip_ok', 'chip da conversa saudável: a resposta sai por ele');
reset role;
update public.devices set circuit_open_until = now() + interval '5 minutes', failure_streak = 3
 where id = 'c4300000-0000-4000-8000-00000000000b';
set local role service_role;
select extensions.is(
  public.eva_chip_router_reply_device('c4400000-0000-4000-8000-000000000001',
    'c4300000-0000-4000-8000-00000000000b', false)
    - 'previousDeviceId' - 'routerEnabled',
  jsonb_build_object('deviceId', 'c4300000-0000-4000-8000-00000000000a', 'switched', true,
    'reason', 'switched_to_healthy_chip',
    'continuityMessage', 'Oi, aqui é a Eva da Roteador de chips, continuando seu atendimento por este número.'),
  'chip caiu: a resposta passa para o próximo chip saudável, com a continuidade no nome da empresa');
reset role;
select extensions.is(
  (select device_id from public.conversations where id = 'c4400000-0000-4000-8000-000000000001'),
  'c4300000-0000-4000-8000-00000000000a'::uuid, 'a conversa passa para o chip novo');

insert into private.eva_chip_pool_members(device_id, empresa_id, stage)
values ('c4300000-0000-4000-8000-00000000000c', 'c4100000-0000-4000-8000-000000000001', 'quarentena');
update public.devices set status = 'disconnected' where id = 'c4300000-0000-4000-8000-00000000000a';
set local role service_role;
select extensions.is(
  public.eva_chip_router_reply_device('c4400000-0000-4000-8000-000000000001',
    'c4300000-0000-4000-8000-00000000000a', true)->>'reason',
  'no_healthy_chip', 'sem chip saudável (outro em quarentena) a resposta espera, sem trocar');

-- ── 4. OTP pelo chip mais saudável ───────────────────────────────────────────────────────
select extensions.is(
  private.eva_chip_router_otp_device('c4100000-0000-4000-8000-000000000001',
    'c4300000-0000-4000-8000-00000000000a'),
  'c4300000-0000-4000-8000-00000000000a'::uuid,
  'sem chip saudável o OTP fica no chip configurado (como com a flag desligada; 20261024050000)');
reset role;
update public.devices set status = 'connected', circuit_open_until = null, failure_streak = 0
 where id in ('c4300000-0000-4000-8000-00000000000a', 'c4300000-0000-4000-8000-00000000000b');
set local role service_role;
select extensions.is(
  private.eva_chip_router_otp_device('c4100000-0000-4000-8000-000000000001',
    'c4300000-0000-4000-8000-00000000000b'),
  'c4300000-0000-4000-8000-00000000000b'::uuid, 'o chip configurado continua preferido enquanto saudável');
reset role;
update public.devices set circuit_open_until = now() + interval '5 minutes'
 where id = 'c4300000-0000-4000-8000-00000000000b';
set local role service_role;
select extensions.is(
  private.eva_chip_router_otp_device('c4100000-0000-4000-8000-000000000001',
    'c4300000-0000-4000-8000-00000000000b'),
  'c4300000-0000-4000-8000-00000000000a'::uuid, 'o chip configurado caiu: o OTP sai do mais saudável do grupo');
reset role;

-- Cota de 20% de OTP esgotada: o código sai mesmo assim pelo chip saudável (20261024050000).
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('c4100000-0000-4000-8000-000000000001', 'eva.chips_pool', true);
insert into private.eva_chip_pool_settings(empresa_id, daily_limit) values ('c4100000-0000-4000-8000-000000000001', 10);
set local session_replication_role = replica;
insert into public.message_delivery_outbox(device_id, source, status, created_at)
select 'c4300000-0000-4000-8000-00000000000a', 'clinic_self_registration_otp', 'sent', now()
  from generate_series(1, 2);
set local session_replication_role = origin;
set local role service_role;
select extensions.is(
  private.eva_chip_router_otp_device('c4100000-0000-4000-8000-000000000001',
    'c4300000-0000-4000-8000-00000000000a'),
  'c4300000-0000-4000-8000-00000000000a'::uuid,
  'cota de OTP esgotada (2 de 10 = 20%) e nenhum outro chip saudável: o OTP não para');
reset role;

select extensions.ok(
  position('eva_chip_router_otp_device' in
    pg_get_functiondef('private.eva_patient_self_registration_active_route()'::regprocedure)) > 0,
  'a rota do OTP usa o chip do grupo');
select extensions.ok(
  position('eva_chip_router_same_pool' in
    pg_get_functiondef('private.eva_reserve_whatsapp_agent_reply_scope(uuid,uuid,uuid,text,text,text,uuid)'::regprocedure)) > 0
  and position('conversation.device_id = p_device_id' in
    pg_get_functiondef('private.eva_reserve_whatsapp_agent_reply_scope(uuid,uuid,uuid,text,text,text,uuid)'::regprocedure)) > 0,
  'a reserva do envio aceita o escopo do grupo e continua exigindo o chip atual da conversa');
select extensions.ok(
  position('crm_contact_suppressions' in
    pg_get_functiondef('public.claim_agent_message_jobs(integer,uuid)'::regprocedure)) > 0
  and position('crm_contact_suppressions' in
    pg_get_functiondef('private.eva_reserve_whatsapp_agent_reply_scope(uuid,uuid,uuid,text,text,text,uuid)'::regprocedure)) > 0,
  'a lista de bloqueio continua valendo no claim e no envio');
select extensions.ok(
  not has_function_privilege('authenticated', 'public.eva_chip_router_reply_device(uuid,uuid,boolean)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_chip_router_reply_device(uuid,uuid,boolean)', 'EXECUTE'),
  'só o servidor troca o chip da resposta');

-- ── 5. C-Level ───────────────────────────────────────────────────────────────────────────
select set_config('request.jwt.claim.sub', 'c4000000-0000-4000-8000-0000000000c1', true);
select set_config('request.jwt.claims', '{"sub":"c4000000-0000-4000-8000-0000000000c1","role":"authenticated"}', true);
set local role authenticated;
select extensions.is(
  public.eva_chip_router_overview('c4100000-0000-4000-8000-000000000001')->>'defaultAgentId',
  'c4200000-0000-4000-8000-000000000001', 'o dono vê o agente do roteador');
select extensions.throws_ok(
  $$select public.eva_chip_router_configure('c4100000-0000-4000-8000-000000000001', null, '', 'teste')$$,
  '22023', 'chip_router_continuity_message_invalid', 'mensagem de continuidade vazia é recusada');
select extensions.is(
  public.eva_chip_router_configure('c4100000-0000-4000-8000-000000000001', null,
    'Oi, é a Eva continuando por aqui.', 'Trocar mensagem')->>'continuityMessage',
  'Oi, é a Eva continuando por aqui.', 'o dono muda a mensagem de continuidade');
reset role;

select * from extensions.finish();
rollback;
