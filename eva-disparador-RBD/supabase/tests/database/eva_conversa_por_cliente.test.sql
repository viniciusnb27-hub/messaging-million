-- 20261023130100_eva_conversa_por_cliente: uma conversa por empresa + cliente.
-- Fixtures sintéticas, desfeitas no rollback; nenhum provedor, mensagem ou fila real.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('c2000000-0000-4000-8000-000000000001', 'conversa-cliente-dono@example.invalid'),
  ('c2000000-0000-4000-8000-000000000002', 'conversa-cliente-vendedor@example.invalid');
-- The agent owner also needs an active EVA profile in production
-- (private.crm_agent_company_access -> private.eva_profile_is_active).
insert into public.profiles(id, name, active) values
  ('c2000000-0000-4000-8000-000000000001', 'Dono', true),
  ('c2000000-0000-4000-8000-000000000002', 'Vendedor', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values
  ('c2000000-0000-4000-8000-000000000002', 'admin'::public.app_role);
insert into public.crm_empresas(id, name, slug) values
  ('c2100000-0000-4000-8000-000000000001', 'Conversa por cliente', 'conversa-por-cliente'),
  ('c2100000-0000-4000-8000-000000000002', 'Conversa por cliente desligada', 'conversa-por-cliente-off');
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('c2100000-0000-4000-8000-000000000001', 'c2000000-0000-4000-8000-000000000002', 'seller', true);
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('c2100000-0000-4000-8000-000000000001', 'c2000000-0000-4000-8000-000000000001', 'operator'),
  ('c2100000-0000-4000-8000-000000000002', 'c2000000-0000-4000-8000-000000000001', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('c2200000-0000-4000-8000-000000000001', 'c2000000-0000-4000-8000-000000000001',
   'c2100000-0000-4000-8000-000000000001', 'Agente SPIN', 'receptive', 'active'),
  ('c2200000-0000-4000-8000-000000000002', 'c2000000-0000-4000-8000-000000000001',
   'c2100000-0000-4000-8000-000000000001', 'Agente campanha', 'prospecting', 'active'),
  ('c2200000-0000-4000-8000-000000000003', 'c2000000-0000-4000-8000-000000000001',
   'c2100000-0000-4000-8000-000000000002', 'Agente outra empresa', 'receptive', 'active');
insert into public.devices(id, user_id, name, instance_name, provider, status, phone_number) values
  ('c2300000-0000-4000-8000-00000000000a', 'c2000000-0000-4000-8000-000000000001',
   'Chip A', 'conversacliente-a', 'uazapi', 'connected', '5541900000001'),
  ('c2300000-0000-4000-8000-00000000000b', 'c2000000-0000-4000-8000-000000000001',
   'Chip B', 'conversacliente-b', 'uazapi', 'connected', '5541900000002'),
  ('c2300000-0000-4000-8000-00000000000c', 'c2000000-0000-4000-8000-000000000001',
   'Chip C', 'conversacliente-c', 'uazapi', 'connected', '5541900000003'),
  ('c2300000-0000-4000-8000-00000000000d', 'c2000000-0000-4000-8000-000000000001',
   'Chip D', 'conversacliente-d', 'uazapi', 'connected', '5541900000004');
insert into public.device_empresa_assignments(device_id, empresa_id) values
  ('c2300000-0000-4000-8000-00000000000a', 'c2100000-0000-4000-8000-000000000001'),
  ('c2300000-0000-4000-8000-00000000000b', 'c2100000-0000-4000-8000-000000000001'),
  ('c2300000-0000-4000-8000-00000000000c', 'c2100000-0000-4000-8000-000000000002'),
  ('c2300000-0000-4000-8000-00000000000d', 'c2100000-0000-4000-8000-000000000002');

-- Cliente 1 falou com o chip A (agente SPIN). Mensagem antiga gravada no chip A.
insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status, last_message_at) values
  ('c2400000-0000-4000-8000-000000000001', 'c2200000-0000-4000-8000-000000000001',
   'c2300000-0000-4000-8000-00000000000a', 'c2100000-0000-4000-8000-000000000001',
   '5541988880001', 'active', now() - interval '1 hour');
insert into public.messages(id, conversation_id, role, content) values
  ('c2500000-0000-4000-8000-000000000001', 'c2400000-0000-4000-8000-000000000001', 'user', 'Oi, quero saber do plano');

-- Empresa com a flag desligada: o mesmo desenho, nos chips C e D.
insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status, last_message_at) values
  ('c2400000-0000-4000-8000-0000000000f1', 'c2200000-0000-4000-8000-000000000003',
   'c2300000-0000-4000-8000-00000000000c', 'c2100000-0000-4000-8000-000000000002',
   '5541988880009', 'active', now() - interval '1 hour');

