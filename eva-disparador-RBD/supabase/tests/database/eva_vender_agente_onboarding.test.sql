-- Eva Vende, frente J (20261111300000): agente de auditoria de venda e onboarding.
-- Duas franquias sintéticas, tudo revertido no fim (rollback). Nenhum provedor, mensagem ou cobrança.
-- Depende da migration da E3 (20261111250000): private.eva_sale_audits.
begin;

create extension if not exists pgtap with schema extensions;
select plan(58);

-- 01 Diretoria · 02 supervisor A · 03 supervisor B · 04 vendedor A · 05 vendedor B · 06 vendedor A2
insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
)
select ('f1300000-0000-0000-0000-00000000000' || n)::uuid, '00000000-0000-0000-0000-000000000000',
  'authenticated', 'authenticated', 'j-user-' || n || '@example.test', 'not-used', now(),
  '{"provider":"email"}', '{}'::jsonb, now(), now()
from generate_series(1, 6) n
on conflict (id) do nothing;

insert into public.profiles (id, name, email, active)
select ('f1300000-0000-0000-0000-00000000000' || n)::uuid,
  (array['Diretoria','Sup A','Sup B','Vend A','Vend B','Vend A2'])[n],
  'j-user-' || n || '@example.test', true
from generate_series(1, 6) n
on conflict (id) do update set name = excluded.name, email = excluded.email, active = true;

insert into public.crm_empresas (id, name, slug, active)
values ('f1300000-0000-0000-0000-000000000010', 'J Auditoria', 'j-auditoria', true)
on conflict (id) do update set active = true;

insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active)
select 'f1300000-0000-0000-0000-000000000010', ('f1300000-0000-0000-0000-00000000000' || n)::uuid,
  case when n = 1 then 'admin' else 'operator' end, '{}'::jsonb, true
from generate_series(1, 6) n
on conflict (empresa_id, user_id) do update set active = true;

insert into public.user_roles (user_id, role) values
  ('f1300000-0000-0000-0000-000000000001', 'c_level'),
  ('f1300000-0000-0000-0000-000000000002', 'franchise_manager'),
  ('f1300000-0000-0000-0000-000000000003', 'franchise_manager'),
  ('f1300000-0000-0000-0000-000000000004', 'seller'),
  ('f1300000-0000-0000-0000-000000000005', 'seller'),
  ('f1300000-0000-0000-0000-000000000006', 'seller')
on conflict do nothing;

insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'f1300000-0000-0000-0000-000000000001', true, 'f1300000-0000-0000-0000-000000000001', 'J pgTAP owner')
on conflict (singleton) do update set user_id = excluded.user_id, active = true,
  appointed_by = excluded.appointed_by, appointment_reason = excluded.appointment_reason,
  revoked_at = null, revoked_by = null, revocation_reason = null;

insert into public.pipelines(id, name, owner_id, position, empresa_id)
values ('f1300000-0000-0000-0000-000000000301', 'J pipeline', 'f1300000-0000-0000-0000-000000000001', 0,
  'f1300000-0000-0000-0000-000000000010');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id)
values ('f1300000-0000-0000-0000-000000000302', 'f1300000-0000-0000-0000-000000000301', 'Novo', 0, 'slate',
  'f1300000-0000-0000-0000-000000000010');
insert into public.pipeline_sellers(pipeline_id, seller_id, position, empresa_id)
select 'f1300000-0000-0000-0000-000000000301', ('f1300000-0000-0000-0000-00000000000' || n)::uuid, n,
  'f1300000-0000-0000-0000-000000000010'
from unnest(array[4, 5, 6]) n;

-- Duas franquias criadas pela Diretoria, cada uma com seus vendedores.
select set_config('request.jwt.claims', '{"sub":"f1300000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select set_config('fj.a', (public.eva_revenda_create('f1300000-0000-0000-0000-000000000010', 'Franquia A', 'FJ-A',
  'f1300000-0000-0000-0000-000000000002', 'j franquia A', 'fj-create-a-01')->>'businessUnitId'), true);
select set_config('fj.b', (public.eva_revenda_create('f1300000-0000-0000-0000-000000000010', 'Franquia B', 'FJ-B',
  'f1300000-0000-0000-0000-000000000003', 'j franquia B', 'fj-create-b-01')->>'businessUnitId'), true);
select public.eva_revenda_team_member_set('f1300000-0000-0000-0000-000000000010', current_setting('fj.a')::uuid,
  'f1300000-0000-0000-0000-000000000004', true, 'CLT', 'vendedor A entra', 'fj-team-a-04');
