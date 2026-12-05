-- Revisão da captação (20261026741000): índices por 8 últimos dígitos e entrada repetida. Fixtures sintéticas, desfeitas no rollback.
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


insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled) values
  ('ca100000-0000-4000-8000-000000000001', 'eva.lead_capture_ads', true);

-- ── 1. Índices por expressão existem e batem com as funções ─────────────────────────────
select extensions.ok(exists (select 1 from pg_indexes where schemaname = 'public'
    and indexname = 'crm_leads_empresa_phone_tail8_idx'), 'índice dos 8 últimos dígitos em crm_leads');
select extensions.ok(exists (select 1 from pg_indexes where schemaname = 'public'
    and indexname = 'eva_finance_customers_empresa_phone_tail8_idx'), 'índice dos 8 últimos dígitos em clientes financeiros');
select extensions.ok(exists (select 1 from pg_indexes where schemaname = 'public'
    and indexname = 'appointments_phone_tail8_idx'), 'índice dos 8 últimos dígitos em consultas concluídas');

-- ── 2. A entrada repetida devolve o resultado anterior, sem duplicar ────────────────────
select extensions.is(
  public.eva_lead_intake_submit('captacao-site', 'meta_lead_ads', jsonb_build_object(
    'name', 'Rita Meta', 'phone', '41977770020', 'consent', true, 'consent_text', 'Formulário Meta',
    'consent_at', now(), 'external_key', 'meta:lead-rep-1') ) ->> 'outcome',
  'created', 'a primeira entrada cria o lead');
select extensions.is(
  public.eva_lead_intake_submit('captacao-site', 'meta_lead_ads', jsonb_build_object(
    'name', 'Rita Meta', 'phone', '41977770020', 'consent', true, 'consent_text', 'Formulário Meta',
    'consent_at', now(), 'external_key', 'meta:lead-rep-1')) ->> 'replay',
  'true', 'o reenvio da mesma entrada é replay');
select extensions.is(
  (select count(*)::int from public.crm_leads where contact_number = '5541977770020'), 1,
  'o reenvio não duplica o lead');
select extensions.is(
  (select count(*)::int from public.crm_lead_acquisition_touches where external_key = 'meta:lead-rep-1'), 1,
  'o reenvio não duplica o toque');

-- ── 3. A conferência também roda depois do bloqueio por telefone ────────────────────────
select extensions.ok(
  (select position('external_key = v_external_key' in substr(prosrc, position('pg_advisory_xact_lock' in prosrc))) > 0
     from pg_proc where oid = 'public.eva_lead_intake_submit(text,text,jsonb,text)'::regprocedure),
  'a conferência de entrada repetida também aparece depois do bloqueio por telefone');

-- ── 4. Permissões não mudaram ───────────────────────────────────────────────────────────
select extensions.ok(not has_function_privilege('anon', 'public.eva_lead_intake_submit(text,text,jsonb,text)', 'execute'),
  'anon não chama a entrada');
select extensions.ok(not has_function_privilege('authenticated', 'public.eva_lead_intake_submit(text,text,jsonb,text)', 'execute'),
  'authenticated não chama a entrada');
select extensions.ok(has_function_privilege('service_role', 'public.eva_lead_intake_submit(text,text,jsonb,text)', 'execute'),
  'service_role chama a entrada');

select * from extensions.finish();
rollback;
