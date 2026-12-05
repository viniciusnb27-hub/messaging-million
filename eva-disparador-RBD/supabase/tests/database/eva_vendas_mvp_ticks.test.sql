-- 20261120500000_eva_vendas_mvp_ticks: job do agente esgotado, volta à IA, aviso de canal caído e
-- teto de IA. Fixtures sintéticas, desfeitas no rollback; nenhum provedor, mensagem ou fila real.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('d5000000-0000-4000-8000-0000000000c1', 'vendas-mvp-ticks-dono@example.invalid');
insert into public.crm_empresas(id, name, slug, active) values
  ('d5100000-0000-4000-8000-00000000000a', 'Vendas MVP A', 'vendas-mvp-a', true),
  ('d5100000-0000-4000-8000-00000000000b', 'Vendas MVP B', 'vendas-mvp-b', true);
insert into public.profiles(id, name, active) values
  ('d5000000-0000-4000-8000-0000000000c1', 'Dono sintético', true)
on conflict (id) do update set active = true;
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('d5100000-0000-4000-8000-00000000000a', 'd5000000-0000-4000-8000-0000000000c1', 'admin', true),
  ('d5100000-0000-4000-8000-00000000000b', 'd5000000-0000-4000-8000-0000000000c1', 'admin', true);
insert into public.agents(id, user_id, name, status, empresa_id) values
  ('d5200000-0000-4000-8000-00000000000a', 'd5000000-0000-4000-8000-0000000000c1', 'Agente A', 'active', 'd5100000-0000-4000-8000-00000000000a'),
  ('d5200000-0000-4000-8000-00000000000b', 'd5000000-0000-4000-8000-0000000000c1', 'Agente B', 'active', 'd5100000-0000-4000-8000-00000000000b');
select set_config('app.eva_conversation_control_write', 'on', false);
insert into public.conversations(id, agent_id, empresa_id, contact_number, status, agent_paused, paused_by) values
  -- 1..2: jobs esgotados (A e B); 3: A com job de 4 tentativas
  ('d5400000-0000-4000-8000-000000000001', 'd5200000-0000-4000-8000-00000000000a', 'd5100000-0000-4000-8000-00000000000a', 'vmvp:1', 'active', false, 'none'),
  ('d5400000-0000-4000-8000-000000000002', 'd5200000-0000-4000-8000-00000000000b', 'd5100000-0000-4000-8000-00000000000b', 'vmvp:2', 'active', false, 'none'),
  ('d5400000-0000-4000-8000-000000000003', 'd5200000-0000-4000-8000-00000000000a', 'd5100000-0000-4000-8000-00000000000a', 'vmvp:3', 'active', false, 'none'),
  -- 11: humano há 6 h (A); 12: humano há 1 h (A); 13: humano há 6 h (B)
  ('d5400000-0000-4000-8000-000000000011', 'd5200000-0000-4000-8000-00000000000a', 'd5100000-0000-4000-8000-00000000000a', 'vmvp:11', 'transferred', true, 'human'),
  ('d5400000-0000-4000-8000-000000000012', 'd5200000-0000-4000-8000-00000000000a', 'd5100000-0000-4000-8000-00000000000a', 'vmvp:12', 'transferred', true, 'human'),
  ('d5400000-0000-4000-8000-000000000013', 'd5200000-0000-4000-8000-00000000000b', 'd5100000-0000-4000-8000-00000000000b', 'vmvp:13', 'transferred', true, 'human');
insert into public.devices(id, user_id, name, instance_name, provider, status, api_url) values
  ('d5900000-0000-4000-8000-00000000000a', 'd5000000-0000-4000-8000-0000000000c1', 'Chip sintético', 'vmvp-chip', 'uazapi', 'connected', 'https://provider.invalid');
insert into public.conversations(id, agent_id, empresa_id, contact_number, status, agent_paused, paused_by, archived_at) values
  -- 14: arquivada; 15: encerrada; 16: retida pelo aquecimento. Todas pausadas por humano há 9 h: nenhuma volta.
  ('d5400000-0000-4000-8000-000000000014', 'd5200000-0000-4000-8000-00000000000a', 'd5100000-0000-4000-8000-00000000000a', 'vmvp:14', 'closed', true, 'human', now()),
  ('d5400000-0000-4000-8000-000000000015', 'd5200000-0000-4000-8000-00000000000a', 'd5100000-0000-4000-8000-00000000000a', 'vmvp:15', 'closed', true, 'human', null),
  ('d5400000-0000-4000-8000-000000000016', 'd5200000-0000-4000-8000-00000000000a', 'd5100000-0000-4000-8000-00000000000a', 'vmvp:16', 'transferred', true, 'human', null);
