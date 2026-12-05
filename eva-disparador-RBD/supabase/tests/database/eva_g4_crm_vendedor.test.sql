-- 20261026190000..20261026190400 (frente G4, CRM e vendedor): VEN-04, VEN-05, VEN-08, GES-04,
-- GES-11 e GES-01. Sintético, tudo volta no rollback, nenhum envio nem efeito de provedor.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- Empresa A: vendedor C (responsável pelo lead), vendedor D (outro vendedor de A), supervisor S
-- (equipe com C e D) e o dono C-Level. Empresa B: vendedor B.
insert into auth.users(id, email) values
  ('1a400000-0000-4000-8000-00000000000c', 'g4-seller-c@example.invalid'),
  ('1a400000-0000-4000-8000-00000000000d', 'g4-seller-d@example.invalid'),
  ('1a400000-0000-4000-8000-00000000000e', 'g4-supervisor@example.invalid'),
  ('1a400000-0000-4000-8000-00000000000b', 'g4-seller-b@example.invalid'),
  ('1a400000-0000-4000-8000-0000000000c1', 'g4-owner@example.invalid');
insert into public.profiles(id, name, active) values
  ('1a400000-0000-4000-8000-00000000000c', 'Vendedora C', true),
  ('1a400000-0000-4000-8000-00000000000d', 'Vendedora D', true),
  ('1a400000-0000-4000-8000-00000000000e', 'Supervisor S', true),
  ('1a400000-0000-4000-8000-00000000000b', 'Vendedor B', true),
  ('1a400000-0000-4000-8000-0000000000c1', 'Dono', true)
on conflict (id) do update set active = true, name = excluded.name;
insert into public.user_roles(user_id, role) values
  ('1a400000-0000-4000-8000-00000000000c', 'seller'::public.app_role),
  ('1a400000-0000-4000-8000-00000000000d', 'seller'::public.app_role),
  ('1a400000-0000-4000-8000-00000000000e', 'supervisor'::public.app_role),
  ('1a400000-0000-4000-8000-00000000000b', 'seller'::public.app_role),
  ('1a400000-0000-4000-8000-0000000000c1', 'c_level'::public.app_role)
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, '1a400000-0000-4000-8000-0000000000c1', true, '1a400000-0000-4000-8000-0000000000c1', 'G4 fixture')
on conflict (singleton) do update set user_id = excluded.user_id, active = true,
  appointed_by = excluded.appointed_by, appointment_reason = excluded.appointment_reason;
insert into public.crm_empresas(id, name, slug, active) values
  ('2a400000-0000-4000-8000-00000000000a', 'G4 A', 'g4-a', true),
  ('2a400000-0000-4000-8000-00000000000b', 'G4 B', 'g4-b', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('2a400000-0000-4000-8000-00000000000a', '1a400000-0000-4000-8000-00000000000c', 'seller', true),
  ('2a400000-0000-4000-8000-00000000000a', '1a400000-0000-4000-8000-00000000000d', 'seller', true),
  ('2a400000-0000-4000-8000-00000000000a', '1a400000-0000-4000-8000-00000000000e', 'supervisor', true),
  ('2a400000-0000-4000-8000-00000000000b', '1a400000-0000-4000-8000-00000000000b', 'seller', true);

set local session_replication_role = replica;
-- Chip sem atribuição ativa a empresa nenhuma: ninguém além do dono passa em
-- private.user_can_access_device. É o caso do 403 (VEN-05).
insert into public.devices(id, user_id, name, instance_name, status) values
  ('9a400000-0000-4000-8000-000000000001', '1a400000-0000-4000-8000-0000000000c1', 'Chip G4', 'g4-chip', 'connected');
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('5a400000-0000-4000-8000-00000000000a', '1a400000-0000-4000-8000-0000000000c1', '2a400000-0000-4000-8000-00000000000a', 'Agente G4', 'prospecting', 'active');
insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status, agent_paused, paused_by) values
  -- passagem da IA para o vendedor: pausada pela IA, ninguém assumiu
  ('6a400000-0000-4000-8000-0000000000a1', '5a400000-0000-4000-8000-00000000000a', '9a400000-0000-4000-8000-000000000001', '2a400000-0000-4000-8000-00000000000a', '5541922220001', 'transferred', true, 'ai'),
  -- conversa da IA, ainda não pausada
  ('6a400000-0000-4000-8000-0000000000a2', '5a400000-0000-4000-8000-00000000000a', '9a400000-0000-4000-8000-000000000001', '2a400000-0000-4000-8000-00000000000a', '5541922220002', 'active', false, 'none');