create function pg_temp.route(p_device uuid, p_phone text) returns text language sql as $$
  select coalesce(r.conversation_id::text, '-') || '|' || coalesce(r.route_reason, '-')
    from public.resolve_inbound_route(p_device, p_phone) r $$;

-- ── 1. Flag nasce desligada e nada muda ──────────────────────────────────────────────────
select extensions.is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.chips_conversa_cliente'),
  false, 'a flag eva.chips_conversa_cliente nasce desligada');
select extensions.is(
  private.eva_chips_flag('c2100000-0000-4000-8000-000000000001', 'eva.chips_conversa_cliente'),
  false, 'sem override a empresa lê a flag desligada');

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  pg_temp.route('c2300000-0000-4000-8000-00000000000d', '5541988880009'),
  '-|inactive_conversation_no_product_agent',
  'flag desligada: outro chip da mesma empresa não acha a conversa do cliente (como hoje)');
select extensions.is(
  pg_temp.route('c2300000-0000-4000-8000-00000000000c', '+55 (41) 98888-0009'),
  'c2400000-0000-4000-8000-0000000000f1|conversation',
  'flag desligada: o chip da conversa continua achando a conversa');
reset role;

-- Conversa nova no chip D com a flag desligada: não mescla.
insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status) values
  ('c2400000-0000-4000-8000-0000000000f2', 'c2200000-0000-4000-8000-000000000003',
   'c2300000-0000-4000-8000-00000000000d', 'c2100000-0000-4000-8000-000000000002',
   '5541988880009', 'active');
select extensions.is(
  (select count(*)::int from public.conversations
    where empresa_id = 'c2100000-0000-4000-8000-000000000002' and merged_into_conversation_id is null
      and status = 'active'),
  2, 'flag desligada: as duas conversas do cliente seguem abertas, nada é mesclado');
insert into public.messages(conversation_id, role, content) values
  ('c2400000-0000-4000-8000-0000000000f2', 'user', 'mensagem d');
update public.conversations set device_id = 'c2300000-0000-4000-8000-00000000000a'
 where id = 'c2400000-0000-4000-8000-0000000000f2';
select extensions.is(
  (select source_device_id from public.messages where conversation_id = 'c2400000-0000-4000-8000-0000000000f2'),
  'c2300000-0000-4000-8000-00000000000a'::uuid,
  'flag desligada: trocar o chip da conversa reescreve o chip das mensagens (como hoje)');

-- ── 2. Flag ligada: qualquer chip da empresa continua a conversa ─────────────────────────
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('c2100000-0000-4000-8000-000000000001', 'eva.chips_conversa_cliente', true);

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  pg_temp.route('c2300000-0000-4000-8000-00000000000b', '5541988880001'),
  'c2400000-0000-4000-8000-000000000001|customer_conversation',
  'flag ligada: a mensagem no chip B cai na conversa do cliente aberta no chip A');
reset role;
select extensions.is(
  (select device_id from public.conversations where id = 'c2400000-0000-4000-8000-000000000001'),
  'c2300000-0000-4000-8000-00000000000b'::uuid,
  'a conversa passa para o chip que recebeu (a resposta sai por ele)');
select extensions.is(
  (select customer_key from public.conversations where id = 'c2400000-0000-4000-8000-000000000001'),
  'phone:5541988880001', 'a conversa raiz guarda a chave do cliente');
select extensions.is(
  (select source_device_id from public.messages where id = 'c2500000-0000-4000-8000-000000000001'),
  'c2300000-0000-4000-8000-00000000000a'::uuid,
  'a mensagem antiga continua marcada com o chip A');
insert into public.messages(id, conversation_id, role, content) values
  ('c2500000-0000-4000-8000-000000000002', 'c2400000-0000-4000-8000-000000000001', 'user', 'Voltei pelo outro número');
