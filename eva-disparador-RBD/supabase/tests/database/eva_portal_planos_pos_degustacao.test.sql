-- F50-C: a degustação usada não volta como consulta grátis (fixture da 207). Transação descartável, sem provedor.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();
insert into auth.users(id,email) values
 ('a0000000-0000-4000-8000-000000000001','paid-holder@example.invalid'),
 ('a0000000-0000-4000-8000-000000000002','paid-dependent@example.invalid');
insert into public.profiles(id,active) values
 ('a0000000-0000-4000-8000-000000000001',true),
 ('a0000000-0000-4000-8000-000000000002',true)
on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active) values
 ('a1000000-0000-4000-8000-000000000001','Paid priority fixture','paid-priority-fixture',true),
 ('a1000000-0000-4000-8000-000000000002','Paid priority foreign','paid-priority-foreign',true);
insert into public.eva_products(id,code,name,status)
values ('a2000000-0000-4000-8000-000000000001','MOBIMEDICAL','MobiMedical','active')
on conflict(code) do update set status='active';
select set_config('test.paid_product_id',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.pipelines(id,name,owner_id,empresa_id)
values ('a2100000-0000-4000-8000-000000000001','Paid priority pipeline','a0000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id)
values ('a2200000-0000-4000-8000-000000000001','a2100000-0000-4000-8000-000000000001','Patients','a1000000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name) values
 ('a3000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001','a2100000-0000-4000-8000-000000000001','a2200000-0000-4000-8000-000000000001','Synthetic holder'),
 ('a3000000-0000-4000-8000-000000000002','a1000000-0000-4000-8000-000000000001','a2100000-0000-4000-8000-000000000001','a2200000-0000-4000-8000-000000000001','Synthetic dependent');
insert into public.eva_identity_profiles(user_id,email,cpf_digits,status) values
 ('a0000000-0000-4000-8000-000000000001','paid-holder@example.invalid','52998224725','active'),
 ('a0000000-0000-4000-8000-000000000002','paid-dependent@example.invalid','11144477735','active');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status) values
 ('a1000000-0000-4000-8000-000000000001','a3000000-0000-4000-8000-000000000001','a0000000-0000-4000-8000-000000000001','ACTIVE'),
 ('a1000000-0000-4000-8000-000000000001','a3000000-0000-4000-8000-000000000002','a0000000-0000-4000-8000-000000000002','ACTIVE');
insert into public.eva_client_relationships(empresa_id,product_id,responsible_client_id,beneficiary_client_id,relationship_type,status)
values ('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'a3000000-0000-4000-8000-000000000001','a3000000-0000-4000-8000-000000000002','DEPENDENT','ACTIVE');
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('a1000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000001', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status)
values ('a2300000-0000-4000-8000-000000000001','a0000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001','Synthetic clinical provider','receptive','active');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,enabled,effect_mode,default_agent_id,base_url)
values ('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'MOBIMEDICAL',true,'ACTIVE','a2300000-0000-4000-8000-000000000001','https://clinic.invalid');
insert into public.eva_clinic_provider_bindings(empresa_id,product_id,client_id,provider_key,provider_client_ref_hash,status,last_verified_at,metadata)
select 'a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,link.client_id,
 'MOBIMEDICAL',encode(sha256(convert_to(identity.cpf_digits,'UTF8')),'hex'),'ACTIVE',now(),'{"identityHashScheme":"sha256-cpf-digits-v1"}'::jsonb
from public.eva_client_auth_links link join public.eva_identity_profiles identity on identity.user_id=link.user_id
where link.empresa_id='a1000000-0000-4000-8000-000000000001';
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,document,source_lead_id)
values ('a4000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001','person','Synthetic holder','52998224725','a3000000-0000-4000-8000-000000000001');
insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents)
values ('a5000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001','a4000000-0000-4000-8000-000000000001','a3000000-0000-4000-8000-000000000001','paid-priority','active',5990);
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status)
values ('a6000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001','a5000000-0000-4000-8000-000000000001',1,current_date,5990,'paid');
insert into public.eva_finance_payments(id,empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at,raw_event_id)
values ('a7000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001','a6000000-0000-4000-8000-000000000001','asaas','paid-priority-payment','confirmed',5990,now(),'paid-priority-event');
insert into private.eva_finance_asaas_event_inbox(id,empresa_id,account_ref,event_id,normalized_event)
values ('a8000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001','fixture-account','paid-priority-event','{"eventType":"PAYMENT_RECEIVED","paymentStatus":"RECEIVED","paymentId":"paid-priority-payment","grossAmountCents":5990,"category":"RECEIVED"}');
insert into public.eva_clinic_entitlements(id,empresa_id,product_id,client_id,entitlement_type,status,remaining_uses,valid_until,source_ref)
values ('a9000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'a3000000-0000-4000-8000-000000000001','PA','ACTIVE',2,now()+interval '1 month','asaas:paid-priority-holder');
insert into private.eva_clinic_received_entitlements(entitlement_id,payment_id,inbox_id)
values ('a9000000-0000-4000-8000-000000000001','a7000000-0000-4000-8000-000000000001','a8000000-0000-4000-8000-000000000001');

update auth.users set phone=case id when 'a0000000-0000-4000-8000-000000000001'::uuid then '5541991110001' else '5541991110002' end,
 phone_confirmed_at=now() where id in ('a0000000-0000-4000-8000-000000000001','a0000000-0000-4000-8000-000000000002');
update public.eva_identity_profiles set display_name='Synthetic patient',eva_role='client',
 phone=case user_id when 'a0000000-0000-4000-8000-000000000001'::uuid then '5541991110001' else '5541991110002' end
 where user_id in ('a0000000-0000-4000-8000-000000000001','a0000000-0000-4000-8000-000000000002');
insert into public.user_roles(user_id,role) values('a0000000-0000-4000-8000-000000000001','client'),('a0000000-0000-4000-8000-000000000002','client') on conflict do nothing;

update public.eva_client_relationships set status='ENDED' where empresa_id='a1000000-0000-4000-8000-000000000001';

-- Patient 1 remains paid; patient 2 is a new independent native patient.
delete from public.eva_clinic_provider_bindings where client_id='a3000000-0000-4000-8000-000000000002';
insert into private.eva_patient_auth_accounts(user_id,empresa_id)
 select id,'a1000000-0000-4000-8000-000000000001' from auth.users where id in ('a0000000-0000-4000-8000-000000000001','a0000000-0000-4000-8000-000000000002');
insert into auth.sessions(id,user_id,created_at,updated_at,not_after) values
 ('b1000000-0000-4000-8000-000000000002','a0000000-0000-4000-8000-000000000002',now(),now(),now()+interval '1 day');
insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash,pin_hash)
 values(repeat('d',64),'a0000000-0000-4000-8000-000000000002','b1000000-0000-4000-8000-000000000002',encode(extensions.digest(repeat('a',64),'sha256'),'hex'),repeat('e',64));
