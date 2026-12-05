-- 20261111250000 (Trem V1 "Eva Vende", E3): confirmação da venda subida pelo vendedor no portal.
-- RPC do vendedor (status de firstContactResultSchema), texto da entrega vindo do banco e a
-- exceção estreita da barreira 5 da faixa transacional; as outras barreiras continuam valendo.
-- Horário fixo (p_at) para não depender da hora do CI. Fixtures sintéticas, desfeitas no rollback.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select plan(33);

-- ── Fixture ──────────────────────────────────────────────────────────────────────────────
insert into auth.users(id, aud, role, email, created_at, updated_at) values
  ('e3000000-0000-4000-8000-000000000001', 'authenticated', 'authenticated', 'e3-ana@example.invalid', now(), now()),
  ('e3000000-0000-4000-8000-000000000002', 'authenticated', 'authenticated', 'e3-bruno@example.invalid', now(), now())
on conflict (id) do nothing;
insert into public.profiles(id, name, active) values
  ('e3000000-0000-4000-8000-000000000001', 'Ana Vendedora', true),
  ('e3000000-0000-4000-8000-000000000002', 'Bruno Vendedor', true)
on conflict (id) do update set name = excluded.name, active = true;
insert into public.eva_products(code, name, status, sales_enabled, billing_enabled)
values ('MOBIMEDICAL', 'MobiMedical', 'active', true, true)
on conflict (code) do update set status = 'active';

set local session_replication_role = replica;
insert into public.crm_empresas(id, name, slug, active) values
  ('e3100000-0000-4000-8000-000000000001', 'E3 empresa', 'e3-confirmacao-empresa', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('e3100000-0000-4000-8000-000000000001', 'e3000000-0000-4000-8000-000000000001', 'seller', true),
  ('e3100000-0000-4000-8000-000000000001', 'e3000000-0000-4000-8000-000000000002', 'seller', true);
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('e3200000-0000-4000-8000-000000000001', 'e3000000-0000-4000-8000-000000000001',
   'e3100000-0000-4000-8000-000000000001', 'E3 receptivo', 'receptive', 'active');
insert into public.devices(id, user_id, name, instance_name, provider, status) values
  ('e3300000-0000-4000-8000-000000000001', 'e3000000-0000-4000-8000-000000000001',
   'E3 chip', 'e3chip', 'uazapi', 'connected');
insert into public.device_empresa_assignments(device_id, empresa_id) values
  ('e3300000-0000-4000-8000-000000000001', 'e3100000-0000-4000-8000-000000000001');
-- L1 (Ana, criado por ela), L2 (Bruno), L3 (da Ana, mas importado), L4 (Ana, sem proposta),
-- L5 (Ana, pediu SAIR), L6 (Ana, o número já escreveu).
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number,
  assigned_seller_id) values
  ('e3600000-0000-4000-8000-000000000001', 'e3100000-0000-4000-8000-000000000001',
   'e3610000-0000-4000-8000-000000000001', 'e3620000-0000-4000-8000-000000000001',
   'Carla Cliente', '5541988810001', 'e3000000-0000-4000-8000-000000000001'),
  ('e3600000-0000-4000-8000-000000000002', 'e3100000-0000-4000-8000-000000000001',
   'e3610000-0000-4000-8000-000000000001', 'e3620000-0000-4000-8000-000000000001',
   'Davi Cliente', '5541988810002', 'e3000000-0000-4000-8000-000000000002'),
  ('e3600000-0000-4000-8000-000000000003', 'e3100000-0000-4000-8000-000000000001',
   'e3610000-0000-4000-8000-000000000001', 'e3620000-0000-4000-8000-000000000001',
   'Eva Importada', '5541988810003', 'e3000000-0000-4000-8000-000000000001'),
  ('e3600000-0000-4000-8000-000000000004', 'e3100000-0000-4000-8000-000000000001',
   'e3610000-0000-4000-8000-000000000001', 'e3620000-0000-4000-8000-000000000001',
   'Fabi Cliente', '5541988810004', 'e3000000-0000-4000-8000-000000000001'),
  ('e3600000-0000-4000-8000-000000000005', 'e3100000-0000-4000-8000-000000000001',
   'e3610000-0000-4000-8000-000000000001', 'e3620000-0000-4000-8000-000000000001',
   'Gil Cliente', '5541988810005', 'e3000000-0000-4000-8000-000000000001'),
  ('e3600000-0000-4000-8000-000000000006', 'e3100000-0000-4000-8000-000000000001',
   'e3610000-0000-4000-8000-000000000001', 'e3620000-0000-4000-8000-000000000001',
   'Hugo Cliente', '5541988810006', 'e3000000-0000-4000-8000-000000000001');
