-- LSX import: classificação cortesia x pagante (20261027240000) e relatório agregado.
-- Fixtures sintéticas, revertidas no rollback.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

select extensions.is(private.eva_clinic_lsx_import_class('ACTIVE',203,current_date+30),'PAGANTE_LSX','ativo com plano vigente paga');
select extensions.is(private.eva_clinic_lsx_import_class('ACTIVE',null,null),'CORTESIA_CANDIDATA','ativo sem plano é candidato a cortesia');
select extensions.is(private.eva_clinic_lsx_import_class('ACTIVE',203,current_date-1),'CORTESIA_CANDIDATA','plano vencido não paga');
select extensions.is(private.eva_clinic_lsx_import_class('INACTIVE',203,current_date+30),'INATIVO','inativo na LSX');
select extensions.is(private.eva_clinic_lsx_import_class(null,null,null),'SEM_STATUS','sem status');
select extensions.ok(not has_function_privilege(r,'private.eva_clinic_lsx_import_class(text,integer,date)','EXECUTE'),r||' não executa o classificador')
 from unnest(array['anon','authenticated','service_role']) r;
select extensions.ok((select prosecdef and proconfig @> array['search_path=""'] from pg_proc where oid='public.eva_clinic_lsx_import_report(uuid,uuid)'::regprocedure),'relatório é definer com search_path vazio');
select extensions.ok(has_function_privilege('service_role','public.eva_clinic_lsx_import_report(uuid,uuid)','EXECUTE')
 and not has_function_privilege('anon','public.eva_clinic_lsx_import_report(uuid,uuid)','EXECUTE')
 and not has_function_privilege('authenticated','public.eva_clinic_lsx_import_report(uuid,uuid)','EXECUTE'),'relatório só para service_role');
select extensions.is((select count(*)::integer from pg_proc p join pg_namespace n on n.oid=p.pronamespace
 where n.nspname='private' and p.proname='eva_clinic_lsx_import_class_patch'),0,'o helper de patch foi removido');
select extensions.ok(position('klass' in pg_get_functiondef('public.eva_clinic_lsx_import_apply_page(uuid,integer,jsonb,integer,integer)'::regprocedure))>0,'apply_page conta as classes');

-- ── Fixture (same shape as eva_patient_plan_scope_reuse_lead) ────────────────────────────
insert into public.crm_empresas(id,name,slug,active) values
 ('c7100000-0000-4000-8000-000000000001','LSX import fixture','lsx-import-fixture',true);
insert into auth.users(id,email,phone,phone_confirmed_at,raw_app_meta_data) values
 ('c7000000-0000-4000-8000-000000000001','lsx-owner@example.invalid','5541992000001',now(),'{}'),
 ('c7000000-0000-4000-8000-000000000002','lsx-patient@example.invalid','5541991000002',now(),
  '{"eva_patient_self_registration_challenge_id":"c7400000-0000-4000-8000-000000000002"}');
insert into public.profiles(id,active) values('c7000000-0000-4000-8000-000000000001',true)
 on conflict(id) do update set active=true;
insert into public.eva_products(id,code,name,status)
 values('c7200000-0000-4000-8000-000000000001','MOBIMEDICAL','MobiMedical','active')
 on conflict(code) do update set status='active';
