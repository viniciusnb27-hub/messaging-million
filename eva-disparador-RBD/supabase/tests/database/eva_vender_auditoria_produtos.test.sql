-- 20261113200000 (Eva Vende V1.1, frente C): auditoria de venda também para MobiPedidos e FreeMobi,
-- e mensagem sem link. Flags desligadas mantêm o comportamento de hoje. Horário fixo (p_at) para não
-- depender da hora do CI. Fixtures sintéticas, desfeitas no rollback. Nenhum provedor, mensagem ou cobrança.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select plan(32);

-- ── Fixture ──────────────────────────────────────────────────────────────────────────────
insert into auth.users(id, aud, role, email, created_at, updated_at) values
  ('c1000000-0000-4000-8000-000000000001', 'authenticated', 'authenticated', 'c1-ana@example.invalid', now(), now())
on conflict (id) do nothing;
insert into public.profiles(id, name, active) values
  ('c1000000-0000-4000-8000-000000000001', 'Ana Vendedora', true)
on conflict (id) do update set name = excluded.name, active = true;
insert into public.eva_products(code, name, status, sales_enabled, billing_enabled)
values ('MOBIPEDIDOS', 'MobiPedidos', 'active', true, true),
       ('FREEMOBI', 'FreeMobi', 'active', true, true)
on conflict (code) do update set status = 'active';

set local session_replication_role = replica;
insert into public.crm_empresas(id, name, slug, active) values
  ('c1100000-0000-4000-8000-000000000001', 'C1 empresa', 'c1-auditoria-produtos', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('c1100000-0000-4000-8000-000000000001', 'c1000000-0000-4000-8000-000000000001', 'seller', true);
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('c1200000-0000-4000-8000-000000000001', 'c1000000-0000-4000-8000-000000000001',
   'c1100000-0000-4000-8000-000000000001', 'C1 receptivo', 'receptive', 'active');
insert into public.devices(id, user_id, name, instance_name, provider, status) values
  ('c1300000-0000-4000-8000-000000000001', 'c1000000-0000-4000-8000-000000000001',
   'C1 chip', 'c1chip', 'uazapi', 'connected');
insert into public.device_empresa_assignments(device_id, empresa_id) values
  ('c1300000-0000-4000-8000-000000000001', 'c1100000-0000-4000-8000-000000000001');
-- L1 MobiPedidos (flag desligada), L2 MobiPedidos (audita), L3 MobiPedidos (sem a flag do sem-link),
-- L4 FreeMobi (flag desligada), L5 FreeMobi (audita), L6 plano grátis, L7 MobiMedical.
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number,
  assigned_seller_id)
select ('c1600000-0000-4000-8000-00000000000' || n)::uuid, 'c1100000-0000-4000-8000-000000000001',
  'c1610000-0000-4000-8000-000000000001', 'c1620000-0000-4000-8000-000000000001',
  (array['Lia Um', 'Davi Dois', 'Teo Tres', 'Rui Quatro', 'Bia Cinco', 'Gil Seis', 'Mel Sete'])[n],
  '554198892000' || n, 'c1000000-0000-4000-8000-000000000001'
from generate_series(1, 7) n;
-- O que o gatilho private.audit_crm_lead_change grava quando o vendedor cria pelo portal.
insert into public.crm_lead_audit_events(empresa_id, lead_id, actor_user_id, source, action, metadata)
select 'c1100000-0000-4000-8000-000000000001', lead.id, lead.assigned_seller_id, 'crm', 'lead_created',
       jsonb_build_object('assigned_seller_id', lead.assigned_seller_id)
  from public.crm_leads lead where lead.id::text like 'c1600000-%';
-- Prova de origem que a RPC do portal grava (20261113000000).
insert into private.eva_seller_sale_provenance(lead_id, empresa_id, seller_id, origin)
select lead.id, lead.empresa_id, lead.assigned_seller_id, 'seller_portal'
  from public.crm_leads lead where lead.id::text like 'c1600000-%';