select extensions.is(
  (select source_device_id from public.messages where id = 'c2500000-0000-4000-8000-000000000002'),
  'c2300000-0000-4000-8000-00000000000b'::uuid,
  'a mensagem nova fica marcada com o chip B');

-- ── 3. Conversa nova do mesmo cliente (ex.: disparo pelo chip A) vira a raiz ──────────────
insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status, is_waiting_reply, last_message_at) values
  ('c2400000-0000-4000-8000-000000000002', 'c2200000-0000-4000-8000-000000000002',
   'c2300000-0000-4000-8000-00000000000a', 'c2100000-0000-4000-8000-000000000001',
   '5541988880001', 'active', true, now());
select extensions.is(
  (select merged_into_conversation_id from public.conversations where id = 'c2400000-0000-4000-8000-000000000001'),
  'c2400000-0000-4000-8000-000000000002'::uuid,
  'a conversa antiga é mesclada na nova');
select extensions.is(
  (select status::text || '/' || merged_previous_status::text from public.conversations
    where id = 'c2400000-0000-4000-8000-000000000001'),
  'closed/active', 'a mesclada fecha e guarda o status anterior');
select extensions.is(
  (select count(*)::int from public.messages where conversation_id = 'c2400000-0000-4000-8000-000000000001'),
  2, 'nenhuma mensagem é apagada ou movida');
select extensions.is(
  (select customer_key from public.conversations where id = 'c2400000-0000-4000-8000-000000000002'),
  'phone:5541988880001', 'a nova raiz recebe a chave do cliente');
select extensions.is(
  (select count(*)::int from private.eva_customer_conversation_merges
    where root_conversation_id = 'c2400000-0000-4000-8000-000000000002'
      and merged_conversation_id = 'c2400000-0000-4000-8000-000000000001'
      and previous_status = 'active' and source = 'new_conversation'),
  1, 'a mesclagem fica registrada');

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  pg_temp.route('c2300000-0000-4000-8000-00000000000b', '5541988880001'),
  'c2400000-0000-4000-8000-000000000002|customer_conversation',
  'a próxima mensagem, em qualquer chip, cai na raiz');
reset role;

-- ── 4. Conversa com humano continua sendo a raiz ─────────────────────────────────────────
insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status, last_message_at) values
  ('c2400000-0000-4000-8000-000000000011', 'c2200000-0000-4000-8000-000000000001',
   'c2300000-0000-4000-8000-00000000000a', 'c2100000-0000-4000-8000-000000000001',
   '5541988880002', 'transferred', now() - interval '2 hours');
insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status, last_message_at) values
  ('c2400000-0000-4000-8000-000000000012', 'c2200000-0000-4000-8000-000000000002',
   'c2300000-0000-4000-8000-00000000000b', 'c2100000-0000-4000-8000-000000000001',
   '5541988880002', 'active', now());
select extensions.is(
  (select merged_into_conversation_id from public.conversations where id = 'c2400000-0000-4000-8000-000000000012'),
  'c2400000-0000-4000-8000-000000000011'::uuid,
  'conversa nova de quem está com um vendedor entra na conversa do vendedor');
select extensions.is(
  (select status::text from public.conversations where id = 'c2400000-0000-4000-8000-000000000011'),
  'transferred', 'a conversa do vendedor não muda de status');

-- ── 5. Lead acompanha a raiz ─────────────────────────────────────────────────────────────
insert into public.pipelines(id, name, owner_id, position, empresa_id) values
  ('c2700000-0000-4000-8000-000000000001', 'Funil', 'c2000000-0000-4000-8000-000000000001', 0,
   'c2100000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
  ('c2710000-0000-4000-8000-000000000001', 'c2700000-0000-4000-8000-000000000001', 'Novo', 0, '#64748b',
   'c2100000-0000-4000-8000-000000000001');
set local session_replication_role = replica;
insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status, last_message_at) values
  ('c2400000-0000-4000-8000-000000000021', 'c2200000-0000-4000-8000-000000000001',
   'c2300000-0000-4000-8000-00000000000a', 'c2100000-0000-4000-8000-000000000001',
   '5541988880003', 'active', now() - interval '3 hours'),
  ('c2400000-0000-4000-8000-000000000022', 'c2200000-0000-4000-8000-000000000001',
   'c2300000-0000-4000-8000-00000000000b', 'c2100000-0000-4000-8000-000000000001',
   '5541988880003', 'paused', now() - interval '1 hour');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number, conversation_id) values
  ('c2600000-0000-4000-8000-000000000021', 'c2100000-0000-4000-8000-000000000001',
   'c2700000-0000-4000-8000-000000000001', 'c2710000-0000-4000-8000-000000000001',
   'Cliente 3', '5541988880003', 'c2400000-0000-4000-8000-000000000021');
