-- Patient plan scope reuses the single unbound WhatsApp lead that carries the
-- phone the patient just confirmed by OTP, and keeps refusing ambiguous or
-- already-bound leads. All fixtures are synthetic and rolled back.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into public.crm_empresas(id,name,slug,active) values
 ('b9100000-0000-4000-8000-000000000001','Lead reuse fixture','lead-reuse-fixture',true);
insert into auth.users(id,email,phone,phone_confirmed_at,raw_app_meta_data) values
 ('b9000000-0000-4000-8000-000000000001','reuse-owner@example.invalid','5541991000001',now(),'{}'),
 ('b9000000-0000-4000-8000-000000000002','reuse-patient@example.invalid','5541991000002',now(),
  '{"eva_patient_self_registration_challenge_id":"b9400000-0000-4000-8000-000000000002"}'),
 ('b9000000-0000-4000-8000-000000000003','reuse-other@example.invalid','5541991000003',now(),'{}');
insert into public.profiles(id,active) values('b9000000-0000-4000-8000-000000000001',true)
 on conflict(id) do update set active=true;
insert into public.eva_products(id,code,name,status)
 values('b9200000-0000-4000-8000-000000000001','MOBIMEDICAL','MobiMedical','active')
 on conflict(code) do update set status='active';
select set_config('test.reuse_product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.pipelines(id,name,owner_id,empresa_id)
 values('b9210000-0000-4000-8000-000000000001','Lead reuse pipeline','b9000000-0000-4000-8000-000000000001','b9100000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values
 ('b9220000-0000-4000-8000-000000000001','b9210000-0000-4000-8000-000000000001','Patients','b9100000-0000-4000-8000-000000000001'),
 ('b9220000-0000-4000-8000-000000000002','b9210000-0000-4000-8000-000000000001','Campaign','b9100000-0000-4000-8000-000000000001');
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('b9100000-0000-4000-8000-000000000001', 'b9000000-0000-4000-8000-000000000001', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status,crm_enabled,crm_pipeline_id,crm_default_stage_id)
 values('b9230000-0000-4000-8000-000000000001','b9000000-0000-4000-8000-000000000001','b9100000-0000-4000-8000-000000000001',
  'Lead reuse agent','receptive','active',true,'b9210000-0000-4000-8000-000000000001','b9220000-0000-4000-8000-000000000001');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,enabled,effect_mode,default_agent_id,base_url)
 values('b9100000-0000-4000-8000-000000000001',current_setting('test.reuse_product')::uuid,'MOBIMEDICAL',true,'ACTIVE',
  'b9230000-0000-4000-8000-000000000001','https://clinic.invalid');

-- The WhatsApp campaign lead that already carries the patient's phone, formatted
-- differently, sitting in another stage with no account bound to it.
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number)
 values('b9300000-0000-4000-8000-000000000001','b9100000-0000-4000-8000-000000000001','b9210000-0000-4000-8000-000000000001',
  'b9220000-0000-4000-8000-000000000002','','+55 41 99100-0002');

insert into private.eva_patient_self_registration_challenges(
 id,challenge_sha256,full_name,phone,cpf_key_hash,phone_key_hash,request_ip_hash,consent_version,status,route_empresa_id,route_agent_id,verified_at
) values('b9400000-0000-4000-8000-000000000002',repeat('1',64),'Synthetic reuse patient','5541991000002',repeat('2',64),repeat('3',64),repeat('4',64),
 'portal-patient-registration-v1','VERIFIED','b9100000-0000-4000-8000-000000000001','b9230000-0000-4000-8000-000000000001',now());
insert into private.eva_patient_self_registration_consents(challenge_id,consent_version,request_ip_hash)
 values('b9400000-0000-4000-8000-000000000002','portal-patient-registration-v1',repeat('4',64));
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select set_config('request.jwt.claim.role','service_role',true);
select extensions.is(public.eva_patient_self_registration_bind_account(
 'b9400000-0000-4000-8000-000000000002','b9000000-0000-4000-8000-000000000002','11144477735',repeat('2',64),repeat('3',64)
)->>'outcome','COMPLETED','real binder completes the verified account');

insert into private.eva_patient_auth_accounts(user_id,empresa_id)
 values('b9000000-0000-4000-8000-000000000002','b9100000-0000-4000-8000-000000000001');
insert into auth.sessions(id,user_id,created_at,updated_at,not_after)
 values('b9500000-0000-4000-8000-000000000002','b9000000-0000-4000-8000-000000000002',now(),now(),now()+interval '1 day');
insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash,pin_hash)
 values(repeat('5',64),'b9000000-0000-4000-8000-000000000002','b9500000-0000-4000-8000-000000000002',
  encode(extensions.digest(repeat('6',64),'sha256'),'hex'),repeat('7',64));
create function pg_temp.reuse_patient() returns void language plpgsql as $$ begin
 perform set_config('request.jwt.claim.sub','b9000000-0000-4000-8000-000000000002',true);
 perform set_config('request.jwt.claim.role','authenticated',true);
 perform set_config('request.jwt.claims','{"sub":"b9000000-0000-4000-8000-000000000002","role":"authenticated","session_id":"b9500000-0000-4000-8000-000000000002"}',true);
 perform set_config('request.headers',jsonb_build_object('x-eva-patient-proof',repeat('6',64))::text,true);
end; $$;
select pg_temp.reuse_patient();
select set_config('test.reuse_leads_before',(select count(*)::text from public.crm_leads where empresa_id='b9100000-0000-4000-8000-000000000001'),true);

-- Case 1: the single unbound lead with the same phone digits is reused.
select extensions.is(private.eva_patient_plan_scope(auth.uid(),true)->>'clientId','b9300000-0000-4000-8000-000000000001',
 'verified patient is bound to the WhatsApp lead that carries the confirmed phone');
select extensions.is((select count(*)::integer from public.eva_client_auth_links where user_id=auth.uid()),1,'exactly one auth link is created');
select extensions.is((select client_id from public.eva_client_auth_links where user_id=auth.uid() and status='ACTIVE'),
 'b9300000-0000-4000-8000-000000000001'::uuid,'the auth link points to the reused lead');
select extensions.is((select count(*)::integer from public.crm_leads where empresa_id='b9100000-0000-4000-8000-000000000001'),
 current_setting('test.reuse_leads_before')::integer,'no new lead is created when the lead is reused');
select extensions.ok((select pipeline_id='b9210000-0000-4000-8000-000000000001' and stage_id='b9220000-0000-4000-8000-000000000002'
 and assigned_seller_id is null and lifecycle_status='active' from public.crm_leads where id='b9300000-0000-4000-8000-000000000001'),
 'reuse keeps pipeline, stage, seller and lifecycle of the lead');
select extensions.is((select contact_name from public.crm_leads where id='b9300000-0000-4000-8000-000000000001'),
 'Synthetic reuse patient','reuse fills the empty contact name from the verified identity');
select extensions.is((select routed_product_id from public.crm_leads where id='b9300000-0000-4000-8000-000000000001'),
 current_setting('test.reuse_product')::uuid,'reuse routes the lead to the clinical product');
select extensions.is((select count(*)::integer from public.eva_commands where actor_user_id=auth.uid()
 and command_type='patient.plan.dependent.claim' and aggregate_id='b9300000-0000-4000-8000-000000000001' and payload->>'reusedLead'='true'),1,
 'reuse is recorded as a governed command flagged reusedLead');
select extensions.is((select count(*)::integer from public.eva_event_ledger where actor_user_id=auth.uid()
 and event_type='patient.plan.client.linked' and payload->>'reusedLead'='true'),1,'reuse is recorded in the event ledger flagged reusedLead');

-- Case 2: idempotent.
select extensions.is(private.eva_patient_plan_scope(auth.uid(),true)->>'clientId','b9300000-0000-4000-8000-000000000001','second call returns the same client');
select extensions.is((select count(*)::integer from public.eva_client_auth_links where user_id=auth.uid()),1,'second call creates no second link');
select extensions.is((select count(*)::integer from public.crm_leads where empresa_id='b9100000-0000-4000-8000-000000000001'),
 current_setting('test.reuse_leads_before')::integer,'second call creates no lead');

-- Case 3: the only matching lead is already bound to another account -> refused.
delete from public.eva_event_ledger where actor_user_id=auth.uid();
delete from public.eva_commands where actor_user_id=auth.uid();
delete from public.eva_client_auth_links where user_id=auth.uid();
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status,created_by)
 values('b9100000-0000-4000-8000-000000000001','b9300000-0000-4000-8000-000000000001','b9000000-0000-4000-8000-000000000003','ACTIVE','b9000000-0000-4000-8000-000000000003');
select extensions.throws_ok($q$select private.eva_patient_plan_scope(auth.uid(),true)$q$,'42501','patient_plan_client_reconciliation_required',
 'lead already bound to another account is not taken over');