insert into private.eva_patient_self_registration_challenges(id,challenge_sha256,phone_key_hash,request_ip_hash,consent_version,status,route_empresa_id,bound_user_id,completed_at)
 values('b2000000-0000-4000-8000-000000000002',repeat('1',64),repeat('2',64),repeat('3',64),'portal-patient-registration-v1','COMPLETED','a1000000-0000-4000-8000-000000000001','a0000000-0000-4000-8000-000000000002',now());
insert into private.eva_patient_self_registration_consents(challenge_id,user_id,consent_version,request_ip_hash,completed_at)
 values('b2000000-0000-4000-8000-000000000002','a0000000-0000-4000-8000-000000000002','portal-patient-registration-v1',repeat('3',64),now());
create function pg_temp.patient() returns void language plpgsql as $$ begin
 perform set_config('request.jwt.claim.sub','a0000000-0000-4000-8000-000000000002',true);
 perform set_config('request.jwt.claim.role','authenticated',true);
 perform set_config('request.jwt.claims','{"sub":"a0000000-0000-4000-8000-000000000002","role":"authenticated","session_id":"b1000000-0000-4000-8000-000000000002"}',true);
 perform set_config('request.headers',jsonb_build_object('x-eva-patient-proof',repeat('a',64))::text,true);
end; $$;
create function pg_temp.service() returns void language plpgsql as $$ begin
 perform set_config('request.jwt.claim.sub','',true);
 perform set_config('request.jwt.claim.role','service_role',true);
 perform set_config('request.jwt.claims','{"role":"service_role"}',true);