insert into public.eva_product_plans(id, product_id, code, name, status, billing_interval, price_cents)
select 'c1700000-0000-4000-8000-000000000001', id, 'ZZ_C1_PEDIDOS', 'Completo Teste', 'draft', 'monthly', 7990
  from public.eva_products where code = 'MOBIPEDIDOS';
insert into public.eva_product_plans(id, product_id, code, name, status, billing_interval, price_cents)
select 'c1700000-0000-4000-8000-000000000002', id, 'ZZ_C1_FREE', 'Plano Livre Teste', 'draft', 'monthly', 2990
  from public.eva_products where code = 'FREEMOBI';
insert into public.eva_product_plans(id, product_id, code, name, status, billing_interval, price_cents)
select 'c1700000-0000-4000-8000-000000000003', id, 'ZZ_C1_ZERO', 'Plano Zero Teste', 'draft', 'monthly', 0
  from public.eva_products where code = 'FREEMOBI';
set local session_replication_role = origin;

-- Os gatilhos de auditoria precisam disparar mesmo nas inserções de fixture em modo replica.
alter table private.eva_product_sales enable always trigger eva_vender_sale_audit_product_sales;
alter table private.eva_product_proposals enable always trigger eva_vender_sale_audit_product_proposals;

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled) values
  ('c1100000-0000-4000-8000-000000000001', 'eva.vender_agente_onboarding', true),
  ('c1100000-0000-4000-8000-000000000001', 'eva.vender_primeiro_contato', true),
  ('c1100000-0000-4000-8000-000000000001', 'eva.whatsapp_transacional', true),
  ('c1100000-0000-4000-8000-000000000001', 'eva.proposta_profissional', true)
on conflict (empresa_id, flag_key) do update set enabled = true;
-- Auditoria só do PAP (20261113600000): a empresa amplia a lista para o portal (leads seller_portal).
update private.eva_feature_flag_overrides set config = config || '{"audit_origins":["seller_portal","field_sale","manual","other"]}'::jsonb
 where empresa_id = 'c1100000-0000-4000-8000-000000000001' and flag_key = 'eva.vender_primeiro_contato';

update private.eva_external_effect_controls set mode = 'allowlist', global_allowed = false
 where effect = 'whatsapp';
update private.eva_whatsapp_global_dispatch_policy set enabled = false where singleton;
insert into private.eva_external_effect_empresa_allowlist(effect, empresa_id, reason)
values ('whatsapp', 'c1100000-0000-4000-8000-000000000001', 'teste c1')
on conflict do nothing;

create function pg_temp.at(p_day integer, p_time time) returns timestamptz language sql stable as $$
  select (((now() at time zone 'America/Sao_Paulo')::date + p_day) + p_time)
    at time zone 'America/Sao_Paulo'
$$;
create function pg_temp.sale(p_id uuid, p_lead uuid, p_plan uuid, p_hash text) returns void language sql as $$
  insert into private.eva_product_sales(id, empresa_id, product_id, plan_id, source, seller_user_id, lead_id,
    token_hash, status, valid_until)
  select p_id, 'c1100000-0000-4000-8000-000000000001', plan.product_id, plan.id, 'SELLER_LINK',
    'c1000000-0000-4000-8000-000000000001', p_lead, p_hash, 'OPEN', current_date + 7
    from public.eva_product_plans plan where plan.id = p_plan
$$;
create function pg_temp.prop(p_id uuid, p_lead uuid, p_plan uuid) returns void language sql as $$
  insert into private.eva_product_proposals(id, empresa_id, product_id, product_plan_id, customer_id,
    source_lead_id, seller_user_id, status, valid_until)
  select p_id, 'c1100000-0000-4000-8000-000000000001', plan.product_id, plan.id, gen_random_uuid(),
    p_lead, 'c1000000-0000-4000-8000-000000000001', 'SENT', current_date + 7
    from public.eva_product_plans plan where plan.id = p_plan
$$;
create function pg_temp.audits(p_lead uuid) returns integer language sql as $$
  select count(*)::int from private.eva_sale_audits where lead_id = p_lead