insert into public.pipelines(id, name, owner_id, position, empresa_id) values
  ('7a400000-0000-4000-8000-00000000000a', 'Funil G4', '1a400000-0000-4000-8000-0000000000c1', 0, '2a400000-0000-4000-8000-00000000000a');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
  ('7b400000-0000-4000-8000-00000000000a', '7a400000-0000-4000-8000-00000000000a', 'Proposta enviada', 0, '#64748b', '2a400000-0000-4000-8000-00000000000a');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, assigned_seller_id, lifecycle_status, conversation_id, value, updated_at) values
  ('8a400000-0000-4000-8000-0000000000c1', '2a400000-0000-4000-8000-00000000000a', '7a400000-0000-4000-8000-00000000000a', '7b400000-0000-4000-8000-00000000000a', 'Lead ativo C', '1a400000-0000-4000-8000-00000000000c', 'active', '6a400000-0000-4000-8000-0000000000a1', 100, now() - interval '3 minutes'),
  ('8a400000-0000-4000-8000-0000000000c2', '2a400000-0000-4000-8000-00000000000a', '7a400000-0000-4000-8000-00000000000a', '7b400000-0000-4000-8000-00000000000a', 'Lead qualificado C', '1a400000-0000-4000-8000-00000000000c', 'qualified', '6a400000-0000-4000-8000-0000000000a2', 250, now() - interval '2 minutes'),
  ('8a400000-0000-4000-8000-0000000000c3', '2a400000-0000-4000-8000-00000000000a', '7a400000-0000-4000-8000-00000000000a', '7b400000-0000-4000-8000-00000000000a', 'Lead convertido C', '1a400000-0000-4000-8000-00000000000c', 'converted', null, 500, now()),
  ('8a400000-0000-4000-8000-0000000000c4', '2a400000-0000-4000-8000-00000000000a', '7a400000-0000-4000-8000-00000000000a', '7b400000-0000-4000-8000-00000000000a', 'Lead perdido C', '1a400000-0000-4000-8000-00000000000c', 'lost', null, 900, now());
insert into public.commercial_teams(id, empresa_id, name, supervisor_user_id, active) values
  ('3a400000-0000-4000-8000-00000000000a', '2a400000-0000-4000-8000-00000000000a', 'Equipe G4', '1a400000-0000-4000-8000-00000000000e', true);
insert into public.commercial_team_members(team_id, seller_user_id, active) values
  ('3a400000-0000-4000-8000-00000000000a', '1a400000-0000-4000-8000-00000000000c', true),
  ('3a400000-0000-4000-8000-00000000000a', '1a400000-0000-4000-8000-00000000000d', true);
-- Meta mensal real só da vendedora C (R$ 1.000,00); D fica sem meta.
insert into private.eva_revenda_seller_goals(empresa_id, business_unit_id, seller_user_id, period_month, target_cents, command_id, set_by) values
  ('2a400000-0000-4000-8000-00000000000a', '4a400000-0000-4000-8000-00000000000a', '1a400000-0000-4000-8000-00000000000c',
   date_trunc('month', current_date)::date, 100000, '4b400000-0000-4000-8000-00000000000a', '1a400000-0000-4000-8000-0000000000c1');
set local session_replication_role = origin;

create function pg_temp.g4_as(p_user uuid) returns void language sql as $$
  select set_config('request.jwt.claim.sub', p_user::text, true),
         set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
$$;

-- ── VEN-04 / GES-11: o lead qualificado continua no Meu Dia ─────────────────────────────
select pg_temp.g4_as('1a400000-0000-4000-8000-00000000000c');
select extensions.is(
  (public.eva_seller_action_queue('2a400000-0000-4000-8000-00000000000a', 50)->'counts'->>'assignedOpen')::integer,
  2, 'Meu Dia: a fila do vendedor conta o lead ativo e o qualificado');
select extensions.ok(
  exists (select 1 from jsonb_array_elements(
            public.eva_seller_action_queue('2a400000-0000-4000-8000-00000000000a', 50)->'items') item
          where item::text like '%8a400000-0000-4000-8000-0000000000c2%'),
  'Meu Dia: o lead qualificado aparece na lista');
