-- Frente G5 (26/10/2026): WhatsApp de entrada.
--   20261026190500: mensagem de telefone com lead arquivado não dá erro; vira 'archived_lead'.
--   20261026190600: opt-out registrado sempre (com e sem conversa), por produto com a flag.
--   20261026190700: renovação de campaign_reply vencido recusada.
-- Fixtures sintéticas, desfeitas no rollback.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('e5000000-0000-4000-8000-000000000001', 'g5-owner@example.invalid')
on conflict (id) do nothing;

set local session_replication_role = replica;

insert into public.crm_empresas(id, name, slug, active) values
  ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'MobiMedical', 'g5-mobimedical-fixture', true)
on conflict (id) do nothing;
insert into public.crm_empresas(id, name, slug, active) values
  ('e5100000-0000-4000-8000-000000000001', 'G5 empresa', 'g5-empresa-fixture', true);

insert into public.pipelines(id, name, owner_id, position, empresa_id, product_key) values
  ('e5150000-0000-4000-8000-000000000001', 'G5 MobiMedical', 'e5000000-0000-4000-8000-000000000001', 0,
   '8669ed16-61bf-41e1-a95a-35d27ea2972e', 'MOBIMEDICAL'),
  ('e5150000-0000-4000-8000-000000000002', 'G5 Telemedicina', 'e5000000-0000-4000-8000-000000000001', 0,
   'e5100000-0000-4000-8000-000000000001', 'MOBIMEDICAL'),
  ('e5150000-0000-4000-8000-000000000003', 'G5 FreeMobi', 'e5000000-0000-4000-8000-000000000001', 0,
   'e5100000-0000-4000-8000-000000000001', 'FREEMOBI');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
  ('e5160000-0000-4000-8000-000000000001', 'e5150000-0000-4000-8000-000000000001', 'Entrada', 0, 'slate',
   '8669ed16-61bf-41e1-a95a-35d27ea2972e');

insert into public.agents(id, user_id, name, type, status, llm_provider, crm_enabled,
  crm_pipeline_id, crm_default_stage_id, crm_assignment, empresa_id) values
  ('e5200000-0000-4000-8000-000000000001', 'e5000000-0000-4000-8000-000000000001', 'G5 receptivo MM',
   'receptive', 'active', 'openai', true, 'e5150000-0000-4000-8000-000000000001',
   'e5160000-0000-4000-8000-000000000001', 'unassigned', '8669ed16-61bf-41e1-a95a-35d27ea2972e'),
  ('e5200000-0000-4000-8000-000000000002', 'e5000000-0000-4000-8000-000000000001', 'G5 campanha tele',
   'prospecting', 'active', 'openai', false, 'e5150000-0000-4000-8000-000000000002', null, 'unassigned',
   'e5100000-0000-4000-8000-000000000001'),
  ('e5200000-0000-4000-8000-000000000003', 'e5000000-0000-4000-8000-000000000001', 'G5 campanha freemobi',
   'prospecting', 'active', 'openai', false, 'e5150000-0000-4000-8000-000000000003', null, 'unassigned',
   'e5100000-0000-4000-8000-000000000001');

insert into public.devices(id, user_id, name, instance_name, provider, status) values
  ('e5300000-0000-4000-8000-000000000001', 'e5000000-0000-4000-8000-000000000001', 'G5 chip tele', 'g5chiptele', 'uazapi', 'connected'),
  ('e5300000-0000-4000-8000-000000000002', 'e5000000-0000-4000-8000-000000000001', 'G5 chip freemobi', 'g5chipfreemobi', 'uazapi', 'connected'),
  ('e5300000-0000-4000-8000-000000000003', 'e5000000-0000-4000-8000-000000000001', 'G5 chip solto', 'g5chipsolto', 'uazapi', 'connected');
insert into public.device_empresa_assignments(device_id, empresa_id, product_key) values
  ('e5300000-0000-4000-8000-000000000001', 'e5100000-0000-4000-8000-000000000001', 'MOBIMEDICAL'),
  ('e5300000-0000-4000-8000-000000000002', 'e5100000-0000-4000-8000-000000000001', 'FREEMOBI');

-- Lead arquivado da MobiMedical dono da identidade do telefone 5541988770101.
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number,
  position, lifecycle_status) values
  ('e5400000-0000-4000-8000-000000000001', '8669ed16-61bf-41e1-a95a-35d27ea2972e',
   'e5150000-0000-4000-8000-000000000001', 'e5160000-0000-4000-8000-000000000001', 'Arquivado',
   '5541988770101', 0, 'archived');
insert into public.crm_lead_identities(empresa_id, lead_id, kind, canonical_value, display_value) values
  ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'e5400000-0000-4000-8000-000000000001', 'phone',
   '5541988770101', '5541988770101');