select public.eva_revenda_team_member_set('f1300000-0000-0000-0000-000000000010', current_setting('fj.a')::uuid,
  'f1300000-0000-0000-0000-000000000006', true, 'MEI', 'vendedor A2 entra', 'fj-team-a-06');
select public.eva_revenda_team_member_set('f1300000-0000-0000-0000-000000000010', current_setting('fj.b')::uuid,
  'f1300000-0000-0000-0000-000000000005', true, 'MEI', 'vendedor B entra', 'fj-team-b-05');
reset role;

select set_config('fj.qa', (select q.id::text from public.crm_lead_intake_queues q
  where q.commercial_team_id = (select source_commercial_team_id from private.eva_business_units
    where id = current_setting('fj.a')::uuid) and q.active limit 1), true);
select set_config('fj.qb', (select q.id::text from public.crm_lead_intake_queues q
  where q.commercial_team_id = (select source_commercial_team_id from private.eva_business_units
    where id = current_setting('fj.b')::uuid) and q.active limit 1), true);
select set_config('request.jwt.claims', '{}', true);

-- Lead A (vendedor A), Lead B (vendedor B), Lead A2 (vendedor A2, mesma franquia de A), Lead WA.
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number, lifecycle_status,
  assigned_seller_id, claimed_from_queue_id, claimed_at)
values
  ('f1300000-0000-0000-0000-000000000401', 'f1300000-0000-0000-0000-000000000010', 'f1300000-0000-0000-0000-000000000301',
   'f1300000-0000-0000-0000-000000000302', 'Lead A', '5541988880061', 'active', 'f1300000-0000-0000-0000-000000000004',
   current_setting('fj.qa')::uuid, now()),
  ('f1300000-0000-0000-0000-000000000402', 'f1300000-0000-0000-0000-000000000010', 'f1300000-0000-0000-0000-000000000301',
   'f1300000-0000-0000-0000-000000000302', 'Lead B', '5541988880062', 'active', 'f1300000-0000-0000-0000-000000000005',
   current_setting('fj.qb')::uuid, now()),
  ('f1300000-0000-0000-0000-000000000403', 'f1300000-0000-0000-0000-000000000010', 'f1300000-0000-0000-0000-000000000301',
   'f1300000-0000-0000-0000-000000000302', 'Lead A2', '5541988880063', 'active', 'f1300000-0000-0000-0000-000000000006',
   current_setting('fj.qa')::uuid, now()),
  ('f1300000-0000-0000-0000-000000000404', 'f1300000-0000-0000-0000-000000000010', 'f1300000-0000-0000-0000-000000000301',
   'f1300000-0000-0000-0000-000000000302', 'Lead WA', '5541988880064', 'active', 'f1300000-0000-0000-0000-000000000004',
   current_setting('fj.qa')::uuid, now());

-- Confirmações da E3 (FKs desligadas só para o insert; a E3 testa as dela).
set local session_replication_role = replica;
insert into private.eva_sale_audits
  (id, empresa_id, lead_id, proposal_id, link_id, origin, actor_id, destination_hash, status, outbox_id, reserved_at)
select ('f1300000-0000-0000-0000-00000000050' || n)::uuid, 'f1300000-0000-0000-0000-000000000010',
  ('f1300000-0000-0000-0000-00000000040' || n)::uuid, gen_random_uuid(), gen_random_uuid(), 'manual',
  (array['f1300000-0000-0000-0000-000000000004','f1300000-0000-0000-0000-000000000005','f1300000-0000-0000-0000-000000000006','f1300000-0000-0000-0000-000000000004'])[n]::uuid,
  repeat(n::text, 64), 'reserved', gen_random_uuid(),
  now() - (array[interval '2 hours', interval '30 hours', interval '1 hour', interval '3 hours'])[n]
from generate_series(1, 4) n;
set local session_replication_role = origin;

-- Agente de vendas, mapeado para "novo" (escolha de agente por tipo de cliente, já existente).
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('f1300000-0000-0000-0000-0000000000a1', 'f1300000-0000-0000-0000-000000000001',
   'f1300000-0000-0000-0000-000000000010', 'SPIN venda', 'receptive', 'active');
insert into private.eva_customer_type_agents(empresa_id, customer_type, agent_id)
values ('f1300000-0000-0000-0000-000000000010', 'novo', 'f1300000-0000-0000-0000-0000000000a1');
insert into public.devices(id, user_id, name, instance_name, provider, status) values
  ('f1300000-0000-0000-0000-00000000000d', 'f1300000-0000-0000-0000-000000000001', 'Chip J', 'j-onboarding', 'uazapi', 'connected');
