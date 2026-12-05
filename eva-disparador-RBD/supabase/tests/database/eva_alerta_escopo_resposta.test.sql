-- 20261120800000_eva_alerta_escopo_resposta: alerta do escopo de resposta da IA em campanha.
-- Fixtures sintéticas, desfeitas no rollback; nenhum provedor, mensagem ou fila real.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('d8000000-0000-4000-8000-0000000000c1', 'escopo-alerta-dono@example.invalid');
insert into public.crm_empresas(id, name, slug, active) values
  ('d8100000-0000-4000-8000-00000000000a', 'Escopo A', 'escopo-a', true),
  ('d8100000-0000-4000-8000-00000000000b', 'Escopo B', 'escopo-b', true);
insert into public.profiles(id, name, active) values
  ('d8000000-0000-4000-8000-0000000000c1', 'Dono sintético', true)
on conflict (id) do update set active = true;
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('d8100000-0000-4000-8000-00000000000a', 'd8000000-0000-4000-8000-0000000000c1', 'admin', true),
  ('d8100000-0000-4000-8000-00000000000b', 'd8000000-0000-4000-8000-0000000000c1', 'admin', true);
insert into public.agents(id, user_id, name, status, empresa_id, type) values
  ('d8200000-0000-4000-8000-00000000000a', 'd8000000-0000-4000-8000-0000000000c1', 'Agente A', 'active', 'd8100000-0000-4000-8000-00000000000a', 'prospecting'),
  ('d8200000-0000-4000-8000-00000000000b', 'd8000000-0000-4000-8000-0000000000c1', 'Agente B', 'active', 'd8100000-0000-4000-8000-00000000000b', 'prospecting');
insert into public.devices (id, user_id, name, instance_name, provider, status) values
  ('d8300000-0000-4000-8000-00000000000a', 'd8000000-0000-4000-8000-0000000000c1', 'Chip A', 'escopo-chip-a', 'uazapi', 'connected'),
  ('d8300000-0000-4000-8000-00000000000b', 'd8000000-0000-4000-8000-0000000000c1', 'Chip B', 'escopo-chip-b', 'uazapi', 'connected');
insert into public.device_empresa_assignments (device_id, empresa_id, assigned_by, product_key) values
  ('d8300000-0000-4000-8000-00000000000a', 'd8100000-0000-4000-8000-00000000000a', 'd8000000-0000-4000-8000-0000000000c1', 'MOBIMEDICAL'),
  ('d8300000-0000-4000-8000-00000000000b', 'd8100000-0000-4000-8000-00000000000b', 'd8000000-0000-4000-8000-0000000000c1', 'MOBIMEDICAL');
-- Campanha 'running' sem o guard de envio externo (fixture sintética; nada é enviado).
set local session_replication_role = replica;
insert into public.blast_campaigns (
  id, agent_id, user_id, name, status, total_contacts, interval_seconds, approval_status,
  send_window_start, send_window_end, send_weekdays, send_timezone, empresa_id
) values
  ('d8400000-0000-4000-8000-00000000000a', 'd8200000-0000-4000-8000-00000000000a', 'd8000000-0000-4000-8000-0000000000c1',
   'Campanha A', 'running', 1, 5, 'approved', time '00:00:00', time '23:59:59.999999',
   array[1,2,3,4,5,6,7]::smallint[], 'UTC', 'd8100000-0000-4000-8000-00000000000a'),
  ('d8400000-0000-4000-8000-00000000000b', 'd8200000-0000-4000-8000-00000000000b', 'd8000000-0000-4000-8000-0000000000c1',
   'Campanha B', 'running', 1, 5, 'approved', time '00:00:00', time '23:59:59.999999',
   array[1,2,3,4,5,6,7]::smallint[], 'UTC', 'd8100000-0000-4000-8000-00000000000b');
set local session_replication_role = origin;
-- A: escopo vence em 2 h, 3 de 10 tentativas. B: escopo idêntico (não pode ser alertado com B desligada).
insert into private.eva_whatsapp_agent_reply_scopes (
  id, empresa_id, device_id, agent_id, route_kind, campaign_id, active, starts_at, expires_at, max_attempts, used_attempts, reason
) values
  ('d8500000-0000-4000-8000-00000000000a', 'd8100000-0000-4000-8000-00000000000a', 'd8300000-0000-4000-8000-00000000000a',
   'd8200000-0000-4000-8000-00000000000a', 'campaign_reply', 'd8400000-0000-4000-8000-00000000000a', true,
   now() - interval '1 day', now() + interval '2 hours', 10, 3, 'Synthetic escopo A vencendo'),
  ('d8500000-0000-4000-8000-00000000000b', 'd8100000-0000-4000-8000-00000000000b', 'd8300000-0000-4000-8000-00000000000b',
   'd8200000-0000-4000-8000-00000000000b', 'campaign_reply', 'd8400000-0000-4000-8000-00000000000b', true,
   now() - interval '1 day', now() + interval '2 hours', 10, 9, 'Synthetic escopo B vencendo');
insert into private.eva_clevel_alert_recipients(label, phone, active, empresa_id) values
  ('Dono A', '5541900000801', true, 'd8100000-0000-4000-8000-00000000000a'),
  ('Dono B', '5541900000802', true, 'd8100000-0000-4000-8000-00000000000b');

create function pg_temp.svc() returns text language sql as $$
  select set_config('request.jwt.claims', '{"role":"service_role"}', true) $$;
