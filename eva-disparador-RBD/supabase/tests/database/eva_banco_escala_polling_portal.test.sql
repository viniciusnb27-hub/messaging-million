-- 20261024270000_eva_banco_escala_polling_portal: a fila de respostas sai cedo quando não há
-- trabalho, sem mudar o que ela reserva; índices do portal existem. Fixtures sintéticas,
-- desfeitas no rollback; nenhum provedor real.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- Colunas de campanha que existem em produção e não no histórico do repositório.
alter table public.conversations
  add column if not exists campaign_id uuid,
  add column if not exists blast_contact_id uuid;

insert into auth.users(id, email) values
  ('c6000000-0000-4000-8000-0000000000c1', 'fila-ociosa@example.invalid');
insert into public.profiles(id, name, active) values
  ('c6000000-0000-4000-8000-0000000000c1', 'Dono', true)
on conflict (id) do update set active = true;
insert into public.crm_empresas(id, name, slug, active) values
  ('c6100000-0000-4000-8000-000000000001', 'Fila ociosa', 'fila-ociosa', true);
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('c6100000-0000-4000-8000-000000000001', 'c6000000-0000-4000-8000-0000000000c1', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
-- Agente A tem escopo de resposta; agente B não tem.
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('c6200000-0000-4000-8000-000000000001', 'c6000000-0000-4000-8000-0000000000c1',
   'c6100000-0000-4000-8000-000000000001', 'Agente com escopo', 'receptive', 'active'),
  ('c6200000-0000-4000-8000-000000000002', 'c6000000-0000-4000-8000-0000000000c1',
   'c6100000-0000-4000-8000-000000000001', 'Agente sem escopo', 'receptive', 'active');
insert into public.devices(id, user_id, name, instance_name, provider, status, phone_number) values
  ('c6300000-0000-4000-8000-00000000000a', 'c6000000-0000-4000-8000-0000000000c1',
   'Chip 01', 'fila-ociosa-a', 'uazapi', 'connected', '5541900000041');
insert into public.device_empresa_assignments(device_id, empresa_id) values
  ('c6300000-0000-4000-8000-00000000000a', 'c6100000-0000-4000-8000-000000000001');

update private.eva_external_effect_controls
   set mode = 'allowlist', global_allowed = false, updated_reason = 'pgTAP fixture'
 where effect = 'whatsapp_agent_reply';
insert into private.eva_external_effect_empresa_allowlist(effect, empresa_id, reason)
values ('whatsapp_agent_reply', 'c6100000-0000-4000-8000-000000000001', 'pgTAP fixture')
on conflict (effect, empresa_id) do update set reason = excluded.reason;

insert into private.eva_whatsapp_agent_reply_scopes(
  id, empresa_id, device_id, agent_id, route_kind, active, starts_at, expires_at,
  max_attempts, used_attempts, reason, scope_policy)
values ('c6800000-0000-4000-8000-000000000001', 'c6100000-0000-4000-8000-000000000001',
  'c6300000-0000-4000-8000-00000000000a', 'c6200000-0000-4000-8000-000000000001',
  'spontaneous_inbound', true, now() - interval '2 hours', now() + interval '30 days',
  1, 0, 'Atendimento receptivo contínuo', 'fresh_inbound_continuous');

insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status) values
  ('c6400000-0000-4000-8000-000000000001', 'c6200000-0000-4000-8000-000000000001',
   'c6300000-0000-4000-8000-00000000000a', 'c6100000-0000-4000-8000-000000000001',
   '5541988880041', 'active'),
  ('c6400000-0000-4000-8000-000000000002', 'c6200000-0000-4000-8000-000000000002',
   'c6300000-0000-4000-8000-00000000000a', 'c6100000-0000-4000-8000-000000000001',
   '5541988880042', 'active');
insert into public.messages(id, conversation_id, role, content, source_device_id) values
  ('c6500000-0000-4000-8000-000000000001', 'c6400000-0000-4000-8000-000000000001', 'user', 'Oi',
   'c6300000-0000-4000-8000-00000000000a'),
  ('c6500000-0000-4000-8000-000000000002', 'c6400000-0000-4000-8000-000000000001', 'user', 'Ainda aí?',
   'c6300000-0000-4000-8000-00000000000a'),
  ('c6500000-0000-4000-8000-000000000003', 'c6400000-0000-4000-8000-000000000002', 'user', 'Olá',
   'c6300000-0000-4000-8000-00000000000a');

