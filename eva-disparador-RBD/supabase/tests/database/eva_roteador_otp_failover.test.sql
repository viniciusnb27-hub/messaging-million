-- 20261024050000_eva_roteador_otp_failover: ponta a ponta do roteador com as quatro flags
-- ligadas (eva.chips_pool, eva.chips_roteador, eva.chips_conversa_cliente,
-- eva.chips_agente_por_tipo): OTP do portal nativo com queda de chip, reserva de OTP, troca de
-- chip mantendo a conversa do cliente, SPIN e disparo do Agente 4 no grupo, e nada entre
-- empresas. Fixtures sintéticas, desfeitas no rollback; nenhum provedor real.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- Colunas de campanha que existem em produção e não no histórico do repositório.
alter table public.conversations
  add column if not exists campaign_id uuid,
  add column if not exists blast_contact_id uuid;

-- ── Fixture: empresa X (MobiMedical de teste) com chips A, B, C e empresa Y com o chip D ──
insert into auth.users(id, aud, role, phone, phone_confirmed_at, created_at, updated_at) values
  ('c9000000-0000-4000-8000-000000000001', 'authenticated', 'authenticated', '5511999000101', now(), now(), now()),
  ('c9000000-0000-4000-8000-000000000002', 'authenticated', 'authenticated', '5511999000102', now(), now(), now()),
  ('c9000000-0000-4000-8000-0000000000c1', 'authenticated', 'authenticated', null, null, now(), now());
insert into public.profiles(id, name, active) values
  ('c9000000-0000-4000-8000-000000000001', 'Paciente um', true),
  ('c9000000-0000-4000-8000-000000000002', 'Paciente dois', true),
  ('c9000000-0000-4000-8000-0000000000c1', 'Dono', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values
  ('c9000000-0000-4000-8000-000000000001', 'client'),
  ('c9000000-0000-4000-8000-000000000002', 'client'),
  ('c9000000-0000-4000-8000-0000000000c1', 'c_level')
on conflict do nothing;
delete from private.eva_c_level_owner;
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, 'c9000000-0000-4000-8000-0000000000c1', 'Synthetic chip failover owner');
insert into public.eva_identity_profiles(user_id, display_name, email, phone, cpf_digits, eva_role, status, identity_source) values
  ('c9000000-0000-4000-8000-000000000001', 'Paciente um', null, '5511999000101', '52998224725', 'client', 'active', 'supabase'),
  ('c9000000-0000-4000-8000-000000000002', 'Paciente dois', null, '5511999000102', '11144477735', 'client', 'active', 'supabase');

insert into public.crm_empresas(id, name, slug, active) values
  ('c9100000-0000-4000-8000-00000000000a', 'MobiMedical Teste', 'mobimedical-teste-roteador', true),
  ('c9100000-0000-4000-8000-00000000000b', 'Outra Empresa', 'outra-empresa-roteador', true);
