-- Synthetic database contract only: no patient, provider, or production data.
-- Status do cliente, fonte única (20261026200000).
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

select ok((select not p.prosecdef and p.provolatile='s' from pg_proc p
  where p.oid='public.eva_client_status(uuid,uuid[])'::regprocedure),'the status function is a stable security invoker');
select ok((select p.prosecdef and p.proconfig=array['search_path=""'] from pg_proc p
  where p.oid='public.eva_client_status_resolve(uuid,uuid)'::regprocedure),'the row resolver is a definer with an empty search_path');
select ok(has_function_privilege('authenticated','public.eva_client_status(uuid,uuid[])','execute')
  and not has_function_privilege('anon','public.eva_client_status(uuid,uuid[])','execute')
  and not has_function_privilege('anon','public.eva_client_status_resolve(uuid,uuid)','execute'),'anon has no access');
select ok((select relrowsecurity from pg_class where oid='private.eva_client_status_lsx_map'::regclass)
  and not has_table_privilege('authenticated','private.eva_client_status_lsx_map','select'),'the LSX map is private');
select is((select string_agg(status,',' order by precedence desc) from private.eva_client_status_lsx_map),
  'CANCELADO,SUSPENSO,INADIMPLENTE,PAGANTE,DEPENDENTE,CORTESIA,DEGUSTACAO,OPORTUNIDADE','precedence of the eight statuses');
select is((select string_agg(status,',' order by status) from private.eva_client_status_lsx_map where lsx_active),
  'CORTESIA,DEGUSTACAO,DEPENDENTE,INADIMPLENTE,PAGANTE','who is active in LSX');
select is((select count(*)::integer from private.eva_clinic_trial_active(gen_random_uuid()))
  +(select count(*)::integer from private.eva_clinic_trial_ended(gen_random_uuid())),0,'no trial source yet');

-- Fixture: a member, an outsider, a client with a courtesy and a lead without a plan.
insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('ce010000-0000-4000-8000-000000000001','authenticated','authenticated','member.status@example.invalid',now(),now()),
 ('ce010000-0000-4000-8000-000000000002','authenticated','authenticated','outsider.status@example.invalid',now(),now());
insert into public.profiles(id,name,active) values
 ('ce010000-0000-4000-8000-000000000001','Synthetic member',true),
 ('ce010000-0000-4000-8000-000000000002','Synthetic outsider',true) on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values ('ce010000-0000-4000-8000-000000000001','c_level') on conflict do nothing;
insert into private.eva_c_level_owner(singleton,user_id,appointed_by,appointment_reason)
 values(true,'ce010000-0000-4000-8000-000000000001','ce010000-0000-4000-8000-000000000001','Synthetic status certification; rollback')
 on conflict(singleton) do update set user_id=excluded.user_id,appointed_by=excluded.appointed_by,appointment_reason=excluded.appointment_reason;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source) values
 ('ce010000-0000-4000-8000-000000000001','Synthetic member','member.status@example.invalid',null,null,'c_level','active','supabase');