select extensions.is(
  (public.eva_seller_workspace_summary('2a400000-0000-4000-8000-00000000000a')->'queue'->>'assignedOpen')::integer,
  2, 'resumo do vendedor: oportunidades abertas incluem a qualificada');
select extensions.is(
  (public.eva_seller_workspace_summary('2a400000-0000-4000-8000-00000000000a')->'pipeline'->>'openValue')::numeric,
  350::numeric, 'resumo do vendedor: valor do funil soma ativo e qualificado, sem convertido e perdido');
select extensions.lives_ok(
  $$select public.eva_seller_stage_options('2a400000-0000-4000-8000-00000000000a', '8a400000-0000-4000-8000-0000000000c2')$$,
  'o vendedor ainda abre as etapas do lead qualificado');
select extensions.throws_ok(
  $$select public.eva_seller_stage_options('2a400000-0000-4000-8000-00000000000a', '8a400000-0000-4000-8000-0000000000c3')$$,
  '42501', 'Lead nao encontrado ou fora da sua carteira ativa',
  'lead convertido continua fora do trabalho do vendedor');

-- ── GES-04: a supervisão usa a meta real ────────────────────────────────────────────────
select pg_temp.g4_as('1a400000-0000-4000-8000-00000000000e');
select extensions.is(
  (public.eva_supervisor_commercial_summary('2a400000-0000-4000-8000-00000000000a')->>'targetCents')::bigint,
  100000::bigint, 'meta da equipe = soma das metas mensais gravadas');
select extensions.is(
  (public.eva_supervisor_commercial_summary('2a400000-0000-4000-8000-00000000000a')->>'actualCents')::bigint,
  50000::bigint, 'produção = convertidos do mês');
select extensions.is(
  (public.eva_supervisor_commercial_summary('2a400000-0000-4000-8000-00000000000a')->>'attainmentPercent')::numeric,
  50.00::numeric, 'atingimento deixa de ser 0 fixo');
select extensions.is(
  (select (s->>'openLeads')::integer from jsonb_array_elements(
     public.eva_supervisor_commercial_summary('2a400000-0000-4000-8000-00000000000a')->'sellers') s
   where s->>'userId' = '1a400000-0000-4000-8000-00000000000c'),
  2, 'GES-11: oportunidades abertas da vendedora incluem a qualificada');
select extensions.ok(
  (select s->'targetCents' = 'null'::jsonb and s->'attainmentPercent' = 'null'::jsonb
   from jsonb_array_elements(
     public.eva_supervisor_commercial_summary('2a400000-0000-4000-8000-00000000000a')->'sellers') s
   where s->>'userId' = '1a400000-0000-4000-8000-00000000000d'),
  'vendedora sem meta gravada fica sem meta (null), não 0%');
select pg_temp.g4_as('1a400000-0000-4000-8000-00000000000c');
select extensions.throws_ok(
  $$select public.eva_supervisor_commercial_summary('2a400000-0000-4000-8000-00000000000a')$$,
  '42501', 'Sem acesso supervisor', 'vendedor continua sem acesso ao resumo da supervisão');

-- ── VEN-05: o vendedor responsável pelo lead responde a conversa passada pela IA ────────
set local role authenticated;
select pg_temp.g4_as('1a400000-0000-4000-8000-00000000000c');
select extensions.is(
  public.eva_conversation_human_send_allowed('6a400000-0000-4000-8000-0000000000a1'),
  true, 'vendedor do lead envia na conversa pausada pela IA, sem acesso ao chip');
select extensions.is(
  public.eva_conversation_human_send_allowed('6a400000-0000-4000-8000-0000000000a2'),
  false, 'conversa ainda com a IA (não pausada) continua sem envio humano');
select pg_temp.g4_as('1a400000-0000-4000-8000-00000000000d');
select extensions.is(
  public.eva_conversation_human_send_allowed('6a400000-0000-4000-8000-0000000000a1'),
  false, 'outro vendedor da mesma empresa não envia no lead que não é dele');
select extensions.throws_ok(
  $$select public.eva_conversation_takeover('6a400000-0000-4000-8000-0000000000a1', 'CONVERSATION_TAKEOVER', null, 'g4-takeover-d-0001')$$,
  '42501', 'Conversation is not authorized for this actor',
  'outro vendedor da mesma empresa não assume o lead que não é dele');