insert into public.conversations(id, agent_id, device_id, contact_number, contact_name, empresa_id, created_at) values
  ('e5500000-0000-4000-8000-000000000001', 'e5200000-0000-4000-8000-000000000001', null,
   '5541988770101', 'Arquivado volta', '8669ed16-61bf-41e1-a95a-35d27ea2972e', now()),
  ('e5500000-0000-4000-8000-000000000002', 'e5200000-0000-4000-8000-000000000002',
   'e5300000-0000-4000-8000-000000000001', '5541988770202', 'Sai da tele',
   'e5100000-0000-4000-8000-000000000001', now());
insert into public.messages(id, conversation_id, role, content, created_at) values
  ('e5600000-0000-4000-8000-000000000001', 'e5500000-0000-4000-8000-000000000001', 'user', 'Oi, voltei', now());

insert into public.blast_campaigns(id, agent_id, user_id, empresa_id, name, status, approval_status) values
  ('e5700000-0000-4000-8000-000000000001', 'e5200000-0000-4000-8000-000000000002',
   'e5000000-0000-4000-8000-000000000001', 'e5100000-0000-4000-8000-000000000001', 'G5 tele', 'running', 'approved'),
  ('e5700000-0000-4000-8000-000000000002', 'e5200000-0000-4000-8000-000000000003',
   'e5000000-0000-4000-8000-000000000001', 'e5100000-0000-4000-8000-000000000001', 'G5 freemobi', 'running', 'approved');
insert into public.blast_contacts(id, campaign_id, phone, status) values
  ('e5800000-0000-4000-8000-000000000001', 'e5700000-0000-4000-8000-000000000001', '5541988770202', 'pending'),
  ('e5800000-0000-4000-8000-000000000002', 'e5700000-0000-4000-8000-000000000002', '5541988770202', 'pending');

set local session_replication_role = origin;

update private.eva_crm_lead_materialization_cutover
   set new_event_not_before = now() - interval '1 hour'
 where singleton;
alter table public.crm_leads add column if not exists routing_status text;
alter table public.crm_leads add column if not exists routing_source text;
alter table public.crm_leads add column if not exists routing_due_at timestamptz;

-- ── 1. Lead arquivado ───────────────────────────────────────────────────────────────────
select extensions.lives_ok(
  $$select public.eva_crm_materialize_lead_for_new_message('e5600000-0000-4000-8000-000000000001')$$,
  'a message from a phone owned by an archived lead does not raise');
select extensions.is(
  (select concat_ws('|', outcome, coalesce(lead_id::text, 'none'))
     from private.eva_crm_lead_materialization_events
    where message_id = 'e5600000-0000-4000-8000-000000000001'),
  'archived_lead|none',
  'the event is recorded as archived_lead, without a lead');
select extensions.is(
  (select lifecycle_status from public.crm_leads where id = 'e5400000-0000-4000-8000-000000000001'),
  'archived', 'the archived lead stays archived');
select extensions.is(
  (select count(*)::int from public.messages where id = 'e5600000-0000-4000-8000-000000000001'),
  1, 'the message is kept');
select extensions.is(
  public.eva_crm_materialize_lead_for_new_message('e5600000-0000-4000-8000-000000000001'),
  null::uuid, 'a replay is idempotent');

-- ── 2. Opt-out com a flag desligada: desde 20261031241700 (decisão do dono) já vale só para
-- o produto da conversa, com ou sem a flag ────────────────────────────────────────────────
select extensions.is(
  (public.eva_record_inbound_optout('e5100000-0000-4000-8000-000000000001',
     'e5500000-0000-4000-8000-000000000002', '5541988770202', 'Pediu para sair', 'g5_test',
     repeat('a', 64)) ->> 'scope'),
  'product', 'flag off: the opt-out covers the conversation product (owner decision 29/10)');
select extensions.is(
  (select concat_ws('|', product_key, device_id::text) from public.crm_contact_optout_audit
    where event_key = repeat('a', 64)),
  'MOBIMEDICAL|e5300000-0000-4000-8000-000000000001',
  'the audit records the chip and its product');
select extensions.is(
  (select count(*)::int from public.blast_contacts
    where id in ('e5800000-0000-4000-8000-000000000001', 'e5800000-0000-4000-8000-000000000002')
      and status = 'cancelled'),
  1, 'flag off: only pending sends of the same product are cancelled');

-- ── 3. Flag ligada: vale só para o produto do chip ───────────────────────────────────────
set local session_replication_role = replica;
update public.crm_contact_suppressions set active = false, lifted_at = now()
 where empresa_id = 'e5100000-0000-4000-8000-000000000001';
update public.blast_contacts set status = 'pending'
 where id in ('e5800000-0000-4000-8000-000000000001', 'e5800000-0000-4000-8000-000000000002');
set local session_replication_role = origin;
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('e5100000-0000-4000-8000-000000000001', 'eva.optout_por_produto', true);