select set_config('test.lsx_product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
select set_config('test.lsx_empresa','c7100000-0000-4000-8000-000000000001',true);
insert into public.pipelines(id,name,owner_id,empresa_id)
 values('c7210000-0000-4000-8000-000000000001','LSX import pipeline','c7000000-0000-4000-8000-000000000001','c7100000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values
 ('c7220000-0000-4000-8000-000000000001','c7210000-0000-4000-8000-000000000001','Patients','c7100000-0000-4000-8000-000000000001');
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('c7100000-0000-4000-8000-000000000001', 'c7000000-0000-4000-8000-000000000001', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status,crm_enabled,crm_pipeline_id,crm_default_stage_id)
 values('c7230000-0000-4000-8000-000000000001','c7000000-0000-4000-8000-000000000001','c7100000-0000-4000-8000-000000000001',
  'LSX import agent','receptive','active',true,'c7210000-0000-4000-8000-000000000001','c7220000-0000-4000-8000-000000000001');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,enabled,effect_mode,default_agent_id,base_url)
 values('c7100000-0000-4000-8000-000000000001',current_setting('test.lsx_product')::uuid,'MOBIMEDICAL',true,'ACTIVE',
  'c7230000-0000-4000-8000-000000000001','https://clinic.invalid');

create function pg_temp.as_service() returns void language plpgsql as $$ begin
 perform set_config('request.jwt.claims','{"role":"service_role"}',true);
 perform set_config('request.jwt.claim.role','service_role',true);
 perform set_config('request.jwt.claim.sub','',true);
end; $$;
create function pg_temp.page(p_run jsonb,p_page integer,p_patients jsonb,p_next integer) returns jsonb language sql as $$
 select public.eva_clinic_lsx_import_apply_page((p_run->>'runId')::uuid,p_page,p_patients,p_next,jsonb_array_length(p_patients));
$$;
select pg_temp.as_service();

-- DRY_RUN: conta classes e não grava nada.
select set_config('test.run',public.eva_clinic_lsx_import_run_start(current_setting('test.lsx_empresa')::uuid,current_setting('test.lsx_product')::uuid,'DRY_RUN',0)::text,true);
select set_config('test.result',pg_temp.page(current_setting('test.run')::jsonb,1,format('[
 {"providerPatientId":"201","cpf":"111.444.777-35","name":"Pagante Sintético","providerStatus":"ACTIVE","planId":"203","planExpiry":"%s","isHolder":true},
 {"providerPatientId":"202","cpf":"529.982.247-25","name":"Cortesia Sintética","providerStatus":"ACTIVE","isHolder":true}]',current_date+30)::jsonb,null)::text,true);
select extensions.is(current_setting('test.result')::jsonb#>>'{counters,classes,PAGANTE_LSX}','1','dry run conta o pagante');
select extensions.is(current_setting('test.result')::jsonb#>>'{counters,classes,CORTESIA_CANDIDATA}','1','dry run conta a candidata a cortesia');
select extensions.is((select count(*)::integer from private.eva_clinic_lsx_import_patients),0,'dry run não grava recibo');

-- APPLY: só a candidata fica elegível a cortesia.
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled) values(current_setting('test.lsx_empresa')::uuid,'eva.clinic_lsx_import',true);
select set_config('test.run',public.eva_clinic_lsx_import_run_start(current_setting('test.lsx_empresa')::uuid,current_setting('test.lsx_product')::uuid,'APPLY',0)::text,true);
select pg_temp.page(current_setting('test.run')::jsonb,1,format('[
 {"providerPatientId":"201","cpf":"11144477735","name":"Pagante Sintético","providerStatus":"ACTIVE","planId":"203","planExpiry":"%s","isHolder":true},
 {"providerPatientId":"202","cpf":"52998224725","name":"Cortesia Sintética","providerStatus":"ACTIVE","isHolder":true}]',current_date+30)::jsonb,null);
select extensions.is((select courtesy_status from private.eva_clinic_lsx_import_patients where provider_patient_id='201'),'NOT_REQUIRED','pagante não entra na cortesia');
select extensions.is((select courtesy_status from private.eva_clinic_lsx_import_patients where provider_patient_id='202'),'ELIGIBLE','candidata fica elegível');

-- Relatório: só contagens.
select set_config('test.report',public.eva_clinic_lsx_import_report(current_setting('test.lsx_empresa')::uuid,current_setting('test.lsx_product')::uuid)::text,true);
select extensions.is(current_setting('test.report')::jsonb#>>'{recibos,importados}','2','relatório conta os importados');
select extensions.is(current_setting('test.report')::jsonb#>>'{importadosPorClasse,PAGANTE_LSX}','1','relatório conta pagantes');
select extensions.is(current_setting('test.report')::jsonb#>>'{cortesiaDosImportados,ELIGIBLE}','1','relatório conta elegíveis');
select extensions.is(current_setting('test.report')::jsonb->>'externalEffects','false','relatório sem efeito externo');
select extensions.ok(current_setting('test.report') !~ '11144477735|52998224725|Sintétic','relatório não traz CPF nem nome');
select * from extensions.finish();
rollback;
