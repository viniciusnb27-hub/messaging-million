-- 20261023130400_eva_agente_por_tipo_de_cliente: a EVA escolhe o agente pelo tipo de cliente.
-- Fixtures sintéticas, desfeitas no rollback; nenhum provedor, mensagem, cobrança ou fila real.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('c5000000-0000-4000-8000-0000000000c1', 'tipo-cliente-dono@example.invalid'),
  ('c5000000-0000-4000-8000-000000000002', 'tipo-cliente-vendedor@example.invalid'),
  ('c5000000-0000-4000-8000-000000000003', 'tipo-cliente-paciente@example.invalid');
insert into public.profiles(id, name, active) values
  ('c5000000-0000-4000-8000-0000000000c1', 'Dono', true),
  ('c5000000-0000-4000-8000-000000000002', 'Vendedor', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values
  ('c5000000-0000-4000-8000-0000000000c1', 'c_level'::public.app_role),
  ('c5000000-0000-4000-8000-000000000002', 'seller'::public.app_role);
delete from private.eva_c_level_owner;
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, 'c5000000-0000-4000-8000-0000000000c1', 'Synthetic customer type owner');
insert into public.crm_empresas(id, name, slug, active) values
  ('c5100000-0000-4000-8000-000000000001', 'Agente por tipo', 'agente-por-tipo', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('c5100000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000002', 'seller', true);
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('c5100000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-0000000000c1', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('c5200000-0000-4000-8000-0000000000a1', 'c5000000-0000-4000-8000-0000000000c1',
   'c5100000-0000-4000-8000-000000000001', 'SPIN venda', 'receptive', 'active'),
  ('c5200000-0000-4000-8000-0000000000a2', 'c5000000-0000-4000-8000-0000000000c1',
   'c5100000-0000-4000-8000-000000000001', 'Suporte', 'receptive', 'active'),
  ('c5200000-0000-4000-8000-0000000000a3', 'c5000000-0000-4000-8000-0000000000c1',
   'c5100000-0000-4000-8000-000000000001', 'Reconquista', 'receptive', 'active'),
  ('c5200000-0000-4000-8000-0000000000a4', 'c5000000-0000-4000-8000-0000000000c1',
   'c5100000-0000-4000-8000-000000000001', 'Campanha', 'prospecting', 'active');
insert into public.devices(id, user_id, name, instance_name, provider, status) values
  ('c5300000-0000-4000-8000-00000000000a', 'c5000000-0000-4000-8000-0000000000c1',
   'Chip 01', 'tipocliente-a', 'uazapi', 'connected');
insert into public.device_empresa_assignments(device_id, empresa_id) values
  ('c5300000-0000-4000-8000-00000000000a', 'c5100000-0000-4000-8000-000000000001');
insert into public.pipelines(id, name, owner_id, position, empresa_id) values
  ('c5700000-0000-4000-8000-000000000001', 'Funil', 'c5000000-0000-4000-8000-0000000000c1', 0,
   'c5100000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
  ('c5710000-0000-4000-8000-000000000001', 'c5700000-0000-4000-8000-000000000001', 'Novo', 0, '#64748b',
   'c5100000-0000-4000-8000-000000000001');

-- Fichas: cadastrado (portal), cliente ativo, ex-cliente. Telefone canônico ligado pelo gatilho.
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number) values
  ('c5600000-0000-4000-8000-000000000002', 'c5100000-0000-4000-8000-000000000001',
   'c5700000-0000-4000-8000-000000000001', 'c5710000-0000-4000-8000-000000000001', 'Cadastrado', '5541988880052'),
  ('c5600000-0000-4000-8000-000000000003', 'c5100000-0000-4000-8000-000000000001',
   'c5700000-0000-4000-8000-000000000001', 'c5710000-0000-4000-8000-000000000001', 'Cliente ativo', '5541988880053'),
  ('c5600000-0000-4000-8000-000000000004', 'c5100000-0000-4000-8000-000000000001',
   'c5700000-0000-4000-8000-000000000001', 'c5710000-0000-4000-8000-000000000001', 'Ex-cliente', '5541988880054');

set local session_replication_role = replica;
insert into public.eva_client_auth_links(empresa_id, client_id, user_id, status) values
  ('c5100000-0000-4000-8000-000000000001', 'c5600000-0000-4000-8000-000000000002',
   'c5000000-0000-4000-8000-000000000003', 'ACTIVE');
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, source_lead_id, legacy_source, legacy_id) values
  ('c5800000-0000-4000-8000-000000000003', 'c5100000-0000-4000-8000-000000000001', 'person', 'Cliente ativo',
   'c5600000-0000-4000-8000-000000000003', 'pgtap', 'tipo-0003'),
  ('c5800000-0000-4000-8000-000000000004', 'c5100000-0000-4000-8000-000000000001', 'person', 'Ex-cliente',
   'c5600000-0000-4000-8000-000000000004', 'pgtap', 'tipo-0004');
insert into public.eva_finance_contracts(empresa_id, customer_id, contract_number, status, gross_amount_cents, legacy_source, legacy_id) values
  ('c5100000-0000-4000-8000-000000000001', 'c5800000-0000-4000-8000-000000000003', 'TIPO-0003', 'active', 3990, 'pgtap', 'tipo-0003'),
  ('c5100000-0000-4000-8000-000000000001', 'c5800000-0000-4000-8000-000000000004', 'TIPO-0004', 'cancelled', 3990, 'pgtap', 'tipo-0004');
set local session_replication_role = origin;

create function pg_temp.route(p_phone text) returns text language sql as $$
  select coalesce(r.agent_id::text, '-') || '|' || r.route_reason
    from public.resolve_inbound_route('c5300000-0000-4000-8000-00000000000a', p_phone) r $$;

-- ── 1. Classificação ─────────────────────────────────────────────────────────────────────
select extensions.is(
  private.eva_customer_type_classify('c5100000-0000-4000-8000-000000000001', null)->>'customerType',
  'novo', 'sem ficha o cliente é novo');
select extensions.is(
  private.eva_customer_type_classify('c5100000-0000-4000-8000-000000000001',
    'c5600000-0000-4000-8000-000000000002')->>'customerType',
  'cadastrado', 'conta no portal sem contrato: cadastrado sem compra');
select extensions.is(
  private.eva_customer_type_classify('c5100000-0000-4000-8000-000000000001',
    'c5600000-0000-4000-8000-000000000003')->>'customerType',
  'cliente_ativo', 'contrato ativo: cliente ativo');
select extensions.is(
  private.eva_customer_type_classify('c5100000-0000-4000-8000-000000000001',
    'c5600000-0000-4000-8000-000000000004')->>'customerType',
  'ex_cliente', 'só contrato cancelado: ex-cliente');

-- ── 2. Flag desligada: nada muda ─────────────────────────────────────────────────────────
select extensions.is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.chips_agente_por_tipo'),
  false, 'a flag eva.chips_agente_por_tipo nasce desligada');
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(pg_temp.route('5541988880053'), '-|inactive_conversation_no_product_agent',
  'flag desligada: o roteador é o de antes');
