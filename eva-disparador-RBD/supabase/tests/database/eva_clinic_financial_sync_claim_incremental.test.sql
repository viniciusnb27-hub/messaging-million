-- 20261026650100: claim da reconciliação com a LSX incremental e com custo limitado.
-- Fixtures sintéticas, desfeitas no rollback; nenhum paciente, LSX ou provedor real.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- ── Contrato ─────────────────────────────────────────────────────────────────────────────
select extensions.ok((select bool_and(relrowsecurity) from pg_class where oid in
  ('private.eva_clinic_financial_sync_touches'::regclass,'private.eva_clinic_financial_sync_cursors'::regclass)),
  'fila de tocados e cursor com RLS');
select extensions.ok(not has_table_privilege(r,'private.eva_clinic_financial_sync_touches','select')
  and not has_table_privilege(r,'private.eva_clinic_financial_sync_cursors','select'),format('%s não lê a fila nem o cursor',r))
  from unnest(array['anon','authenticated','service_role']) r;
select extensions.ok(not has_function_privilege(r,f,'execute'),format('%s não executa %s',r,f))
  from unnest(array['anon','authenticated','service_role']) r,
  unnest(array['private.eva_clinic_financial_sync_touch(uuid,uuid)','private.eva_clinic_financial_sync_touch_contract(uuid)',
    'private.eva_clinic_financial_sync_touch_trigger()']) f;
select extensions.ok(has_function_privilege('service_role','public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer)','execute')
  and not has_function_privilege('authenticated','public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer)','execute')
  and not has_function_privilege('anon','public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer)','execute'),
  'o claim continua só do service_role');
select extensions.ok((select prosecdef and proconfig=array['search_path=""'] from pg_proc
  where oid='public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer)'::regprocedure),'o claim continua DEFINER com search_path vazio');
select extensions.ok(position('eva_clinic_lsx_status_projection' in
  pg_get_functiondef('public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer)'::regprocedure))>0
  and position('v_budget constant integer:=1000' in
  pg_get_functiondef('public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer)'::regprocedure))>0,
  'o claim continua lendo a projeção do status, com orçamento por chamada');

-- ── Fixture ──────────────────────────────────────────────────────────────────────────────
insert into auth.users(id,email) values ('fa000000-0000-4000-8000-000000000001','claim-inc@example.invalid');
insert into public.crm_empresas(id,name,slug,active) values ('fa100000-0000-4000-8000-000000000001','Claim incremental','claim-incremental',true);
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active';
select set_config('test.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.profiles(id,name,active) values ('fa000000-0000-4000-8000-000000000001','Dono',true)
 on conflict(id) do update set active=true;
insert into public.crm_empresa_members(empresa_id,user_id,role,active)
 values ('fa100000-0000-4000-8000-000000000001','fa000000-0000-4000-8000-000000000001','admin',true);
insert into public.agents(id,user_id,empresa_id,name,type,status)
 values ('fa300000-0000-4000-8000-000000000001','fa000000-0000-4000-8000-000000000001','fa100000-0000-4000-8000-000000000001','Agente','receptive','active');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
 values ('fa100000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'MOBIMEDICAL','fa300000-0000-4000-8000-000000000001',
  'https://clinic.invalid',true,'ACTIVE','{}');
-- 1200 clientes com vínculo e sem identidade de paciente: cada um é avaliado e descartado.
insert into public.pipelines(id,name,owner_id,position,empresa_id) values
 ('fa700000-0000-4000-8000-000000000001','Funil','fa000000-0000-4000-8000-000000000001',0,'fa100000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,position,color,empresa_id) values
 ('fa710000-0000-4000-8000-000000000001','fa700000-0000-4000-8000-000000000001','Novo',0,'#64748b','fa100000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name)
select gen_random_uuid(),'fa100000-0000-4000-8000-000000000001','fa700000-0000-4000-8000-000000000001',
  'fa710000-0000-4000-8000-000000000001','Cliente '||n from generate_series(1,1200) n;
insert into public.eva_clinic_provider_bindings(empresa_id,product_id,client_id,provider_key,provider_client_ref_hash,metadata)
select l.empresa_id,current_setting('test.product')::uuid,l.id,'MOBIMEDICAL',
  encode(extensions.digest(l.id::text,'sha256'),'hex'),'{}'::jsonb
  from public.crm_leads l where l.empresa_id='fa100000-0000-4000-8000-000000000001';
create temp table claim_ids as select client_id, row_number() over (order by client_id) as rn
  from public.eva_clinic_provider_bindings where empresa_id='fa100000-0000-4000-8000-000000000001';
create function pg_temp.claim() returns jsonb language plpgsql as $$
declare r jsonb; begin
  perform set_config('request.jwt.claims','{"role":"service_role"}',true);
  r:=public.eva_clinic_financial_sync_claim_batch('fa100000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,25);
  return r;
end; $$;
create function pg_temp.cursor() returns uuid language sql as $$
  select after_client_id from private.eva_clinic_financial_sync_cursors where empresa_id='fa100000-0000-4000-8000-000000000001' $$;

-- ── Varredura limitada e circular ────────────────────────────────────────────────────────
select extensions.is(jsonb_array_length(pg_temp.claim()->'records'),0,'nenhum vínculo elegível: lote vazio');
select extensions.is(pg_temp.cursor(),(select client_id from claim_ids where rn=1000),
  'uma chamada varre no máximo 1000 vínculos e guarda onde parou');
select pg_temp.claim();
select extensions.is(pg_temp.cursor(),(select client_id from claim_ids where rn=800),
  'a seguinte termina a lista e dá a volta até gastar o orçamento');
delete from public.eva_clinic_provider_bindings where client_id in (select client_id from claim_ids where rn>500);
select pg_temp.claim();
select extensions.is(pg_temp.cursor(),null::uuid,'lista inteira varrida: a próxima chamada recomeça do início');

-- ── Fila de tocados ──────────────────────────────────────────────────────────────────────
insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,reason_code,payload)
values ('fa100000-0000-4000-8000-000000000001','client',(select client_id from claim_ids where rn=7),'status.changed',
  'SYSTEM_RECONCILIATION','{}'::jsonb);
select extensions.is((select count(*)::int from private.eva_clinic_financial_sync_touches
  where client_id=(select client_id from claim_ids where rn=7)),1,'status.changed marca o cliente para a próxima rodada');
select pg_temp.claim();
select extensions.is((select count(*)::int from private.eva_clinic_financial_sync_touches
  where empresa_id='fa100000-0000-4000-8000-000000000001'),0,'o claim consome os tocados');

select * from extensions.finish();
rollback;