end; $$;
create function pg_temp.trial_id() returns uuid language sql as $$ select (current_setting('test.trial')::jsonb->>'trialId')::uuid; $$;
create function pg_temp.claim(r boolean default false) returns jsonb language sql as $$
 select public.eva_clinic_trial_provisioning_claim(pg_temp.trial_id(),'a0000000-0000-4000-8000-000000000002',r); $$;
create function pg_temp.complete(s text default 'VERIFIED',patient text default '123',tag text default '456',h text default repeat('f',64))
 returns jsonb language sql as $$ select public.eva_clinic_trial_provisioning_complete(pg_temp.trial_id(),'a0000000-0000-4000-8000-000000000002',s,patient,tag,h); $$;
create function pg_temp.emergency(u uuid default 'a0000000-0000-4000-8000-000000000002',c uuid default 'a3000000-0000-4000-8000-000000000002')
 returns jsonb language sql as $$ select public.eva_clinic_emergency_session_claim(u,'a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,c,'b3000000-0000-4000-8000-000000000001'); $$;
select extensions.ok(not has_function_privilege('authenticated','public.eva_clinic_trial_provisioning_claim(uuid,uuid,boolean)','EXECUTE'),'browser cannot claim');
select extensions.ok(not has_function_privilege('anon','public.eva_clinic_trial_provisioning_complete(uuid,uuid,text,text,text,text)','EXECUTE'),'anon cannot complete');
select extensions.ok(not has_function_privilege('service_role','private.eva_clinic_emergency_session_claim_paid_legacy(uuid,uuid,uuid,uuid,uuid)','EXECUTE'),'service cannot bypass wrapper');
select extensions.ok(to_regprocedure('public.eva_clinic_emergency_session_claim_paid_legacy(uuid,uuid,uuid,uuid,uuid)') is null,'no exposed legacy bypass');
update private.eva_patient_auth_devices set unlocked_until=now()+interval '15 minutes';
select pg_temp.patient();

-- Flag desligada: nada muda (o titular novo segue elegível).
select extensions.is(public.eva_patient_clinic_trial_eligibility()->>'eligible','true','flag off: eligibility unchanged');
select extensions.ok(not private.eva_clinic_free_visit_used('a1000000-0000-4000-8000-000000000001',
  current_setting('test.paid_product_id')::uuid,'a3000000-0000-4000-8000-000000000002'),'flag off: helper says not used');

insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled)
values ('a1000000-0000-4000-8000-000000000001','eva.portal_planos_pos_degustacao',true);
select extensions.is(public.eva_patient_clinic_trial_eligibility()->>'eligible','true','flag on, no degustação: still eligible');

-- Degustação do titular ativada e encerrada (consulta usada).
insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,
  required_capability,risk_class,external_effect,reason_code,actor_user_id,result)
values ('f5000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,
  'patient.clinic.trial.207.consent','clinic.trial','f5000000-0000-4000-8000-000000000002','f50-degustacao-fixture',
  '{}'::jsonb,'EXECUTED','patient.plan.self','HIGH',false,'CLINIC_OPERATION','a0000000-0000-4000-8000-000000000002','{}'::jsonb);
