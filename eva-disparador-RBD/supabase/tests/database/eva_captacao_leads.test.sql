-- Captação de leads de anúncio/site (20261026230000). Fixtures sintéticas, desfeitas no rollback.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('ca000000-0000-4000-8000-000000000001', 'captacao-owner@example.invalid')
on conflict (id) do nothing;

set local session_replication_role = replica;

insert into public.crm_empresas(id, name, slug, active) values
  ('ca100000-0000-4000-8000-000000000001', 'Captação empresa', 'captacao-empresa-fixture', true);
insert into public.pipelines(id, name, owner_id, position, empresa_id, product_key) values
  ('ca150000-0000-4000-8000-000000000001', 'Captação funil', 'ca000000-0000-4000-8000-000000000001', 0,
   'ca100000-0000-4000-8000-000000000001', 'MOBIMEDICAL');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
  ('ca160000-0000-4000-8000-000000000001', 'ca150000-0000-4000-8000-000000000001', 'Entrada', 0, 'slate',
   'ca100000-0000-4000-8000-000000000001');
insert into public.agents(id, user_id, name, type, status, llm_provider, crm_enabled,
  crm_pipeline_id, crm_default_stage_id, crm_assignment, empresa_id) values
  ('ca200000-0000-4000-8000-000000000001', 'ca000000-0000-4000-8000-000000000001', 'Captação SPIN',
   'prospecting', 'active', 'openai', true, 'ca150000-0000-4000-8000-000000000001',
   'ca160000-0000-4000-8000-000000000001', 'unassigned', 'ca100000-0000-4000-8000-000000000001');
insert into public.devices(id, user_id, name, instance_name, provider, status) values
  ('ca300000-0000-4000-8000-000000000001', 'ca000000-0000-4000-8000-000000000001', 'Captação chip',
   'capchip', 'uazapi', 'connected');
-- Lead arquivado dono do telefone 5541977770009.
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number,
  position, lifecycle_status) values
  ('ca400000-0000-4000-8000-000000000009', 'ca100000-0000-4000-8000-000000000001',
   'ca150000-0000-4000-8000-000000000001', 'ca160000-0000-4000-8000-000000000001', 'Arquivado',
   '5541977770009', 0, 'archived');
insert into public.crm_lead_identities(empresa_id, lead_id, kind, canonical_value, display_value) values
  ('ca100000-0000-4000-8000-000000000001', 'ca400000-0000-4000-8000-000000000009', 'phone',
   '5541977770009', '5541977770009');

set local session_replication_role = origin;

insert into private.eva_lead_intake_sources(id, source_key, empresa_id, default_channel, pipeline_id,
  allowed_origins, meta_page_ids, whatsapp_number, opening_agent_id, opening_device_id, active) values
  ('ca900000-0000-4000-8000-000000000001', 'captacao-site', 'ca100000-0000-4000-8000-000000000001',
   'LANDING', 'ca150000-0000-4000-8000-000000000001', array['https://mobimedical.example'],
   array['1234567890'], '5541997264160', 'ca200000-0000-4000-8000-000000000001',
   'ca300000-0000-4000-8000-000000000001', true);

-- ── 1. Segurança ────────────────────────────────────────────────────────────────────────
select extensions.ok(not has_function_privilege('anon', 'public.eva_lead_intake_submit(text,text,jsonb,text)', 'execute'),
  'anon cannot call the intake RPC directly');
select extensions.ok(not has_function_privilege('authenticated', 'public.eva_lead_intake_submit(text,text,jsonb,text)', 'execute'),
  'authenticated cannot call the intake RPC directly');
select extensions.ok(has_function_privilege('service_role', 'public.eva_lead_intake_submit(text,text,jsonb,text)', 'execute'),
  'service_role calls the intake RPC');
select extensions.ok(not has_table_privilege('authenticated', 'public.crm_lead_acquisition_touches', 'insert'),
  'authenticated cannot write touches');
select extensions.ok(not has_table_privilege('anon', 'public.crm_lead_acquisition_touches', 'select'),
  'anon cannot read touches');
select extensions.ok((select relrowsecurity from pg_class where oid = 'public.crm_lead_acquisition_touches'::regclass),
  'touches have RLS');