insert into public.device_empresa_assignments(device_id, empresa_id)
values ('f1300000-0000-0000-0000-00000000000d', 'f1300000-0000-0000-0000-000000000010');
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f1300000-0000-0000-0000-000000000010', 'eva.chips_agente_por_tipo', true);

create function pg_temp.route(p_phone text) returns text language sql as $$
  select coalesce(r.agent_id::text, '-') || '|' || r.route_reason
    from public.resolve_inbound_route('f1300000-0000-0000-0000-00000000000d', p_phone) r $$;

-- ── 1. Flag, parâmetros, grants ──────────────────────────────────────────────────────────
select is((select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.vender_agente_onboarding'),
  false, 'a flag nasce desligada');
select is((select config ->> 'no_reply_hours' from private.eva_feature_flag_defaults
  where flag_key = 'eva.vender_agente_onboarding'), '24', 'padrão da flag: 24 horas sem resposta');
select is((select config ->> 'notify_supervisor' from private.eva_feature_flag_defaults
  where flag_key = 'eva.vender_agente_onboarding'), 'true', 'padrão da flag: avisa o supervisor');
select ok(not has_function_privilege('anon', 'public.eva_vender_onboarding_status(uuid,uuid)', 'execute'),
  'anon não lê o estado da auditoria');
select ok(not has_function_privilege('anon', 'public.eva_vender_onboarding_event_record(uuid,uuid,text,jsonb)', 'execute')
  and not has_function_privilege('authenticated', 'public.eva_vender_onboarding_event_record(uuid,uuid,text,jsonb)', 'execute'),
  'só o service_role grava os desfechos');
select ok(has_function_privilege('service_role', 'public.eva_vender_onboarding_event_record(uuid,uuid,text,jsonb)', 'execute'),
  'o service_role grava os desfechos');

-- ── 2. O agente (inativo, com marcador de prompt, criado pela fábrica de cada empresa) ─────
select set_config('fj.agent', public.eva_vender_onboarding_agent_ensure(
  'f1300000-0000-0000-0000-000000000010', 'f1300000-0000-0000-0000-000000000001')::text, true);
select is((select status::text || '|' || type::text from public.agents where id = current_setting('fj.agent')::uuid),
  'inactive|receptive', 'o agente nasce inativo e receptivo');
select ok((select prompt_compiled like '%# Eva: auditoria de venda e boas-vindas%'
    and prompt_compiled not like '%PROMPT_J_PENDENTE%' from public.agents where id = current_setting('fj.agent')::uuid),
  'o agente nasce com o prompt final do roteiro (sem o marcador pendente)');
select is(public.eva_vender_onboarding_agent_ensure('f1300000-0000-0000-0000-000000000010',
  'f1300000-0000-0000-0000-000000000001'), current_setting('fj.agent')::uuid,
  'criar de novo devolve o mesmo agente (uma empresa, um agente J)');
update public.agents set status = 'active' where id = current_setting('fj.agent')::uuid;

-- ── 3. Roteamento: flag OFF não muda o agente ─────────────────────────────────────────────
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select is(pg_temp.route('5541988880061'), 'f1300000-0000-0000-0000-0000000000a1|customer_type_agent',
  'flag desligada: o cliente da venda continua com o agente de vendas');
reset role;

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f1300000-0000-0000-0000-000000000010', 'eva.vender_agente_onboarding', true);

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select is(pg_temp.route('5541988880061'), current_setting('fj.agent') || '|customer_type_agent',
  'flag ligada: o cliente que recebeu a confirmação fala com o agente J');
select is(pg_temp.route('5541988880099'), 'f1300000-0000-0000-0000-0000000000a1|customer_type_agent',
  'flag ligada: cliente sem auditoria continua com o agente de vendas');
reset role;

-- ── 4. Gatilho da auditoria (funções da E3 trocadas por duas de teste, dentro da transação) ─
create table public.zz_j_audit_log(lead_id uuid, proposal_id uuid, actor_id uuid);
-- Auditoria só do PAP (20261113600000): a origem de teste (manual) entra na lista da empresa.
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled, config)
values ('f1300000-0000-0000-0000-000000000010', 'eva.vender_primeiro_contato', false, '{"audit_origins":["seller_portal","field_sale","manual","other"]}'::jsonb);
drop function if exists private.eva_sale_origin(uuid, uuid);
drop function if exists private.eva_sale_audit_enqueue(uuid, uuid, uuid, uuid);
create function private.eva_sale_origin(p_empresa_id uuid, p_lead_id uuid)
returns text language sql stable as $$
  select case when (select contact_name from public.crm_leads where id = p_lead_id) = 'Lead WA'
    then 'whatsapp_eva' else 'manual' end $$;
