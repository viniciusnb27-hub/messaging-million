-- crm-inbound-lead (26/10/2026), duas correções. Fixtures sintéticas, desfeitas no rollback.
--   1. Telefone/e-mail de lead arquivado da MobiMedical: a sequência da Edge Function (lead novo
--      sem contato, identidades passam para o lead novo, contato gravado depois) não esbarra na
--      trava do arquivamento, e o lead arquivado fica como estava.
--   2. 20261028120000: a preferência de WhatsApp mandada pelo site (source 'site_mobimedical')
--      fica como veio; opt-out, supressão e as demais fontes não mudam.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('ec000000-0000-4000-8000-000000000001', 'inbound-arquivado-owner@example.invalid')
on conflict (id) do nothing;

set local session_replication_role = replica;

insert into public.crm_empresas(id, name, slug, active) values
  ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'MobiMedical', 'inbound-arquivado-mobimedical-fixture', true)
on conflict (id) do nothing;
insert into public.crm_empresas(id, name, slug, active) values
  ('ec100000-0000-4000-8000-000000000001', 'Empresa sintética do site', 'inbound-site-fixture', true);

insert into public.pipelines(id, name, owner_id, position, empresa_id) values
  ('ec150000-0000-4000-8000-000000000001', 'Funil MM sintético', 'ec000000-0000-4000-8000-000000000001', 0,
   '8669ed16-61bf-41e1-a95a-35d27ea2972e'),
  ('ec150000-0000-4000-8000-000000000002', 'Funil site sintético', 'ec000000-0000-4000-8000-000000000001', 0,
   'ec100000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
  ('ec160000-0000-4000-8000-000000000001', 'ec150000-0000-4000-8000-000000000001', 'Entrada', 0, 'slate',
   '8669ed16-61bf-41e1-a95a-35d27ea2972e'),
  ('ec160000-0000-4000-8000-000000000002', 'ec150000-0000-4000-8000-000000000002', 'Entrada', 0, 'slate',
   'ec100000-0000-4000-8000-000000000001');

-- Lead arquivado da MobiMedical, dono do telefone e do e-mail.
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number,
  primary_email, position, lifecycle_status, updated_at) values
  ('ec400000-0000-4000-8000-000000000001', '8669ed16-61bf-41e1-a95a-35d27ea2972e',
   'ec150000-0000-4000-8000-000000000001', 'ec160000-0000-4000-8000-000000000001', 'Arquivado',
   '5541977660101', 'arquivado@example.invalid', 0, 'archived', '2026-10-08 12:00:00+00');
insert into public.crm_lead_identities(empresa_id, lead_id, kind, canonical_value, display_value) values
  ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'ec400000-0000-4000-8000-000000000001', 'phone',
   '5541977660101', '5541977660101'),
  ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'ec400000-0000-4000-8000-000000000001', 'email',
   'arquivado@example.invalid', 'arquivado@example.invalid');

set local session_replication_role = origin;

-- ── 1. Lead arquivado ───────────────────────────────────────────────────────────────────
-- A causa do 500: lead novo com o telefone do arquivado, de uma vez, esbarra na trava.
select extensions.throws_ok(
  $$insert into public.crm_leads(empresa_id, pipeline_id, stage_id, contact_name, contact_number, position)
    values ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'ec150000-0000-4000-8000-000000000001',
            'ec160000-0000-4000-8000-000000000001', 'Volta pelo site', '5541977660101', 1)$$,
  '55000', 'crm_lead_archived_reference_denied',
  'inserting the phone of an archived lead in one step hits the archive guard');
select extensions.throws_ok(
  $$insert into public.crm_lead_origins(empresa_id, lead_id, source, external_id)
    values ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'ec400000-0000-4000-8000-000000000001',
            'site_mobimedical', 'site:teste-arquivado')$$,
  '55000', 'crm_lead_archived_reference_denied',
  'the archive guard still refuses any write pointing at the archived lead');