select pg_temp.g4_as('1a400000-0000-4000-8000-00000000000b');
select extensions.is(
  public.eva_conversation_human_send_allowed('6a400000-0000-4000-8000-0000000000a1'),
  false, 'vendedor de outra empresa não envia');
select pg_temp.g4_as('1a400000-0000-4000-8000-00000000000c');
select extensions.lives_ok(
  $$select public.eva_conversation_takeover('6a400000-0000-4000-8000-0000000000a2', 'CONVERSATION_TAKEOVER', null, 'g4-takeover-c-0002')$$,
  'vendedor do lead assume a conversa');
select extensions.is(
  public.eva_conversation_human_send_allowed('6a400000-0000-4000-8000-0000000000a2'),
  true, 'depois de assumir, o vendedor do lead envia');
select extensions.lives_ok(
  $$select public.eva_conversation_return_to_ai('6a400000-0000-4000-8000-0000000000a2', 'Cliente vai pensar', 'FOLLOW_UP', 'EVA retoma amanhã', null, 'g4-return-c-0002')$$,
  'e devolve à EVA');
-- Outra pessoa (o dono) assumiu a conversa a1: o vendedor do lead não envia por cima dela.
reset role;
set local session_replication_role = replica;
insert into public.eva_conversation_control_receipts(empresa_id, conversation_id, human_owner_id, control_mode, reason_code, idempotency_key)
values ('2a400000-0000-4000-8000-00000000000a', '6a400000-0000-4000-8000-0000000000a1', '1a400000-0000-4000-8000-0000000000c1', 'HUMAN', 'CONVERSATION_TAKEOVER', 'g4-takeover-owner-01');
update public.conversations set paused_by = 'human' where id = '6a400000-0000-4000-8000-0000000000a1';
set local session_replication_role = origin;
set local role authenticated;
select pg_temp.g4_as('1a400000-0000-4000-8000-00000000000c');
select extensions.is(
  public.eva_conversation_human_send_allowed('6a400000-0000-4000-8000-0000000000a1'),
  false, 'com outra pessoa no controle, o vendedor do lead não envia por cima');

-- ── GES-01: gestão de usuários por empresa ──────────────────────────────────────────────
select pg_temp.g4_as('1a400000-0000-4000-8000-0000000000c1');
select extensions.is(
  public.eva_company_users_manage_allowed('2a400000-0000-4000-8000-00000000000a'),
  true, 'Diretoria (dono, org.manage) gerencia os usuários da empresa');
select pg_temp.g4_as('1a400000-0000-4000-8000-00000000000c');
select extensions.is(
  public.eva_company_users_manage_allowed('2a400000-0000-4000-8000-00000000000a'),
  false, 'vendedor não gerencia usuários');
select pg_temp.g4_as('1a400000-0000-4000-8000-00000000000e');
select extensions.is(
  public.eva_company_users_manage_allowed('2a400000-0000-4000-8000-00000000000b'),
  false, 'supervisor de A não gerencia usuários de B');
reset role;
select extensions.ok(
  not has_function_privilege('anon', 'public.eva_company_users_manage_allowed(uuid)', 'EXECUTE'),
  'anon não executa a trava de gestão de usuários');
select extensions.ok(
  (select prosecdef and proconfig @> array['search_path=""']
   from pg_proc where oid = 'public.eva_company_users_manage_allowed(uuid)'::regprocedure),
  'a trava é DEFINER com search_path vazio (authenticated não tem USAGE em private)');
select extensions.ok(
  not has_function_privilege('authenticated', 'private.eva_conversation_lead_seller(uuid,uuid,uuid)', 'EXECUTE'),
  'o helper do vendedor do lead não é executável pelo navegador');

-- ── VEN-08: índice da carteira paginada ─────────────────────────────────────────────────
select extensions.has_index('public', 'crm_leads', 'crm_leads_empresa_updated_id_idx',
  'índice da carteira (empresa_id, updated_at desc, id desc)');
select extensions.has_index('public', 'crm_leads', 'crm_leads_empresa_assignee_idx',
  'o vendedor lê a própria carteira pelo índice que já existe');

select * from extensions.finish();
rollback;