-- ── 1. A saída cedo está na função e ela segue fechada ───────────────────────────────────
select extensions.ok(
  position('eva_claim_idle_exit' in
    pg_get_functiondef('public.claim_agent_message_jobs(integer,uuid)'::regprocedure)) > 0,
  'claim_agent_message_jobs tem a saída cedo da fila ociosa');
select extensions.ok(
  not has_function_privilege('anon', 'public.claim_agent_message_jobs(integer,uuid)', 'execute')
  and not has_function_privilege('authenticated', 'public.claim_agent_message_jobs(integer,uuid)', 'execute')
  and has_function_privilege('service_role', 'public.claim_agent_message_jobs(integer,uuid)', 'execute'),
  'claim_agent_message_jobs segue só para service_role');

-- ── 2. Fila vazia: devolve zero linhas sem erro ──────────────────────────────────────────
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  (select count(*)::int from public.claim_agent_message_jobs(25, 'c6700000-0000-4000-8000-000000000001')
    where conversation_id in ('c6400000-0000-4000-8000-000000000001', 'c6400000-0000-4000-8000-000000000002')),
  0, 'fila vazia não reserva nada');
select extensions.throws_ok(
  $$select * from public.claim_agent_message_jobs(0, 'c6700000-0000-4000-8000-000000000001')$$,
  'P0001', 'Invalid claim limit', 'limite inválido continua recusado antes da saída cedo');
reset role;

-- ── 3. Job vencido com escopo: continua sendo reservado ──────────────────────────────────
insert into public.agent_message_jobs(id, incoming_message_id, conversation_id, agent_id, device_id, route_kind) values
  ('c6600000-0000-4000-8000-000000000001', 'c6500000-0000-4000-8000-000000000001',
   'c6400000-0000-4000-8000-000000000001', 'c6200000-0000-4000-8000-000000000001',
   'c6300000-0000-4000-8000-00000000000a', 'spontaneous_inbound');

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  (select count(*)::int from public.claim_agent_message_jobs(25, 'c6700000-0000-4000-8000-000000000002')
    where id = 'c6600000-0000-4000-8000-000000000001'),
  1, 'job vencido com escopo ativo é reservado');
reset role;

-- ── 4. Processamento abandonado há mais de 10 min: é retomado ────────────────────────────
update public.agent_message_jobs set claimed_at = now() - interval '11 minutes'
 where id = 'c6600000-0000-4000-8000-000000000001';
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  (select count(*)::int from public.claim_agent_message_jobs(25, 'c6700000-0000-4000-8000-000000000003')
    where id = 'c6600000-0000-4000-8000-000000000001'),
  1, 'processamento abandonado é retomado');
reset role;
update public.agent_message_jobs set status = 'succeeded', claimed_at = null, claim_token = null
 where id = 'c6600000-0000-4000-8000-000000000001';

-- ── 5. Job sem tentativas restantes e job de agente sem escopo: nada reservado ───────────
insert into public.agent_message_jobs(id, incoming_message_id, conversation_id, agent_id, device_id, route_kind, attempt_count) values
  ('c6600000-0000-4000-8000-000000000002', 'c6500000-0000-4000-8000-000000000002',
   'c6400000-0000-4000-8000-000000000001', 'c6200000-0000-4000-8000-000000000001',
   'c6300000-0000-4000-8000-00000000000a', 'spontaneous_inbound', 5),
  ('c6600000-0000-4000-8000-000000000003', 'c6500000-0000-4000-8000-000000000003',
   'c6400000-0000-4000-8000-000000000002', 'c6200000-0000-4000-8000-000000000002',
   'c6300000-0000-4000-8000-00000000000a', 'spontaneous_inbound', 0);

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  (select count(*)::int from public.claim_agent_message_jobs(25, 'c6700000-0000-4000-8000-000000000004')
    where conversation_id in ('c6400000-0000-4000-8000-000000000001', 'c6400000-0000-4000-8000-000000000002')),
  0, 'job esgotado e job de agente sem escopo não são reservados');
reset role;
select extensions.is(
  (select status from public.agent_message_jobs where id = 'c6600000-0000-4000-8000-000000000003'),
  'pending', 'job de agente sem escopo continua pendente');

-- ── 6. Índices do portal ─────────────────────────────────────────────────────────────────
select extensions.has_index('private', 'eva_patient_self_registration_consents',
  'eva_patient_self_registration_consents_user_idx', 'consentimento do portal por user_id');
select extensions.has_index('public', 'crm_empresa_members', 'crm_empresa_members_any_user_idx',
  'membro de empresa por user_id, ativo ou não');
select extensions.has_index('public', 'eva_client_auth_links', 'eva_client_auth_links_client_idx',
  'vínculo de login por client_id');

select * from extensions.finish();
rollback;