-- O que o gatilho private.audit_crm_lead_change grava quando o vendedor cria pelo portal.
insert into public.crm_lead_audit_events(empresa_id, lead_id, actor_user_id, source, action, metadata)
select 'e3100000-0000-4000-8000-000000000001', lead.id, lead.assigned_seller_id, 'crm', 'lead_created',
       jsonb_build_object('assigned_seller_id', lead.assigned_seller_id)
  from public.crm_leads lead
 where lead.id::text like 'e3600000-%' and lead.id <> 'e3600000-0000-4000-8000-000000000003';
insert into public.crm_lead_audit_events(empresa_id, lead_id, actor_user_id, source, action, metadata)
values ('e3100000-0000-4000-8000-000000000001', 'e3600000-0000-4000-8000-000000000003', null, 'crm',
  'lead_created', '{"assigned_seller_id":"e3000000-0000-4000-8000-000000000001"}');
-- A prova de origem que a RPC do portal grava (20261113000000); o importado (L3) não tem.
insert into private.eva_seller_sale_provenance(lead_id, empresa_id, seller_id, origin)
select lead.id, lead.empresa_id, lead.assigned_seller_id, 'seller_portal'
  from public.crm_leads lead
 where lead.id::text like 'e3600000-%' and lead.id <> 'e3600000-0000-4000-8000-000000000003';
insert into public.crm_contact_suppressions(empresa_id, lead_id, channel, reason, source, active)
values ('e3100000-0000-4000-8000-000000000001', 'e3600000-0000-4000-8000-000000000005', 'all',
  'SAIR', 'teste e3', true);
insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status) values
  ('e3400000-0000-4000-8000-000000000006', 'e3200000-0000-4000-8000-000000000001',
   'e3300000-0000-4000-8000-000000000001', 'e3100000-0000-4000-8000-000000000001', '5541988810006', 'active');
insert into public.messages(conversation_id, role, content)
values ('e3400000-0000-4000-8000-000000000006', 'user', 'Oi');
set local session_replication_role = origin;

insert into private.eva_sales_proposal_price_tiers(empresa_id, customer_kind, plan_code, min_lives,
  max_lives, unit_amount_cents, source, effective_from)
values ('e3100000-0000-4000-8000-000000000001', 'PERSON', 'INDIVIDUAL', 1, 1, 3990, 'fixture', date '2026-10-01');
insert into private.eva_sales_proposals(id, empresa_id, lead_id, seller_user_id, customer_kind, plan_code,
  lives, unit_amount_cents, monthly_amount_cents, price_tier, billing_mode, holder_cpf_digits, status,
  valid_until, sent_at)
values ('e3700000-0000-4000-8000-000000000001', 'e3100000-0000-4000-8000-000000000001',
  'e3600000-0000-4000-8000-000000000001', 'e3000000-0000-4000-8000-000000000001', 'PERSON', 'INDIVIDUAL',
  1, 3990, 3990, '{"source":"fixture"}', 'PREPAID', '11144477735', 'SENT',
  private.eva_sales_proposal_today() + 7, now());

-- Uma venda por origem (caminho interno da frente J): Campo, API, manual, importação, outra e
-- uma venda que nasceu no WhatsApp com a Eva (proposta montada pela Eva no chat).
set local session_replication_role = replica;
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number,
  assigned_seller_id, routing_source)
select ('e3800000-0000-4000-8000-00000000000' || n)::uuid, 'e3100000-0000-4000-8000-000000000001',
  'e3610000-0000-4000-8000-000000000001', 'e3620000-0000-4000-8000-000000000001',
  'Origem ' || n, '554198882000' || n,
  case when n in (1, 6) then 'e3000000-0000-4000-8000-000000000001'::uuid end,
  case when n = 1 then 'field_sale' end
from generate_series(1, 6) n;
insert into public.crm_lead_origins(empresa_id, lead_id, source) values
  ('e3100000-0000-4000-8000-000000000001', 'e3800000-0000-4000-8000-000000000002', 'yatta-api'),
  ('e3100000-0000-4000-8000-000000000001', 'e3800000-0000-4000-8000-000000000004', 'import_csv');