create function private.eva_sale_audit_enqueue(p_empresa_id uuid, p_lead_id uuid,
  p_proposal_id uuid default null, p_actor_id uuid default null)
returns jsonb language plpgsql as $$
begin
  insert into public.zz_j_audit_log values (p_lead_id, p_proposal_id, p_actor_id);
  return jsonb_build_object('status', 'queued');
end $$;

select is((select count(*)::int from pg_trigger where tgname like 'eva_vender_sale_audit_%' and not tgisinternal),
  4, 'quatro gatilhos: proposta do vendedor, proposta de produto, link de venda do MobiPedidos e venda manual');
select is((select count(*)::int from pg_trigger where (tgname like 'eva_vender_accept_%' or tgname like 'eva_vender_optout_%')
  and not tgisinternal), 4, 'gatilhos de aceite (2) e de opt-out (2)');
select is((select string_agg(private.eva_vender_audit_reply_branch(x.t), ',' order by x.o) from unnest(array[
  'Sim, confirmo', 'Não reconheço essa compra', 'quanto custa?', 'quero trocar de plano', 'SAIR', 'não confirmo'])
  with ordinality as x(t, o)), 'confirmed,not_recognized,price_question,plan_change,opt_out,denied',
  'ramos da resposta seguem detectReplyBranch');

-- Proposta de teste (SENT, aberta): o gatilho da auditoria dispara no insert.
create function pg_temp.prop(p_id uuid, p_lead uuid, p_status text) returns void language sql as $$
  insert into private.eva_sales_proposals(id, empresa_id, lead_id, seller_user_id, customer_kind, plan_code, lives,
    unit_amount_cents, monthly_amount_cents, price_tier, holder_cpf_digits, status, valid_until, sent_at)
  values (p_id, 'f1300000-0000-0000-0000-000000000010', p_lead, 'f1300000-0000-0000-0000-000000000004',
    'PERSON', 'INDIVIDUAL', 1, 4990, 4990, '{}'::jsonb, ('1000000' || right(p_id::text, 4)), p_status, current_date + 5, now()) $$;

-- a) on_sent (padrão): a proposta que vira SENT dispara com o id EXATO dela.
select pg_temp.prop('f1300000-0000-0000-0000-000000000801', 'f1300000-0000-0000-0000-000000000401', 'SENT');
select is((select proposal_id from public.zz_j_audit_log where lead_id = 'f1300000-0000-0000-0000-000000000401'),
  'f1300000-0000-0000-0000-000000000801'::uuid, 'on_sent: o gatilho passa o id exato da proposta que disparou');
update private.eva_sales_proposals set updated_at = now() where id = 'f1300000-0000-0000-0000-000000000801';
select is((select count(*)::int from public.zz_j_audit_log where lead_id = 'f1300000-0000-0000-0000-000000000401'),
  1, 'a mesma proposta dispara uma vez só');
select pg_temp.prop('f1300000-0000-0000-0000-000000000802', 'f1300000-0000-0000-0000-000000000404', 'SENT');
select is((select count(*)::int from public.zz_j_audit_log where lead_id = 'f1300000-0000-0000-0000-000000000404'),
  0, 'venda nascida no WhatsApp da Eva não dispara');
update private.eva_feature_flag_overrides set enabled = false
 where empresa_id = 'f1300000-0000-0000-0000-000000000010' and flag_key = 'eva.vender_agente_onboarding';
select pg_temp.prop('f1300000-0000-0000-0000-000000000803', 'f1300000-0000-0000-0000-000000000403', 'SENT');
select is((select count(*)::int from public.zz_j_audit_log where lead_id = 'f1300000-0000-0000-0000-000000000403'),
  0, 'flag desligada: nenhuma venda dispara');
update private.eva_feature_flag_overrides set enabled = true
 where empresa_id = 'f1300000-0000-0000-0000-000000000010' and flag_key = 'eva.vender_agente_onboarding';

-- b) proposta de produto (MobiPedidos/FreeMobi): não enfileira, registra o evento no ledger.
alter table private.eva_product_proposals enable always trigger eva_vender_sale_audit_product_proposals;
set local session_replication_role = replica;
insert into private.eva_product_proposals(id, empresa_id, product_id, product_plan_id, customer_id, source_lead_id, status, valid_until)
values ('f1300000-0000-0000-0000-000000000901', 'f1300000-0000-0000-0000-000000000010', gen_random_uuid(),
  gen_random_uuid(), gen_random_uuid(), 'f1300000-0000-0000-0000-000000000403', 'SENT', current_date + 5);
