-- Site/landing ligados à Eva (20261027150000): sinais de anúncio do formulário e estado das conexões.
-- Sintético, desfeito no rollback. Nenhum provedor é chamado.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('f1500000-0000-4000-8000-000000000001', 'site-owner@example.invalid'),
  ('f1500000-0000-4000-8000-000000000002', 'site-outsider@example.invalid');
insert into public.profiles(id, active) values
  ('f1500000-0000-4000-8000-000000000001', true),
  ('f1500000-0000-4000-8000-000000000002', true)
on conflict (id) do update set active = true;
insert into public.crm_empresas(id, name, slug, active) values
  ('f1510000-0000-4000-8000-000000000001', 'Site fixture', 'site-pixel-fixture', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('f1510000-0000-4000-8000-000000000001', 'f1500000-0000-4000-8000-000000000001', 'admin', true);
insert into public.pipelines(id, name, owner_id, position, empresa_id, product_key) values
  ('f1520000-0000-4000-8000-000000000001', 'Site funil', 'f1500000-0000-4000-8000-000000000001', 0,
   'f1510000-0000-4000-8000-000000000001', 'MOBIMEDICAL');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
  ('f1530000-0000-4000-8000-000000000001', 'f1520000-0000-4000-8000-000000000001', 'Entrada', 0, 'slate',
   'f1510000-0000-4000-8000-000000000001');
insert into private.eva_lead_intake_sources(id, source_key, empresa_id, default_channel, pipeline_id,
  allowed_origins, whatsapp_number, active) values
  ('f1590000-0000-4000-8000-000000000001', 'site-pixel-fixture', 'f1510000-0000-4000-8000-000000000001',
   'LANDING', 'f1520000-0000-4000-8000-000000000001', array['https://mobimedical.example'],
   '5541997264160', true);

create function pg_temp.act_as(p_user uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
  select set_config('request.jwt.claim.sub', p_user::text, true);
  select set_config('request.jwt.claim.role', 'authenticated', true);
$$;
create function pg_temp.act_as_service() returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('role', 'service_role')::text, true);
  select set_config('request.jwt.claim.sub', '', true);
  select set_config('request.jwt.claim.role', 'service_role', true);
$$;

-- Grants.
select extensions.ok(has_function_privilege('service_role', 'public.eva_lead_intake_ads_signals(text,uuid,jsonb)', 'execute')
  and not has_function_privilege('anon', 'public.eva_lead_intake_ads_signals(text,uuid,jsonb)', 'execute')
  and not has_function_privilege('authenticated', 'public.eva_lead_intake_ads_signals(text,uuid,jsonb)', 'execute'),
  'sinais de anúncio: só service_role');
select extensions.ok(has_function_privilege('authenticated', 'public.eva_acquisition_connections(uuid)', 'execute')
  and not has_function_privilege('anon', 'public.eva_acquisition_connections(uuid)', 'execute'),
  'conexões: só quem está logado');

-- Entrada do lead com a captação e as conversões ligadas.
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled) values
  ('f1510000-0000-4000-8000-000000000001', 'eva.lead_capture_ads', true),
  ('f1510000-0000-4000-8000-000000000001', 'eva.ads_conversions', true),
  ('f1510000-0000-4000-8000-000000000001', 'eva.ads_conversions_google', true);
create temp table t_lead as
  select (public.eva_lead_intake_submit('site-pixel-fixture', 'form', jsonb_build_object(
    'name', 'Maria Site', 'phone', '41977771500', 'consent', true, 'consent_text', 'Aceito contato',
    'consent_at', now(), 'external_key', 'form:7d3c2b1a-0000-4000-8000-0000000000aa',
    'utm_source', 'facebook', 'utm_medium', 'paid_social', 'utm_campaign', 'teste'))
    ->> 'lead_id')::uuid as id;
select extensions.ok((select id from t_lead) is not null, 'lead entrou pela captação');
select extensions.is((select count(*)::integer from private.eva_ads_conversion_jobs
  where lead_id = (select id from t_lead) and conversion = 'Lead' and status = 'PENDING'), 2,
  'Lead pendente para Meta e Google');

-- Sinais: sem service_role é recusado.
select extensions.throws_ok(format($q$select public.eva_lead_intake_ads_signals('site-pixel-fixture', %L, '{}'::jsonb)$q$,
  (select id from t_lead)), '42501', null, 'sem service_role os sinais são recusados');

