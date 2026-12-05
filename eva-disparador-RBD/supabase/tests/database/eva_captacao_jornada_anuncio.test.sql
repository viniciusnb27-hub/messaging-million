-- Jornada do lead de anúncio de ponta a ponta (captação 20261026230000 + abordagem 20261026270000 +
-- conversões 20261026320000 + sinais 20261027150000), com a abordagem REAL (sem dublê). Cobre:
-- lead nasce em ANUNCIO_META com a campanha; repetição do mesmo envio não duplica; campanha liberada
-- vira queued e não liberada vira skipped_by_approach; conversão META só sai com ads_consent.
-- Fixtures sintéticas, desfeitas no rollback.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('cb000000-0000-4000-8000-000000000001', 'jornada-owner@example.invalid')
on conflict (id) do nothing;

set local session_replication_role = replica;
insert into public.crm_empresas(id, name, slug, active) values
  ('cb100000-0000-4000-8000-000000000001', 'Jornada empresa', 'jornada-anuncio-fixture', true);
insert into public.pipelines(id, name, owner_id, position, empresa_id, product_key) values
  ('cb150000-0000-4000-8000-000000000001', 'Jornada funil', 'cb000000-0000-4000-8000-000000000001', 0,
   'cb100000-0000-4000-8000-000000000001', 'MOBIMEDICAL');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
  ('cb160000-0000-4000-8000-000000000001', 'cb150000-0000-4000-8000-000000000001', 'Entrada', 0, 'slate',
   'cb100000-0000-4000-8000-000000000001');
insert into public.agents(id, user_id, name, type, status, llm_provider, crm_enabled,
  crm_pipeline_id, crm_default_stage_id, crm_assignment, empresa_id) values
  ('cb200000-0000-4000-8000-000000000001', 'cb000000-0000-4000-8000-000000000001', 'Jornada SPIN',
   'prospecting', 'active', 'openai', true, 'cb150000-0000-4000-8000-000000000001',
   'cb160000-0000-4000-8000-000000000001', 'unassigned', 'cb100000-0000-4000-8000-000000000001');
insert into public.devices(id, user_id, name, instance_name, provider, status) values
  ('cb300000-0000-4000-8000-000000000001', 'cb000000-0000-4000-8000-000000000001', 'Jornada chip',
   'jornadachip', 'uazapi', 'connected');
set local session_replication_role = origin;

insert into private.eva_lead_intake_sources(id, source_key, empresa_id, default_channel, pipeline_id,
  allowed_origins, meta_page_ids, whatsapp_number, opening_agent_id, opening_device_id, active) values
  ('cb900000-0000-4000-8000-000000000001', 'jornada-meta', 'cb100000-0000-4000-8000-000000000001',
   'ANUNCIO_META', 'cb150000-0000-4000-8000-000000000001', array['https://mobimedical.example'],
   array['9876543210'], '5541997264160', 'cb200000-0000-4000-8000-000000000001',
   'cb300000-0000-4000-8000-000000000001', true);
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled) values
  ('cb100000-0000-4000-8000-000000000001', 'eva.lead_capture_ads', true),
  ('cb100000-0000-4000-8000-000000000001', 'eva.ad_lead_approach', true),
  ('cb100000-0000-4000-8000-000000000001', 'eva.ads_conversions', true);

-- A abordagem, os sinais e o claim exigem service_role.
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select set_config('request.jwt.claim.role', 'service_role', true);

-- Só 'camp-liberada' está liberada; 'camp-fechada' existe e está desligada.
insert into public.eva_ad_lead_campaigns(empresa_id, campaign_key, enabled, label) values
  ('cb100000-0000-4000-8000-000000000001', 'camp-liberada', true, 'Campanha liberada'),
  ('cb100000-0000-4000-8000-000000000001', 'camp-fechada', false, 'Campanha fechada');

-- ── 1. Formulário aceito: lead ANUNCIO_META com a campanha ──────────────────────────────
create temp table t_ok on commit drop as
  select public.eva_lead_intake_submit('jornada-meta', 'meta_lead_ads', jsonb_build_object(
    'name', 'Ana Anúncio', 'phone', '41988880001', 'consent', true,
    'consent_text', 'Aceito contato pelo WhatsApp.', 'consent_at', now(),
    'external_key', 'meta:jornada-1', 'utm_campaign', 'camp-liberada', 'meta_campaign_id', '111')) as res;
select extensions.is((select res ->> 'accepted' from t_ok), 'true', 'formulário aceito');
select extensions.is((select res ->> 'outcome' from t_ok), 'created', 'lead novo criado');
select extensions.is(
  (select concat_ws('|', channel, utm_campaign) from public.crm_lead_acquisition_touches
    where external_key = 'meta:jornada-1'),
  'ANUNCIO_META|camp-liberada', 'toque grava canal ANUNCIO_META e utm_campaign');

-- ── 2. Mesmo envio de novo: não duplica ─────────────────────────────────────────────────
create temp table t_dup on commit drop as
  select public.eva_lead_intake_submit('jornada-meta', 'meta_lead_ads', jsonb_build_object(
    'name', 'Ana Anúncio', 'phone', '41988880001', 'consent', true,
    'consent_text', 'Aceito contato pelo WhatsApp.', 'consent_at', now(),
    'external_key', 'meta:jornada-1', 'utm_campaign', 'camp-liberada')) as res;
