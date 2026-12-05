-- 20261113600000 (Eva Vende V1.1): auditoria de venda só para venda do PAP, não para o funil.
-- Decisão do dono (09/11). Regra única private.eva_sale_audit_applies: origem em audit_origins
-- (padrão ["field_sale"]) ou seller_portal/manual de vendedor com work_mode = 'field'
-- (audit_field_sellers, padrão true). whatsapp_eva, import e partner_api nunca.
-- Fixtures sintéticas, desfeitas no rollback.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select plan(14);

-- ── Fixture ──────────────────────────────────────────────────────────────────────────────
-- Vendedora A (interna, portal = funil) e vendedor B (campo/PAP).
insert into auth.users(id, aud, role, email, created_at, updated_at) values
  ('ad000000-0000-4000-8000-000000000001', 'authenticated', 'authenticated', 'ad-ana@example.invalid', now(), now()),
  ('ad000000-0000-4000-8000-000000000002', 'authenticated', 'authenticated', 'ad-beto@example.invalid', now(), now())
on conflict (id) do nothing;
insert into public.profiles(id, name, active) values
  ('ad000000-0000-4000-8000-000000000001', 'Ana Interna', true),
  ('ad000000-0000-4000-8000-000000000002', 'Beto Campo', true)
on conflict (id) do update set name = excluded.name, active = true;
insert into public.eva_products(code, name, status, sales_enabled, billing_enabled)
values ('MOBIMEDICAL', 'MobiMedical', 'active', true, true)
on conflict (code) do update set status = 'active';

set local session_replication_role = replica;
insert into public.crm_empresas(id, name, slug, active) values
  ('ad100000-0000-4000-8000-000000000001', 'AD empresa', 'ad-auditoria-origens', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('ad100000-0000-4000-8000-000000000001', 'ad000000-0000-4000-8000-000000000001', 'seller', true),
  ('ad100000-0000-4000-8000-000000000001', 'ad000000-0000-4000-8000-000000000002', 'seller', true);
insert into private.eva_sales_seller_profiles(empresa_id, seller_user_id, employment_type, work_mode, active) values
  ('ad100000-0000-4000-8000-000000000001', 'ad000000-0000-4000-8000-000000000001', 'CLT', 'internal', true),
  ('ad100000-0000-4000-8000-000000000001', 'ad000000-0000-4000-8000-000000000002', 'PJ', 'field', true);
-- L1 campo (field_sale, da Ana), L2 portal Ana, L3 portal Beto, L4 portal Ana (gatilho),
-- L5 portal Beto (gatilho), L6 portal Ana (override), L7 nasceu na conversa com a Eva.
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number,
  assigned_seller_id, routing_source)
select ('ad600000-0000-4000-8000-00000000000' || n)::uuid, 'ad100000-0000-4000-8000-000000000001',
  'ad610000-0000-4000-8000-000000000001', 'ad620000-0000-4000-8000-000000000001',
  'Cliente ' || n, '554198894000' || n,
  case when n in (3, 5) then 'ad000000-0000-4000-8000-000000000002'::uuid
       when n = 7 then null
       else 'ad000000-0000-4000-8000-000000000001'::uuid end,
  case when n = 1 then 'field_sale' end
from generate_series(1, 7) n;
-- O que o portal grava (gatilho de auditoria do lead e prova de origem, 20261113000000).
insert into public.crm_lead_audit_events(empresa_id, lead_id, actor_user_id, source, action, metadata)
select lead.empresa_id, lead.id, lead.assigned_seller_id, 'crm', 'lead_created',
       jsonb_build_object('assigned_seller_id', lead.assigned_seller_id)
  from public.crm_leads lead
 where lead.id::text like 'ad600000-%' and lead.assigned_seller_id is not null;
insert into private.eva_seller_sale_provenance(lead_id, empresa_id, seller_id, origin)
select lead.id, lead.empresa_id, lead.assigned_seller_id, 'seller_portal'
  from public.crm_leads lead
 where lead.id::text like 'ad600000-%' and lead.routing_source is null and lead.assigned_seller_id is not null;