insert into public.crm_manual_sales(empresa_id, seller_id, lead_id, customer_name, product_name, gross_amount)
values ('e3100000-0000-4000-8000-000000000001', 'e3000000-0000-4000-8000-000000000001',
  'e3800000-0000-4000-8000-000000000003', 'Origem 3', 'MobiMedical', 39.90);
set local session_replication_role = origin;
insert into private.eva_sales_proposals(empresa_id, lead_id, seller_user_id, customer_kind, plan_code,
  lives, unit_amount_cents, monthly_amount_cents, price_tier, billing_mode, holder_cpf_digits, status,
  valid_until, sent_at, origin_channel)
select 'e3100000-0000-4000-8000-000000000001', ('e3800000-0000-4000-8000-00000000000' || n)::uuid,
  'e3000000-0000-4000-8000-000000000001', 'PERSON', 'INDIVIDUAL', 1, 3990, 3990, '{"source":"fixture"}',
  'PREPAID', '11144477735', 'SENT', private.eva_sales_proposal_today() + 7, now(),
  case when n = 6 then 'EVA' else 'SELLER' end
from generate_series(1, 6) n;

-- Estado de hoje em produção: WhatsApp em allowlist, empresa liberada, disparo global desligado.
update private.eva_external_effect_controls set mode = 'allowlist', global_allowed = false
 where effect = 'whatsapp';
update private.eva_whatsapp_global_dispatch_policy set enabled = false where singleton;
insert into private.eva_external_effect_empresa_allowlist(effect, empresa_id, reason)
values ('whatsapp', 'e3100000-0000-4000-8000-000000000001', 'teste e3')
on conflict do nothing;

create function pg_temp.at(p_day integer, p_time time) returns timestamptz language sql stable as $$
  select (((now() at time zone 'America/Sao_Paulo')::date + p_day) + p_time)
    at time zone 'America/Sao_Paulo'
$$;
create function pg_temp.tx(p_reason text, p_outbox uuid default null, p_at timestamptz default null)
returns text language sql as $$
  select private.eva_whatsapp_transactional_decide('e3300000-0000-4000-8000-000000000001',
    '5541988810001', p_reason, 'sistema', p_outbox, coalesce(p_at, pg_temp.at(0, '12:00')))->>'code'
$$;

-- ── Catálogo e acesso ────────────────────────────────────────────────────────────────────
select is((select enabled from private.eva_feature_flag_defaults
            where flag_key = 'eva.vender_primeiro_contato'), false, 'a flag nasce desligada');
select has_trigger('public', 'crm_leads', 'audit_crm_lead_change',
  'o lead do vendedor é reconhecido pelo gatilho de auditoria que já existe');