set local session_replication_role = origin;
select is((select count(*)::int from public.zz_j_audit_log where lead_id = 'f1300000-0000-0000-0000-000000000403'),
  0, 'proposta de produto (MobiPedidos/FreeMobi) não chama a enqueue');
select is((select count(*)::int from public.eva_event_ledger
  where aggregate_id = 'f1300000-0000-0000-0000-000000000901' and event_type = 'sale_audit.skipped_unsupported_product'),
  1, 'proposta de produto registra sale_audit.skipped_unsupported_product');

-- c) venda manual: só segue com UMA proposta aberta do lead; sem ela, recusa sem enfileirar.
insert into public.crm_manual_sales(id, empresa_id, seller_id, lead_id, customer_name, product_name, gross_amount)
values ('f1300000-0000-0000-0000-000000000601', 'f1300000-0000-0000-0000-000000000010',
  'f1300000-0000-0000-0000-000000000005', 'f1300000-0000-0000-0000-000000000402', 'Cliente B', 'MobiMedical', 89.90);
select is((select (select count(*) from public.zz_j_audit_log where lead_id = 'f1300000-0000-0000-0000-000000000402')::text
  || '|' || (select count(*) from public.eva_event_ledger
      where aggregate_id = 'f1300000-0000-0000-0000-000000000601' and event_type = 'sale_audit.skipped_no_exact_proposal')::text),
  '0|1', 'venda manual sem proposta exata: recusa sem enfileirar e registra o motivo');
insert into public.crm_manual_sales(id, empresa_id, seller_id, lead_id, customer_name, product_name, gross_amount)
values ('f1300000-0000-0000-0000-000000000602', 'f1300000-0000-0000-0000-000000000010',
  'f1300000-0000-0000-0000-000000000004', 'f1300000-0000-0000-0000-000000000401', 'Cliente A', 'MobiMedical', 89.90);
select is((select count(*)::int from public.zz_j_audit_log
  where lead_id = 'f1300000-0000-0000-0000-000000000401' and proposal_id = 'f1300000-0000-0000-0000-000000000801'),
  2, 'venda manual com a única proposta aberta do lead passa o id exato dela');

-- d) on_sale_created: SENT não dispara; ACCEPTED dispara com o id exato.
update private.eva_feature_flag_overrides set config = '{"audit_trigger": "on_sale_created"}'::jsonb
 where empresa_id = 'f1300000-0000-0000-0000-000000000010' and flag_key = 'eva.vender_agente_onboarding';
select pg_temp.prop('f1300000-0000-0000-0000-000000000804', 'f1300000-0000-0000-0000-000000000402', 'SENT');
select is((select count(*)::int from public.zz_j_audit_log where lead_id = 'f1300000-0000-0000-0000-000000000402'),
  0, 'on_sale_created: a proposta SENT não dispara');
alter table private.eva_sales_proposals enable always trigger eva_vender_sale_audit_sales_proposals;
set local session_replication_role = replica;
update private.eva_sales_proposals set status = 'ACCEPTED', contract_id = gen_random_uuid(), accepted_at = now()
 where id = 'f1300000-0000-0000-0000-000000000804';
set local session_replication_role = origin;
select is((select proposal_id from public.zz_j_audit_log where lead_id = 'f1300000-0000-0000-0000-000000000402'),
  'f1300000-0000-0000-0000-000000000804'::uuid, 'on_sale_created: a proposta ACCEPTED dispara com o id exato');
update private.eva_feature_flag_overrides set config = '{}'::jsonb
 where empresa_id = 'f1300000-0000-0000-0000-000000000010' and flag_key = 'eva.vender_agente_onboarding';

-- ── 5. Read model: estados, prazo por empresa e "sem resposta" calculado na leitura ────────
select is(private.eva_vender_onboarding_params('f1300000-0000-0000-0000-000000000010')::text, '(24,t,on_sent)',
  'sem override da empresa: 24 horas e avisa o supervisor');

select set_config('request.jwt.claims', '{"sub":"f1300000-0000-0000-0000-000000000004","role":"authenticated"}', true);
set local role authenticated;
select is(public.eva_vender_onboarding_status('f1300000-0000-0000-0000-000000000010',
  'f1300000-0000-0000-0000-000000000401')->>'state', 'waiting_confirmation',
  'o vendedor dono vê "aguardando confirmação" dentro do prazo');
select throws_ok($$select public.eva_vender_onboarding_status('f1300000-0000-0000-0000-000000000010',
  'f1300000-0000-0000-0000-000000000402')$$, '42501', 'onboarding_sem_acesso',
  'o vendedor A não vê o lead do vendedor B');