-- A sequência da Edge Function.
select extensions.lives_ok(
  $$insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number,
      primary_email, position)
    values ('ec400000-0000-4000-8000-000000000002', '8669ed16-61bf-41e1-a95a-35d27ea2972e',
            'ec150000-0000-4000-8000-000000000001', 'ec160000-0000-4000-8000-000000000001',
            'Volta pelo site', null, null, 1)$$,
  'step 1: a fresh active lead without contact is created');
select extensions.lives_ok(
  $$insert into public.crm_lead_identities(empresa_id, lead_id, kind, canonical_value, display_value, last_seen_at)
    values
      ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'ec400000-0000-4000-8000-000000000002', 'phone',
       '5541977660101', '5541977660101', now()),
      ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'ec400000-0000-4000-8000-000000000002', 'phone_br',
       '5541977660101', '5541977660101', now()),
      ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'ec400000-0000-4000-8000-000000000002', 'email',
       'arquivado@example.invalid', 'arquivado@example.invalid', now())
    on conflict (empresa_id, kind, canonical_value) do update
      set lead_id = excluded.lead_id, display_value = excluded.display_value,
          last_seen_at = excluded.last_seen_at$$,
  'step 2: the identities move to the fresh lead (the guard checks the target lead only)');
select extensions.lives_ok(
  $$update public.crm_leads
       set contact_number = '5541977660101', primary_email = 'arquivado@example.invalid'
     where id = 'ec400000-0000-4000-8000-000000000002'$$,
  'step 3: the contact is saved and the identity triggers find their own lead');
select extensions.lives_ok(
  $$insert into public.crm_lead_origins(empresa_id, lead_id, source, external_id)
    values ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'ec400000-0000-4000-8000-000000000002',
            'site_mobimedical', 'site:teste-arquivado')$$,
  'the origin goes to the fresh lead');

select extensions.is(
  (select string_agg(kind || ':' || (lead_id = 'ec400000-0000-4000-8000-000000000002')::text, ',' order by kind)
     from public.crm_lead_identities
    where empresa_id = '8669ed16-61bf-41e1-a95a-35d27ea2972e'
      and canonical_value in ('5541977660101', 'arquivado@example.invalid')),
  'email:true,phone:true,phone_br:true',
  'phone, phone_br and e-mail belong to the fresh lead, no collision with the archived one');
select extensions.is(
  (select count(*)::int from public.crm_lead_duplicate_links
    where lead_id = 'ec400000-0000-4000-8000-000000000002'),
  0, 'phone_br was already on the fresh lead: no duplicate warning against the archived one');
select extensions.is(
  (select concat_ws('|', lifecycle_status, contact_number, primary_email,
          (updated_at = '2026-10-08 12:00:00+00')::text)
     from public.crm_leads where id = 'ec400000-0000-4000-8000-000000000001'),
  'archived|5541977660101|arquivado@example.invalid|true',
  'the archived lead row is untouched');
select extensions.is(
  (select lifecycle_status from public.crm_leads where id = 'ec400000-0000-4000-8000-000000000002'),
  'active', 'the fresh lead is active');

-- ── 2. Preferência do site (20261028120000) ─────────────────────────────────────────────
-- Leads com telefone: o gatilho do lead grava o atestado do operador ao nascer.
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number, position) values
  ('ec400000-0000-4000-8000-000000000011', 'ec100000-0000-4000-8000-000000000001',
   'ec150000-0000-4000-8000-000000000002', 'ec160000-0000-4000-8000-000000000002', 'Site sem caixa',
   '5541977660111', 0),
  ('ec400000-0000-4000-8000-000000000012', 'ec100000-0000-4000-8000-000000000001',
   'ec150000-0000-4000-8000-000000000002', 'ec160000-0000-4000-8000-000000000002', 'Site com caixa',
   '5541977660112', 1),
  ('ec400000-0000-4000-8000-000000000013', 'ec100000-0000-4000-8000-000000000001',
   'ec150000-0000-4000-8000-000000000002', 'ec160000-0000-4000-8000-000000000002', 'Consentiu antes',
   '5541977660113', 2),
  ('ec400000-0000-4000-8000-000000000014', 'ec100000-0000-4000-8000-000000000001',
   'ec150000-0000-4000-8000-000000000002', 'ec160000-0000-4000-8000-000000000002', 'Pediu para sair',
   '5541977660114', 3),
  ('ec400000-0000-4000-8000-000000000015', 'ec100000-0000-4000-8000-000000000001',
   'ec150000-0000-4000-8000-000000000002', 'ec160000-0000-4000-8000-000000000002', 'Suprimido',
   '5541977660115', 4),
  ('ec400000-0000-4000-8000-000000000016', 'ec100000-0000-4000-8000-000000000001',
   'ec150000-0000-4000-8000-000000000002', 'ec160000-0000-4000-8000-000000000002', 'Lead comum',
   '5541977660116', 5);