insert into private.eva_clinic_degustacoes(empresa_id,product_id,client_id,status,kind,consultations_granted,days_granted,
  consultations_used,phone_sha256,cpf_sha256,granted_via,granted_by_ref,reason,grant_command_id,portal_activated_at,ends_at,closed_at,close_reason)
values ('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'a3000000-0000-4000-8000-000000000002',
  'ENCERRADA','CONSULTA',1,30,1,repeat('b',64),encode(extensions.digest('11144477735','sha256'),'hex'),'SPIN','test:f50',
  'Degustação de teste','f5000000-0000-4000-8000-000000000001',
  now()-interval '2 hours',now()+interval '29 days',now()-interval '1 hour','consultation_used');

select extensions.ok(private.eva_clinic_free_visit_used('a1000000-0000-4000-8000-000000000001',
  current_setting('test.paid_product_id')::uuid,'a3000000-0000-4000-8000-000000000002'),'used degustação counts as the free visit');
select extensions.is(public.eva_patient_clinic_trial_eligibility()->>'eligible','false','used degustação: the free visit is not offered again');
select extensions.is(public.eva_patient_clinic_trial_eligibility()->>'trialAvailable','false','used degustação: trialAvailable false');
select extensions.throws_ok($q$select public.eva_patient_clinic_trial_prepare(true)$q$,'42501','patient_clinic_trial_unavailable',
  'used degustação: the free visit cannot be prepared');
select extensions.is((select count(*)::integer from private.eva_clinic_trial_provisionings
  where client_id='a3000000-0000-4000-8000-000000000002'),0,'refusal writes nothing');

-- 1 por CPF: outra ficha com o mesmo CPF também não ganha a consulta grátis.
select extensions.ok(private.eva_clinic_free_visit_used('a1000000-0000-4000-8000-000000000001',
  current_setting('test.paid_product_id')::uuid,'a3000000-0000-4000-8000-000000000099',
  encode(extensions.digest('11144477735','sha256'),'hex')),'same CPF on another record counts as used');

-- Titular com plano (fixture 1: pagante e cadastrado na clínica) também não vê a consulta grátis.
select extensions.ok(private.eva_clinic_free_visit_used('a1000000-0000-4000-8000-000000000001',
  current_setting('test.paid_product_id')::uuid,'a3000000-0000-4000-8000-000000000001'),'paid holder bound at the clinic: no free visit');
select extensions.ok(exists(select 1 from private.eva_clinic_received_pa_entitlement_ids('a1000000-0000-4000-8000-000000000001',
  current_setting('test.paid_product_id')::uuid,'a3000000-0000-4000-8000-000000000001')),'paid holder keeps the paid PA');

-- A prontidão usa a mesma regra; ninguém da API executa o teste direto.
select extensions.ok(pg_get_functiondef('public.eva_clinic_patient_readiness(uuid,uuid,uuid)'::regprocedure)
  like '%eva_clinic_free_visit_used(p_empresa_id, p_product_id, v_beneficiary) into v_trial%','readiness uses the shared rule');
select extensions.ok(not has_function_privilege('authenticated','private.eva_clinic_free_visit_used(uuid,uuid,uuid,text)','EXECUTE')
  and not has_function_privilege('anon','private.eva_clinic_free_visit_used(uuid,uuid,uuid,text)','EXECUTE')
  and not has_function_privilege('service_role','private.eva_clinic_free_visit_used(uuid,uuid,uuid,text)','EXECUTE'),
  'helper not executable by API roles');
select extensions.ok((select not prosecdef from pg_proc where oid='private.eva_clinic_free_visit_used(uuid,uuid,uuid,text)'::regprocedure),
  'helper is SECURITY INVOKER');
select extensions.ok(to_regprocedure('private.eva_f50_free_visit_patch(regprocedure,text,text)') is null,'patch helper dropped');
select extensions.is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.portal_planos_pos_degustacao'),
  false,'flag is born off');

select * from extensions.finish();
rollback;