reset role;
select extensions.is(
  (select count(*)::int from public.crm_lead_customer_types where empresa_id = 'c5100000-0000-4000-8000-000000000001'),
  0, 'flag desligada: nenhuma ficha é marcada');

-- ── 3. Flag ligada ───────────────────────────────────────────────────────────────────────
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('c5100000-0000-4000-8000-000000000001', 'eva.chips_agente_por_tipo', true);
insert into private.eva_customer_type_agents(empresa_id, customer_type, agent_id) values
  ('c5100000-0000-4000-8000-000000000001', 'novo', 'c5200000-0000-4000-8000-0000000000a1'),
  ('c5100000-0000-4000-8000-000000000001', 'cliente_ativo', 'c5200000-0000-4000-8000-0000000000a2');

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(pg_temp.route('5541988880051'),
  'c5200000-0000-4000-8000-0000000000a1|customer_type_agent', 'cliente novo vai para o SPIN de venda');
select extensions.is(pg_temp.route('5541988880053'),
  'c5200000-0000-4000-8000-0000000000a2|customer_type_agent', 'cliente ativo vai para o suporte');
select extensions.is(pg_temp.route('5541988880054'),
  '-|customer_type_without_agent', 'ex-cliente sem agente configurado fica sem agente (Inbox "Sem atendente")');
reset role;
select extensions.is(
  (select customer_type from public.crm_lead_customer_types where lead_id = 'c5600000-0000-4000-8000-000000000003'),
  'cliente_ativo', 'o tipo fica marcado na ficha do lead');