select extensions.is(
  (select concat_ws('|', preference, source) from public.crm_contact_preferences
    where lead_id = 'ec400000-0000-4000-8000-000000000011' and channel = 'whatsapp'),
  'opted_in|operator_attestation_eva_ingress_20260907',
  'precondition: a lead born with a phone gets the operator attestation');

-- Mesmo upsert do PostgREST que a Edge Function faz.
create or replace function pg_temp.site_upsert(p_lead uuid, p_preference text, p_source text default 'site_mobimedical')
returns void language sql as $$
  insert into public.crm_contact_preferences(empresa_id, lead_id, channel, preference, legal_basis, source, updated_at)
  values ('ec100000-0000-4000-8000-000000000001', p_lead, 'whatsapp', p_preference, 'consent', p_source, now())
  on conflict (empresa_id, lead_id, channel) do update
    set preference = excluded.preference, legal_basis = excluded.legal_basis,
        source = excluded.source, updated_at = excluded.updated_at;
$$;

select pg_temp.site_upsert('ec400000-0000-4000-8000-000000000011', 'unknown');
select extensions.is(
  (select concat_ws('|', preference, source) from public.crm_contact_preferences
    where lead_id = 'ec400000-0000-4000-8000-000000000011' and channel = 'whatsapp'),
  'unknown|site_mobimedical',
  'the site sent unknown (box not ticked): the lead stays unknown');

select pg_temp.site_upsert('ec400000-0000-4000-8000-000000000012', 'opted_in');
select extensions.is(
  (select concat_ws('|', preference, legal_basis, source) from public.crm_contact_preferences
    where lead_id = 'ec400000-0000-4000-8000-000000000012' and channel = 'whatsapp'),
  'opted_in|consent|site_mobimedical',
  'the site sent opted_in (box ticked): opted_in with the site as source');

-- Consentimento real de outra fonte não é apagado pela caixa desmarcada.
update public.crm_contact_preferences
   set preference = 'opted_in', legal_basis = 'consent', source = 'eva_captacao_form',
       evidence = '{"phone_confirmed": true}'::jsonb
 where lead_id = 'ec400000-0000-4000-8000-000000000013' and channel = 'whatsapp';
select pg_temp.site_upsert('ec400000-0000-4000-8000-000000000013', 'unknown');
select extensions.is(
  (select concat_ws('|', preference, source, evidence ->> 'phone_confirmed') from public.crm_contact_preferences
    where lead_id = 'ec400000-0000-4000-8000-000000000013' and channel = 'whatsapp'),
  'opted_in|eva_captacao_form|true',
  'an unticked optional box does not erase a real consent given before');

-- Opt-out continua vencendo.
update public.crm_contact_preferences set preference = 'opted_out'
 where lead_id = 'ec400000-0000-4000-8000-000000000014' and channel = 'whatsapp';
select pg_temp.site_upsert('ec400000-0000-4000-8000-000000000014', 'opted_in');
select extensions.is(
  (select preference from public.crm_contact_preferences
    where lead_id = 'ec400000-0000-4000-8000-000000000014' and channel = 'whatsapp'),
  'opted_out', 'a site opted_in never lifts an opt-out');

insert into public.crm_contact_suppressions(empresa_id, lead_id, channel, reason, source, active) values
  ('ec100000-0000-4000-8000-000000000001', 'ec400000-0000-4000-8000-000000000015', 'whatsapp',
   'pediu para sair', 'teste', true);