select pg_temp.act_as_service();
select extensions.is(public.eva_lead_intake_ads_signals('site-pixel-fixture', (select id from t_lead), jsonb_build_object(
  'fbp', 'fb.1.1730000000000.123456789', 'fbc', 'não é fbc', 'fbclid', 'AbCdEf1234567890',
  'ads_consent', true, 'ads_consent_version', '2026-10-27', 'event_id', '7D3C2B1A-0000-4000-8000-0000000000AA'))
  ->> 'recorded', 'true', 'sinais gravados');
select extensions.is((select fbp from private.eva_ads_lead_attribution where lead_id = (select id from t_lead)),
  'fb.1.1730000000000.123456789', 'fbp guardado');
select extensions.is((select fbc from private.eva_ads_lead_attribution where lead_id = (select id from t_lead)),
  null, 'fbc fora do formato é descartado, sem erro');
select extensions.is((select ads_consent_version from private.eva_ads_lead_attribution
  where lead_id = (select id from t_lead)), '2026-10-27', 'aceite de anúncios com versão');
select extensions.is((select count(*)::integer from private.eva_ads_conversion_jobs
  where lead_id = (select id from t_lead) and conversion = 'Lead'
    and event_key = '7d3c2b1a-0000-4000-8000-0000000000aa'), 2,
  'event_id do Lead igual ao eventID do Pixel (deduplicação)');
select extensions.is(public.eva_lead_intake_ads_signals('site-pixel-fixture', gen_random_uuid(), '{}'::jsonb) ->> 'recorded',
  'false', 'lead de outra empresa ou inexistente não grava');

-- Conexões.
select pg_temp.act_as('f1500000-0000-4000-8000-000000000002');
select extensions.throws_ok($q$select public.eva_acquisition_connections('f1510000-0000-4000-8000-000000000001')$q$,
  '42501', null, 'quem não é da empresa não lê as conexões');
select pg_temp.act_as('f1500000-0000-4000-8000-000000000001');
select extensions.is(jsonb_array_length(public.eva_acquisition_connections('f1510000-0000-4000-8000-000000000001')), 7,
  'sete conexões (seis antigas + whatsapp_ctwa)');
select extensions.is((select c ->> 'state' from jsonb_array_elements(public.eva_acquisition_connections('f1510000-0000-4000-8000-000000000001')) c
  where c ->> 'key' = 'landing_page'), 'connected', 'landing page conectada');
select extensions.is((select c ->> 'state' from jsonb_array_elements(public.eva_acquisition_connections('f1510000-0000-4000-8000-000000000001')) c
  where c ->> 'key' = 'site'), 'not_configured', 'site sem fonte própria: não configurado');
select extensions.is((select c ->> 'state' from jsonb_array_elements(public.eva_acquisition_connections('f1510000-0000-4000-8000-000000000001')) c
  where c ->> 'key' = 'meta_pixel'), 'connected', 'o fbp recebido prova que o Pixel roda no site');
select extensions.is((select c ->> 'state' from jsonb_array_elements(public.eva_acquisition_connections('f1510000-0000-4000-8000-000000000001')) c
  where c ->> 'key' = 'meta_capi'), 'not_configured', 'Conversions API sem token: não configurada');
select extensions.ok(position('fb.1.' in public.eva_acquisition_connections('f1510000-0000-4000-8000-000000000001')::text) = 0,
  'o retorno não carrega valores');

-- Prontidão (20261101110000).
select extensions.is((select c ->> 'state' from jsonb_array_elements(public.eva_acquisition_connections('f1510000-0000-4000-8000-000000000001')) c
  where c ->> 'key' = 'whatsapp_ctwa'), 'not_configured', 'sem toque de WhatsApp: whatsapp_ctwa não configurado');
select extensions.ok(not exists (select 1 from jsonb_array_elements(public.eva_acquisition_connections('f1510000-0000-4000-8000-000000000001')) c
  where jsonb_typeof(c -> 'prerequisites') is distinct from 'array'), 'todo item traz a lista prerequisites');
select extensions.is((select p ->> 'ok' from jsonb_array_elements(public.eva_acquisition_connections('f1510000-0000-4000-8000-000000000001') -> 0 -> 'prerequisites') p
  where p ->> 'code' = 'sem_fonte'), 'true', 'captação ligada com fonte ativa: sem_fonte ok');