select extensions.ok((select relrowsecurity from pg_class where oid = 'private.eva_lead_intake_sources'::regclass),
  'sources have RLS');
select extensions.ok(not (select prosecdef from pg_proc where oid = 'public.eva_crm_lead_acquisition(uuid,uuid[])'::regprocedure),
  'the CRM read is SECURITY INVOKER');

-- ── 2. Flag desligada ───────────────────────────────────────────────────────────────────
select extensions.is(
  public.eva_lead_intake_submit('captacao-site', 'form', jsonb_build_object(
    'name', 'Maria', 'phone', '41977770001', 'consent', true, 'consent_text', 'Aceito', 'consent_at', now())) ->> 'code',
  'intake_disabled', 'flag off: nothing enters');
select extensions.is((public.eva_lead_intake_source_config('captacao-site') ->> 'enabled')::boolean, false,
  'source config reports disabled while the flag is off');

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled) values
  ('ca100000-0000-4000-8000-000000000001', 'eva.lead_capture_ads', true);

-- ── 3. Validação ────────────────────────────────────────────────────────────────────────
select extensions.is(
  public.eva_lead_intake_submit('captacao-site', 'form', jsonb_build_object(
    'name', 'Maria', 'phone', '41977770001')) ->> 'code',
  'consent_required', 'the site form needs LGPD consent');
select extensions.is(
  public.eva_lead_intake_submit('captacao-site', 'form', jsonb_build_object(
    'name', 'Maria', 'phone', '4133330000', 'consent', true, 'consent_text', 'Aceito', 'consent_at', now())) ->> 'code',
  'invalid_phone', 'a landline is not a WhatsApp');
select extensions.is(
  public.eva_lead_intake_submit('nao-existe', 'form', '{}'::jsonb) ->> 'code',
  'source_unknown', 'unknown source');

-- ── 4. Lead novo (primeira mensagem ainda desligada) ────────────────────────────────────
select extensions.is(
  public.eva_lead_intake_submit('captacao-site', 'form', jsonb_build_object(
    'name', 'Maria Souza', 'phone', '(41) 97777-0001', 'email', 'Maria@Example.invalid',
    'consent', true, 'consent_text', 'Aceito receber contato pelo WhatsApp.', 'consent_at', now(),
    'external_key', 'form:sub-1', 'utm_source', 'instagram', 'utm_medium', 'paid_social',
    'utm_campaign', 'mm-curitiba-out')) ->> 'outcome',
  'created', 'a new phone creates a lead');
select extensions.is(
  (select concat_ws('|', contact_number, primary_email, operational_owner, sale_actor, commercial_attribution, routing_source)
     from public.crm_leads where empresa_id = 'ca100000-0000-4000-8000-000000000001' and contact_number = '5541977770001'),
  '5541977770001|maria@example.invalid|EVA|EVA|EVA_DIRECT|eva_captacao',
  'the lead is born owned by the Eva');
select extensions.is(
  (select concat_ws('|', channel, owner_key, cost_center_key, utm_campaign, first_touch_status, is_first_touch::text)
     from public.crm_lead_acquisition_touches where external_key = 'form:sub-1'),
  'ANUNCIO_META|EVA_INTERNO|ANUNCIO_META/mm-curitiba-out|mm-curitiba-out|skipped_flag_off|true',
  'channel, campaign, cost center and owner are recorded');
select extensions.is(
  (select count(*)::int from public.eva_event_ledger
    where event_type = 'lead.created' and empresa_id = 'ca100000-0000-4000-8000-000000000001'),
  1, 'lead.created goes to the ledger');
select extensions.ok(
  (select payload::text not like '%Maria%' and payload::text not like '%5541977770001%'
     from public.eva_event_ledger
    where event_type = 'lead.created' and empresa_id = 'ca100000-0000-4000-8000-000000000001'),
  'the ledger event carries no personal data');
select extensions.is(
  (select concat_ws('|', aggregate_type, payload ->> 'channel', payload ->> 'owner', payload ->> 'source',
     payload -> 'utm' ->> 'campaign')
     from public.eva_event_ledger
    where event_type = 'lead.created' and empresa_id = 'ca100000-0000-4000-8000-000000000001'),
  'client|ANUNCIO_META|EVA_INTERNO|captacao-site|mm-curitiba-out',
  'lead.created follows the integrated contract');