set local session_replication_role = origin;

insert into private.eva_sales_proposal_price_tiers(empresa_id, customer_kind, plan_code, min_lives,
  max_lives, unit_amount_cents, source, effective_from)
values ('ad100000-0000-4000-8000-000000000001', 'PERSON', 'INDIVIDUAL', 1, 1, 3990, 'fixture', date '2026-10-01');
create function pg_temp.prop(p_lead integer, p_origin_channel text default 'SELLER') returns void language sql as $$
  insert into private.eva_sales_proposals(id, empresa_id, lead_id, seller_user_id, customer_kind, plan_code,
    lives, unit_amount_cents, monthly_amount_cents, price_tier, billing_mode, holder_cpf_digits, status,
    valid_until, sent_at, origin_channel)
  select ('ad700000-0000-4000-8000-00000000000' || p_lead)::uuid, lead.empresa_id, lead.id,
    coalesce(lead.assigned_seller_id, 'ad000000-0000-4000-8000-000000000001'), 'PERSON', 'INDIVIDUAL',
    1, 3990, 3990, '{"source":"fixture"}', 'PREPAID', '11144477735', 'SENT',
    private.eva_sales_proposal_today() + 7, now(), p_origin_channel
    from public.crm_leads lead where lead.id = ('ad600000-0000-4000-8000-00000000000' || p_lead)::uuid
$$;
create function pg_temp.enqueue(p_lead integer, p_actor uuid default null) returns jsonb language sql as $$
  select private.eva_sale_audit_enqueue('ad100000-0000-4000-8000-000000000001',
    ('ad600000-0000-4000-8000-00000000000' || p_lead)::uuid, null, p_actor)
$$;
create function pg_temp.audits(p_lead integer) returns integer language sql as $$
  select count(*)::int from private.eva_sale_audits
   where lead_id = ('ad600000-0000-4000-8000-00000000000' || p_lead)::uuid
$$;
create function pg_temp.skipped(p_lead integer) returns text language sql as $$
  select string_agg((payload ->> 'origin') || '|' || coalesce(payload ->> 'sellerWorkMode', '-'), ',')
    from public.eva_event_ledger
   where event_type = 'sale_audit.skipped_origin'
     and payload ->> 'leadId' = ('ad600000-0000-4000-8000-00000000000' || p_lead)
$$;

-- Propostas do caminho direto antes de ligar o gatilho (agente J desligado: não enfileira).
select pg_temp.prop(1);
select pg_temp.prop(2);
select pg_temp.prop(3);
select pg_temp.prop(6);
select pg_temp.prop(7, 'EVA');

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled) values
  ('ad100000-0000-4000-8000-000000000001', 'eva.vender_primeiro_contato', true),
  ('ad100000-0000-4000-8000-000000000001', 'eva.whatsapp_transacional', true),
  ('ad100000-0000-4000-8000-000000000001', 'eva.proposta_profissional', true)
on conflict (empresa_id, flag_key) do update set enabled = true, config = '{}'::jsonb;

-- ── Padrão e acesso ──────────────────────────────────────────────────────────────────────
select is((select config -> 'audit_origins' from private.eva_feature_flag_defaults
            where flag_key = 'eva.vender_primeiro_contato'), '["field_sale"]'::jsonb,
  'padrão da flag: audit_origins = ["field_sale"]');
select is((select config ->> 'audit_field_sellers' from private.eva_feature_flag_defaults
            where flag_key = 'eva.vender_primeiro_contato'), 'true',
  'padrão da flag: audit_field_sellers = true');
select ok(not exists (select 1 from unnest(array['anon', 'authenticated', 'service_role']) r(role_name)
    where has_function_privilege(r.role_name, 'private.eva_sale_audit_origins(uuid)', 'EXECUTE')
       or has_function_privilege(r.role_name, 'private.eva_sale_audit_seller_mode(uuid,uuid,uuid)', 'EXECUTE')
       or has_function_privilege(r.role_name, 'private.eva_sale_audit_applies(uuid,uuid,text,uuid)', 'EXECUTE')),
  'as funções da regra não têm EXECUTE para os papéis da API');