-- As conversões ligadas sem token da Conversions API dão sem_credencial (coberto acima pelo
-- meta_capi not_configured); desligadas aqui para isolar os pré-requisitos da captação.
update private.eva_feature_flag_overrides set enabled = false
 where empresa_id = 'f1510000-0000-4000-8000-000000000001' and flag_key = 'eva.ads_conversions';
select pg_temp.act_as_service();
select extensions.is(public.eva_acquisition_prerequisites_missing('f1510000-0000-4000-8000-000000000001'), '[]'::jsonb,
  'tudo certo: nada falta');
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled) values
  ('f1510000-0000-4000-8000-000000000001', 'eva.ad_lead_approach', true);
insert into public.eva_ad_lead_campaigns(empresa_id, campaign_key, enabled, label)
  values ('f1510000-0000-4000-8000-000000000001', 'cmp-off', false, 'Campanha desligada');
select extensions.is(public.eva_acquisition_prerequisites_missing('f1510000-0000-4000-8000-000000000001'),
  '[{"item":"meta_lead_ads","code":"sem_campanha_liberada"}]'::jsonb,
  'abordagem ligada sem campanha enabled: falta sem_campanha_liberada');
update public.eva_ad_lead_campaigns set enabled = true where campaign_key = 'cmp-off';
select extensions.is(public.eva_acquisition_prerequisites_missing('f1510000-0000-4000-8000-000000000001'), '[]'::jsonb,
  'campanha liberada: nada falta');

update private.eva_lead_intake_sources set default_channel = 'ANUNCIO_META' where source_key = 'site-pixel-fixture';
select extensions.is(public.eva_acquisition_prerequisites_missing('f1510000-0000-4000-8000-000000000001'),
  '[{"item":"meta_lead_ads","code":"sem_pagina_meta"}]'::jsonb,
  'fonte ANUNCIO_META sem meta_page_ids: sem_pagina_meta');
update private.eva_lead_intake_sources set meta_page_ids = array['123456789'] where source_key = 'site-pixel-fixture';
select extensions.is(public.eva_acquisition_prerequisites_missing('f1510000-0000-4000-8000-000000000001'), '[]'::jsonb,
  'fonte com página do Meta: nada falta');

update private.eva_lead_intake_sources set active = false where source_key = 'site-pixel-fixture';
select extensions.is(public.eva_acquisition_prerequisites_missing('f1510000-0000-4000-8000-000000000001'),
  '[{"item":"meta_lead_ads","code":"sem_fonte"},{"item":"whatsapp_ctwa","code":"sem_fonte"}]'::jsonb,
  'captação ligada sem fonte ativa: sem_fonte em meta_lead_ads e whatsapp_ctwa');
update private.eva_lead_intake_sources set active = true where source_key = 'site-pixel-fixture';

insert into public.crm_lead_acquisition_touches(empresa_id, lead_id, source_key, capture_kind, channel,
  external_key, outcome, received_at)
  values ('f1510000-0000-4000-8000-000000000001', (select id from t_lead), 'site-pixel-fixture', 'whatsapp_link',
  'WHATSAPP', 'wa:prontidao-1', 'created', now() - interval '1 day');
select pg_temp.act_as('f1500000-0000-4000-8000-000000000001');
select extensions.is((select c ->> 'state' from jsonb_array_elements(public.eva_acquisition_connections('f1510000-0000-4000-8000-000000000001')) c
  where c ->> 'key' = 'whatsapp_ctwa'), 'connected', 'toque de WhatsApp nos últimos 7 dias: whatsapp_ctwa conectado');

select extensions.ok(has_function_privilege('service_role', 'public.eva_acquisition_prerequisites_missing(uuid)', 'execute')
  and not has_function_privilege('authenticated', 'public.eva_acquisition_prerequisites_missing(uuid)', 'execute')
  and not has_function_privilege('anon', 'public.eva_acquisition_prerequisites_missing(uuid)', 'execute'),
  'prerequisites_missing: só service_role');
select extensions.throws_ok($q$select public.eva_acquisition_prerequisites_missing('f1510000-0000-4000-8000-000000000001')$q$,
  '42501', null, 'usuário logado não chama prerequisites_missing');

select * from extensions.finish();
rollback;
