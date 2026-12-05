-- 20261025120100_eva_chip_router_otp_conversa: o OTP do portal sai pelo chip da conversa do
-- paciente; sem conversa ou com o chip dela fora, a regra de 20261024050000. Mesma fixture do
-- teste do failover (empresa X com chips A, B, C e empresa Y com o chip D). Fixtures
-- sintéticas, desfeitas no rollback; nenhum provedor real.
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

-- ── 2. Paciente dois já conversa pelo chip B: o código sai pelo B ────────────────────────
insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status, last_message_at) values
  ('c9500000-0000-4000-8000-0000000000e1', 'c9200000-0000-4000-8000-0000000000a1',
   'c9300000-0000-4000-8000-00000000000b', 'c9100000-0000-4000-8000-00000000000a', '5511999000102', 'active', now());
select extensions.is(
  public.eva_patient_auth_command('request', jsonb_build_object('token_hash', repeat('6', 64),
    'identifier', '11144477735', 'identifier_hash', repeat('7', 64), 'browser_hash', repeat('8', 64),
    'ip_hash', repeat('9', 64)))->>'phone',
  '+5511999000102', 'paciente dois pede o código');
select extensions.is(current_setting('eva.chip_router_otp_phone', true), '',
  'pedido que não é o envio do código não guarda telefone');
select extensions.is(
  public.eva_patient_auth_command('hook_claim', jsonb_build_object('hook_id_hash', repeat('a', 64),
    'user_id', 'c9000000-0000-4000-8000-000000000002', 'phone', '+5511999000102'))->>'device_id',
  'c9300000-0000-4000-8000-00000000000b',
  'o código do paciente dois sai pelo chip B, o da conversa dele, e não pelo configurado A');
select extensions.is(
  (select count(*)::integer from public.message_delivery_outbox
    where device_id = 'c9300000-0000-4000-8000-00000000000b' and status = 'sending'),
  1, 'a caixa de saída registra o envio pelo chip B');
select extensions.is(pg_temp.otp_route(), 'c9300000-0000-4000-8000-00000000000b'::uuid,
  'rota e conferência escolhem o mesmo chip na mesma transação');

-- ── 3. Chip da conversa fora: volta para a regra de antes ────────────────────────────────
update public.devices set circuit_open_until = now() + interval '5 minutes'
 where id = 'c9300000-0000-4000-8000-00000000000b';
select extensions.is(
  private.eva_chip_router_otp_device('c9100000-0000-4000-8000-00000000000a', 'c9300000-0000-4000-8000-00000000000a'),
  'c9300000-0000-4000-8000-00000000000a'::uuid, 'chip B com circuito aberto: o código sai pelo configurado A');
update public.devices set circuit_open_until = null where id = 'c9300000-0000-4000-8000-00000000000b';
insert into private.eva_chip_pool_members(device_id, empresa_id, stage) values
  ('c9300000-0000-4000-8000-00000000000b', 'c9100000-0000-4000-8000-00000000000a', 'quarentena');
select extensions.is(
  private.eva_chip_router_otp_device('c9100000-0000-4000-8000-00000000000a', 'c9300000-0000-4000-8000-00000000000a'),
  'c9300000-0000-4000-8000-00000000000a'::uuid, 'chip B em quarentena: o código sai pelo configurado A');
delete from private.eva_chip_pool_members where device_id = 'c9300000-0000-4000-8000-00000000000b';

-- ── 4. Conversa em outra empresa nunca leva o código para lá ─────────────────────────────
insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status, last_message_at) values
  ('c9500000-0000-4000-8000-0000000000e2', 'c9200000-0000-4000-8000-0000000000b1',
   'c9300000-0000-4000-8000-00000000000d', 'c9100000-0000-4000-8000-00000000000b', '5511999000101', 'active', now());
select set_config('eva.chip_router_otp_phone', '5511999000101', true);
select extensions.is(
  private.eva_chip_router_otp_device('c9100000-0000-4000-8000-00000000000a', 'c9300000-0000-4000-8000-00000000000a'),
  'c9300000-0000-4000-8000-00000000000a'::uuid,
  'paciente um só conversa na empresa Y (chip D): o OTP da empresa X fica no configurado');

-- ── 5. Flag desligada: nada muda ─────────────────────────────────────────────────────────
select set_config('eva.chip_router_otp_phone', '5511999000102', true);
delete from private.eva_feature_flag_overrides
 where empresa_id = 'c9100000-0000-4000-8000-00000000000a' and flag_key = 'eva.chips_roteador';
select extensions.is(
  private.eva_chip_router_otp_device('c9100000-0000-4000-8000-00000000000a', 'c9300000-0000-4000-8000-00000000000a'),
  'c9300000-0000-4000-8000-00000000000a'::uuid,
  'roteador desligado: o código sai pelo configurado mesmo com conversa no chip B');
select extensions.ok(
  not has_function_privilege('authenticated', 'public.eva_patient_auth_command(text,jsonb)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_patient_auth_command(text,jsonb)', 'EXECUTE'),
  'o comando do portal continua só do servidor');

select * from extensions.finish();
rollback;