insert into public.eva_conversation_control_receipts
  (id, empresa_id, conversation_id, human_owner_id, control_mode, reason_code, idempotency_key, created_at)
select ('d5700000-0000-4000-8000-0000000000' || n)::uuid, 'd5100000-0000-4000-8000-00000000000a',
       ('d5400000-0000-4000-8000-0000000000' || n)::uuid, 'd5000000-0000-4000-8000-0000000000c1', 'HUMAN',
       'CONVERSATION_TAKEOVER', 'vmvp-' || n, now() - interval '9 hours'
  from unnest(array['14', '15', '16']) n;
insert into private.eva_warmup_observed_messages
  (empresa_id, device_id, partner_key, direction, classification, review_status, review_due_at, conversation_id, reason, hold_paused_at)
values ('d5100000-0000-4000-8000-00000000000a', 'd5900000-0000-4000-8000-00000000000a', '5541900000999', 'in', 'review', 'pending',
        now() + interval '1 day', 'd5400000-0000-4000-8000-000000000016', 'vmvp_hold', now());
insert into public.messages(id, conversation_id, role, content) values
  ('d5500000-0000-4000-8000-000000000001', 'd5400000-0000-4000-8000-000000000001', 'user', 'oi'),
  ('d5500000-0000-4000-8000-000000000002', 'd5400000-0000-4000-8000-000000000002', 'user', 'oi'),
  ('d5500000-0000-4000-8000-000000000003', 'd5400000-0000-4000-8000-000000000003', 'user', 'oi');
insert into public.agent_message_jobs(id, incoming_message_id, conversation_id, agent_id, status, attempt_count) values
  ('d5600000-0000-4000-8000-000000000001', 'd5500000-0000-4000-8000-000000000001', 'd5400000-0000-4000-8000-000000000001', 'd5200000-0000-4000-8000-00000000000a', 'failed', 5),
  ('d5600000-0000-4000-8000-000000000002', 'd5500000-0000-4000-8000-000000000002', 'd5400000-0000-4000-8000-000000000002', 'd5200000-0000-4000-8000-00000000000b', 'failed', 5),
  ('d5600000-0000-4000-8000-000000000003', 'd5500000-0000-4000-8000-000000000003', 'd5400000-0000-4000-8000-000000000003', 'd5200000-0000-4000-8000-00000000000a', 'failed', 4);
insert into public.eva_conversation_control_receipts
  (id, empresa_id, conversation_id, human_owner_id, control_mode, reason_code, idempotency_key, created_at) values
  ('d5700000-0000-4000-8000-000000000011', 'd5100000-0000-4000-8000-00000000000a', 'd5400000-0000-4000-8000-000000000011', 'd5000000-0000-4000-8000-0000000000c1', 'HUMAN', 'CONVERSATION_TAKEOVER', 'vmvp-11', now() - interval '6 hours'),
  ('d5700000-0000-4000-8000-000000000012', 'd5100000-0000-4000-8000-00000000000a', 'd5400000-0000-4000-8000-000000000012', 'd5000000-0000-4000-8000-0000000000c1', 'HUMAN', 'CONVERSATION_TAKEOVER', 'vmvp-12', now() - interval '1 hour'),
  ('d5700000-0000-4000-8000-000000000013', 'd5100000-0000-4000-8000-00000000000b', 'd5400000-0000-4000-8000-000000000013', 'd5000000-0000-4000-8000-0000000000c1', 'HUMAN', 'CONVERSATION_TAKEOVER', 'vmvp-13', now() - interval '6 hours');
insert into private.eva_clevel_alert_recipients(label, phone, active, empresa_id) values
  ('Dono A', '5541900000501', true, 'd5100000-0000-4000-8000-00000000000a'),
  ('Dono B', '5541900000502', true, 'd5100000-0000-4000-8000-00000000000b');

create function pg_temp.svc() returns text language sql as $$
  select set_config('request.jwt.claims', '{"role":"service_role"}', true) $$;
create function pg_temp.fila(p_empresa uuid) returns integer language sql as $$
  select count(*)::int from private.eva_sistema_alertas_whatsapp where empresa_id = p_empresa $$;

