-- 20261024260100_eva_receptive_continuous_scope_expiry: escopo receptivo contínuo vencido
-- não responde mais. Fixtures sintéticas, desfeitas no rollback; nenhum provedor real.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- Colunas de campanha que existem em produção e não no histórico do repositório.
alter table public.conversations
  add column if not exists campaign_id uuid,
  add column if not exists blast_contact_id uuid;

insert into auth.users(id, email) values
  ('c5000000-0000-4000-8000-0000000000c1', 'escopo-vencido@example.invalid');
insert into public.profiles(id, name, active) values
  ('c5000000-0000-4000-8000-0000000000c1', 'Dono', true)
on conflict (id) do update set active = true;
insert into public.crm_empresas(id, name, slug, active) values
  ('c5100000-0000-4000-8000-000000000001', 'Escopo vencido', 'escopo-vencido', true);
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('c5100000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-0000000000c1', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('c5200000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-0000000000c1',
   'c5100000-0000-4000-8000-000000000001', 'Agente SPIN', 'receptive', 'active');
insert into public.devices(id, user_id, name, instance_name, provider, status, phone_number) values
  ('c5300000-0000-4000-8000-00000000000a', 'c5000000-0000-4000-8000-0000000000c1',
   'Chip 01', 'escopo-vencido-a', 'uazapi', 'connected', '5541900000031');
insert into public.device_empresa_assignments(device_id, empresa_id) values
  ('c5300000-0000-4000-8000-00000000000a', 'c5100000-0000-4000-8000-000000000001');

update private.eva_external_effect_controls
   set mode = 'allowlist', global_allowed = false, updated_reason = 'pgTAP fixture'
 where effect = 'whatsapp_agent_reply';
insert into private.eva_external_effect_empresa_allowlist(effect, empresa_id, reason)
values ('whatsapp_agent_reply', 'c5100000-0000-4000-8000-000000000001', 'pgTAP fixture')
on conflict (effect, empresa_id) do update set reason = excluded.reason;

insert into private.eva_whatsapp_agent_reply_scopes(
  id, empresa_id, device_id, agent_id, route_kind, active, starts_at, expires_at,
  max_attempts, used_attempts, reason, scope_policy)
values ('c5800000-0000-4000-8000-000000000001', 'c5100000-0000-4000-8000-000000000001',
  'c5300000-0000-4000-8000-00000000000a', 'c5200000-0000-4000-8000-000000000001',
  'spontaneous_inbound', true, now() - interval '2 hours', now() + interval '30 days',
  1, 0, 'Atendimento receptivo contínuo', 'fresh_inbound_continuous');

insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status) values
  ('c5400000-0000-4000-8000-000000000001', 'c5200000-0000-4000-8000-000000000001',
   'c5300000-0000-4000-8000-00000000000a', 'c5100000-0000-4000-8000-000000000001',
   '5541988880031', 'active');
insert into public.messages(id, conversation_id, role, content, source_device_id) values
  ('c5500000-0000-4000-8000-000000000001', 'c5400000-0000-4000-8000-000000000001', 'user', 'Oi',
   'c5300000-0000-4000-8000-00000000000a'),
  ('c5500000-0000-4000-8000-000000000002', 'c5400000-0000-4000-8000-000000000001', 'user', 'Quanto custa?',
   'c5300000-0000-4000-8000-00000000000a');
insert into public.agent_message_jobs(id, incoming_message_id, conversation_id, agent_id, device_id, route_kind) values
  ('c5600000-0000-4000-8000-000000000001', 'c5500000-0000-4000-8000-000000000001',
   'c5400000-0000-4000-8000-000000000001', 'c5200000-0000-4000-8000-000000000001',
   'c5300000-0000-4000-8000-00000000000a', 'spontaneous_inbound'),
  ('c5600000-0000-4000-8000-000000000002', 'c5500000-0000-4000-8000-000000000002',
   'c5400000-0000-4000-8000-000000000001', 'c5200000-0000-4000-8000-000000000001',
   'c5300000-0000-4000-8000-00000000000a', 'spontaneous_inbound');

