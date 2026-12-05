-- Origem de anúncio clique-para-WhatsApp (20261101100000). Fixtures sintéticas, desfeitas no rollback.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('c7000000-0000-4000-8000-000000000001', 'ctwa-owner@example.invalid')
on conflict (id) do nothing;

set local session_replication_role = replica;

insert into public.crm_empresas(id, name, slug, active) values
  ('c7100000-0000-4000-8000-000000000001', 'CTWA empresa', 'ctwa-empresa-fixture', true),
  ('c7100000-0000-4000-8000-000000000002', 'CTWA outra', 'ctwa-outra-fixture', true);
insert into public.pipelines(id, name, owner_id, position, empresa_id, product_key) values
  ('c7150000-0000-4000-8000-000000000001', 'CTWA funil', 'c7000000-0000-4000-8000-000000000001', 0,
   'c7100000-0000-4000-8000-000000000001', 'MOBIMEDICAL');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
  ('c7160000-0000-4000-8000-000000000001', 'c7150000-0000-4000-8000-000000000001', 'Entrada', 0, 'slate',
   'c7100000-0000-4000-8000-000000000001');
insert into public.agents(id, user_id, name, type, status, llm_provider, empresa_id) values
  ('c7200000-0000-4000-8000-000000000001', 'c7000000-0000-4000-8000-000000000001', 'CTWA agente',
   'prospecting', 'active', 'openai', 'c7100000-0000-4000-8000-000000000001');
insert into public.devices(id, user_id, name, instance_name, provider, status) values
  ('c7300000-0000-4000-8000-000000000001', 'c7000000-0000-4000-8000-000000000001', 'CTWA chip',
   'ctwachip', 'uazapi', 'connected'),
  ('c7300000-0000-4000-8000-000000000002', 'c7000000-0000-4000-8000-000000000001', 'CTWA chip outra',
   'ctwachip2', 'uazapi', 'connected');
insert into public.device_empresa_assignments(device_id, empresa_id) values
  ('c7300000-0000-4000-8000-000000000001', 'c7100000-0000-4000-8000-000000000001'),
  ('c7300000-0000-4000-8000-000000000002', 'c7100000-0000-4000-8000-000000000002');
insert into public.conversations(id, agent_id, device_id, contact_number, status, empresa_id) values
  ('c7500000-0000-4000-8000-000000000001', 'c7200000-0000-4000-8000-000000000001',
   'c7300000-0000-4000-8000-000000000001', '5541977771111', 'active',
   'c7100000-0000-4000-8000-000000000001');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number,
  position, conversation_id) values
  ('c7400000-0000-4000-8000-000000000001', 'c7100000-0000-4000-8000-000000000001',
   'c7150000-0000-4000-8000-000000000001', 'c7160000-0000-4000-8000-000000000001', 'Cliente CTWA',
   '5541977771111', 0, 'c7500000-0000-4000-8000-000000000001');

set local session_replication_role = origin;

-- ── 1. Segurança ────────────────────────────────────────────────────────────────────────
select extensions.ok(not has_function_privilege('anon',
  'public.eva_whatsapp_ctwa_touch_record(uuid,text,jsonb)', 'execute'), 'anon cannot record CTWA touches');
select extensions.ok(not has_function_privilege('authenticated',
  'public.eva_whatsapp_ctwa_touch_record(uuid,text,jsonb)', 'execute'), 'authenticated cannot record CTWA touches');
select extensions.ok(has_function_privilege('service_role',
  'public.eva_whatsapp_ctwa_touch_record(uuid,text,jsonb)', 'execute'), 'service_role records CTWA touches');
select extensions.is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.whatsapp_ctwa_origem'),
  false, 'the CTWA flag is born off');

-- ── 2. Flag desligada ───────────────────────────────────────────────────────────────────
select extensions.is(
  public.eva_whatsapp_ctwa_touch_record('c7300000-0000-4000-8000-000000000001', '5541977771111',
    '{"adId":"120210000000001","ctwaClid":"clid-1","sourceUrl":"https://fb.me/a"}'::jsonb) ->> 'code',
  'flag_off', 'flag off: nothing recorded');
