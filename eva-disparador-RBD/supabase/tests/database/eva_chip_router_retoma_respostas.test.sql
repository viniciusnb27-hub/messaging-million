-- 20261025190200_eva_chip_router_retoma_respostas: resposta presa porque nenhum chip pôde
-- enviar volta para a fila quando um chip do grupo está saudável. Fixtures sintéticas,
-- desfeitas no rollback; nenhum provedor, mensagem ou fila real.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

alter table public.conversations
  add column if not exists campaign_id uuid,
  add column if not exists blast_contact_id uuid;

insert into auth.users(id, email) values
  ('c7000000-0000-4000-8000-0000000000c1', 'retoma-respostas-dono@example.invalid');
insert into public.crm_empresas(id, name, slug, active) values
  ('c7100000-0000-4000-8000-00000000000a', 'Retoma MobiMedical', 'retoma-respostas-a', true),
  ('c7100000-0000-4000-8000-00000000000b', 'Retoma outra', 'retoma-respostas-b', true);
insert into public.profiles(id, name, active) values
  ('c7000000-0000-4000-8000-0000000000c1', 'Dono', true)
on conflict (id) do update set active = true;
insert into public.crm_empresa_members(empresa_id, user_id, role) values
  ('c7100000-0000-4000-8000-00000000000a', 'c7000000-0000-4000-8000-0000000000c1', 'operator'),
  ('c7100000-0000-4000-8000-00000000000b', 'c7000000-0000-4000-8000-0000000000c1', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('c7200000-0000-4000-8000-0000000000a1', 'c7000000-0000-4000-8000-0000000000c1',
   'c7100000-0000-4000-8000-00000000000a', 'SPIN', 'receptive', 'active'),
  ('c7200000-0000-4000-8000-0000000000b1', 'c7000000-0000-4000-8000-0000000000c1',
   'c7100000-0000-4000-8000-00000000000b', 'Outra', 'receptive', 'active');
insert into public.devices(id, user_id, name, instance_name, provider, status, phone_number) values
  ('c7300000-0000-4000-8000-00000000000a', 'c7000000-0000-4000-8000-0000000000c1', 'Chip A', 'retoma-a', 'uazapi', 'disconnected', '5541900000701'),
  ('c7300000-0000-4000-8000-00000000000b', 'c7000000-0000-4000-8000-0000000000c1', 'Chip B', 'retoma-b', 'uazapi', 'disconnected', '5541900000702'),
  ('c7300000-0000-4000-8000-00000000000d', 'c7000000-0000-4000-8000-0000000000c1', 'Chip D', 'retoma-d', 'uazapi', 'disconnected', '5541900000704');
insert into public.device_empresa_assignments(device_id, empresa_id) values
  ('c7300000-0000-4000-8000-00000000000a', 'c7100000-0000-4000-8000-00000000000a'),
  ('c7300000-0000-4000-8000-00000000000b', 'c7100000-0000-4000-8000-00000000000a'),
  ('c7300000-0000-4000-8000-00000000000d', 'c7100000-0000-4000-8000-00000000000b');

set local session_replication_role = replica;
insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status) values
  ('c7500000-0000-4000-8000-000000000001', 'c7200000-0000-4000-8000-0000000000a1',
   'c7300000-0000-4000-8000-00000000000a', 'c7100000-0000-4000-8000-00000000000a', '5541988880701', 'active'),
  ('c7500000-0000-4000-8000-000000000002', 'c7200000-0000-4000-8000-0000000000a1',
   'c7300000-0000-4000-8000-00000000000a', 'c7100000-0000-4000-8000-00000000000a', '5541988880702', 'active'),
  ('c7500000-0000-4000-8000-000000000003', 'c7200000-0000-4000-8000-0000000000a1',
   'c7300000-0000-4000-8000-00000000000a', 'c7100000-0000-4000-8000-00000000000a', '5541988880703', 'active'),
  ('c7500000-0000-4000-8000-000000000004', 'c7200000-0000-4000-8000-0000000000b1',
   'c7300000-0000-4000-8000-00000000000d', 'c7100000-0000-4000-8000-00000000000b', '5541988880704', 'active');