insert into public.crm_empresa_members(empresa_id, user_id, role) values
  ('c9100000-0000-4000-8000-00000000000a', 'c9000000-0000-4000-8000-0000000000c1', 'operator'),
  ('c9100000-0000-4000-8000-00000000000b', 'c9000000-0000-4000-8000-0000000000c1', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.eva_products(code, name, status, sales_enabled, billing_enabled)
values ('MOBIMEDICAL', 'MobiMedical', 'active', true, true)
on conflict (code) do update set status = 'active';

insert into public.agents(id, user_id, empresa_id, name, type, status, restrictions, crm_enabled, followup_max) values
  ('c9200000-0000-4000-8000-0000000000f1', 'c9000000-0000-4000-8000-0000000000c1',
   'c9100000-0000-4000-8000-00000000000a', 'OTP dedicado', 'receptive', 'active',
   'PATIENT_SELF_REGISTRATION_OTP_ONLY', false, 0);
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('c9200000-0000-4000-8000-0000000000a1', 'c9000000-0000-4000-8000-0000000000c1',
   'c9100000-0000-4000-8000-00000000000a', 'SPIN', 'receptive', 'active'),
  ('c9200000-0000-4000-8000-0000000000b1', 'c9000000-0000-4000-8000-0000000000c1',
   'c9100000-0000-4000-8000-00000000000b', 'Agente da outra empresa', 'receptive', 'active');

insert into public.devices(id, user_id, name, instance_name, provider, status, phone_number, api_url) values
  ('c9300000-0000-4000-8000-00000000000a', 'c9000000-0000-4000-8000-0000000000c1', 'Chip A', 'falha-a', 'uazapi', 'connected', '5541900000901', 'https://provider.invalid'),
  ('c9300000-0000-4000-8000-00000000000b', 'c9000000-0000-4000-8000-0000000000c1', 'Chip B', 'falha-b', 'uazapi', 'connected', '5541900000902', 'https://provider.invalid'),
  ('c9300000-0000-4000-8000-00000000000c', 'c9000000-0000-4000-8000-0000000000c1', 'Chip C', 'falha-c', 'uazapi', 'connected', '5541900000903', 'https://provider.invalid'),
  ('c9300000-0000-4000-8000-00000000000d', 'c9000000-0000-4000-8000-0000000000c1', 'Chip D', 'falha-d', 'uazapi', 'connected', '5541900000904', 'https://provider.invalid');
insert into public.device_empresa_assignments(device_id, empresa_id) values
  ('c9300000-0000-4000-8000-00000000000a', 'c9100000-0000-4000-8000-00000000000a'),
  ('c9300000-0000-4000-8000-00000000000b', 'c9100000-0000-4000-8000-00000000000a'),
  ('c9300000-0000-4000-8000-00000000000c', 'c9100000-0000-4000-8000-00000000000a'),
  ('c9300000-0000-4000-8000-00000000000d', 'c9100000-0000-4000-8000-00000000000b');

-- OTP configurado no chip A, como o chip01 de hoje.
insert into public.eva_clinic_product_config(empresa_id, product_id, provider_key, default_agent_id, base_url, enabled, effect_mode, metadata)
select 'c9100000-0000-4000-8000-00000000000a', id, 'MOBIMEDICAL', 'c9200000-0000-4000-8000-0000000000f1',
  'https://clinic.invalid', false, 'SHADOW',
  '{"patientRegistrationAgentId":"c9200000-0000-4000-8000-0000000000f1","patientRegistrationDeviceId":"c9300000-0000-4000-8000-00000000000a"}'
  from public.eva_products where code = 'MOBIMEDICAL';

-- Pacientes do portal da empresa X.
insert into public.pipelines(id, name, owner_id, empresa_id) values
  ('c9400000-0000-4000-8000-000000000001', 'Pacientes', 'c9000000-0000-4000-8000-0000000000c1', 'c9100000-0000-4000-8000-00000000000a');
insert into public.pipeline_stages(id, pipeline_id, name, empresa_id) values
  ('c9410000-0000-4000-8000-000000000001', 'c9400000-0000-4000-8000-000000000001', 'Pacientes', 'c9100000-0000-4000-8000-00000000000a');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number) values
  ('c9420000-0000-4000-8000-000000000001', 'c9100000-0000-4000-8000-00000000000a', 'c9400000-0000-4000-8000-000000000001',
   'c9410000-0000-4000-8000-000000000001', 'Paciente um', '5511999000101'),
  ('c9420000-0000-4000-8000-000000000002', 'c9100000-0000-4000-8000-00000000000a', 'c9400000-0000-4000-8000-000000000001',
   'c9410000-0000-4000-8000-000000000001', 'Paciente dois', '5511999000102');
insert into public.eva_client_auth_links(empresa_id, client_id, user_id, status) values
  ('c9100000-0000-4000-8000-00000000000a', 'c9420000-0000-4000-8000-000000000001', 'c9000000-0000-4000-8000-000000000001', 'ACTIVE'),
  ('c9100000-0000-4000-8000-00000000000a', 'c9420000-0000-4000-8000-000000000002', 'c9000000-0000-4000-8000-000000000002', 'ACTIVE');

-- As quatro flags ligadas nas duas empresas; o chip C da empresa X está em quarentena.
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
select empresa.id, flag.key, true
  from (values ('c9100000-0000-4000-8000-00000000000a'::uuid), ('c9100000-0000-4000-8000-00000000000b'::uuid)) empresa(id)
 cross join (values ('eva.chips_pool'), ('eva.chips_roteador'), ('eva.chips_conversa_cliente'), ('eva.chips_agente_por_tipo')) flag(key);
insert into private.eva_chip_router_settings(empresa_id, default_agent_id) values
  ('c9100000-0000-4000-8000-00000000000a', 'c9200000-0000-4000-8000-0000000000a1'),
  ('c9100000-0000-4000-8000-00000000000b', 'c9200000-0000-4000-8000-0000000000b1');