set local session_replication_role = origin;

-- ── 6. Mesclagem em lote: prévia, aplicação e permissão ──────────────────────────────────
select set_config('request.jwt.claims', '{"role":"authenticated"}', true);
select extensions.throws_ok(
  $$select private.eva_customer_conversation_merge_20261021('c2100000-0000-4000-8000-000000000001', true)$$,
  '42501', 'service_role_required', 'a mesclagem em lote exige service_role');

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  private.eva_customer_conversation_merge_20261021('c2100000-0000-4000-8000-000000000001') - 'empresaId',
  '{"applied": false, "mergedNow": 0, "conversationsToMerge": 1, "customersWithSeveralConversations": 1}'::jsonb,
  'a prévia conta o cliente com duas conversas e não mexe em nada');
select extensions.is(
  (select merged_into_conversation_id from public.conversations where id = 'c2400000-0000-4000-8000-000000000021'),
  null::uuid, 'depois da prévia nada foi mesclado');
select extensions.is(
  (private.eva_customer_conversation_merge_20261021('c2100000-0000-4000-8000-000000000001', true)->>'mergedNow')::int,
  1, 'aplicar mescla a conversa repetida');
select extensions.is(
  (private.eva_customer_conversation_merge_20261021('c2100000-0000-4000-8000-000000000001', true)->>'mergedNow')::int,
  0, 'rodar de novo não mescla mais nada');
reset role;
select extensions.is(
  (select merged_into_conversation_id from public.conversations where id = 'c2400000-0000-4000-8000-000000000021'),
  'c2400000-0000-4000-8000-000000000022'::uuid,
  'a conversa pausada (humano) vira a raiz');
select extensions.is(
  (select conversation_id from public.crm_leads where id = 'c2600000-0000-4000-8000-000000000021'),
  'c2400000-0000-4000-8000-000000000022'::uuid,
  'a ficha do lead passa para a raiz, que não tinha ficha');
select extensions.is(
  (select moved_lead_id from private.eva_customer_conversation_merges
    where merged_conversation_id = 'c2400000-0000-4000-8000-000000000021'),
  'c2600000-0000-4000-8000-000000000021'::uuid,
  'o registro guarda o lead movido para desfazer');

-- ── 7. Só o servidor mexe na mesclagem ───────────────────────────────────────────────────
select set_config('request.jwt.claim.sub', 'c2000000-0000-4000-8000-000000000002', true);
select set_config('request.jwt.claims', '{"sub":"c2000000-0000-4000-8000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select extensions.throws_ok(
  $$update public.conversations set merged_into_conversation_id = null
     where id = 'c2400000-0000-4000-8000-000000000021'$$,
  '42501', 'Conversation merge columns are server-managed',
  'o navegador não desfaz nem cria mesclagem');
reset role;

select extensions.ok(
  not has_function_privilege('authenticated', 'public.resolve_inbound_route(uuid,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.resolve_inbound_route(uuid,text)', 'EXECUTE'),
  'o roteador continua fechado para anon e authenticated');
select extensions.ok(
  not has_function_privilege('authenticated', 'private.eva_customer_conversation_adopt(uuid,text,uuid,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'private.eva_customer_conversation_merge_20261021(uuid,boolean)', 'EXECUTE'),
  'mesclagem fechada para authenticated');
select extensions.ok(
  position('conversation.history.reset' in
    pg_get_functiondef('public.resolve_inbound_route(uuid,text)'::regprocedure)) > 0,
  'o roteador mantém o corte do reset de histórico');
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.throws_ok(
  $$insert into public.conversations(agent_id, device_id, empresa_id, contact_number, status, customer_key)
    values ('c2200000-0000-4000-8000-000000000001', 'c2300000-0000-4000-8000-00000000000a',
            'c2100000-0000-4000-8000-000000000001', '5541988880007', 'active', 'phone:5541988880001')$$,
  '23505', null, 'só existe uma raiz por cliente');

select * from extensions.finish();
rollback;