-- ── Grants: só service_role executa ─────────────────────────────────────────────────────────
select extensions.ok(
  not has_function_privilege('authenticated', 'public.eva_agent_job_exhausted_tick(integer)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_conversation_auto_return_tick(integer)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_channel_health_notify_tick(integer)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_ai_cost_cap_tick(integer)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.eva_agent_job_exhausted_tick(integer)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.eva_ai_cost_cap_tick(integer)', 'EXECUTE'),
  'só service_role executa os quatro ticks');
select extensions.ok(
  (select count(*) from private.eva_feature_flag_defaults
    where flag_key in ('eva.agente_job_esgotado_handoff', 'eva.conversa_volta_ia') and not enabled) = 2,
  'as duas flags novas nascem desligadas');

-- ── 1. Job esgotado ─────────────────────────────────────────────────────────────────────────
select pg_temp.svc();
set local role service_role;
select extensions.is(public.eva_agent_job_exhausted_tick(50) ->> 'ran', 'false', 'flag off: job esgotado não faz nada');
reset role;
select extensions.is((select agent_paused from public.conversations where id = 'd5400000-0000-4000-8000-000000000001'),
  false, 'flag off: conversa segue com a IA');

update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.agente_job_esgotado_handoff';
-- Só A liga: B fica de fora pelo override.
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled, config)
values ('d5100000-0000-4000-8000-00000000000b', 'eva.agente_job_esgotado_handoff', false, '{}'::jsonb)
on conflict (empresa_id, flag_key) do update set enabled = false;
update private.eva_feature_flag_defaults set enabled = false where flag_key = 'eva.alertas_clevel_whatsapp';

select pg_temp.svc();
set local role service_role;
select extensions.is(public.eva_agent_job_exhausted_tick(50) ->> 'handled', '1', 'trata só o job esgotado da empresa ligada');
reset role;
select extensions.is((select agent_paused::text || '/' || paused_by::text from public.conversations where id = 'd5400000-0000-4000-8000-000000000001'),
  'true/ai', 'a IA é pausada na conversa do job esgotado');
select extensions.is((select agent_paused from public.conversations where id = 'd5400000-0000-4000-8000-000000000002'),
  false, 'não toca a empresa com a flag desligada');
select extensions.is((select agent_paused from public.conversations where id = 'd5400000-0000-4000-8000-000000000003'),
  false, 'job com 4 tentativas não é tratado');
select extensions.is(pg_temp.fila('d5100000-0000-4000-8000-00000000000a'), 0, 'alertas do C-level desligados: nada na fila');

select pg_temp.svc();
set local role service_role;
select extensions.is(public.eva_agent_job_exhausted_tick(50) ->> 'handled', '0', 'idempotente: segunda rodada não trata de novo');
reset role;
select extensions.is((select count(*)::int from public.eva_event_ledger
  where aggregate_id = 'd5400000-0000-4000-8000-000000000001' and event_type = 'conversation.agent_job_exhausted_handoff'),
  1, 'um evento no ledger por job');

-- Com o alerta do C-level ligado: novo job esgotado enfileira para os destinatários da própria empresa.
update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.alertas_clevel_whatsapp';
update public.agent_message_jobs set attempt_count = 5 where id = 'd5600000-0000-4000-8000-000000000003';
select pg_temp.svc();
set local role service_role;
select public.eva_agent_job_exhausted_tick(50);
reset role;
select extensions.is(pg_temp.fila('d5100000-0000-4000-8000-00000000000a'), 1, 'aviso entra na fila da empresa A');
select extensions.is(pg_temp.fila('d5100000-0000-4000-8000-00000000000b'), 0, 'nada para a empresa B');
select extensions.ok((private.eva_system_health_signals() -> 'critical') @> '[{"key":"agent:job_exhausted"}]',
  'job esgotado vira item crítico em eva_system_health');

-- Job esgotado velho (>24 h) não é varrido; conversa com job mais novo não é passada para humano.
insert into public.messages(id, conversation_id, role, content) values
  ('d5500000-0000-4000-8000-000000000004', 'd5400000-0000-4000-8000-000000000001', 'user', 'velho'),
  ('d5500000-0000-4000-8000-000000000005', 'd5400000-0000-4000-8000-000000000001', 'user', 'novo');