insert into public.crm_empresas(id,name,slug,active) values ('ce020000-0000-4000-8000-000000000001','Client Status','client-status',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
 ('ce020000-0000-4000-8000-000000000001','ce010000-0000-4000-8000-000000000001','admin',true);
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active',sales_enabled=true,billing_enabled=true;
select set_config('test.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.agents(id,user_id,empresa_id,name,type,status)
 values ('ce030000-0000-4000-8000-000000000001','ce010000-0000-4000-8000-000000000001','ce020000-0000-4000-8000-000000000001','Synthetic agent','receptive','active');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
 values ('ce020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'MOBIMEDICAL','ce030000-0000-4000-8000-000000000001','https://clinic.invalid',true,'ACTIVE','{}');
insert into public.pipelines(id,name,owner_id,empresa_id) values ('ce040000-0000-4000-8000-000000000001','Synthetic Status','ce010000-0000-4000-8000-000000000001','ce020000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values ('ce050000-0000-4000-8000-000000000001','ce040000-0000-4000-8000-000000000001','Synthetic','ce020000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('ce060000-0000-4000-8000-000000000001','ce020000-0000-4000-8000-000000000001','ce040000-0000-4000-8000-000000000001','ce050000-0000-4000-8000-000000000001','Synthetic courtesy','5511999006001'),
 ('ce060000-0000-4000-8000-000000000002','ce020000-0000-4000-8000-000000000001','ce040000-0000-4000-8000-000000000001','ce050000-0000-4000-8000-000000000001','Synthetic lead','5511999006002');
insert into public.eva_finance_tenant_legal_identities(empresa_id,cnpj,legal_name,verified_at,verified_by)
 values('ce020000-0000-4000-8000-000000000001','00000000000191','Synthetic seller',now(),'ce010000-0000-4000-8000-000000000001');
insert into public.eva_finance_settings(empresa_id,gateway_provider,gateway_mode,tax_rate_bps)
 values('ce020000-0000-4000-8000-000000000001','asaas','live',0)
 on conflict(empresa_id) do update set gateway_provider='asaas',gateway_mode='live',tax_rate_bps=0;
insert into public.eva_product_catalog(product_key,name) values('mobimedical','MobiMedical') on conflict do nothing;
insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id) values
 ('ce070000-0000-4000-8000-000000000001','ce020000-0000-4000-8000-000000000001','mobimedical','Individual','monthly',3990,true,'client-status-fixture','pa_individual');
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select set_config('request.jwt.claim.role','service_role',true);
select is(public.eva_finance_approve_patient_plan_offer('ce020000-0000-4000-8000-000000000001','ce010000-0000-4000-8000-000000000001',
  'ce070000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'INDIVIDUAL','synthetic laboratory','client-status-individual',
  now()-interval '1 day',now()+interval '1 year','client-status-approval-1','Synthetic approval; no provider effects')->>'totalLives','1','Individual offer approved');
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled) values('ce020000-0000-4000-8000-000000000001','eva.clinic_courtesy',true);
select is(public.eva_clinic_courtesy_grant('ce060000-0000-4000-8000-000000000001',30,'Fixture de status')->>'outcome','GRANTED','a courtesy fixture');

select is((select status from public.eva_client_status('ce020000-0000-4000-8000-000000000001',
  array['ce060000-0000-4000-8000-000000000001']::uuid[])),'CORTESIA','a courtesy patient is CORTESIA');
select ok((select (detail->>'courtesy_until')::timestamptz=private.eva_clinic_courtesy_end_from_today(30) and detail->>'lsx_active'='true'
  from public.eva_client_status('ce020000-0000-4000-8000-000000000001',array['ce060000-0000-4000-8000-000000000001']::uuid[])),
  'with its last day and active in LSX');
-- 20261026310000: a lead without a plan, courtesy or free visit is an opportunity, inactive in LSX.
select ok((select status='OPORTUNIDADE' and detail->>'lsx_active'='false'
  from public.eva_client_status('ce020000-0000-4000-8000-000000000001',array['ce060000-0000-4000-8000-000000000002']::uuid[])),
  'a lead without a plan is an opportunity, inactive in LSX');
update public.crm_leads set lifecycle_status='archived' where id='ce060000-0000-4000-8000-000000000002';
select is((select status from public.eva_client_status('ce020000-0000-4000-8000-000000000001',
  array['ce060000-0000-4000-8000-000000000002']::uuid[])),null,'an archived lead is out of the funnel and has no status');
update public.crm_leads set lifecycle_status='active' where id='ce060000-0000-4000-8000-000000000002';
select is((select count(*)::integer from public.eva_client_status('ce020000-0000-4000-8000-000000000001')),2,
  'null client list returns every visible client');

-- The courtesy ends without payment: OPORTUNIDADE, inactive in LSX, never CANCELADO.
select is(private.eva_client_status_record_change('ce020000-0000-4000-8000-000000000001','ce060000-0000-4000-8000-000000000001',
  'CORTESIA','ce090000-0000-4000-8000-000000000001','test'),'CORTESIA','no change, no event');
update private.eva_clinic_courtesies set ends_at=starts_at where client_id='ce060000-0000-4000-8000-000000000001';
-- 20261026490100: without the Diretoria alert the date alone never cuts access.
select is((select status from public.eva_client_status('ce020000-0000-4000-8000-000000000001',
  array['ce060000-0000-4000-8000-000000000001']::uuid[])),'CORTESIA','a courtesy past its date without the alert keeps access');
select private.eva_clinic_courtesy_expiry_sweep('ce020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid);
select ok((select status='OPORTUNIDADE' and detail->>'lsx_active'='false'
  from public.eva_client_status('ce020000-0000-4000-8000-000000000001',array['ce060000-0000-4000-8000-000000000001']::uuid[])),
  'an ended courtesy is an opportunity, inactive in LSX');
select is(private.eva_client_status_record_change('ce020000-0000-4000-8000-000000000001','ce060000-0000-4000-8000-000000000001',
  'CORTESIA','ce090000-0000-4000-8000-000000000001','test'),'OPORTUNIDADE','the change is recorded');
select ok((select count(*)=1 from public.eva_event_ledger where event_type='status.changed' and aggregate_type='client'
  and aggregate_id='ce060000-0000-4000-8000-000000000001' and causation_id='ce090000-0000-4000-8000-000000000001'
  and payload->>'status_before'='CORTESIA' and payload->>'status_after'='OPORTUNIDADE'),
  'one status.changed with its cause');

select set_config('request.jwt.claim.role','',true);
select set_config('request.jwt.claims','{"role":"authenticated","sub":"ce010000-0000-4000-8000-000000000002"}',true);
set local role authenticated;
select throws_ok($$select public.eva_client_status_resolve('ce020000-0000-4000-8000-000000000001','ce060000-0000-4000-8000-000000000001')$$,
  '42501','client_status_access_denied','an outsider gets nothing');
select is((select count(*)::integer from public.eva_client_status('ce020000-0000-4000-8000-000000000001')),0,
  'and sees no client through RLS');
reset role;

select * from finish();
rollback;