select ok(not has_function_privilege('anon', 'public.eva_vendedor_primeiro_contato_enfileirar(uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.eva_vendedor_primeiro_contato_enfileirar(uuid,uuid)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.eva_vendedor_primeiro_contato_enfileirar(uuid,uuid)', 'EXECUTE')
  and not has_table_privilege('anon', 'private.eva_sale_audits', 'SELECT')
  and not has_table_privilege('authenticated', 'private.eva_sale_audits', 'SELECT')
  and has_function_privilege('service_role', 'private.eva_sale_audit_enqueue(uuid,uuid,uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'private.eva_sale_audit_enqueue(uuid,uuid,uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'private.eva_sale_audit_enqueue(uuid,uuid,uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'private.eva_sale_origin(uuid,uuid)', 'EXECUTE'),
  'anon sem acesso; só o vendedor chama a RPC; o caminho interno é só do service_role');

-- ── RPC do vendedor ──────────────────────────────────────────────────────────────────────
set local role authenticated;
select set_config('request.jwt.claims',
  '{"sub":"e3000000-0000-4000-8000-000000000001","role":"authenticated"}', true);
select is((public.eva_vendedor_primeiro_contato_enfileirar('e3100000-0000-4000-8000-000000000001', 'e3600000-0000-4000-8000-000000000001')->>'status'), 'disabled', 'flag desligada: disabled');
reset role;

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled) values
  ('e3100000-0000-4000-8000-000000000001', 'eva.vender_primeiro_contato', true),
  ('e3100000-0000-4000-8000-000000000001', 'eva.whatsapp_transacional', true),
  ('e3100000-0000-4000-8000-000000000001', 'eva.proposta_profissional', true)
on conflict (empresa_id, flag_key) do update set enabled = true;
-- Auditoria só do PAP (20261113600000): aqui a empresa amplia a lista para testar as outras origens.
update private.eva_feature_flag_overrides set config = config || '{"audit_origins":["seller_portal","field_sale","manual","other"]}'::jsonb
 where empresa_id = 'e3100000-0000-4000-8000-000000000001' and flag_key = 'eva.vender_primeiro_contato';

set local role authenticated;
select set_config('request.jwt.claims',
  '{"sub":"e3000000-0000-4000-8000-000000000001","role":"authenticated"}', true);
select is((public.eva_vendedor_primeiro_contato_enfileirar('e3100000-0000-4000-8000-000000000001', 'e3600000-0000-4000-8000-000000000002')->>'status'), 'not_allowed', 'lead de outro vendedor: not_allowed');
select is((public.eva_vendedor_primeiro_contato_enfileirar('e3100000-0000-4000-8000-000000000001', 'e3600000-0000-4000-8000-000000000003')->>'status'), 'not_allowed',
  'lead da vendedora que ela não criou no portal (importado): not_allowed');
select is((public.eva_vendedor_primeiro_contato_enfileirar('e3100000-0000-4000-8000-000000000001', 'e3600000-0000-4000-8000-000000000004')->>'status'), 'no_open_proposal', 'sem proposta aberta: no_open_proposal');
select is((public.eva_vendedor_primeiro_contato_enfileirar('e3100000-0000-4000-8000-000000000001', 'e3600000-0000-4000-8000-000000000005')->>'status'), 'opted_out', 'cliente que pediu SAIR: opted_out');
select is((public.eva_vendedor_primeiro_contato_enfileirar('e3100000-0000-4000-8000-000000000001', 'e3600000-0000-4000-8000-000000000006')->>'status'), 'has_conversation',
  'o número já escreveu: has_conversation (fluxo normal)');
select is((public.eva_vendedor_primeiro_contato_enfileirar('e3100000-0000-4000-8000-000000000001', 'e3600000-0000-4000-8000-000000000001')->>'status'), 'queued', 'venda da própria vendedora: queued');
select is((public.eva_vendedor_primeiro_contato_enfileirar('e3100000-0000-4000-8000-000000000001', 'e3600000-0000-4000-8000-000000000001')->>'status'), 'already_sent', 'segundo pedido: already_sent');
reset role;

select ok(exists (select 1 from private.eva_sale_audits c
    join private.eva_sales_proposal_links l on l.id = c.link_id
   where c.lead_id = 'e3600000-0000-4000-8000-000000000001' and c.status = 'pending'
     and l.channel = 'SELLER' and l.delivery_status = 'PENDING'),
  'confirmação pendente com o link da proposta na fila de entrega de hoje');
select set_config('test.link', (select link_id::text from private.eva_sale_audits
  where lead_id = 'e3600000-0000-4000-8000-000000000001'), true);

-- ── Entrega: texto vem do banco ──────────────────────────────────────────────────────────
select ok((select bool_and(row ->> 'messageTemplate' like 'Oi, Carla! Aqui é a Eva, da MobiMedical, conferindo a sua contratação.%'
      and position('Você acabou de contratar com Ana o plano' in row ->> 'messageTemplate') > 0
      and position('pago por PIX.' in row ->> 'messageTemplate') > 0
      and position('Para confirmar, toque no link: {{link}}' in row ->> 'messageTemplate') > 0
      and position('NÃO RECONHEÇO' in row ->> 'messageTemplate') > 0
      and position('SAIR' in row ->> 'messageTemplate') > 0)
    from jsonb_array_elements(private.eva_sales_proposal_deliveries_claim_at(20, pg_temp.at(0, '12:00'))) row
   where row ->> 'linkId' = current_setting('test.link')),
  'o claim da proposta entrega o texto da auditoria (cliente, vendedora, plano, valor, pagamento, link, NÃO RECONHEÇO, SAIR)');

-- ── Exceção da barreira 5 ────────────────────────────────────────────────────────────────
select is(pg_temp.tx('flow_crm'), 'destination_not_in_test_list',
  'entrega da confirmação passa a barreira 5 e para no modo de teste (barreira 6 vale)');
select is(pg_temp.tx('cobranca'), 'destination_whatsapp_not_validated',
  'qualquer outro motivo continua barrado na barreira 5');
select ok(private.eva_whatsapp_transactional_test_destination_add(
  'e3100000-0000-4000-8000-000000000001', '5541988810001', interval '7 days', 'teste e3') is not null,
  'número de teste entra na allowlist de teste');
select is(pg_temp.tx('flow_crm'), 'allowed', 'confirmação liberada no horário com o número de teste');
select is(pg_temp.tx('flow_crm', null, pg_temp.at(0, '20:30')), 'outside_window',
  '20h30: fora do horário (barreira 7 vale)');

set local session_replication_role = replica;
insert into public.message_delivery_outbox(id, device_id, source, idempotency_key, content, status) values
  ('e3500000-0000-4000-8000-000000000001', 'e3300000-0000-4000-8000-000000000001', 'followup',
   'link:e3-outro:1', 'outro envio', 'pending'),
  ('e3500000-0000-4000-8000-000000000002', 'e3300000-0000-4000-8000-000000000001', 'followup',
   'proposta:' || current_setting('test.link') || ':1', 'confirmação', 'pending');
set local session_replication_role = origin;

select is(pg_temp.tx('flow_crm', 'e3500000-0000-4000-8000-000000000001'), 'destination_whatsapp_not_validated',
  'reserva de outro envio (não é a entrega da proposta) não usa a exceção');
select is(pg_temp.tx('flow_crm', 'e3500000-0000-4000-8000-000000000002'), 'reserved',
  'reserva da entrega da proposta: registrada');
select ok(exists (select 1 from private.eva_whatsapp_transactional_log log
    where log.outbox_id = 'e3500000-0000-4000-8000-000000000002' and log.reason = 'auditoria_venda')
  and exists (select 1 from private.eva_sale_audits c
    where c.link_id::text = current_setting('test.link') and c.status = 'reserved'
      and c.outbox_id = 'e3500000-0000-4000-8000-000000000002'),
  'envio registrado na faixa com o motivo auditoria_venda e confirmação reservada');
select is(pg_temp.tx('flow_crm', 'e3500000-0000-4000-8000-000000000002'), 'already_reserved',
  'mesma reserva: idempotente');
select is(pg_temp.tx('flow_crm'), 'destination_whatsapp_not_validated',
  'uma vez por venda: depois de reservada, a exceção não abre de novo');

-- ── Origem da venda: whatsapp_eva não dispara; as outras disparam, uma vez ──────────────
create function pg_temp.audit_twice(p_lead uuid) returns text language sql as $$
  select (private.eva_sale_audit_enqueue('e3100000-0000-4000-8000-000000000001', p_lead) ->> 'status')
    || '/' || (private.eva_sale_audit_enqueue('e3100000-0000-4000-8000-000000000001', p_lead) ->> 'status')
$$;
create function pg_temp.origin(p_lead uuid) returns text language sql as $$
  select private.eva_sale_origin('e3100000-0000-4000-8000-000000000001', p_lead)
$$;
select is(pg_temp.origin('e3600000-0000-4000-8000-000000000001'), 'seller_portal',
  'seller_portal: lead criado pela vendedora no portal (auditoria já disparada acima)');
select is(pg_temp.origin('e3800000-0000-4000-8000-000000000001') || ':'
  || pg_temp.audit_twice('e3800000-0000-4000-8000-000000000001'), 'field_sale:queued/already_sent',
  'field_sale: dispara uma vez');
select is(pg_temp.origin('e3800000-0000-4000-8000-000000000002') || ':'
  || pg_temp.audit_twice('e3800000-0000-4000-8000-000000000002'), 'partner_api:origin_not_audited/origin_not_audited',
  'partner_api: nunca dispara (auditoria só do PAP)');
select is(pg_temp.origin('e3800000-0000-4000-8000-000000000003') || ':'
  || pg_temp.audit_twice('e3800000-0000-4000-8000-000000000003'), 'manual:queued/already_sent',
  'manual: dispara uma vez');
select is(pg_temp.origin('e3800000-0000-4000-8000-000000000004') || ':'
  || pg_temp.audit_twice('e3800000-0000-4000-8000-000000000004'), 'import:origin_not_audited/origin_not_audited',
  'import: nunca dispara (auditoria só do PAP)');
select is(pg_temp.origin('e3800000-0000-4000-8000-000000000005') || ':'
  || pg_temp.audit_twice('e3800000-0000-4000-8000-000000000005'), 'other:queued/already_sent',
  'other (na dúvida): dispara uma vez');
select is(pg_temp.origin('e3800000-0000-4000-8000-000000000006') || ':'
  || pg_temp.audit_twice('e3800000-0000-4000-8000-000000000006')
  || ':' || (select count(*)::text from private.eva_sale_audits
              where lead_id = 'e3800000-0000-4000-8000-000000000006'),
  'whatsapp_eva:has_conversation/has_conversation:0',
  'whatsapp_eva: venda que nasceu na conversa com a Eva não dispara');

-- ── Cotas contra abuso e uma vez por número ─────────────────────────────────────────────
-- L9a: mesmo número do L1 (já auditado); L9b: lead da Ana; L9c: lead sem vendedor.
set local session_replication_role = replica;
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number,
  assigned_seller_id) values
  ('e3900000-0000-4000-8000-000000000001', 'e3100000-0000-4000-8000-000000000001',
   'e3610000-0000-4000-8000-000000000001', 'e3620000-0000-4000-8000-000000000001',
   'Mesmo Numero', '5541988810001', null),
  ('e3900000-0000-4000-8000-000000000002', 'e3100000-0000-4000-8000-000000000001',
   'e3610000-0000-4000-8000-000000000001', 'e3620000-0000-4000-8000-000000000001',
   'Cota Vendedor', '5541988830002', 'e3000000-0000-4000-8000-000000000001'),
  ('e3900000-0000-4000-8000-000000000003', 'e3100000-0000-4000-8000-000000000001',
   'e3610000-0000-4000-8000-000000000001', 'e3620000-0000-4000-8000-000000000001',
   'Cota Empresa', '5541988830003', null);