insert into public.agent_message_jobs(id, incoming_message_id, conversation_id, agent_id, status, attempt_count, created_at, updated_at) values
  ('d5600000-0000-4000-8000-000000000004', 'd5500000-0000-4000-8000-000000000004', 'd5400000-0000-4000-8000-000000000001', 'd5200000-0000-4000-8000-00000000000a', 'failed', 5, now() - interval '3 days', now() - interval '2 days');
select pg_temp.svc();
set local role service_role;
select extensions.is(public.eva_agent_job_exhausted_tick(50) ->> 'handled', '0', 'job esgotado com mais de 24 h não é varrido');
reset role;
update public.agent_message_jobs set updated_at = now() where id = 'd5600000-0000-4000-8000-000000000004';
insert into public.agent_message_jobs(id, incoming_message_id, conversation_id, agent_id, status, attempt_count) values
  ('d5600000-0000-4000-8000-000000000005', 'd5500000-0000-4000-8000-000000000005', 'd5400000-0000-4000-8000-000000000001', 'd5200000-0000-4000-8000-00000000000a', 'succeeded', 1);
select pg_temp.svc();
set local role service_role;
select extensions.is(public.eva_agent_job_exhausted_tick(50) ->> 'handled', '0', 'job mais novo concluído na conversa: não passa para humano');
reset role;
delete from public.agent_message_jobs where id = 'd5600000-0000-4000-8000-000000000005';
-- O item de saúde só aparece com a flag do handoff ligada.
update private.eva_feature_flag_defaults set enabled = false where flag_key = 'eva.agente_job_esgotado_handoff';
select extensions.ok(not ((private.eva_system_health_signals() -> 'critical') @> '[{"key":"agent:job_exhausted"}]'),
  'flag do handoff desligada: sem item de job esgotado no painel');
update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.agente_job_esgotado_handoff';

-- ── 2. Volta à IA ───────────────────────────────────────────────────────────────────────────
select pg_temp.svc();
set local role service_role;
select extensions.is(public.eva_conversation_auto_return_tick(50) ->> 'ran', 'false', 'flag off: volta à IA não faz nada');
reset role;
select extensions.is((select agent_paused from public.conversations where id = 'd5400000-0000-4000-8000-000000000011'),
  true, 'flag off: conversa segue pausada');

update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.conversa_volta_ia';
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled, config)
values ('d5100000-0000-4000-8000-00000000000b', 'eva.conversa_volta_ia', false, '{}'::jsonb)
on conflict (empresa_id, flag_key) do update set enabled = false;

select pg_temp.svc();
set local role service_role;
select extensions.is(public.eva_conversation_auto_return_tick(50) ->> 'returned', '1', 'devolve só a conversa parada há mais de 4 h');
reset role;
select extensions.is((select agent_paused::text || '/' || paused_by::text || '/' || status::text from public.conversations
  where id = 'd5400000-0000-4000-8000-000000000011'), 'false/none/active', 'conversa 11 volta ativa para a IA');
select extensions.is((select agent_paused from public.conversations where id = 'd5400000-0000-4000-8000-000000000012'),
  true, 'resposta humana recente: continua com o humano');
select extensions.is((select agent_paused from public.conversations where id = 'd5400000-0000-4000-8000-000000000013'),
  true, 'não toca a empresa com a flag desligada');
select extensions.is((select count(*)::int from public.conversations
  where id in ('d5400000-0000-4000-8000-000000000014', 'd5400000-0000-4000-8000-000000000015', 'd5400000-0000-4000-8000-000000000016')
    and agent_paused), 3, 'arquivada, encerrada e retida pelo aquecimento não voltam para a IA');
select extensions.is((select human_owner_id::text || '/' || control_mode from public.eva_conversation_control_receipts
  where conversation_id = 'd5400000-0000-4000-8000-000000000011' and control_mode = 'AI'),
  'd5000000-0000-4000-8000-0000000000c1/AI', 'recibo AI com o dono do último recibo HUMAN');
select extensions.is((select count(*)::int from public.eva_event_ledger
  where aggregate_id = 'd5400000-0000-4000-8000-000000000011' and event_type = 'conversation.returned_to_ai'),
  1, 'ledger registra a devolução');

select pg_temp.svc();
set local role service_role;
select extensions.is(public.eva_conversation_auto_return_tick(50) ->> 'returned', '0', 'idempotente: segunda rodada não devolve de novo');
reset role;

-- Resposta humana de verdade (entrega manual do atendente) adia a devolução, mesmo com a assunção antiga.
update public.eva_conversation_control_receipts set created_at = now() - interval '9 hours'
 where id = 'd5700000-0000-4000-8000-000000000012';