reset role;

select set_config('request.jwt.claims', '{"sub":"f1300000-0000-0000-0000-000000000006","role":"authenticated"}', true);
set local role authenticated;
select throws_ok($$select public.eva_vender_onboarding_status('f1300000-0000-0000-0000-000000000010',
  'f1300000-0000-0000-0000-000000000401')$$, '42501', 'onboarding_sem_acesso',
  'o vendedor A2 não vê o lead do colega da mesma franquia');
reset role;

select set_config('request.jwt.claims', '{"sub":"f1300000-0000-0000-0000-000000000005","role":"authenticated"}', true);
set local role authenticated;
select is(public.eva_vender_onboarding_status('f1300000-0000-0000-0000-000000000010',
  'f1300000-0000-0000-0000-000000000402')->>'state', 'no_reply',
  'passou de 24 horas sem resposta: "sem resposta" calculado na leitura');
reset role;
select is((select count(*)::int from public.eva_event_ledger where aggregate_id = 'f1300000-0000-0000-0000-000000000502'),
  0, 'o "sem resposta" calculado não grava evento');

-- Prazo da empresa (override no config da flag) e padrão quando o valor está ausente.
update private.eva_feature_flag_overrides set config = '{"no_reply_hours": 48, "notify_supervisor": false}'::jsonb
 where empresa_id = 'f1300000-0000-0000-0000-000000000010' and flag_key = 'eva.vender_agente_onboarding';
select is(private.eva_vender_onboarding_params('f1300000-0000-0000-0000-000000000010')::text, '(48,f,on_sent)',
  'o prazo e o aviso ao supervisor vêm do parâmetro da empresa');
select set_config('request.jwt.claims', '{"sub":"f1300000-0000-0000-0000-000000000005","role":"authenticated"}', true);
set local role authenticated;
select is(public.eva_vender_onboarding_status('f1300000-0000-0000-0000-000000000010',
  'f1300000-0000-0000-0000-000000000402')->>'state', 'waiting_confirmation',
  'com 48 horas de prazo, 30 horas ainda é "aguardando"');
reset role;
update private.eva_feature_flag_overrides set config = '{}'::jsonb
 where empresa_id = 'f1300000-0000-0000-0000-000000000010' and flag_key = 'eva.vender_agente_onboarding';
update private.eva_feature_flag_defaults set config = config - 'no_reply_hours' - 'notify_supervisor'
 where flag_key = 'eva.vender_agente_onboarding';
select is(private.eva_vender_onboarding_params('f1300000-0000-0000-0000-000000000010')::text, '(24,t,on_sent)',
  'parâmetros ausentes: valor padrão de 24 horas e avisa o supervisor');

-- ── 6. Supervisor da unidade ─────────────────────────────────────────────────────────────
select set_config('request.jwt.claims', '{"sub":"f1300000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select is(public.eva_vender_onboarding_status('f1300000-0000-0000-0000-000000000010',
  'f1300000-0000-0000-0000-000000000401')->>'state', 'waiting_confirmation',
  'o supervisor da unidade vê o lead do vendedor da equipe');
select throws_ok($$select public.eva_vender_onboarding_status('f1300000-0000-0000-0000-000000000010',
  'f1300000-0000-0000-0000-000000000402')$$, '42501', 'onboarding_sem_acesso',
  'o supervisor A não vê o lead da franquia B');
reset role;

-- ── 7. Desfechos no ledger, "não reconheço" e onboarding ──────────────────────────────────
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select is(public.eva_vender_onboarding_event_record('f1300000-0000-0000-0000-000000000010',
  'f1300000-0000-0000-0000-000000000401', 'sale_audit.not_recognized', '{"motivo":"nao_comprei"}')->>'status',
  'recorded', 'registra "não reconheço" no ledger');
select is(public.eva_vender_onboarding_event_record('f1300000-0000-0000-0000-000000000010',
  'f1300000-0000-0000-0000-000000000401', 'sale_audit.not_recognized')->>'status',
  'duplicate', 'o mesmo desfecho não duplica');
select throws_ok($$select public.eva_vender_onboarding_event_record('f1300000-0000-0000-0000-000000000010',
  'f1300000-0000-0000-0000-000000000401', 'sale_audit.invented')$$, '22023', 'onboarding_evento_invalido',
  'nome de evento fora da lista é recusado');
select throws_ok($$select public.eva_vender_onboarding_event_record('f1300000-0000-0000-0000-000000000010',
  'f1300000-0000-0000-0000-000000000402', 'onboarding.started')$$, '55000', 'onboarding_sem_venda_confirmada',
  'onboarding não começa sem a venda confirmada');