insert into public.crm_lead_audit_events(empresa_id, lead_id, actor_user_id, source, action, metadata)
values ('e3100000-0000-4000-8000-000000000001', 'e3900000-0000-4000-8000-000000000002',
  'e3000000-0000-4000-8000-000000000001', 'crm', 'lead_created',
  '{"assigned_seller_id":"e3000000-0000-4000-8000-000000000001"}');
insert into private.eva_seller_sale_provenance(lead_id, empresa_id, seller_id, origin)
values ('e3900000-0000-4000-8000-000000000002', 'e3100000-0000-4000-8000-000000000001',
  'e3000000-0000-4000-8000-000000000001', 'seller_portal');
set local session_replication_role = origin;
insert into private.eva_sales_proposals(empresa_id, lead_id, seller_user_id, customer_kind, plan_code,
  lives, unit_amount_cents, monthly_amount_cents, price_tier, billing_mode, holder_cpf_digits, status,
  valid_until, sent_at)
select 'e3100000-0000-4000-8000-000000000001', ('e3900000-0000-4000-8000-00000000000' || n)::uuid,
  'e3000000-0000-4000-8000-000000000001', 'PERSON', 'INDIVIDUAL', 1, 3990, 3990, '{"source":"fixture"}',
  'PREPAID', '11144477735', 'SENT', private.eva_sales_proposal_today() + 7, now()