select extensions.is(
  (public.eva_record_inbound_optout('e5100000-0000-4000-8000-000000000001',
     'e5500000-0000-4000-8000-000000000002', '5541988770202', 'Pediu para sair', 'g5_test',
     repeat('b', 64)) ->> 'product_key'),
  'MOBIMEDICAL', 'flag on: the opt-out is for the chip''s product');
select extensions.is(
  (select string_agg(coalesce(product_key, 'all'), ',') from public.crm_contact_suppressions
    where empresa_id = 'e5100000-0000-4000-8000-000000000001' and active),
  'MOBIMEDICAL', 'one active suppression, for that product only');
select extensions.is(
  (select string_agg(id::text || ':' || status::text, ',' order by id) from public.blast_contacts
    where id in ('e5800000-0000-4000-8000-000000000001', 'e5800000-0000-4000-8000-000000000002')),
  'e5800000-0000-4000-8000-000000000001:cancelled,e5800000-0000-4000-8000-000000000002:pending',
  'only the campaign of the same product is cancelled');

-- A replay records nothing new.
select extensions.is(
  (public.eva_record_inbound_optout('e5100000-0000-4000-8000-000000000001',
     'e5500000-0000-4000-8000-000000000002', '5541988770202', 'Pediu para sair', 'g5_test',
     repeat('b', 64)) ->> 'recorded'),
  'false', 'a webhook replay is a no-op');

-- ── 4. Sem agente: registra pela empresa do chip ─────────────────────────────────────────
-- Sem conversa não há produto do funil: na dúvida bloqueia, a supressão vale para todos os
-- produtos (20261031241700), sempre na empresa do chip.
select extensions.is(
  (select r ->> 'scope' || ':' || coalesce(r ->> 'product_key', 'all')
     from (select public.eva_record_unrouted_inbound_optout('e5300000-0000-4000-8000-000000000002',
       '5541988770303', 'Pediu para sair', 'g5_test', repeat('c', 64)) as r) x),
  'all_products:all', 'an opt-out to a chip without agent is recorded for the chip''s tenant, for every product');
select extensions.is(
  (select count(*)::int from public.crm_contact_optout_audit
    where event_key = repeat('c', 64) and conversation_id is null
      and empresa_id = 'e5100000-0000-4000-8000-000000000001'),
  1, 'the audit has no conversation');
select extensions.is(
  (public.eva_record_unrouted_inbound_optout('e5300000-0000-4000-8000-000000000003',
     '5541988770303', 'Pediu para sair', 'g5_test', repeat('d', 64)) ->> 'reason'),
  'device_without_tenant', 'a chip without tenant records nothing and does not raise');

-- Global opt-out covers a later product opt-out.
delete from private.eva_feature_flag_overrides
 where empresa_id = 'e5100000-0000-4000-8000-000000000001' and flag_key = 'eva.optout_por_produto';
select public.eva_record_unrouted_inbound_optout('e5300000-0000-4000-8000-000000000002',
  '5541988770404', 'Pediu para sair', 'g5_test', repeat('e', 64));
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('e5100000-0000-4000-8000-000000000001', 'eva.optout_por_produto', true);
select public.eva_record_unrouted_inbound_optout('e5300000-0000-4000-8000-000000000002',
  '5541988770404', 'Pediu para sair', 'g5_test', repeat('f', 64));
select extensions.is(
  (select count(*)::int from public.crm_contact_suppressions
    where empresa_id = 'e5100000-0000-4000-8000-000000000001' and active
      and destination_hash = encode(extensions.digest('5541988770404', 'sha256'), 'hex')),
  1, 'an all-products opt-out already covers the product one');

-- ── 5. Privilégios ───────────────────────────────────────────────────────────────────────
select extensions.ok(
  not has_function_privilege('authenticated', 'public.eva_record_unrouted_inbound_optout(uuid,text,text,text,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_record_unrouted_inbound_optout(uuid,text,text,text,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'private.eva_record_inbound_optout_core(uuid,uuid,uuid,text,text,text,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_record_inbound_optout(uuid,uuid,text,text,text,text)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.eva_record_unrouted_inbound_optout(uuid,text,text,text,text)', 'EXECUTE'),
  'opt-out RPCs are service_role only');

-- ── 6. Renovação de campaign_reply vencido ───────────────────────────────────────────────
select extensions.ok(
  pg_get_functiondef('public.eva_whatsapp_reply_scope_renew(uuid,uuid,timestamptz,text,text)'::regprocedure)
    like '%whatsapp_reply_scope_campaign_reply_expired%',
  'renewal refuses an expired campaign_reply scope');
select extensions.is(
  (select count(*)::int from private.eva_whatsapp_agent_reply_scopes
    where route_kind = 'campaign_reply' and active and expires_at <= now()),
  0, 'no expired campaign_reply scope stays active');

select * from extensions.finish();
rollback;