insert into public.messages(id, conversation_id, role, content) values
  ('c7510000-0000-4000-8000-000000000001', 'c7500000-0000-4000-8000-000000000001', 'user', 'Oi, quero o plano'),
  ('c7510000-0000-4000-8000-000000000002', 'c7500000-0000-4000-8000-000000000002', 'user', 'Oi'),
  ('c7510000-0000-4000-8000-000000000003', 'c7500000-0000-4000-8000-000000000003', 'user', 'Oi'),
  ('c7510000-0000-4000-8000-000000000033', 'c7500000-0000-4000-8000-000000000003', 'user', 'Alguém?'),
  ('c7510000-0000-4000-8000-000000000004', 'c7500000-0000-4000-8000-000000000004', 'user', 'Oi');
-- 1: preso por chip (deve voltar); 2: falha de outro tipo (não volta); 3: preso, mas já chegou
-- job mais novo (não volta); 4: preso na empresa com o roteador desligado (não volta).
insert into public.agent_message_jobs(id, incoming_message_id, conversation_id, agent_id, device_id,
  status, attempt_count, next_attempt_at, error_category, created_at, updated_at, route_kind) values
  ('c7600000-0000-4000-8000-000000000001', 'c7510000-0000-4000-8000-000000000001', 'c7500000-0000-4000-8000-000000000001',
   'c7200000-0000-4000-8000-0000000000a1', 'c7300000-0000-4000-8000-00000000000a', 'failed', 5, now() - interval '1 hour',
   'process_message_chip_unavailable', now() - interval '2 hours', now() - interval '1 hour', 'spontaneous_inbound'),
  ('c7600000-0000-4000-8000-000000000002', 'c7510000-0000-4000-8000-000000000002', 'c7500000-0000-4000-8000-000000000002',
   'c7200000-0000-4000-8000-0000000000a1', 'c7300000-0000-4000-8000-00000000000a', 'failed', 5, now() - interval '1 hour',
   'process_message_http_error', now() - interval '2 hours', now() - interval '1 hour', 'spontaneous_inbound'),
  ('c7600000-0000-4000-8000-000000000003', 'c7510000-0000-4000-8000-000000000003', 'c7500000-0000-4000-8000-000000000003',
   'c7200000-0000-4000-8000-0000000000a1', 'c7300000-0000-4000-8000-00000000000a', 'failed', 5, now() - interval '1 hour',
   'process_message_chip_unavailable', now() - interval '2 hours', now() - interval '1 hour', 'spontaneous_inbound'),
  ('c7600000-0000-4000-8000-000000000033', 'c7510000-0000-4000-8000-000000000033', 'c7500000-0000-4000-8000-000000000003',
   'c7200000-0000-4000-8000-0000000000a1', 'c7300000-0000-4000-8000-00000000000a', 'succeeded', 1, now(),
   null, now() - interval '30 minutes', now() - interval '30 minutes', 'spontaneous_inbound'),
  ('c7600000-0000-4000-8000-000000000004', 'c7510000-0000-4000-8000-000000000004', 'c7500000-0000-4000-8000-000000000004',
   'c7200000-0000-4000-8000-0000000000b1', 'c7300000-0000-4000-8000-00000000000d', 'failed', 5, now() - interval '1 hour',
   'process_message_chip_unavailable', now() - interval '2 hours', now() - interval '1 hour', 'spontaneous_inbound');
set local session_replication_role = origin;

create function pg_temp.job(p_id uuid) returns text language sql as $$
  select status || '/' || attempt_count from public.agent_message_jobs where id = p_id $$;

-- ── 1. Fechada para o navegador ──────────────────────────────────────────────────────────
select extensions.ok(
  not has_function_privilege('authenticated', 'public.eva_chip_router_revive_stuck_replies(integer)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_chip_router_revive_stuck_replies(integer)', 'EXECUTE')
  and not has_table_privilege('authenticated', 'private.eva_chip_router_job_revivals', 'SELECT'),
  'o navegador não retoma jobs nem lê a trilha');