from generate_series(1, 3) n;

select is(private.eva_sale_audit_enqueue('e3100000-0000-4000-8000-000000000001',
    'e3900000-0000-4000-8000-000000000001') ->> 'status', 'already_sent_phone',
  'uma vez por número: outro lead com o mesmo telefone dentro da janela de 7 dias não recebe');
update private.eva_feature_flag_overrides set config = config || '{"seller_per_day":1}'
 where empresa_id = 'e3100000-0000-4000-8000-000000000001' and flag_key = 'eva.vender_primeiro_contato';
select is(private.eva_sale_audit_enqueue('e3100000-0000-4000-8000-000000000001',
    'e3900000-0000-4000-8000-000000000002', null, 'e3000000-0000-4000-8000-000000000001') ->> 'status',
  'limit_seller_day', 'cota diária do vendedor (config da empresa) estourada: limit_seller_day');
update private.eva_feature_flag_overrides set config = config || jsonb_build_object('company_per_day',
    (select count(*) from private.eva_sale_audits where empresa_id = 'e3100000-0000-4000-8000-000000000001'))
 where empresa_id = 'e3100000-0000-4000-8000-000000000001' and flag_key = 'eva.vender_primeiro_contato';
select is(private.eva_sale_audit_enqueue('e3100000-0000-4000-8000-000000000001',
    'e3900000-0000-4000-8000-000000000003') ->> 'status',
  'limit_company_day', 'cota diária da empresa (config da empresa) estourada: limit_company_day');

select * from finish();
rollback;