reset role;
select is((select count(*)::int from public.eva_event_ledger
  where aggregate_id = 'f1300000-0000-0000-0000-000000000501' and event_type = 'sale_audit.not_recognized'),
  1, 'um evento sale_audit.not_recognized no ledger');

select set_config('request.jwt.claims', '{"sub":"f1300000-0000-0000-0000-000000000004","role":"authenticated"}', true);
set local role authenticated;
select is((select s ->> 'state' || '|' || (s ->> 'alert') || '|' || (s ->> 'existingCharge')
  from (select public.eva_vender_onboarding_status('f1300000-0000-0000-0000-000000000010',
    'f1300000-0000-0000-0000-000000000401') s) q), 'not_recognized|true|false',
  'não reconheço: o vendedor vê o alerta e que não há cobrança criada');
reset role;
select set_config('request.jwt.claims', '{"sub":"f1300000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select is(public.eva_vender_onboarding_status('f1300000-0000-0000-0000-000000000010',
  'f1300000-0000-0000-0000-000000000401')->>'alert', 'true', 'não reconheço: o supervisor também vê o alerta');
reset role;

-- Depois do "não reconheço" o cliente deixa de ir para o agente J.
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select is(pg_temp.route('5541988880061'), 'f1300000-0000-0000-0000-0000000000a1|customer_type_agent',
  'depois do "não reconheço" a conversa volta para o agente de vendas');

-- Conversas dos clientes (criadas só agora para não mexer nos testes de rota acima).
reset role;
insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status) values
  ('f1300000-0000-0000-0000-000000000702', 'f1300000-0000-0000-0000-0000000000a1',
   'f1300000-0000-0000-0000-00000000000d', 'f1300000-0000-0000-0000-000000000010', '5541988880062', 'active'),
  ('f1300000-0000-0000-0000-000000000704', 'f1300000-0000-0000-0000-0000000000a1',
   'f1300000-0000-0000-0000-00000000000d', 'f1300000-0000-0000-0000-000000000010', '5541988880064', 'active'),
  ('f1300000-0000-0000-0000-000000000705', 'f1300000-0000-0000-0000-0000000000a1',
   'f1300000-0000-0000-0000-00000000000d', 'f1300000-0000-0000-0000-000000000010', '5541988880099', 'active');
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
reset role;

-- Caminho feliz no lead A2: SIM confirma (e o agente repete o link), o aceite no link começa o onboarding.
select is(public.eva_vender_audit_reply_apply('f1300000-0000-0000-0000-000000000010',
  'f1300000-0000-0000-0000-000000000403', 'Sim, confirmo')->>'repeatLink', 'true',
  'SIM registra sale_audit.confirmed e pede para repetir o link');
reset role;
select is((select count(*)::int from public.eva_event_ledger
  where aggregate_id = 'f1300000-0000-0000-0000-000000000503' and event_type = 'onboarding.started'),
  0, 'o SIM sozinho não começa o onboarding');
select is(private.eva_vender_onboarding_on_accept('f1300000-0000-0000-0000-000000000010',
  'f1300000-0000-0000-0000-000000000403')->>'status', 'recorded',
  'o aceite no link começa o onboarding (onboarding.started)');
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select public.eva_vender_onboarding_event_record('f1300000-0000-0000-0000-000000000010',
  'f1300000-0000-0000-0000-000000000403', 'onboarding.step_completed', '{"step":"primeiro_acesso"}');
reset role;
select set_config('request.jwt.claims', '{"sub":"f1300000-0000-0000-0000-000000000006","role":"authenticated"}', true);
set local role authenticated;
select is((select s ->> 'state' || '|' || (s -> 'stepsCompleted')::text
  from (select public.eva_vender_onboarding_status('f1300000-0000-0000-0000-000000000010',
    'f1300000-0000-0000-0000-000000000403') s) q), 'onboarding|["primeiro_acesso"]',
  'onboarding em andamento com o passo concluído');
reset role;
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select public.eva_vender_onboarding_event_record('f1300000-0000-0000-0000-000000000010',
  'f1300000-0000-0000-0000-000000000403', 'onboarding.completed');
reset role;
select set_config('request.jwt.claims', '{"sub":"f1300000-0000-0000-0000-000000000006","role":"authenticated"}', true);
set local role authenticated;
select is(public.eva_vender_onboarding_status('f1300000-0000-0000-0000-000000000010',
  'f1300000-0000-0000-0000-000000000403')->>'state', 'onboarding_done', 'onboarding concluído');
reset role;