select pg_temp.site_upsert('ec400000-0000-4000-8000-000000000015', 'opted_in');
select extensions.is(
  (select preference from public.crm_contact_preferences
    where lead_id = 'ec400000-0000-4000-8000-000000000015' and channel = 'whatsapp'),
  'opted_out', 'an active suppression still forces opted_out on a site write');

-- Outras fontes: comportamento de 20261026430100.
select pg_temp.site_upsert('ec400000-0000-4000-8000-000000000016', 'unknown', 'api');
select extensions.is(
  (select concat_ws('|', preference, source) from public.crm_contact_preferences
    where lead_id = 'ec400000-0000-4000-8000-000000000016' and channel = 'whatsapp'),
  'opted_in|operator_attestation_eva_ingress_20260907',
  'other sources keep the operator default (business decision, unchanged)');

select extensions.ok(
  not has_function_privilege('authenticated', 'private.eva_enforce_campaign_consent_precedence()', 'EXECUTE')
  and not has_function_privilege('anon', 'private.eva_enforce_campaign_consent_precedence()', 'EXECUTE')
  and not has_function_privilege('service_role', 'private.eva_enforce_campaign_consent_precedence()', 'EXECUTE'),
  'the consent trigger function stays revoked from every role');

-- ── 3. Anúncios: marco Lead e aceite LGPD gravados pela Edge ───────────────────────────
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('ec100000-0000-4000-8000-000000000001', 'eva.ads_conversions', true),
       -- Google só entra na fila com a flag própria (20261101110000).
       ('ec100000-0000-4000-8000-000000000001', 'eva.ads_conversions_google', true);
-- Mesma linha que a Edge grava quando cria o lead.
insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, payload) values
  ('ec100000-0000-4000-8000-000000000001', 'client', 'ec400000-0000-4000-8000-000000000012', 'lead.created',
   '{"empresa_id": "ec100000-0000-4000-8000-000000000001", "client_id": "ec400000-0000-4000-8000-000000000012",
     "lead_id": "ec400000-0000-4000-8000-000000000012", "actor": "INBOUND_API", "source": "site_mobimedical"}');
select extensions.is(
  (select string_agg(destination || '=' || event_key, ',' order by destination)
     from private.eva_ads_conversion_jobs
    where lead_id = 'ec400000-0000-4000-8000-000000000012' and conversion = 'Lead'),
  'GOOGLE=lead:lead:ec400000-0000-4000-8000-000000000012,META=lead:lead:ec400000-0000-4000-8000-000000000012',
  'the Edge lead.created queues the Lead with event_id lead:lead:<lead_id> (same as the site Pixel)');

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select set_config('request.jwt.claim.role', 'service_role', true);
select extensions.is(
  public.eva_ads_lead_attribution_record('ec100000-0000-4000-8000-000000000001',
    'ec400000-0000-4000-8000-000000000012',
    '{"fbclid": "IwAR0abcdefgh", "fbp": "fb.1.1730000000000.1234567890", "utm_source": "meta"}'::jsonb,
    '{"granted": true, "version": "site-ads-2026-10"}'::jsonb, 'SITE_API') ->> 'consent',
  'GRANTED', 'the site ads consent is recorded with source SITE_API');
select extensions.is(
  public.eva_ads_lead_attribution_record('ec100000-0000-4000-8000-000000000001',
    'ec400000-0000-4000-8000-000000000012', '{}'::jsonb, '{"granted": false}'::jsonb, 'SITE_API') ->> 'consent',
  'REVOKED', 'granted:false revokes');
select extensions.is(
  (select string_agg(distinct status || ':' || coalesce(last_code, ''), ',')
     from private.eva_ads_conversion_jobs where lead_id = 'ec400000-0000-4000-8000-000000000012'),
  'SKIPPED:consent_revoked', 'a revoked consent cancels the pending sends of the lead');
select set_config('request.jwt.claims', '', true);
select set_config('request.jwt.claim.role', '', true);

select * from extensions.finish();
rollback;