insert into public.message_delivery_outbox(id, conversation_id, source, status)
values ('d5800000-0000-4000-8000-000000000012', 'd5400000-0000-4000-8000-000000000012', 'manual', 'sent');
insert into public.messages(conversation_id, role, content, delivery_outbox_id)
values ('d5400000-0000-4000-8000-000000000012', 'assistant', 'resposta humana', 'd5800000-0000-4000-8000-000000000012');
select pg_temp.svc();
set local role service_role;
select extensions.is(public.eva_conversation_auto_return_tick(50) ->> 'returned', '0', 'mensagem humana (entrega manual) adia a devolução');
reset role;

-- Mensagem da própria IA (entrega 'agent') NÃO conta como resposta humana: a conversa volta.
update public.message_delivery_outbox set source = 'agent' where id = 'd5800000-0000-4000-8000-000000000012';
select pg_temp.svc();
set local role service_role;
select extensions.is(public.eva_conversation_auto_return_tick(50) ->> 'returned', '1', 'resposta da IA não adia a devolução');
reset role;
select extensions.is((select agent_paused from public.conversations where id = 'd5400000-0000-4000-8000-000000000012'),
  false, 'conversa 12 voltou para a IA');

-- Pausa nova depois da devolução automática: o relógio conta da devolução (recibo AI), não do recibo HUMAN antigo.
update public.conversations set agent_paused = true, paused_by = 'human', status = 'transferred'
 where id = 'd5400000-0000-4000-8000-000000000012';
select pg_temp.svc();
set local role service_role;
select extensions.is(public.eva_conversation_auto_return_tick(50) ->> 'returned', '0', 'pausa nova: o relógio recomeça na devolução, não volta já');
reset role;
-- Passadas as horas desde a devolução, volta de novo e a chave do recibo muda (contador).
update public.eva_conversation_control_receipts set created_at = now() - interval '8 hours'
 where conversation_id = 'd5400000-0000-4000-8000-000000000012' and control_mode = 'AI';
select pg_temp.svc();
set local role service_role;
select extensions.is(public.eva_conversation_auto_return_tick(50) ->> 'returned', '1', 'pausa nova volta de novo (chave com contador)');
reset role;
select extensions.is((select count(*)::int from public.eva_conversation_control_receipts
  where conversation_id = 'd5400000-0000-4000-8000-000000000012' and control_mode = 'AI'), 2, 'dois recibos AI, um por pausa');

-- ── 3. Aviso de canal caído ─────────────────────────────────────────────────────────────────
insert into private.eva_channel_health(empresa_id, channel_kind, channel_ref, label, status, reason, notify_requested)
values ('d5100000-0000-4000-8000-00000000000a', 'whatsapp', 'vmvp-chip-a', 'Aparelho teste A', 'caido', 'desconectado', true),
       ('d5100000-0000-4000-8000-00000000000b', 'whatsapp', 'vmvp-chip-b', 'Aparelho teste B', 'caido', 'desconectado', true);
select pg_temp.svc();
set local role service_role;
select extensions.is(public.eva_channel_health_notify_tick(50) ->> 'ran', 'false', 'flag de aviso off: não faz nada');
reset role;
select extensions.is((select count(*)::int from private.eva_channel_health where notify_requested), 2, 'flag off: pedidos intactos');
-- Canais que voltaram ao normal (status ok) com pedido pendente: só se zera onde a flag de aviso está ligada.
insert into private.eva_channel_health(empresa_id, channel_kind, channel_ref, label, status, notify_requested)
values ('d5100000-0000-4000-8000-00000000000a', 'whatsapp', 'vmvp-ok-a', 'Aparelho ok A', 'ok', true),
       ('d5100000-0000-4000-8000-00000000000b', 'whatsapp', 'vmvp-ok-b', 'Aparelho ok B', 'ok', true);