create function pg_temp.fila(p_empresa uuid) returns integer language sql as $$
  select count(*)::int from private.eva_sistema_alertas_whatsapp where empresa_id = p_empresa $$;

-- ── Grants e flag ───────────────────────────────────────────────────────────────────────────
select extensions.ok(
  not has_function_privilege('authenticated', 'public.eva_reply_scope_expiry_tick(integer)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_reply_scope_expiry_tick(integer)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.eva_reply_scope_expiry_tick(integer)', 'EXECUTE'),
  'só service_role executa o tick');
select extensions.ok(
  (select not enabled and (config->>'horas_antes')::int = 24 and (config->>'pct_tentativas')::int = 80
     from private.eva_feature_flag_defaults where flag_key = 'eva.alerta_escopo_resposta'),
  'flag nasce desligada com horas_antes=24 e pct_tentativas=80');

-- ── Flag OFF não faz nada ───────────────────────────────────────────────────────────────────
update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.alertas_clevel_whatsapp';
select pg_temp.svc();
set local role service_role;
select extensions.is(public.eva_reply_scope_expiry_tick(50) ->> 'ran', 'false', 'flag off: não faz nada');
reset role;
select extensions.is(pg_temp.fila('d8100000-0000-4000-8000-00000000000a'), 0, 'flag off: fila vazia');
select extensions.is((select count(*)::int from private.eva_reply_scope_alerted), 0, 'flag off: nada marcado');

-- ── Liga só A (B fica de fora pelo override) ────────────────────────────────────────────────
update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.alerta_escopo_resposta';
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled, config)
values ('d8100000-0000-4000-8000-00000000000b', 'eva.alerta_escopo_resposta', false, '{}'::jsonb)
on conflict (empresa_id, flag_key) do update set enabled = false;

select pg_temp.svc();
set local role service_role;
select extensions.is(public.eva_reply_scope_expiry_tick(50) ->> 'venceEmBreve', '1', 'alerta o escopo da empresa A que vence em 2 h');
reset role;
select extensions.is(pg_temp.fila('d8100000-0000-4000-8000-00000000000a'), 1, 'um aviso na fila da empresa A');
select extensions.is(pg_temp.fila('d8100000-0000-4000-8000-00000000000b'), 0, 'não alerta a outra empresa');
select extensions.is((select count(*)::int from private.eva_reply_scope_alerted
  where empresa_id = 'd8100000-0000-4000-8000-00000000000b'), 0, 'empresa B sem marca');

-- Idempotente: segunda rodada não repete.
select pg_temp.svc();
set local role service_role;
select extensions.is(public.eva_reply_scope_expiry_tick(50) ->> 'alertsQueued', '0', 'idempotente: segunda rodada não avisa de novo');
reset role;
select extensions.is(pg_temp.fila('d8100000-0000-4000-8000-00000000000a'), 1, 'fila de A continua com 1');

-- Tentativas: A passa de 80%; uma vez, motivo próprio.
update private.eva_whatsapp_agent_reply_scopes set used_attempts = 8 where id = 'd8500000-0000-4000-8000-00000000000a';
select pg_temp.svc();
set local role service_role;
select extensions.is(public.eva_reply_scope_expiry_tick(50) ->> 'tentativas', '1', 'alerta escopo com 80% das tentativas');
select extensions.is(public.eva_reply_scope_expiry_tick(50) ->> 'tentativas', '0', 'tentativas: segunda rodada não repete');
reset role;
select extensions.is(pg_temp.fila('d8100000-0000-4000-8000-00000000000a'), 2, 'fila de A com os dois motivos');

-- Escopo longe do vencimento e com poucas tentativas não alerta.
update private.eva_whatsapp_agent_reply_scopes
   set expires_at = now() + interval '10 days', used_attempts = 1
 where id = 'd8500000-0000-4000-8000-00000000000b';
select extensions.is(
  (select count(*)::int from private.eva_reply_scope_alerted where scope_key = 'd8500000-0000-4000-8000-00000000000b'),
  0, 'escopo longe do limite não é marcado');

-- Mensagem espontânea (sem campanha) num chip sem escopo espontâneo não vira alerta de "sem escopo".
set local session_replication_role = replica;
insert into public.conversations(id, agent_id, empresa_id, contact_number, status) values
  ('d8600000-0000-4000-8000-00000000000a', 'd8200000-0000-4000-8000-00000000000a', 'd8100000-0000-4000-8000-00000000000a', 'escopo:1', 'active');
insert into public.messages(id, conversation_id, role, content) values
  ('d8700000-0000-4000-8000-00000000000a', 'd8600000-0000-4000-8000-00000000000a', 'user', 'oi');
insert into public.agent_message_jobs(id, incoming_message_id, conversation_id, agent_id, status, device_id, route_kind) values
  ('d8800000-0000-4000-8000-00000000000a', 'd8700000-0000-4000-8000-00000000000a', 'd8600000-0000-4000-8000-00000000000a',
   'd8200000-0000-4000-8000-00000000000a', 'pending', 'd8300000-0000-4000-8000-00000000000a', 'spontaneous_inbound');
set local session_replication_role = origin;
select pg_temp.svc();
set local role service_role;
select extensions.is(public.eva_reply_scope_expiry_tick(50) ->> 'semEscopo', '0', 'conversa espontânea sem escopo não alerta');
reset role;

select * from extensions.finish();
rollback;