select extensions.ok(
  (select relrowsecurity from pg_class where oid = 'private.eva_chip_router_job_revivals'::regclass),
  'a trilha tem RLS ligada');
select set_config('request.jwt.claims', '{"role":"service_role"}', true);

-- ── 2. Flag desligada: nada muda ─────────────────────────────────────────────────────────
update public.devices set status = 'connected' where id = 'c7300000-0000-4000-8000-00000000000b';
select extensions.is(public.eva_chip_router_revive_stuck_replies(25), 0,
  'roteador desligado: nenhum job é retomado');
select extensions.is(pg_temp.job('c7600000-0000-4000-8000-000000000001'), 'failed/5',
  'o job preso continua como estava');

-- ── 3. Roteador ligado, mas nenhum chip saudável: espera ────────────────────────────────
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled) values
  ('c7100000-0000-4000-8000-00000000000a', 'eva.chips_roteador', true);
update public.devices set status = 'disconnected' where id = 'c7300000-0000-4000-8000-00000000000b';
select extensions.is(public.eva_chip_router_revive_stuck_replies(25), 0,
  'todos os chips do grupo fora: não retoma (a próxima busca tenta de novo)');

-- ── 4. Chip B volta: só o job preso por chip volta para a fila ──────────────────────────
update public.devices set status = 'connected' where id = 'c7300000-0000-4000-8000-00000000000b';
select extensions.is(public.eva_chip_router_revive_stuck_replies(25), 1, 'um job retomado');
select extensions.is(pg_temp.job('c7600000-0000-4000-8000-000000000001'), 'failed/4',
  'o job preso ganha mais uma tentativa (passa pela troca de chip)');
select extensions.ok(
  (select next_attempt_at <= now() from public.agent_message_jobs where id = 'c7600000-0000-4000-8000-000000000001'),
  'e já está vencido para a próxima busca');
select extensions.is(pg_temp.job('c7600000-0000-4000-8000-000000000002'), 'failed/5',
  'falha que não é de chip não é retomada');
select extensions.is(pg_temp.job('c7600000-0000-4000-8000-000000000003'), 'failed/5',
  'conversa que já teve job mais novo não é retomada');
select extensions.is(pg_temp.job('c7600000-0000-4000-8000-000000000004'), 'failed/5',
  'empresa com o roteador desligado não é tocada');
select extensions.is(
  (select revive_count from private.eva_chip_router_job_revivals where job_id = 'c7600000-0000-4000-8000-000000000001'),
  1, 'a retomada fica na trilha');

-- ── 5. Limites: 15 minutos entre retomadas e no máximo 3 ─────────────────────────────────
update public.agent_message_jobs set attempt_count = 5, updated_at = now()
 where id = 'c7600000-0000-4000-8000-000000000001';
select extensions.is(public.eva_chip_router_revive_stuck_replies(25), 0,
  'falhou de novo logo depois: espera 15 minutos');
update private.eva_chip_router_job_revivals set revive_count = 3, last_revived_at = now() - interval '1 hour'
 where job_id = 'c7600000-0000-4000-8000-000000000001';
select extensions.is(public.eva_chip_router_revive_stuck_replies(25), 0,
  'depois de 3 retomadas o job fica para o Inbox');
update private.eva_chip_router_job_revivals set revive_count = 1
 where job_id = 'c7600000-0000-4000-8000-000000000001';
update public.conversations set agent_paused = true where id = 'c7500000-0000-4000-8000-000000000001';
select extensions.is(public.eva_chip_router_revive_stuck_replies(25), 0,
  'conversa pausada (humano assumiu) não é retomada');
update public.conversations set agent_paused = false where id = 'c7500000-0000-4000-8000-000000000001';
update public.agent_message_jobs set updated_at = now() - interval '25 hours'
 where id = 'c7600000-0000-4000-8000-000000000001';
select extensions.is(public.eva_chip_router_revive_stuck_replies(25), 0,
  'job preso há mais de 24 horas não é retomado');

select * from extensions.finish();
rollback;