-- ── 7a. Mensagem do cliente classifica e registra (gatilho em public.messages, sem Edge) ────
select set_config('fj.confirmed', (select count(*)::text from public.eva_event_ledger where event_type = 'sale_audit.confirmed'), true);
insert into public.messages(conversation_id, role, content)
values ('f1300000-0000-0000-0000-000000000705', 'user', 'Sim, confirmo');
select is((select count(*)::text from public.eva_event_ledger where event_type = 'sale_audit.confirmed'),
  current_setting('fj.confirmed'), 'conversa sem auditoria aberta: a mensagem não classifica nem grava nada');
insert into public.messages(conversation_id, role, content)
values ('f1300000-0000-0000-0000-000000000702', 'user', 'Não reconheço essa compra');
select is((select count(*)::int from public.eva_event_ledger
  where aggregate_id = 'f1300000-0000-0000-0000-000000000502' and event_type = 'sale_audit.not_recognized'),
  1, 'mensagem "não reconheço" do cliente grava sale_audit.not_recognized');

insert into public.messages(conversation_id, role, content)
values ('f1300000-0000-0000-0000-000000000704', 'user', 'bom dia, tudo bem com vocês?');
select is((select count(*)::int from public.eva_event_ledger where aggregate_id = 'f1300000-0000-0000-0000-000000000504'),
  0, 'texto qualquer não grava nada');

update private.eva_feature_flag_overrides set enabled = false
 where empresa_id = 'f1300000-0000-0000-0000-000000000010' and flag_key = 'eva.vender_agente_onboarding';
insert into public.messages(conversation_id, role, content)
values ('f1300000-0000-0000-0000-000000000704', 'user', 'Sim, confirmo');
select is((select count(*)::int from public.eva_event_ledger where aggregate_id = 'f1300000-0000-0000-0000-000000000504'),
  0, 'flag desligada: o SIM não grava nada');
update private.eva_feature_flag_overrides set enabled = true
 where empresa_id = 'f1300000-0000-0000-0000-000000000010' and flag_key = 'eva.vender_agente_onboarding';

insert into public.messages(conversation_id, role, content)
values ('f1300000-0000-0000-0000-000000000704', 'user', 'Sim, confirmo');
select is((select count(*)::int from public.eva_event_ledger
  where aggregate_id = 'f1300000-0000-0000-0000-000000000504' and event_type = 'sale_audit.confirmed'),
  1, 'mensagem SIM do cliente grava sale_audit.confirmed');

-- ── 7b. Opt-out de lead em auditoria (CANCELAR/SAIR pelo filtro de sempre) ────────────────
insert into public.crm_contact_suppressions(empresa_id, lead_id, channel, reason, source)
values ('f1300000-0000-0000-0000-000000000010', 'f1300000-0000-0000-0000-000000000402', 'whatsapp', 'SAIR', 'pgtap');
select is((select count(*)::int from public.eva_event_ledger
  where aggregate_id = 'f1300000-0000-0000-0000-000000000502' and event_type = 'sale_audit.opted_out'),
  1, 'o opt-out do lead em auditoria vira sale_audit.opted_out no ledger');
select set_config('request.jwt.claims', '{"sub":"f1300000-0000-0000-0000-000000000005","role":"authenticated"}', true);
set local role authenticated;
select is((select s ->> 'state' || '|' || (s ->> 'alert')
  from (select public.eva_vender_onboarding_status('f1300000-0000-0000-0000-000000000010',
    'f1300000-0000-0000-0000-000000000402') s) q), 'opted_out|true',
  'o read model mostra opted_out com alerta para o vendedor');
reset role;

-- ── 8. Flag desligada e anon ─────────────────────────────────────────────────────────────
update private.eva_feature_flag_overrides set enabled = false
 where empresa_id = 'f1300000-0000-0000-0000-000000000010' and flag_key = 'eva.vender_agente_onboarding';
select set_config('request.jwt.claims', '{"sub":"f1300000-0000-0000-0000-000000000004","role":"authenticated"}', true);
set local role authenticated;
select is((select (s ->> 'enabled') || '|' || coalesce(s ->> 'state', 'nulo')
  from (select public.eva_vender_onboarding_status('f1300000-0000-0000-0000-000000000010',
    'f1300000-0000-0000-0000-000000000401') s) q), 'false|nulo', 'flag desligada: sem estado');
reset role;

select set_config('request.jwt.claims', '{}', true);
set local role anon;
select throws_ok($$select public.eva_vender_onboarding_status('f1300000-0000-0000-0000-000000000010',
  'f1300000-0000-0000-0000-000000000401')$$, '42501', null, 'anon não acessa o estado da auditoria');
reset role;

select * from finish();
rollback;