select extensions.is((select count(*)::integer from public.eva_client_auth_links where user_id=auth.uid()),0,'refusal creates no link');
delete from public.eva_client_auth_links where client_id='b9300000-0000-4000-8000-000000000001';

-- Case 3b: the only matching lead is another holder's dependent -> refused.
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name)
 values('b9300000-0000-4000-8000-000000000009','b9100000-0000-4000-8000-000000000001','b9210000-0000-4000-8000-000000000001','b9220000-0000-4000-8000-000000000001','Synthetic holder');
insert into public.eva_client_relationships(empresa_id,product_id,responsible_client_id,beneficiary_client_id,relationship_type,status)
 values('b9100000-0000-4000-8000-000000000001',current_setting('test.reuse_product')::uuid,'b9300000-0000-4000-8000-000000000009',
  'b9300000-0000-4000-8000-000000000001','DEPENDENT','ACTIVE');
select extensions.throws_ok($q$select private.eva_patient_plan_scope(auth.uid(),true)$q$,'42501','patient_plan_client_reconciliation_required',
 'lead that is another holder''s dependent is not taken over');
delete from public.eva_client_relationships where beneficiary_client_id='b9300000-0000-4000-8000-000000000001';

-- Case 4: two leads with the same phone -> refused.
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number)
 values('b9300000-0000-4000-8000-000000000002','b9100000-0000-4000-8000-000000000001','b9210000-0000-4000-8000-000000000001',
  'b9220000-0000-4000-8000-000000000002','Duplicate campaign lead','5541991000002');
select extensions.throws_ok($q$select private.eva_patient_plan_scope(auth.uid(),true)$q$,'42501','patient_plan_client_reconciliation_required',
 'two leads with the same phone still require human reconciliation');
select extensions.is((select count(*)::integer from public.eva_client_auth_links where user_id=auth.uid()),0,'ambiguous refusal creates no link');

-- Case 5: no matching lead -> a new lead is created and linked (previous behavior).
update public.crm_leads set contact_number='5541990000001' where id='b9300000-0000-4000-8000-000000000001';
update public.crm_leads set contact_number='5541990000002' where id='b9300000-0000-4000-8000-000000000002';
select set_config('test.reuse_leads_before',(select count(*)::text from public.crm_leads where empresa_id='b9100000-0000-4000-8000-000000000001'),true);
select set_config('test.reuse_new_scope',private.eva_patient_plan_scope(auth.uid(),true)::text,true);
select extensions.ok((current_setting('test.reuse_new_scope')::jsonb->>'clientId') is not null
 and (current_setting('test.reuse_new_scope')::jsonb->>'clientId') not in ('b9300000-0000-4000-8000-000000000001','b9300000-0000-4000-8000-000000000002'),
 'without a matching lead a fresh client is materialized');
select extensions.is((select count(*)::integer from public.crm_leads where empresa_id='b9100000-0000-4000-8000-000000000001'),
 current_setting('test.reuse_leads_before')::integer+1,'a new lead is created when no phone matches');
select extensions.ok((select contact_number='5541991000002' and pipeline_id='b9210000-0000-4000-8000-000000000001' and stage_id='b9220000-0000-4000-8000-000000000001'
 from public.crm_leads where id=(current_setting('test.reuse_new_scope')::jsonb->>'clientId')::uuid),'new lead is routed to the agent default stage');
select extensions.is((select count(*)::integer from public.eva_client_auth_links where user_id=auth.uid()
 and client_id=(current_setting('test.reuse_new_scope')::jsonb->>'clientId')::uuid and status='ACTIVE'),1,'new lead is linked to the account');
select extensions.is((select payload->>'reusedLead' from public.eva_commands where actor_user_id=auth.uid() and command_type='patient.plan.dependent.claim'),
 'false','new lead command is flagged reusedLead=false');
select extensions.ok((select prosecdef and proconfig @> array['search_path=""'] from pg_proc
 where oid='private.eva_patient_plan_scope(uuid,boolean)'::regprocedure),'scope keeps security definer and empty search path');
select extensions.ok(not has_function_privilege('anon','private.eva_patient_plan_scope(uuid,boolean)','EXECUTE')
 and not has_function_privilege('authenticated','private.eva_patient_plan_scope(uuid,boolean)','EXECUTE')
 and not has_function_privilege('service_role','private.eva_patient_plan_scope(uuid,boolean)','EXECUTE'),
 'scope remains unavailable to every application role');

select * from extensions.finish();
rollback;