insert into private.eva_chip_pool_members(device_id, empresa_id, stage) values
  ('c9300000-0000-4000-8000-00000000000c', 'c9100000-0000-4000-8000-00000000000a', 'quarentena');

create function pg_temp.otp_route() returns uuid language sql as $$
  select r.device_id from private.eva_patient_self_registration_active_route() r
    join public.eva_clinic_product_config cfg on cfg.empresa_id = r.empresa_id and cfg.provider_key = 'MOBIMEDICAL'
   where private.eva_chip_router_otp_route_pinned(cfg.empresa_id, cfg.metadata->>'patientRegistrationDeviceId', r.device_id)
     and cfg.metadata->>'patientRegistrationAgentId' = r.agent_id::text $$;

-- ── 1. OTP do portal nativo: chip configurado saudável ───────────────────────────────────
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  public.eva_patient_auth_command('activate_cutover', jsonb_build_object(
    'actor_user_id', 'c9000000-0000-4000-8000-0000000000c1', 'release_sha', repeat('a', 40),
    'authorization_reference', 'Synthetic explicit activation'))->>'completed',
  'true', 'com o roteador ligado o portal acha o remetente dedicado');
select extensions.is(pg_temp.otp_route(), 'c9300000-0000-4000-8000-00000000000a'::uuid,
  'chip A saudável: o OTP continua saindo do chip configurado');
select extensions.is(
  public.eva_patient_auth_command('request', jsonb_build_object('token_hash', repeat('1', 64),
    'identifier', '52998224725', 'identifier_hash', repeat('2', 64), 'browser_hash', repeat('3', 64),
    'ip_hash', repeat('4', 64)))->>'phone',
  '+5511999000101', 'paciente um pede o código');
select extensions.is(
  public.eva_patient_auth_command('hook_claim', jsonb_build_object('hook_id_hash', repeat('5', 64),
    'user_id', 'c9000000-0000-4000-8000-000000000001', 'phone', '+5511999000101'))->>'device_id',
  'c9300000-0000-4000-8000-00000000000a', 'o código do paciente um sai pelo chip A');

-- ── 2. Chip A cai: o próximo OTP sai pelo chip B ─────────────────────────────────────────
update public.devices set status = 'disconnected' where id = 'c9300000-0000-4000-8000-00000000000a';
select extensions.is(pg_temp.otp_route(), 'c9300000-0000-4000-8000-00000000000b'::uuid,
  'chip A caiu: a rota do OTP passa para o chip B (não para o C em quarentena nem o D de outra empresa)');
select extensions.is(
  public.eva_patient_auth_command('request', jsonb_build_object('token_hash', repeat('6', 64),
    'identifier', '11144477735', 'identifier_hash', repeat('7', 64), 'browser_hash', repeat('8', 64),
    'ip_hash', repeat('9', 64)))->>'phone',
  '+5511999000102', 'chip A caiu: o paciente dois ainda consegue pedir o código');
select extensions.is(
  public.eva_patient_auth_command('hook_claim', jsonb_build_object('hook_id_hash', repeat('a', 64),
    'user_id', 'c9000000-0000-4000-8000-000000000002', 'phone', '+5511999000102'))->>'device_id',
  'c9300000-0000-4000-8000-00000000000b', 'chip A caiu: o código do paciente dois sai pelo chip B');
select extensions.is(
  (public.eva_patient_auth_command('activation_preflight', '{}'::jsonb)->>'dedicatedSenderReady')::boolean,
  true, 'o painel continua vendo o remetente pronto durante a troca');

-- ── 3. Nenhum chip saudável: fica no configurado e nunca vai para outra empresa ──────────
update public.devices set circuit_open_until = now() + interval '5 minutes'
 where id = 'c9300000-0000-4000-8000-00000000000b';
select extensions.is(
  private.eva_chip_router_otp_device('c9100000-0000-4000-8000-00000000000a', 'c9300000-0000-4000-8000-00000000000a'),
  'c9300000-0000-4000-8000-00000000000a'::uuid,
  'sem chip saudável o OTP fica no configurado (como com a flag desligada), nunca no chip D');
select extensions.is(pg_temp.otp_route(), null::uuid, 'chip configurado fora do ar: sem rota, como hoje');
update public.devices set status = 'connected', circuit_open_until = null
 where id in ('c9300000-0000-4000-8000-00000000000a', 'c9300000-0000-4000-8000-00000000000b');