-- ── Enqueue (caminho direto) ─────────────────────────────────────────────────────────────
select is(pg_temp.enqueue(1) ->> 'status', 'queued', 'venda de campo (field_sale) enfileira');
select is(pg_temp.enqueue(2) ->> 'status', 'origin_not_audited',
  'portal por vendedora interna (funil): origin_not_audited');
select is((select (r ->> 'origin') || '|' || (r ->> 'sellerWorkMode') || '|' || pg_temp.audits(2)
    from pg_temp.enqueue(2) as t(r)), 'seller_portal|internal|0',
  'origin_not_audited traz a origem e a modalidade do vendedor, sem auditoria');
select is(pg_temp.enqueue(3, 'ad000000-0000-4000-8000-000000000002') ->> 'status', 'queued',
  'portal por vendedor de campo (work_mode field) enfileira');

-- ── Gatilho ──────────────────────────────────────────────────────────────────────────────
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('ad100000-0000-4000-8000-000000000001', 'eva.vender_agente_onboarding', true);
select pg_temp.prop(4);
select pg_temp.prop(5);
select is(pg_temp.skipped(4) || '#' || pg_temp.audits(4), 'seller_portal|internal#0',
  'gatilho: portal por vendedora interna grava sale_audit.skipped_origin e não enfileira');
select is(coalesce(pg_temp.skipped(5), '-') || '#' || pg_temp.audits(5), '-#1',
  'gatilho: portal por vendedor de campo enfileira a auditoria');

-- ── Override da empresa ──────────────────────────────────────────────────────────────────
update private.eva_feature_flag_overrides set config = '{"audit_origins":["field_sale","seller_portal"]}'::jsonb
 where empresa_id = 'ad100000-0000-4000-8000-000000000001' and flag_key = 'eva.vender_primeiro_contato';
select is(pg_temp.enqueue(6) ->> 'status', 'queued',
  'override audit_origins com seller_portal: o portal da vendedora interna passa a enfileirar');

update private.eva_feature_flag_overrides
   set config = '{"audit_origins":["field_sale","seller_portal","whatsapp_eva","import","partner_api"]}'::jsonb
 where empresa_id = 'ad100000-0000-4000-8000-000000000001' and flag_key = 'eva.vender_primeiro_contato';
select is((pg_temp.enqueue(7) ->> 'status') || '|' || pg_temp.audits(7), 'has_conversation|0',
  'whatsapp_eva nunca audita, mesmo na lista da empresa');
select is(private.eva_sale_audit_origins('ad100000-0000-4000-8000-000000000001'),
  array['field_sale', 'seller_portal'], 'a lista efetiva descarta whatsapp_eva, import e partner_api');
select ok(not private.eva_sale_audit_applies('ad100000-0000-4000-8000-000000000001',
    'ad600000-0000-4000-8000-000000000007', 'whatsapp_eva', null)
  and not private.eva_sale_audit_applies('ad100000-0000-4000-8000-000000000001',
    'ad600000-0000-4000-8000-000000000002', 'import', null)
  and not private.eva_sale_audit_applies('ad100000-0000-4000-8000-000000000001',
    'ad600000-0000-4000-8000-000000000002', 'partner_api', null),
  'a regra nunca vale para whatsapp_eva, import e partner_api');

update private.eva_feature_flag_overrides set config = '{"audit_field_sellers":false}'::jsonb
 where empresa_id = 'ad100000-0000-4000-8000-000000000001' and flag_key = 'eva.vender_primeiro_contato';
select ok(not private.eva_sale_audit_applies('ad100000-0000-4000-8000-000000000001',
    'ad600000-0000-4000-8000-000000000005', 'seller_portal', 'ad000000-0000-4000-8000-000000000002'),
  'audit_field_sellers false: o portal do vendedor de campo deixa de auditar');

select * from finish();
rollback;