-- ── 1. Escopo contínuo dentro da validade: responde ──────────────────────────────────────
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.ok(
  public.eva_receptive_text_continuous_delivery_required(
    'c5300000-0000-4000-8000-00000000000a', 'c5200000-0000-4000-8000-000000000001',
    'c5400000-0000-4000-8000-000000000001', 'c5500000-0000-4000-8000-000000000001'),
  'escopo contínuo válido exige a entrega do texto');
select extensions.ok(
  public.eva_reserve_whatsapp_agent_reply_scope(
    'c5300000-0000-4000-8000-00000000000a', 'c5200000-0000-4000-8000-000000000001',
    'c5400000-0000-4000-8000-000000000001', 'spontaneous_inbound',
    'agent:escopo-vencido-1:0', '5541988880031', 'c5500000-0000-4000-8000-000000000001'),
  'escopo contínuo válido reserva o envio');
select extensions.is(
  (select count(*)::int from public.claim_agent_message_job(
    'c5600000-0000-4000-8000-000000000001', 'c5700000-0000-4000-8000-000000000001')),
  1, 'escopo contínuo válido libera o job');
reset role;
-- O primeiro job terminou; o segundo não fica bloqueado por um job em andamento.
update public.agent_message_jobs set status = 'succeeded', claimed_at = null, claim_token = null
 where id = 'c5600000-0000-4000-8000-000000000001';

-- ── 2. Escopo contínuo vencido: não responde mais ────────────────────────────────────────
update private.eva_whatsapp_agent_reply_scopes
   set expires_at = now() - interval '1 minute'
 where id = 'c5800000-0000-4000-8000-000000000001';

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.ok(
  not public.eva_receptive_text_continuous_delivery_required(
    'c5300000-0000-4000-8000-00000000000a', 'c5200000-0000-4000-8000-000000000001',
    'c5400000-0000-4000-8000-000000000001', 'c5500000-0000-4000-8000-000000000002'),
  'escopo contínuo vencido não exige nem autoriza a entrega');
select extensions.ok(
  not public.eva_reserve_whatsapp_agent_reply_scope(
    'c5300000-0000-4000-8000-00000000000a', 'c5200000-0000-4000-8000-000000000001',
    'c5400000-0000-4000-8000-000000000001', 'spontaneous_inbound',
    'agent:escopo-vencido-2:0', '5541988880031', 'c5500000-0000-4000-8000-000000000002'),
  'escopo contínuo vencido não reserva envio');
select extensions.is(
  (select count(*)::int from public.claim_agent_message_job(
    'c5600000-0000-4000-8000-000000000002', 'c5700000-0000-4000-8000-000000000002')),
  0, 'escopo contínuo vencido não libera o job exato');
select extensions.is(
  (select count(*)::int from public.claim_agent_message_jobs(25, 'c5700000-0000-4000-8000-000000000003')
    where conversation_id = 'c5400000-0000-4000-8000-000000000001'),
  0, 'escopo contínuo vencido não libera o lote');
reset role;

-- ── 3. Renovado pelo C-Level: volta a responder ──────────────────────────────────────────
update private.eva_whatsapp_agent_reply_scopes
   set expires_at = now() + interval '30 days'
 where id = 'c5800000-0000-4000-8000-000000000001';

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  (select count(*)::int from public.claim_agent_message_job(
    'c5600000-0000-4000-8000-000000000002', 'c5700000-0000-4000-8000-000000000004')),
  1, 'escopo renovado volta a liberar o job');
reset role;

-- ── 4. Escopo bounded continua com validade e tentativas ─────────────────────────────────
select extensions.ok(
  position('scope.expires_at > now() and (scope.scope_policy = ''fresh_inbound_continuous'' or scope.used_attempts < scope.max_attempts)'
    in pg_get_functiondef('public.claim_agent_message_jobs(integer,uuid)'::regprocedure)) > 0,
  'lote: validade vale para as duas políticas, tentativas só para bounded');
select extensions.ok(
  has_function_privilege('anon', 'public.claim_agent_message_job(uuid,uuid)', 'execute') is false
  and has_function_privilege('authenticated', 'public.eva_receptive_text_continuous_delivery_required(uuid,uuid,uuid,uuid)', 'execute') is false,
  'funções de escopo seguem fechadas para anon e authenticated');

select * from extensions.finish();
rollback;