select extensions.is((select count(*)::int from public.crm_lead_acquisition_touches
  where empresa_id = 'c7100000-0000-4000-8000-000000000001'), 0, 'flag off writes no touch');

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled) values
  ('c7100000-0000-4000-8000-000000000001', 'eva.whatsapp_ctwa_origem', true);

-- ── 3. Grava o toque ────────────────────────────────────────────────────────────────────
select extensions.is(
  public.eva_whatsapp_ctwa_touch_record('c7300000-0000-4000-8000-000000000001', '5541977771111',
    '{"adId":"120210000000001","ctwaClid":"clid-1","sourceUrl":"https://fb.me/a"}'::jsonb)
    - 'touch_id',
  '{"ok":true,"code":"recorded","recorded":true,"lead_found":true}'::jsonb,
  'the ad touch is recorded and the reply has no name or phone');
select extensions.is(
  (select concat_ws('|', capture_kind, channel, meta_ad_id, ctwa_clid, source_url, cost_center_key,
      source_key, first_touch_status, outcome, lead_id::text)
     from public.crm_lead_acquisition_touches
    where external_key = 'ctwa:c7500000-0000-4000-8000-000000000001:120210000000001'),
  'whatsapp_ctwa|ANUNCIO_META|120210000000001|clid-1|https://fb.me/a|ANUNCIO_META/ad:120210000000001|'
    || 'whatsapp-ctwa|not_applicable|updated|c7400000-0000-4000-8000-000000000001',
  'channel, ad, click id, cost center and fallback source are recorded');
select extensions.is((select count(*)::int from public.crm_lead_origins
  where lead_id = 'c7400000-0000-4000-8000-000000000001'
    and external_id = 'ctwa:c7500000-0000-4000-8000-000000000001:120210000000001'),
  1, 'the lead origin is recorded');

-- ── 4. Idempotente ──────────────────────────────────────────────────────────────────────
select extensions.is(
  public.eva_whatsapp_ctwa_touch_record('c7300000-0000-4000-8000-000000000001', '5541977771111',
    '{"adId":"120210000000001"}'::jsonb) ->> 'code',
  'duplicate', 'the same ad on the same conversation is not recorded twice');
select extensions.is((select count(*)::int from public.crm_lead_acquisition_touches
  where empresa_id = 'c7100000-0000-4000-8000-000000000001'), 1, 'still one touch');

-- ── 5. Validação e empresa errada ───────────────────────────────────────────────────────
select extensions.is(
  public.eva_whatsapp_ctwa_touch_record('c7300000-0000-4000-8000-000000000001', '5541977771111',
    '{"adId":"x; drop table"}'::jsonb) ->> 'code',
  'invalid_referral', 'an invalid ad id is refused');
-- O chip da outra empresa não enxerga a conversa desta, mesmo com a flag ligada lá.
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled) values
  ('c7100000-0000-4000-8000-000000000002', 'eva.whatsapp_ctwa_origem', true);
select extensions.is(
  public.eva_whatsapp_ctwa_touch_record('c7300000-0000-4000-8000-000000000002', '5541977771111',
    '{"adId":"120210000000002"}'::jsonb) ->> 'code',
  'conversation_not_found', 'another company chip does not reach this conversation');
select extensions.is((select count(*)::int from public.crm_lead_acquisition_touches
  where empresa_id = 'c7100000-0000-4000-8000-000000000002'), 0, 'the other company gets no touch');
select extensions.is(
  public.eva_whatsapp_ctwa_touch_record('c7300000-0000-4000-8000-000000000009', '5541977771111',
    '{"adId":"120210000000001"}'::jsonb) ->> 'code',
  'device_without_empresa', 'an unknown chip is refused');

select * from extensions.finish();
rollback;