-- Sem agente para o tipo, usa o agente do roteador (parte 4).
insert into private.eva_chip_router_settings(empresa_id, default_agent_id)
values ('c5100000-0000-4000-8000-000000000001', 'c5200000-0000-4000-8000-0000000000a3');
set local role service_role;
select extensions.is(pg_temp.route('5541988880054'),
  'c5200000-0000-4000-8000-0000000000a3|customer_type_agent', 'ex-cliente vai para o agente do roteador');
reset role;

-- ── 4. Conversa aberta troca de agente quando o cliente muda de tipo ─────────────────────
insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status) values
  ('c5400000-0000-4000-8000-000000000003', 'c5200000-0000-4000-8000-0000000000a1',
   'c5300000-0000-4000-8000-00000000000a', 'c5100000-0000-4000-8000-000000000001', '5541988880053', 'active'),
  ('c5400000-0000-4000-8000-000000000005', 'c5200000-0000-4000-8000-0000000000a4',
   'c5300000-0000-4000-8000-00000000000a', 'c5100000-0000-4000-8000-000000000001', '5541988880055', 'active');
set local role service_role;
select extensions.is(pg_temp.route('5541988880053'),
  'c5200000-0000-4000-8000-0000000000a2|conversation', 'o cliente comprou: a conversa passa do SPIN para o suporte');
select extensions.is(pg_temp.route('5541988880055'),
  'c5200000-0000-4000-8000-0000000000a4|conversation', 'conversa de campanha continua com o agente da campanha');
reset role;
update public.conversations set status = 'transferred', agent_id = 'c5200000-0000-4000-8000-0000000000a1'
 where id = 'c5400000-0000-4000-8000-000000000003';
set local role service_role;
select extensions.is(pg_temp.route('5541988880053'),
  'c5200000-0000-4000-8000-0000000000a1|conversation', 'conversa com vendedor não troca de agente');
reset role;

-- ── 5. C-Level ───────────────────────────────────────────────────────────────────────────
select set_config('request.jwt.claim.sub', 'c5000000-0000-4000-8000-000000000002', true);
select set_config('request.jwt.claims', '{"sub":"c5000000-0000-4000-8000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select extensions.ok(
  (select count(*) from public.crm_lead_customer_types where empresa_id = 'c5100000-0000-4000-8000-000000000001') > 0,
  'quem é da empresa vê o tipo na ficha');
select extensions.throws_ok(
  $$insert into public.crm_lead_customer_types(lead_id, empresa_id, customer_type)
    values ('c5600000-0000-4000-8000-000000000002', 'c5100000-0000-4000-8000-000000000001', 'cliente_ativo')$$,
  '42501', null, 'o navegador não grava o tipo');
select extensions.throws_ok(
  $$select public.eva_customer_type_agents_configure('c5100000-0000-4000-8000-000000000001', '{"ex_cliente": null}', 'teste')$$,
  '42501', null, 'vendedor não configura o agente por tipo');
reset role;

select set_config('request.jwt.claim.sub', 'c5000000-0000-4000-8000-0000000000c1', true);
select set_config('request.jwt.claims', '{"sub":"c5000000-0000-4000-8000-0000000000c1","role":"authenticated"}', true);
set local role authenticated;
select extensions.throws_ok(
  $$select public.eva_customer_type_agents_configure('c5100000-0000-4000-8000-000000000001',
    '{"ex_cliente": "c5200000-0000-4000-8000-0000000000a4"}', 'Campanha não atende ex-cliente')$$,
  '22023', 'customer_type_agent_invalid', 'agente de prospecção não atende por tipo');
select extensions.is(
  public.eva_customer_type_agents_configure('c5100000-0000-4000-8000-000000000001',
    '{"ex_cliente": "c5200000-0000-4000-8000-0000000000a3", "novo": null}', 'Reconquista e sem venda')->'agents',
  '{"ex_cliente": "c5200000-0000-4000-8000-0000000000a3", "cliente_ativo": "c5200000-0000-4000-8000-0000000000a2"}'::jsonb,
  'o dono escolhe o agente de cada tipo e tira o do novo');
reset role;

select extensions.ok(
  exists (select 1 from pg_policy where polrelid = 'public.crm_lead_customer_types'::regclass
            and polname = 'eva_patient_auth_lock' and not polpermissive),
  'a ficha de tipo tem a trava independente da sessão do paciente');

select * from extensions.finish();
rollback;