-- ── 4. Reserva de 20% para OTP ───────────────────────────────────────────────────────────
insert into private.eva_chip_pool_settings(empresa_id, daily_limit)
values ('c9100000-0000-4000-8000-00000000000a', 10);
select extensions.is(
  private.eva_chip_pool_capacity('c9300000-0000-4000-8000-00000000000a', date_trunc('day', now() at time zone 'America/Sao_Paulo') at time zone 'America/Sao_Paulo' + interval '10 hours')->'remaining',
  '{"otp": 1, "reply": 8, "blast": 5}'::jsonb,
  'limite 10 com 1 OTP já enviado: falta 1 da reserva de 2, respostas usam 8 e disparo no máximo 5');
set local session_replication_role = replica;
insert into public.message_delivery_outbox(device_id, source, status, created_at)
select 'c9300000-0000-4000-8000-00000000000a', 'agent', 'accepted', now() from generate_series(1, 8);
set local session_replication_role = origin;
select extensions.is(
  private.eva_chip_pool_capacity('c9300000-0000-4000-8000-00000000000a', date_trunc('day', now() at time zone 'America/Sao_Paulo') at time zone 'America/Sao_Paulo' + interval '10 hours')->'remaining',
  '{"otp": 1, "reply": 0, "blast": 0}'::jsonb,
  'respostas esgotadas antes das 20h: a reserva de OTP continua livre');
select extensions.ok(
  not private.eva_chip_pool_allows('c9300000-0000-4000-8000-00000000000a', 'blast'),
  'o disparo nunca come a reserva do OTP');
set local session_replication_role = replica;
insert into public.message_delivery_outbox(device_id, source, status, created_at)
select device_id, 'clinic_first_access_otp', 'sent', now()
  from (values ('c9300000-0000-4000-8000-00000000000a'::uuid), ('c9300000-0000-4000-8000-00000000000b'::uuid)) d(device_id),
       generate_series(1, 2);
set local session_replication_role = origin;
select extensions.is(pg_temp.otp_route(), 'c9300000-0000-4000-8000-00000000000a'::uuid,
  'reserva de OTP esgotada nos chips A e B: o código sai mesmo assim pelo configurado');
delete from private.eva_chip_pool_settings where empresa_id = 'c9100000-0000-4000-8000-00000000000a';

-- ── 4b. Chip novo aquecendo no Automind não entra no trabalho do grupo ───────────────────
insert into public.devices(id, user_id, name, instance_name, provider, status, phone_number, api_url) values
  ('c9300000-0000-4000-8000-00000000000e', 'c9000000-0000-4000-8000-0000000000c1', 'Chip E (Salvy novo)',
   'falha-e', 'uazapi', 'connected', '5541900000905', 'https://provider.invalid');
insert into public.device_empresa_assignments(device_id, empresa_id) values
  ('c9300000-0000-4000-8000-00000000000e', 'c9100000-0000-4000-8000-00000000000a');
insert into private.eva_automind_enrollments(empresa_id, device_id, instance_name, status, last_operation, attempt_key, enrolled_at, created_by)
values ('c9100000-0000-4000-8000-00000000000a', 'c9300000-0000-4000-8000-00000000000e', 'falha-e', 'enrolled', 'enroll',
  gen_random_uuid(), now(), 'c9000000-0000-4000-8000-0000000000c1');
update public.devices set status = 'disconnected'
 where id in ('c9300000-0000-4000-8000-00000000000a', 'c9300000-0000-4000-8000-00000000000b');
select extensions.is(
  private.eva_chip_pool_capacity('c9300000-0000-4000-8000-00000000000e')->>'stage',
  'aquecimento', 'chip conectado e aquecendo no Automind conta como aquecimento');
select extensions.is(
  private.eva_chip_router_otp_device('c9100000-0000-4000-8000-00000000000a', 'c9300000-0000-4000-8000-00000000000a'),
  'c9300000-0000-4000-8000-00000000000a'::uuid, 'o OTP não vai para o chip que está aquecendo');
update private.eva_automind_enrollments set status = 'removed', last_operation = 'remove', removed_at = now()
 where device_id = 'c9300000-0000-4000-8000-00000000000e';
select extensions.is(
  private.eva_chip_router_otp_device('c9100000-0000-4000-8000-00000000000a', 'c9300000-0000-4000-8000-00000000000a'),
  'c9300000-0000-4000-8000-00000000000e'::uuid, 'aquecido e fora do Automind: o chip novo assume o OTP');