$$;
create function pg_temp.ledger(p_id uuid, p_type text) returns integer language sql as $$
  select count(*)::int from public.eva_event_ledger where aggregate_id = p_id and event_type = p_type
$$;

-- ── Catálogo ─────────────────────────────────────────────────────────────────────────────
select is((select count(*)::int from private.eva_feature_flag_defaults
            where flag_key in ('eva.vender_auditoria_produtos', 'eva.vender_auditoria_sem_link') and not enabled),
  2, 'as duas flags nascem desligadas');
select is((select count(*)::int from pg_trigger where tgname = 'eva_vender_sale_audit_product_sales' and not tgisinternal),
  1, 'gatilho do link de venda do MobiPedidos (eva_product_sales) existe');
select ok(not has_function_privilege('anon', 'private.eva_product_audit_text(uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'private.eva_product_audit_text(uuid)', 'EXECUTE')
  and not has_function_privilege('service_role', 'private.eva_product_audit_text(uuid)', 'EXECUTE')
  and has_function_privilege('service_role', 'private.eva_sale_audit_enqueue(uuid,uuid,uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'private.eva_sale_audit_enqueue(uuid,uuid,uuid,uuid)', 'EXECUTE'),
  'texto do produto sem GRANT; a enqueue segue só do service_role');

-- ── Flag eva.vender_auditoria_produtos OFF: igual a hoje ─────────────────────────────────
select pg_temp.sale('c1800000-0000-4000-8000-000000000001', 'c1600000-0000-4000-8000-000000000001',
  'c1700000-0000-4000-8000-000000000001', repeat('1', 64));
select is(pg_temp.audits('c1600000-0000-4000-8000-000000000001'), 0,
  'flag OFF: link de venda do MobiPedidos não enfileira auditoria');
set local session_replication_role = replica;
select pg_temp.prop('c1900000-0000-4000-8000-000000000004', 'c1600000-0000-4000-8000-000000000004',
  'c1700000-0000-4000-8000-000000000002');
set local session_replication_role = origin;
select is(pg_temp.audits('c1600000-0000-4000-8000-000000000004')
  || '|' || pg_temp.ledger('c1900000-0000-4000-8000-000000000004', 'sale_audit.skipped_unsupported_product'),
  '0|1', 'flag OFF: proposta de produto só registra sale_audit.skipped_unsupported_product');
select is(private.eva_sale_audit_enqueue('c1100000-0000-4000-8000-000000000001',
    'c1600000-0000-4000-8000-000000000001', 'c1800000-0000-4000-8000-000000000001') ->> 'status',
  'disabled', 'flag OFF: a enqueue direta com id de produto devolve disabled');

-- ── Só eva.vender_auditoria_produtos ON: sem o canal sem link, registra e não enfileira ──
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('c1100000-0000-4000-8000-000000000001', 'eva.vender_auditoria_produtos', true);
select pg_temp.sale('c1800000-0000-4000-8000-000000000003', 'c1600000-0000-4000-8000-000000000003',
  'c1700000-0000-4000-8000-000000000001', repeat('3', 64));
select is(pg_temp.audits('c1600000-0000-4000-8000-000000000003')
  || '|' || pg_temp.ledger('c1800000-0000-4000-8000-000000000003', 'sale_audit.skipped_no_link_channel'),
  '0|1', 'sem a flag do sem-link: registra skipped_no_link_channel e não enfileira');

-- ── As duas flags ON: MobiPedidos e FreeMobi enfileiram com o texto do produto ───────────
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('c1100000-0000-4000-8000-000000000001', 'eva.vender_auditoria_sem_link', true);
select pg_temp.sale('c1800000-0000-4000-8000-000000000002', 'c1600000-0000-4000-8000-000000000002',
  'c1700000-0000-4000-8000-000000000001', repeat('2', 64));
select is((select product_kind || '|' || product_code || '|' || status || '|' || delivery_status || '|' || origin
             from private.eva_sale_audits where lead_id = 'c1600000-0000-4000-8000-000000000002'),
  'product_sale|MOBIPEDIDOS|pending|PENDING|seller_portal',
  'flag ON: o link de venda do MobiPedidos enfileira a auditoria (produto, origem, entrega PENDING)');
select is(private.eva_sale_audit_enqueue('c1100000-0000-4000-8000-000000000001',
    'c1600000-0000-4000-8000-000000000002', 'c1800000-0000-4000-8000-000000000002') ->> 'status',
  'already_sent', 'não enfileira duas vezes a mesma venda');
update private.eva_product_sales set status = 'OPEN' where id = 'c1800000-0000-4000-8000-000000000002';
select is(pg_temp.audits('c1600000-0000-4000-8000-000000000002'), 1,
  'repetir o status da venda não cria outra auditoria');
set local session_replication_role = replica;
select pg_temp.prop('c1900000-0000-4000-8000-000000000005', 'c1600000-0000-4000-8000-000000000005',
  'c1700000-0000-4000-8000-000000000002');
set local session_replication_role = origin;
select is((select product_kind || '|' || product_code from private.eva_sale_audits
            where lead_id = 'c1600000-0000-4000-8000-000000000005'),
  'product_proposal|FREEMOBI', 'flag ON: a proposta de produto (FreeMobi) enfileira a auditoria');
set local session_replication_role = replica;
select pg_temp.prop('c1900000-0000-4000-8000-000000000006', 'c1600000-0000-4000-8000-000000000006',
  'c1700000-0000-4000-8000-000000000003');
set local session_replication_role = origin;
select is(pg_temp.audits('c1600000-0000-4000-8000-000000000006'), 0,
  'plano sem mensalidade não leva auditoria (só boas-vindas)');
select is(private.eva_sale_audit_enqueue('c1100000-0000-4000-8000-000000000001',
    'c1600000-0000-4000-8000-000000000001', 'c1800000-0000-4000-8000-000000000002') ->> 'status',
  'no_open_proposal', 'id de produto de outro lead não vale (a fonte precisa ser deste lead)');

-- ── Entrega: texto do produto, sem link ──────────────────────────────────────────────────
select set_config('test.audit', (select id::text from private.eva_sale_audits
  where lead_id = 'c1600000-0000-4000-8000-000000000002'), true);
select set_config('test.claim', private.eva_sales_proposal_deliveries_claim_at(20, pg_temp.at(0, '12:00'))::text, true);
select ok((select bool_and(row ->> 'messageTemplate' like 'Oi, Davi! Aqui é a Eva, da MobiPedidos, conferindo a sua contratação.%'
      and position('Você acabou de contratar com Ana o plano Completo Teste, por '
        || private.eva_sales_proposal_brl(7990) || ' por mês, pago por PIX recorrente.' in row ->> 'messageTemplate') > 0
      and position('{{link}}' in row ->> 'messageTemplate') = 0
      and position('Responda SIM para confirmar ou NÃO RECONHEÇO' in row ->> 'messageTemplate') > 0
      and position('SAIR' in row ->> 'messageTemplate') > 0
      and row ->> 'reason' = 'auditoria_venda' and row -> 'path' = 'null'::jsonb)
    from jsonb_array_elements(current_setting('test.claim')::jsonb) row
   where row ->> 'linkId' = current_setting('test.audit')),
  'o claim entrega o texto do MobiPedidos (produto, plano, valor, vendedor, sem {{link}}, reason auditoria_venda)');
select ok((select bool_and(row ->> 'messageTemplate' like 'Oi, Bia! Aqui é a Eva, da FreeMobi, conferindo a sua contratação.%'
      and position('o plano Plano Livre Teste, por ' || private.eva_sales_proposal_brl(2990) || ' por mês.' in row ->> 'messageTemplate') > 0)
    from jsonb_array_elements(current_setting('test.claim')::jsonb) row
   where row ->> 'leadId' = 'c1600000-0000-4000-8000-000000000005'),
  'o claim entrega o texto do FreeMobi com o plano e o valor dele');
select is((select delivery_status || '|' || delivery_attempts from private.eva_sale_audits
            where id = current_setting('test.audit')::uuid), 'CLAIMED|1', 'a entrega fica CLAIMED, uma tentativa');
select is(jsonb_array_length(private.eva_sales_proposal_deliveries_claim_at(20, pg_temp.at(0, '12:00'))), 0,
  'segundo claim não devolve a mesma auditoria');

-- ── Exceção da barreira 5 (só esta barreira, uma vez por venda) ──────────────────────────
create function pg_temp.tx(p_reason text, p_outbox uuid default null, p_at timestamptz default null)
returns text language sql as $$
  select private.eva_whatsapp_transactional_decide('c1300000-0000-4000-8000-000000000001',
    '5541988920002', p_reason, 'sistema', p_outbox, coalesce(p_at, pg_temp.at(0, '12:00')))->>'code'
$$;
select is(pg_temp.tx('flow_crm'), 'destination_not_in_test_list',
  'auditoria de produto passa a barreira 5 e para no modo de teste (barreira 6 vale)');
select is(pg_temp.tx('cobranca'), 'destination_whatsapp_not_validated',
  'outro motivo continua barrado na barreira 5');
select ok(private.eva_whatsapp_transactional_test_destination_add(
  'c1100000-0000-4000-8000-000000000001', '5541988920002', interval '7 days', 'teste c1') is not null,
  'número de teste entra na allowlist de teste');
select is(pg_temp.tx('flow_crm', null, pg_temp.at(0, '20:30')), 'outside_window',
  '20h30: fora do horário (barreira 7 vale)');
set local session_replication_role = replica;
insert into public.message_delivery_outbox(id, device_id, source, idempotency_key, content, status) values
  ('c1500000-0000-4000-8000-000000000001', 'c1300000-0000-4000-8000-000000000001', 'followup',
   'proposta:' || current_setting('test.audit') || ':1', 'confirmação', 'pending');
set local session_replication_role = origin;
select is(pg_temp.tx('flow_crm', 'c1500000-0000-4000-8000-000000000001'), 'reserved',
  'reserva da entrega da auditoria de produto: registrada');
select ok(exists (select 1 from private.eva_whatsapp_transactional_log log
    where log.outbox_id = 'c1500000-0000-4000-8000-000000000001' and log.reason = 'auditoria_venda')
  and exists (select 1 from private.eva_sale_audits c
    where c.id = current_setting('test.audit')::uuid and c.status = 'reserved'
      and c.outbox_id = 'c1500000-0000-4000-8000-000000000001'),
  'envio registrado com o motivo auditoria_venda e auditoria reservada');
select is(pg_temp.tx('flow_crm'), 'destination_whatsapp_not_validated',
  'uma vez por venda: depois de reservada, a exceção não abre de novo');

-- ── Marca da entrega (worker) ────────────────────────────────────────────────────────────
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select is(public.eva_sales_proposal_delivery_mark(current_setting('test.audit')::uuid, 'SENT', 'ok'), true,
  'o worker marca a entrega da auditoria de produto pelo id dela');
reset role;
select is((select delivery_status from private.eva_sale_audits where id = current_setting('test.audit')::uuid),
  'SENT', 'entrega marcada SENT');

-- ── MobiMedical com a flag do sem-link: texto sem {{link}} e reason ──────────────────────
insert into private.eva_sales_proposal_price_tiers(empresa_id, customer_kind, plan_code, min_lives,
  max_lives, unit_amount_cents, source, effective_from)
values ('c1100000-0000-4000-8000-000000000001', 'PERSON', 'INDIVIDUAL', 1, 1, 3990, 'fixture', date '2026-10-01');
insert into private.eva_sales_proposals(id, empresa_id, lead_id, seller_user_id, customer_kind, plan_code,
  lives, unit_amount_cents, monthly_amount_cents, price_tier, billing_mode, holder_cpf_digits, status,
  valid_until, sent_at)
values ('c1a00000-0000-4000-8000-000000000007', 'c1100000-0000-4000-8000-000000000001',
  'c1600000-0000-4000-8000-000000000007', 'c1000000-0000-4000-8000-000000000001', 'PERSON', 'INDIVIDUAL',
  1, 3990, 3990, '{"source":"fixture"}', 'PREPAID', '11144477735', 'SENT',
  private.eva_sales_proposal_today() + 7, now());
select is(pg_temp.audits('c1600000-0000-4000-8000-000000000007'), 1,
  'a proposta da MobiMedical segue auditando como antes');
select ok((select bool_and(position('{{link}}' in row ->> 'messageTemplate') = 0
      and row ->> 'messageTemplate' like 'Oi, Mel! Aqui é a Eva, da MobiMedical, conferindo a sua contratação.%'
      and position('Responda SIM para confirmar ou NÃO RECONHEÇO' in row ->> 'messageTemplate') > 0
      and row ->> 'reason' = 'auditoria_venda' and (row ->> 'path') like '/proposta/%')
    from jsonb_array_elements(private.eva_sales_proposal_deliveries_claim_at(20, pg_temp.at(0, '12:00'))) row
   where row ->> 'leadId' = 'c1600000-0000-4000-8000-000000000007'),
  'flag do sem-link ON: a auditoria da MobiMedical sai sem {{link}}, com reason auditoria_venda');
select ok((select position('{{link}}' in private.eva_sale_audit_text(proposal, 'seller_portal')) = 0
    from private.eva_sales_proposals proposal where proposal.id = 'c1a00000-0000-4000-8000-000000000007'),
  'o texto da MobiMedical sem link não carrega o marcador');
update private.eva_feature_flag_overrides set enabled = false
 where empresa_id = 'c1100000-0000-4000-8000-000000000001' and flag_key = 'eva.vender_auditoria_sem_link';
select ok((select position('Para confirmar, toque no link: {{link}}' in private.eva_sale_audit_text(proposal, 'seller_portal')) > 0
    from private.eva_sales_proposals proposal where proposal.id = 'c1a00000-0000-4000-8000-000000000007'),
  'flag do sem-link OFF: o texto da MobiMedical volta a levar o {{link}}');

-- ── Ressalvas da revisão (coordenação, 08/11) ────────────────────────────────────────────
-- Auditoria de produto já reservada não volta ao claim, mesmo com a entrega PENDING.
set local session_replication_role = replica;
insert into public.message_delivery_outbox(id, device_id, source, idempotency_key, content, status) values
  ('c1500000-0000-4000-8000-000000000005', 'c1300000-0000-4000-8000-000000000001', 'followup',
   'proposta:c1-l5:1', 'confirmação', 'pending');
set local session_replication_role = origin;
update private.eva_sale_audits set delivery_status = 'PENDING', status = 'reserved',
  outbox_id = 'c1500000-0000-4000-8000-000000000005'
 where lead_id = 'c1600000-0000-4000-8000-000000000005';
select ok(not exists (select 1
    from jsonb_array_elements(private.eva_sales_proposal_deliveries_claim_at(20, pg_temp.at(0, '12:00'))) row
   where row ->> 'leadId' = 'c1600000-0000-4000-8000-000000000005'),
  'o claim de produto só pega auditoria pending');
-- "Não reconheço" numa venda de produto abre a revisão na fonte do produto, com tipo próprio.
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('c1100000-0000-4000-8000-000000000001', 'eva.vender_auditoria_pausa_cobranca', true);
insert into public.eva_event_ledger (empresa_id, aggregate_type, aggregate_id, event_type, payload)
select empresa_id, 'sale_audit', id, 'sale_audit.not_recognized', '{"alert":true}'::jsonb
  from private.eva_sale_audits where lead_id = 'c1600000-0000-4000-8000-000000000005';
select is((select entity_type || '|' || entity_id from public.eva_data_quality_issues
            where empresa_id = 'c1100000-0000-4000-8000-000000000001'
              and issue_code = 'sale_audit_not_recognized_billing_review'),
  'sales.product_proposal|c1900000-0000-4000-8000-000000000005',
  'revisão do não reconheço na venda de produto aponta para a proposta do produto, com tipo próprio');

select * from finish();
rollback;