select extensions.is(
  (select concat_ws('|', origin.source, origin.attribution ->> 'channel', origin.attribution ->> 'utm_campaign')
     from public.crm_lead_origins origin
     join public.crm_leads lead on lead.id = origin.lead_id
    where lead.contact_number = '5541977770001' and origin.external_id = 'form:sub-1'),
  'captacao-site|ANUNCIO_META|mm-curitiba-out',
  'the origin is written for the Paineis attribution');
select extensions.is(
  (select pref.evidence ->> 'source_key' from public.crm_contact_preferences pref
     join public.crm_leads lead on lead.id = pref.lead_id
    where lead.contact_number = '5541977770001' and pref.channel = 'whatsapp'),
  'captacao-site', 'the consent evidence comes from the form');

-- ── 5. Idempotência ─────────────────────────────────────────────────────────────────────
select extensions.is(
  (public.eva_lead_intake_submit('captacao-site', 'form', jsonb_build_object(
    'name', 'Maria Souza', 'phone', '41977770001', 'consent', true, 'consent_text', 'Aceito',
    'consent_at', now(), 'external_key', 'form:sub-1')) ->> 'replay')::boolean,
  true, 'the same submission is a replay');
select extensions.is(
  public.eva_lead_intake_submit('captacao-site', 'form', jsonb_build_object(
    'name', 'Outro Nome', 'phone', '+55 41 97777-0001', 'email', 'outro@example.invalid', 'consent', true,
    'consent_text', 'Aceito', 'consent_at', now(), 'external_key', 'form:sub-2')) ->> 'outcome',
  'updated', 'a second form with the same phone updates');
select extensions.is(
  (select count(*)::int from public.crm_leads
    where empresa_id = 'ca100000-0000-4000-8000-000000000001' and contact_number = '5541977770001'),
  1, 'never a duplicate lead');
select extensions.is(
  (select concat_ws('|', contact_name, primary_email) from public.crm_leads
    where empresa_id = 'ca100000-0000-4000-8000-000000000001' and contact_number = '5541977770001'),
  'Maria Souza|maria@example.invalid', 'filled name and e-mail are kept');
select extensions.is(
  (select is_first_touch from public.crm_lead_acquisition_touches where external_key = 'form:sub-2'),
  false, 'the second touch is not the first');

-- ── 6. Lead arquivado ───────────────────────────────────────────────────────────────────
select extensions.is(
  public.eva_lead_intake_submit('captacao-site', 'form', jsonb_build_object(
    'name', 'Volta', 'phone', '41977770009', 'consent', true, 'consent_text', 'Aceito', 'consent_at', now(),
    'external_key', 'form:archived')) ->> 'outcome',
  'archived_lead', 'an archived lead is not touched');
select extensions.is(
  (select lifecycle_status from public.crm_leads where id = 'ca400000-0000-4000-8000-000000000009'),
  'archived', 'the archived lead stays archived');

-- ── 7. Abertura da Eva (frente Abordagem, #823) ─────────────────────────────────────────
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled) values
  ('ca100000-0000-4000-8000-000000000001', 'eva.ad_lead_approach', true);

select extensions.is(
  public.eva_lead_intake_submit('captacao-site', 'meta_lead_ads', jsonb_build_object(
    'name', 'Sem Consentimento', 'phone', '41977770002', 'consent', false,
    'external_key', 'meta:1')) ->> 'first_touch',
  'skipped_no_consent', 'no consent, no message');
select extensions.is(
  (select count(*)::int from public.conversations where contact_number = '5541977770002'),
  0, 'a lead without consent never gets a conversation');