update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.observability_channel_health_notify';
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled, config)
values ('d5100000-0000-4000-8000-00000000000b', 'eva.observability_channel_health_notify', false, '{}'::jsonb)
on conflict (empresa_id, flag_key) do update set enabled = false;
select pg_temp.svc();
set local role service_role;
select extensions.is(public.eva_channel_health_notify_tick(50) ->> 'notified', '1', 'avisa só a empresa com o aviso ligado');
reset role;
select extensions.is((select notify_requested from private.eva_channel_health where channel_ref = 'vmvp-chip-a'), false, 'pedido zerado depois do aviso');
select extensions.is((select notify_requested from private.eva_channel_health where channel_ref = 'vmvp-chip-b'), true, 'outra empresa: pedido intacto');
select extensions.is((select notify_requested from private.eva_channel_health where channel_ref = 'vmvp-ok-a'), false, 'canal que voltou, flag ligada: pedido zerado');
select extensions.is((select notify_requested from private.eva_channel_health where channel_ref = 'vmvp-ok-b'), true, 'canal que voltou, flag desligada na empresa: pedido intacto');
select extensions.is(pg_temp.fila('d5100000-0000-4000-8000-00000000000a'), 2, 'fila da empresa A ganhou o aviso do canal');
select pg_temp.svc();
set local role service_role;
select extensions.is(public.eva_channel_health_notify_tick(50) ->> 'notified', '0', 'idempotente: segunda rodada não avisa de novo');
reset role;

-- ── 4. Teto de IA ───────────────────────────────────────────────────────────────────────────
select pg_temp.svc();
set local role service_role;
select extensions.is(public.eva_ai_cost_cap_tick(50) ->> 'ran', 'false', 'flag do teto off: não faz nada');
reset role;
update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.llm_teto_custo';
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled, config)
values ('d5100000-0000-4000-8000-00000000000b', 'eva.llm_teto_custo', false, '{}'::jsonb)
on conflict (empresa_id, flag_key) do update set enabled = false;
insert into public.eva_cost_settings(empresa_id, ai_daily_cap_cents) values
  ('d5100000-0000-4000-8000-00000000000a', 100), ('d5100000-0000-4000-8000-00000000000b', 100)
on conflict (empresa_id) do update set ai_daily_cap_cents = 100;
select pg_temp.svc();
set local role service_role;
select extensions.is(public.eva_ai_cost_cap_tick(50) ->> 'overCap', '0', 'sem custo registrado: ninguém estourou');
reset role;
insert into public.ai_llm_usage(empresa_id, provider, model, occurred_at, outcome, prompt_tokens, completion_tokens, total_tokens, estimated_cost_usd, idempotency_key)
select e, 'synthetic', 'synthetic', now(), 'ok', 1000, 1000, 2000, 10, 'vmvp-cost-' || e::text
  from unnest(array['d5100000-0000-4000-8000-00000000000a', 'd5100000-0000-4000-8000-00000000000b']::uuid[]) e;
select pg_temp.fila('d5100000-0000-4000-8000-00000000000a') as antes_a \gset
select pg_temp.fila('d5100000-0000-4000-8000-00000000000b') as antes_b \gset
select pg_temp.svc();
set local role service_role;
select extensions.is(public.eva_ai_cost_cap_tick(50) ->> 'overCap', '1', 'conta só a empresa com o teto ligado');
reset role;
select extensions.is(pg_temp.fila('d5100000-0000-4000-8000-00000000000a') - :antes_a, 1, 'aviso do teto na fila da empresa A');
select extensions.is(pg_temp.fila('d5100000-0000-4000-8000-00000000000b') - :antes_b, 0, 'empresa B não recebe nada');
select pg_temp.svc();
set local role service_role;
select public.eva_ai_cost_cap_tick(50);
reset role;
select extensions.is(pg_temp.fila('d5100000-0000-4000-8000-00000000000a') - :antes_a, 1, 'uma vez por dia: segunda rodada não repete o aviso');

-- Sem cursor fixo: com limite 1, duas rodadas cobrem as duas empresas (a checada há mais tempo vai primeiro).
delete from private.eva_ai_cost_cap_checked;
update private.eva_feature_flag_overrides set enabled = true
 where empresa_id = 'd5100000-0000-4000-8000-00000000000b' and flag_key = 'eva.llm_teto_custo';
select pg_temp.svc();
set local role service_role;
do $$
begin
  -- uma rodada de limite 1 por empresa existente: o cursor por última checagem cobre todas, inclusive A e B
  for i in 1..(select count(*) from public.crm_empresas) loop
    perform public.eva_ai_cost_cap_tick(1);
  end loop;
end $$;
reset role;
select extensions.is((select count(*)::int from private.eva_ai_cost_cap_checked
  where empresa_id in ('d5100000-0000-4000-8000-00000000000a', 'd5100000-0000-4000-8000-00000000000b')), 2,
  'rodadas de limite 1 checam todas as empresas, nenhuma fica de fora');

select * from extensions.finish();
rollback;