update public.devices set status = 'connected'
 where id in ('c9300000-0000-4000-8000-00000000000a', 'c9300000-0000-4000-8000-00000000000b');
update public.device_empresa_assignments set released_at = now()
 where device_id = 'c9300000-0000-4000-8000-00000000000e';

-- ── 5. SPIN: a conversa do cliente segue entre chips, com o mesmo histórico ──────────────
update private.eva_external_effect_controls
   set mode = 'allowlist', global_allowed = false, updated_reason = 'pgTAP fixture'
 where effect = 'whatsapp_agent_reply';
insert into private.eva_external_effect_empresa_allowlist(effect, empresa_id, reason) values
  ('whatsapp_agent_reply', 'c9100000-0000-4000-8000-00000000000a', 'pgTAP fixture'),
  ('whatsapp_agent_reply', 'c9100000-0000-4000-8000-00000000000b', 'pgTAP fixture')
on conflict (effect, empresa_id) do update set reason = excluded.reason;
-- O dono autorizou o SPIN só no chip A (como o escopo do chip01 hoje).
insert into private.eva_whatsapp_agent_reply_scopes(
  empresa_id, device_id, agent_id, route_kind, active, starts_at, expires_at, max_attempts, reason)
values ('c9100000-0000-4000-8000-00000000000a', 'c9300000-0000-4000-8000-00000000000a',
  'c9200000-0000-4000-8000-0000000000a1', 'spontaneous_inbound', true, now() - interval '1 hour',
  now() + interval '1 day', 100, 'Escopo do SPIN no chip A');

insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status) values
  ('c9500000-0000-4000-8000-000000000001', 'c9200000-0000-4000-8000-0000000000a1',
   'c9300000-0000-4000-8000-00000000000a', 'c9100000-0000-4000-8000-00000000000a', '5541988880901', 'active');
insert into public.messages(id, conversation_id, role, content) values
  ('c9510000-0000-4000-8000-000000000001', 'c9500000-0000-4000-8000-000000000001', 'user', 'Oi, quero saber do plano');

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  (select route_reason || '|' || conversation_id::text
     from public.resolve_inbound_route('c9300000-0000-4000-8000-00000000000a', '5541988880901')),
  'customer_conversation|c9500000-0000-4000-8000-000000000001',
  'SPIN: o cliente que escreve no chip A cai na conversa dele');
reset role;

-- O chip A cai antes da resposta: a resposta troca para o chip B e a conversa vai junto.
update public.devices set circuit_open_until = now() + interval '5 minutes', failure_streak = 3
 where id = 'c9300000-0000-4000-8000-00000000000a';
set local role service_role;
select extensions.is(
  public.eva_chip_router_reply_device('c9500000-0000-4000-8000-000000000001',
    'c9300000-0000-4000-8000-00000000000a', false) - 'previousDeviceId' - 'routerEnabled',
  jsonb_build_object('deviceId', 'c9300000-0000-4000-8000-00000000000b', 'switched', true,
    'reason', 'switched_to_healthy_chip',
    'continuityMessage', 'Oi, aqui é a Eva da MobiMedical Teste, continuando seu atendimento por este número.'),
  'chip A caiu: a resposta passa para o chip B com a mensagem de continuidade da empresa');
reset role;
select extensions.is(
  (select device_id from public.conversations where id = 'c9500000-0000-4000-8000-000000000001'),
  'c9300000-0000-4000-8000-00000000000b'::uuid, 'a mesma conversa (mesmo histórico) agora está no chip B');

-- O cliente responde no número novo (chip B): mesma conversa, e o escopo do chip A vale.
insert into public.messages(id, conversation_id, role, content) values
  ('c9510000-0000-4000-8000-000000000002', 'c9500000-0000-4000-8000-000000000001', 'user', 'Pode me mandar o valor?');
insert into public.agent_message_jobs(id, incoming_message_id, conversation_id, agent_id, device_id, route_kind) values
  ('c9600000-0000-4000-8000-000000000001', 'c9510000-0000-4000-8000-000000000002',
   'c9500000-0000-4000-8000-000000000001', 'c9200000-0000-4000-8000-0000000000a1',
   'c9300000-0000-4000-8000-00000000000b', 'spontaneous_inbound');
set local role service_role;
select extensions.is(
  (select route_reason || '|' || conversation_id::text
     from public.resolve_inbound_route('c9300000-0000-4000-8000-00000000000b', '5541988880901')),
  'customer_conversation|c9500000-0000-4000-8000-000000000001',
  'o cliente respondendo no chip B continua na mesma conversa');