-- Sem a função da Abordagem nada é enviado nem aberto (se o #823 já está na main, o ramo pula).
select extensions.is(
  case when to_regprocedure('public.eva_ad_lead_opening_register(uuid,text,text,uuid)') is null
    then public.eva_lead_intake_submit('captacao-site', 'form', jsonb_build_object(
      'name', 'Sem Abordagem', 'phone', '41977770006', 'consent', true, 'consent_text', 'Aceito',
      'consent_at', now(), 'external_key', 'form:noapproach')) ->> 'first_touch'
    else 'skipped_no_approach' end,
  'skipped_no_approach', 'without the approach function nothing is sent');
select extensions.is(
  (select count(*)::int from public.conversations where contact_number = '5541977770006'),
  0, 'and no conversation is opened');

-- Dublê da Abordagem (rollback no fim do teste): registra e devolve PENDING.
create or replace function public.eva_ad_lead_opening_register(
  p_conversation uuid, p_source text, p_campaign_key text, p_lead uuid default null)
returns jsonb language sql as $$
  select jsonb_build_object('status', 'PENDING', 'variant', 'A', 'duplicate', false,
    'source', p_source, 'campaign_key', p_campaign_key)
$$;

select extensions.is(
  public.eva_lead_intake_submit('captacao-site', 'meta_lead_ads', jsonb_build_object(
    'name', 'João Lima', 'phone', '+5541977770003', 'consent', true, 'consent_text', 'Meta form',
    'consent_at', now(), 'external_key', 'meta:2', 'meta_campaign_id', '333',
    'utm_campaign', 'Mm Curitiba')) ->> 'first_touch',
  'queued', 'the opening is registered with the approach front');
select extensions.is(
  (select concat_ws('|', conversation.agent_id::text, conversation.device_id::text, conversation.contact_number)
     from public.conversations conversation
     join public.crm_leads lead on lead.conversation_id = conversation.id
    where lead.contact_number = '5541977770003'),
  'ca200000-0000-4000-8000-000000000001|ca300000-0000-4000-8000-000000000001|5541977770003',
  'the conversation opens on the source chip and receptive agent, tied to the lead');
select extensions.is(
  (select concat_ws('|', first_touch_status, first_touch_detail, (conversation_id is not null)::text)
     from public.crm_lead_acquisition_touches where external_key = 'meta:2'),
  'queued|PENDING|true', 'the touch records the approach result');
select extensions.is(
  public.eva_lead_intake_submit('captacao-site', 'form', jsonb_build_object(
    'name', 'João Lima', 'phone', '41977770003', 'consent', true, 'consent_text', 'Aceito',
    'consent_at', now(), 'external_key', 'form:again')) ->> 'first_touch',
  'skipped_existing_conversation', 'a phone already talking to the Eva gets no second conversation');
-- Revisão 25/10, item 16: o número digitado no formulário não é confirmado; a Eva não escreve primeiro.
select extensions.is(
  public.eva_lead_intake_submit('captacao-site', 'form', jsonb_build_object(
    'name', 'Número de terceiro', 'phone', '41977770010', 'consent', true, 'consent_text', 'Aceito',
    'consent_at', now(), 'external_key', 'form:await')) ->> 'first_touch',
  'awaiting_confirmation', 'a form phone waits for confirmation before the first message');
select extensions.is(
  (select count(*)::int from public.conversations where contact_number = '5541977770010'),
  0, 'and no conversation is opened for an unconfirmed phone');
select extensions.is(
  (select pref.evidence ->> 'phone_confirmed' from public.crm_contact_preferences pref
     join public.crm_leads lead on lead.id = pref.lead_id
    where lead.contact_number = '5541977770010' and pref.channel = 'whatsapp'),
  'false', 'the consent evidence says the phone is not confirmed');
select extensions.is(
  (select pref.source from public.crm_contact_preferences pref
     join public.crm_leads lead on lead.id = pref.lead_id
    where lead.contact_number = '5541977770010' and pref.channel = 'whatsapp'),
  'eva_captacao_form', 'the real consent source is kept, not overwritten by the operator default');
select extensions.is(
  (select channel from public.crm_lead_acquisition_touches where external_key = 'meta:2'),
  'ANUNCIO_META', 'Meta Lead Ads is a Meta ad');
-- Opt-out existente: nunca reabre.
update public.crm_contact_preferences pref set preference = 'opted_out'
  from public.crm_leads lead
 where lead.id = pref.lead_id and lead.contact_number = '5541977770001' and pref.channel = 'whatsapp';
select extensions.is(
  public.eva_lead_intake_submit('captacao-site', 'form', jsonb_build_object(
    'name', 'Maria Souza', 'phone', '41977770001', 'consent', true, 'consent_text', 'Aceito',
    'consent_at', now(), 'external_key', 'form:sub-3')) ->> 'first_touch',
  'skipped_opted_out', 'opt-out is respected');
select extensions.is(
  (select pref.preference from public.crm_contact_preferences pref
     join public.crm_leads lead on lead.id = pref.lead_id
    where lead.contact_number = '5541977770001' and pref.channel = 'whatsapp'),
  'opted_out', 'a new form never overrides an opt-out');

-- ── 8. Rate limit por telefone ──────────────────────────────────────────────────────────
select public.eva_lead_intake_submit('captacao-site', 'form', jsonb_build_object(
  'name', 'Repetido', 'phone', '41977770004', 'consent', true, 'consent_text', 'Aceito', 'consent_at', now()))
from generate_series(1, 5);
select extensions.is(
  public.eva_lead_intake_submit('captacao-site', 'form', jsonb_build_object(
    'name', 'Repetido', 'phone', '41977770004', 'consent', true, 'consent_text', 'Aceito', 'consent_at', now())) ->> 'code',
  'rate_limited', 'the sixth submission of the same phone in an hour is refused');

-- ── 9. Link de WhatsApp com código ──────────────────────────────────────────────────────
create temporary table captacao_ref as
select public.eva_lead_intake_whatsapp_ref_create('captacao-site', jsonb_build_object(
  'utm_source', 'google', 'utm_medium', 'cpc', 'utm_campaign', 'mm-google')) as result;
select extensions.matches((select result ->> 'code' from captacao_ref), '^EVA-[A-Z0-9]{6}$', 'a ref code is issued');
select extensions.ok((select result ->> 'text' like '%' || (result ->> 'code') || '%' from captacao_ref),
  'the WhatsApp text carries the code');

set local session_replication_role = replica;
insert into public.conversations(id, agent_id, contact_number, contact_name, empresa_id) values
  ('ca500000-0000-4000-8000-000000000001', 'ca200000-0000-4000-8000-000000000001', '5541977770005',
   'Do link', 'ca100000-0000-4000-8000-000000000001');
set local session_replication_role = origin;
insert into public.messages(conversation_id, role, content)
select 'ca500000-0000-4000-8000-000000000001', 'user',
  'Olá! Quero saber mais (código ' || (result ->> 'code') || ')' from captacao_ref;
select extensions.is(
  (select concat_ws('|', channel, utm_campaign, outcome) from public.crm_lead_acquisition_touches
    where conversation_id = 'ca500000-0000-4000-8000-000000000001'),
  'ANUNCIO_GOOGLE|mm-google|pending_conversation', 'the conversation is tied to the ad');
select extensions.ok(
  (select claimed_at is not null from private.eva_lead_intake_whatsapp_refs
    where code = (select result ->> 'code' from captacao_ref)),
  'the code is claimed once');

-- O lead criado depois para a conversa enxerga a origem.
set local session_replication_role = replica;
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number, position,
  conversation_id) values
  ('ca400000-0000-4000-8000-000000000005', 'ca100000-0000-4000-8000-000000000001',
   'ca150000-0000-4000-8000-000000000001', 'ca160000-0000-4000-8000-000000000001', 'Do link',
   '5541977770005', 9, 'ca500000-0000-4000-8000-000000000001');
set local session_replication_role = origin;
select extensions.is(
  (select concat_ws('|', channel, cost_center_key, touches::text)
     from public.eva_crm_lead_acquisition('ca100000-0000-4000-8000-000000000001',
       array['ca400000-0000-4000-8000-000000000005'::uuid])),
  'ANUNCIO_GOOGLE|ANUNCIO_GOOGLE/mm-google|1', 'the CRM read finds the origin through the conversation');

-- Mensagem sem código não faz nada; mensagem com código inválido não falha.
select extensions.lives_ok(
  $$insert into public.messages(conversation_id, role, content)
    values ('ca500000-0000-4000-8000-000000000001', 'user', 'código EVA-ZZZZZZ')$$,
  'an unknown code never fails the message');

select * from extensions.finish();
rollback;