select extensions.is((select res ->> 'replay' from t_dup), 'true', 'repetição devolve o resultado anterior');
select extensions.is((select res ->> 'lead_id' from t_dup), (select res ->> 'lead_id' from t_ok), 'mesmo lead');
select extensions.is((select count(*)::int from public.crm_leads where contact_number = '5541988880001'), 1,
  'um lead só para o telefone');
select extensions.is((select count(*)::int from public.crm_lead_acquisition_touches
  where external_key = 'meta:jornada-1'), 1, 'um toque só para o envio');
select extensions.is((select count(*)::int from private.eva_ads_conversion_jobs
  where lead_id = (select (res ->> 'lead_id')::uuid from t_ok) and conversion = 'Lead' and destination = 'META'), 1,
  'um pedido de conversão só para o envio');

-- ── 3. Campanha liberada vira queued ────────────────────────────────────────────────────
select extensions.is(
  (select concat_ws('|', first_touch_status, first_touch_detail, (conversation_id is not null)::text)
     from public.crm_lead_acquisition_touches where external_key = 'meta:jornada-1'),
  'queued|PENDING|true', 'campanha liberada: primeira mensagem queued');
select extensions.is(
  (select o.status from public.eva_ad_lead_openings o
     join public.crm_lead_acquisition_touches t on t.conversation_id = o.conversation_id
    where t.external_key = 'meta:jornada-1'),
  'PENDING', 'abertura registrada como PENDING');

-- ── 4. Campanha não liberada vira skipped_by_approach ───────────────────────────────────
create temp table t_off on commit drop as
  select public.eva_lead_intake_submit('jornada-meta', 'meta_lead_ads', jsonb_build_object(
    'name', 'Beto Fechado', 'phone', '41988880002', 'consent', true,
    'consent_text', 'Aceito contato pelo WhatsApp.', 'consent_at', now(),
    'external_key', 'meta:jornada-2', 'utm_campaign', 'camp-fechada')) as res;
select extensions.is((select res ->> 'first_touch' from t_off), 'skipped_by_approach',
  'campanha desligada: sem primeira mensagem');
select extensions.is(
  (select first_touch_detail from public.crm_lead_acquisition_touches where external_key = 'meta:jornada-2'),
  'CAMPAIGN_OFF', 'motivo registrado: CAMPAIGN_OFF');
select extensions.is((select res ->> 'outcome' from t_off), 'created', 'o lead entra mesmo com a campanha desligada');

-- ── 5. Conversão META só sai com ads_consent ────────────────────────────────────────────
select extensions.is((select count(*)::int from private.eva_ads_conversion_jobs
  where lead_id in ((select (res ->> 'lead_id')::uuid from t_ok), (select (res ->> 'lead_id')::uuid from t_off))
    and conversion = 'Lead' and destination = 'META' and status = 'PENDING'), 2,
  'os dois leads têm o pedido Lead/META na fila');

select extensions.is(public.eva_lead_intake_ads_signals('jornada-meta', (select (res ->> 'lead_id')::uuid from t_ok),
  jsonb_build_object('ads_consent', true, 'ads_consent_version', '2026-10-27')) ->> 'recorded', 'true',
  'lead com ads_consent: aceite gravado');
-- O lead sem ads_consent passa da janela de espera de 24 h sem aceite.
update private.eva_ads_conversion_jobs set created_at = now() - interval '25 hours'
 where lead_id = (select (res ->> 'lead_id')::uuid from t_off);
update private.eva_ads_conversion_jobs set next_attempt_at = now() - interval '1 second' where status = 'PENDING';

create temp table t_claim on commit drop as select public.eva_ads_conversion_claim(array['META'], 50) as c;
select extensions.is(
  (select count(*)::int from t_claim, jsonb_array_elements(c -> 'records') rec
    where rec ->> 'jobId' = (select j.id::text from private.eva_ads_conversion_jobs j
      where j.lead_id = (select (res ->> 'lead_id')::uuid from t_ok) and j.conversion = 'Lead' and j.destination = 'META')),
  1, 'com ads_consent o Lead/META sai para o worker');
select extensions.is(
  (select count(*)::int from t_claim, jsonb_array_elements(c -> 'records') rec
    where rec ->> 'jobId' = (select j.id::text from private.eva_ads_conversion_jobs j
      where j.lead_id = (select (res ->> 'lead_id')::uuid from t_off) and j.conversion = 'Lead' and j.destination = 'META')),
  0, 'sem ads_consent o Lead/META não sai');
select extensions.is(
  (select concat_ws('|', status, last_code) from private.eva_ads_conversion_jobs
    where lead_id = (select (res ->> 'lead_id')::uuid from t_off) and conversion = 'Lead' and destination = 'META'),
  'SKIPPED|consent_missing', 'sem ads_consent o pedido fecha como SKIPPED consent_missing');

select * from extensions.finish();
rollback;