select extensions.is(
  (select count(*)::int from public.claim_agent_message_job(
    'c9600000-0000-4000-8000-000000000001', 'c9700000-0000-4000-8000-000000000001')),
  1, 'o SPIN responde pelo chip B com o escopo dado no chip A');
reset role;
select extensions.is(
  (select count(*)::int from public.messages where conversation_id = 'c9500000-0000-4000-8000-000000000001'),
  2, 'o histórico do cliente fica numa conversa só');

-- ── 6. Nada vaza entre empresas ──────────────────────────────────────────────────────────
-- O mesmo telefone escreve no chip D (empresa Y): conversa e agente da empresa Y.
set local role service_role;
select extensions.ok(
  (select coalesce(conversation_id::text, '') <> 'c9500000-0000-4000-8000-000000000001'
          and agent_id = 'c9200000-0000-4000-8000-0000000000b1'
     from public.resolve_inbound_route('c9300000-0000-4000-8000-00000000000d', '5541988880901')),
  'o mesmo cliente no chip da outra empresa não vê a conversa da empresa X');
reset role;
select extensions.ok(
  not private.eva_chip_router_same_pool('c9100000-0000-4000-8000-00000000000a',
    'c9300000-0000-4000-8000-00000000000a', 'c9300000-0000-4000-8000-00000000000d')
  and not private.eva_chip_router_same_pool('c9100000-0000-4000-8000-00000000000b',
    'c9300000-0000-4000-8000-00000000000a', 'c9300000-0000-4000-8000-00000000000d'),
  'chips de empresas diferentes nunca são do mesmo grupo');
insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status) values
  ('c9500000-0000-4000-8000-000000000002', 'c9200000-0000-4000-8000-0000000000b1',
   'c9300000-0000-4000-8000-00000000000d', 'c9100000-0000-4000-8000-00000000000b', '5541988880902', 'active');
insert into public.messages(id, conversation_id, role, content) values
  ('c9510000-0000-4000-8000-000000000003', 'c9500000-0000-4000-8000-000000000002', 'user', 'Oi');
insert into public.agent_message_jobs(id, incoming_message_id, conversation_id, agent_id, device_id, route_kind) values
  ('c9600000-0000-4000-8000-000000000002', 'c9510000-0000-4000-8000-000000000003',
   'c9500000-0000-4000-8000-000000000002', 'c9200000-0000-4000-8000-0000000000b1',
   'c9300000-0000-4000-8000-00000000000d', 'spontaneous_inbound');
set local role service_role;
select extensions.is(
  (select count(*)::int from public.claim_agent_message_job(
    'c9600000-0000-4000-8000-000000000002', 'c9700000-0000-4000-8000-000000000002')),
  0, 'o escopo da empresa X não autoriza resposta na empresa Y');
reset role;
update public.devices set status = 'disconnected'
 where id in ('c9300000-0000-4000-8000-00000000000b');
set local role service_role;
select extensions.is(
  public.eva_chip_router_reply_device('c9500000-0000-4000-8000-000000000001',
    'c9300000-0000-4000-8000-00000000000b', true)->>'reason',
  'no_healthy_chip', 'sem chip saudável na empresa X a resposta espera; nunca usa o chip D');
reset role;
update public.devices set status = 'connected', circuit_open_until = null, failure_streak = 0
 where id in ('c9300000-0000-4000-8000-00000000000a', 'c9300000-0000-4000-8000-00000000000b');

-- ── 7. Agente 4: disparo respeita etapa e cota do grupo ──────────────────────────────────
set local role service_role;
select extensions.is(
  public.eva_reserve_device_send_capacity('c9300000-0000-4000-8000-00000000000c', 50)->>'reason',
  'chip_pool_blast_quota', 'chip em quarentena não dispara');
select extensions.is(
  (public.eva_reserve_device_send_capacity('c9300000-0000-4000-8000-00000000000b', 50)->>'reserved')::boolean,
  true, 'chip ativo do grupo dispara dentro da cota');
reset role;

select extensions.ok(
  not has_function_privilege('authenticated', 'private.eva_chip_router_otp_route_pinned(uuid,text,uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'private.eva_chip_router_otp_route_pinned(uuid,text,uuid)', 'EXECUTE'),
  'só o servidor escolhe o chip do OTP');

select * from extensions.finish();
rollback;
