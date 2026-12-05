-- Synthetic clinical saga; disposable database transaction, no provider calls.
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
select pg_temp.patient();
select extensions.throws_ok($q$select public.eva_patient_clinic_trial_prepare(null)$q$,'42501','patient_clinic_trial_denied','NULL consent rejected');
select extensions.throws_ok($q$select public.eva_patient_clinic_trial_prepare(false)$q$,'42501','patient_clinic_trial_denied','false consent rejected');
update private.eva_patient_self_registration_consents set completed_at=null where user_id=auth.uid();
select extensions.throws_ok($q$select public.eva_patient_clinic_trial_prepare(true)$q$,'42501','patient_clinic_trial_denied','original signup must complete');
update private.eva_patient_self_registration_consents set completed_at=now() where user_id=auth.uid();
update public.eva_clinic_product_config set effect_mode='SHADOW' where empresa_id='a1000000-0000-4000-8000-000000000001';
select extensions.is(public.eva_patient_clinic_trial_eligibility()->>'eligible','false','inactive provider is ineligible');
select extensions.throws_ok($q$select public.eva_patient_clinic_trial_prepare(true)$q$,'42501','patient_clinic_trial_denied','inactive config cannot prepare');
update public.eva_clinic_product_config set effect_mode='ACTIVE' where empresa_id='a1000000-0000-4000-8000-000000000001';
update private.eva_patient_auth_devices set unlocked_until=now()-interval '1 second';
select extensions.throws_ok($q$select public.eva_patient_clinic_trial_prepare(true)$q$,'42501','patient_clinic_trial_denied','locked native device denied');
update private.eva_patient_auth_devices set unlocked_until=now()+interval '15 minutes';
select set_config('request.headers','{}',true);
select extensions.throws_ok($q$select public.eva_patient_clinic_trial_prepare(true)$q$,'42501','patient_clinic_trial_denied','missing native proof denied');
select pg_temp.patient();
select extensions.is(public.eva_patient_clinic_trial_eligibility()->>'eligible','true','new independent native patient eligible');
select set_config('test.trial',public.eva_patient_clinic_trial_prepare(true)::text,true);
select extensions.is(current_setting('test.trial')::jsonb->>'status','READY','first PA consent prepares READY');
select extensions.is(public.eva_patient_clinic_trial_prepare(true)->>'trialId',pg_temp.trial_id()::text,'prepare replay same intent');
select extensions.is(public.eva_patient_clinic_trial_status(pg_temp.trial_id())->>'clientId','a3000000-0000-4000-8000-000000000002','status exact own scope');
select extensions.throws_ok($q$select public.eva_patient_clinic_trial_status(null)$q$,'42501','trial_scope_denied','NULL status ID denied');
select pg_temp.service();
select extensions.throws_ok($q$select pg_temp.claim(null)$q$,'42501','trial_service_required','NULL reconcile denied');
select extensions.throws_ok($q$select pg_temp.complete(null)$q$,'42501','trial_complete_denied','NULL completion state denied');
select extensions.throws_ok($q$select pg_temp.complete()$q$,'22023','trial_complete_invalid','READY cannot complete before winning claim');
select extensions.throws_ok($q$select public.eva_clinic_trial_provisioning_claim(pg_temp.trial_id(),'a0000000-0000-4000-8000-000000000001',false)$q$,'42501','trial_scope_denied','cross actor service denied');
select extensions.is(pg_temp.emergency()->>'reason','clinic_trial_provider_verification_required','no PA before provider receipt');
update private.eva_patient_auth_devices set revoked_at=now();
select extensions.throws_ok($q$select pg_temp.claim()$q$,'42501','trial_scope_denied','revoked device service claim denied');
update private.eva_patient_auth_devices set revoked_at=null;
update auth.sessions set not_after=now()-interval '1 second' where id='b1000000-0000-4000-8000-000000000002';
select extensions.throws_ok($q$select pg_temp.claim()$q$,'42501','trial_scope_denied','expired Auth session claim denied');
update auth.sessions set not_after=now()+interval '1 day' where id='b1000000-0000-4000-8000-000000000002';
update private.eva_patient_auth_accounts set empresa_id='a1000000-0000-4000-8000-000000000002' where user_id='a0000000-0000-4000-8000-000000000002';
select extensions.throws_ok($q$select pg_temp.claim()$q$,'42501','trial_scope_denied','native account in foreign company denied');
update private.eva_patient_auth_accounts set empresa_id='a1000000-0000-4000-8000-000000000001' where user_id='a0000000-0000-4000-8000-000000000002';
update private.eva_patient_self_registration_consents set completed_at=null where user_id='a0000000-0000-4000-8000-000000000002';
select extensions.throws_ok($q$select pg_temp.claim()$q$,'42501','trial_scope_denied','service rechecks original signup completion');
update private.eva_patient_self_registration_consents set completed_at=now() where user_id='a0000000-0000-4000-8000-000000000002';
delete from public.user_roles where user_id='a0000000-0000-4000-8000-000000000002' and role='client';
select extensions.throws_ok($q$select pg_temp.claim()$q$,'42501','trial_scope_denied','service requires patient role');
insert into public.user_roles(user_id,role) values('a0000000-0000-4000-8000-000000000002','client');
update public.eva_client_auth_links set status='REVOKED' where user_id='a0000000-0000-4000-8000-000000000002';
select extensions.throws_ok($q$select pg_temp.claim()$q$,'42501','trial_scope_denied','service requires current patient CRM link');
update public.eva_client_auth_links set status='ACTIVE' where user_id='a0000000-0000-4000-8000-000000000002';
update public.eva_client_relationships set status='ACTIVE' where beneficiary_client_id='a3000000-0000-4000-8000-000000000002';
select extensions.throws_ok($q$select pg_temp.claim()$q$,'42501','trial_scope_denied','dependent cannot provision holder-free 207');
update public.eva_client_relationships set status='ENDED' where beneficiary_client_id='a3000000-0000-4000-8000-000000000002';
insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents,commercial_snapshot,legacy_source,legacy_id)
 values('b4000000-0000-4000-8000-000000000002','a1000000-0000-4000-8000-000000000001','a4000000-0000-4000-8000-000000000001','a3000000-0000-4000-8000-000000000002','trial-block-cancelled','cancelled',3990,'{"patientPlan":{"planCode":"INDIVIDUAL"}}','trial-test','blocked-patient');
select extensions.throws_ok($q$select pg_temp.claim()$q$,'42501','trial_scope_denied','cancelled paid patient cannot downgrade into free trial');
select pg_temp.patient();
select extensions.is(public.eva_patient_clinic_trial_eligibility()->>'eligible','false','cancelled paid patient ineligible');
select extensions.throws_ok($q$select public.eva_patient_clinic_trial_prepare(true)$q$,'42501','patient_clinic_trial_denied','cancelled paid patient cannot prepare');
update public.eva_finance_contracts set status='suspended' where id='b4000000-0000-4000-8000-000000000002';
select extensions.is(public.eva_patient_clinic_trial_eligibility()->>'eligible','false','suspended paid patient ineligible');
delete from public.eva_finance_contracts where id='b4000000-0000-4000-8000-000000000002';
select pg_temp.service();
update public.eva_clinic_product_config set base_url='https://changed.invalid' where empresa_id='a1000000-0000-4000-8000-000000000001';
select extensions.throws_ok($q$select pg_temp.claim()$q$,'42501','trial_scope_denied','config switch before dispatch denied');
update public.eva_clinic_product_config set base_url='https://clinic.invalid' where empresa_id='a1000000-0000-4000-8000-000000000001';
select extensions.is(pg_temp.claim()->>'status','CLAIMED','only READY wins provider dispatch');
select extensions.is(pg_temp.claim()->>'status','IN_PROGRESS','second claim cannot POST again');
select extensions.ok(not (pg_temp.claim() ? 'cpf'),'losing worker gets no identity');
select extensions.is((select count(*)::integer from public.eva_commands where command_type='patient.clinic.trial.207.provision' and aggregate_id=pg_temp.trial_id()),1,'winning dispatch recorded exactly once despite repeated claims');
select extensions.ok((select c.external_effect and c.payload->>'externalEffects'='true' and c.payload->>'status'='CLAIMED'
 and c.payload->>'consentCommandId'=t.consent_command_id::text and c.payload->>'cpfSha256'=t.cpf_sha256
 and c.payload->>'providerConfigSha256'=t.provider_config_sha256
 from private.eva_clinic_trial_provisionings t join public.eva_commands c on c.id=t.dispatch_command_id where t.id=pg_temp.trial_id()),'external attempt records consent identity and provider snapshot without claiming success');
select extensions.is((select count(*)::integer from private.eva_clinic_trial_provisionings t join public.eva_commands c on c.id=t.dispatch_command_id
 join public.eva_event_ledger e on e.causation_id=c.id and e.payload=c.payload and e.aggregate_id=t.id
 where t.id=pg_temp.trial_id() and e.event_type='patient.clinic.trial.207.provision'),1,'dispatch event causation and payload match canonical command');
update public.eva_commands set external_effect=false where command_type='patient.clinic.trial.207.provision' and aggregate_id=pg_temp.trial_id();
select extensions.throws_ok($q$select pg_temp.complete()$q$,'42501','trial_scope_denied','completion rejects altered dispatch authority');
update public.eva_commands set external_effect=true where command_type='patient.clinic.trial.207.provision' and aggregate_id=pg_temp.trial_id();
select pg_temp.patient();
select extensions.is(public.eva_patient_clinic_trial_prepare(true)->>'status','IN_PROGRESS','prepare in flight is UI IN_PROGRESS');
select extensions.is(public.eva_patient_clinic_trial_status(pg_temp.trial_id())->>'status','CLAIMED','status retains persisted CLAIMED');
select pg_temp.service();
select extensions.throws_ok($q$select pg_temp.complete('VERIFIED',null,'456',repeat('f',64))$q$,'22023','trial_complete_invalid','NULL patient receipt denied');
select extensions.throws_ok($q$select pg_temp.complete('VERIFIED','0','456',repeat('f',64))$q$,'22023','trial_complete_invalid','nonpositive patient denied');
select extensions.throws_ok($q$select pg_temp.complete('VERIFIED','123',null,repeat('f',64))$q$,'22023','trial_complete_invalid','NULL tag denied');
select extensions.throws_ok($q$select pg_temp.complete('VERIFIED','123','-1',repeat('f',64))$q$,'22023','trial_complete_invalid','nonpositive tag denied');
select extensions.throws_ok($q$select pg_temp.complete('VERIFIED','123','456',null)$q$,'22023','trial_complete_invalid','NULL hash denied');
select extensions.throws_ok($q$select pg_temp.complete('VERIFIED','123','456','abc')$q$,'22023','trial_complete_invalid','short hash denied');
update private.eva_patient_auth_devices set unlocked_until=now()-interval '1 second';
select extensions.throws_ok($q$select pg_temp.complete()$q$,'42501','trial_scope_denied','completion rechecks unlock');
update private.eva_patient_auth_devices set unlocked_until=now()+interval '15 minutes';
update public.eva_identity_profiles set cpf_digits='39053344705' where user_id='a0000000-0000-4000-8000-000000000002';
select extensions.throws_ok($q$select pg_temp.complete()$q$,'42501','trial_scope_denied','changed current CPF cannot bind stale provider identity');
update public.eva_identity_profiles set cpf_digits='11144477735' where user_id='a0000000-0000-4000-8000-000000000002';
update public.eva_clinic_product_config set base_url='https://changed.invalid' where empresa_id='a1000000-0000-4000-8000-000000000001';
select extensions.throws_ok($q$select pg_temp.complete()$q$,'42501','trial_scope_denied','config switch during provider call cannot create false binding');
update public.eva_clinic_product_config set base_url='https://clinic.invalid' where empresa_id='a1000000-0000-4000-8000-000000000001';
select extensions.is(pg_temp.complete('UNKNOWN',null,null,null)->>'status','UNKNOWN','ambiguous write remains UNKNOWN');
select extensions.is(pg_temp.claim()->>'status','UNKNOWN','UNKNOWN never redispatches POST');
select extensions.ok(not (pg_temp.claim() ? 'cpf'),'nonreconcile UNKNOWN has no identity');
select extensions.is(pg_temp.claim(true)->>'cpf','11144477735','explicit reconciliation has only own identity');
select extensions.is(pg_temp.claim(true)->>'providerBaseUrl','https://clinic.invalid','reconciliation carries consent-bound provider URL');
select extensions.is(pg_temp.claim(true)->>'defaultAgentId','a2300000-0000-4000-8000-000000000001','reconciliation carries consent-bound agent');
select extensions.is((select count(*)::integer from private.eva_clinic_emergency_sessions where beneficiary_client_id='a3000000-0000-4000-8000-000000000002'),0,'provision attempt does not consume trial');
-- A concurrent paid binding cannot be replaced by a late trial response.
insert into public.eva_clinic_provider_bindings(empresa_id,product_id,client_id,provider_key,provider_client_ref_hash,status,last_verified_at,metadata)
 values('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'a3000000-0000-4000-8000-000000000002','MOBIMEDICAL',repeat('9',64),'ACTIVE',now(),'{"providerPlanId":203}');
select extensions.throws_ok($q$select pg_temp.complete()$q$,'23505','trial_binding_conflict','late trial response cannot overwrite paid binding');
select extensions.is((select metadata->>'providerPlanId' from public.eva_clinic_provider_bindings where client_id='a3000000-0000-4000-8000-000000000002'),'203','paid metadata unchanged');
delete from public.eva_clinic_provider_bindings where client_id='a3000000-0000-4000-8000-000000000002';
select extensions.is(pg_temp.complete()->>'status','VERIFIED','reconciliation persists verified LSX 207 binding');
select extensions.is(private.eva_clinic_document_for_scope('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'a3000000-0000-4000-8000-000000000002'),'11144477735','canonical CPF hash binding supplies PA document');
select set_config('test.receipt_count',(select count(*)::text from public.eva_commands where command_type='patient.clinic.trial.207.receipt'),true);
select extensions.is(pg_temp.complete()->>'replayed','true','same verified receipt replay stable');
select extensions.is((select count(*)::text from public.eva_commands where command_type='patient.clinic.trial.207.receipt'),current_setting('test.receipt_count'),'replay creates no command');
select extensions.throws_ok($q$select pg_temp.complete('UNKNOWN',null,null,null)$q$,'23505','trial_receipt_conflict','VERIFIED never regresses to UNKNOWN');
select extensions.throws_ok($q$select pg_temp.complete('VERIFIED','999','456',repeat('f',64))$q$,'23505','trial_receipt_conflict','changed verified receipt denied');
select extensions.is(pg_temp.claim()->>'status','VERIFIED','verified default idempotent');
select extensions.ok(not (pg_temp.claim() ? 'cpf'),'verified default no dispatch document');
select extensions.is(pg_temp.claim(true)->>'cpf','11144477735','verified explicit reconciliation can recheck provider with GET');
select extensions.is((select count(*)::integer from public.eva_event_ledger e join public.eva_commands c on c.id=e.causation_id where c.command_type='patient.clinic.trial.207.receipt' and e.payload=c.payload),2,'UNKNOWN and VERIFIED have canonical command/event receipt equality');
select extensions.is((select count(*)::integer from public.eva_commands where command_type='patient.clinic.trial.207.provision' and aggregate_id=pg_temp.trial_id()),1,'GET reconciliations and verified replays never create another external dispatch');
select extensions.is((select count(*)::integer from private.eva_clinic_trial_provisionings t join public.eva_commands c
 on c.aggregate_id=t.id and c.payload->>'dispatchCommandId'=t.dispatch_command_id::text
 where t.id=pg_temp.trial_id() and c.command_type='patient.clinic.trial.207.receipt' and not c.external_effect),2,'observational receipts retain dispatch lineage without a new external effect');
select extensions.is(pg_temp.emergency()->>'outcome','CLAIMED','verified trial can atomically claim first PA');
select extensions.is((select access_kind from private.eva_clinic_emergency_sessions where beneficiary_client_id='a3000000-0000-4000-8000-000000000002'),'TRIAL','new PA records trial');
select extensions.is(pg_temp.emergency()->>'outcome','IN_PROGRESS','pending retry preserved');
update private.eva_clinic_emergency_sessions set status='ACTIVE',consultation_code='synthetic-code',magic_link='https://clinic.invalid/pa' where beneficiary_client_id='a3000000-0000-4000-8000-000000000002';
select extensions.is(pg_temp.emergency()->>'outcome','ACTIVE','active session retry preserved');
-- Paid legacy flow works without native trial provisioning.
select extensions.is(public.eva_clinic_emergency_session_claim('a0000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'a3000000-0000-4000-8000-000000000001','b3000000-0000-4000-8000-000000000003')->>'outcome','CLAIMED','existing RECEIVED paid flow preserved');
select extensions.is((select access_kind from private.eva_clinic_emergency_sessions where beneficiary_client_id='a3000000-0000-4000-8000-000000000001'),'PAID','paid priority retained');
select extensions.is((select remaining_uses from public.eva_clinic_entitlements where id='a9000000-0000-4000-8000-000000000001'),1,'paid quota decremented exactly once');
-- Revocation cannot be prevented by a trial FK; status immediately fails closed.
delete from auth.sessions where id='b1000000-0000-4000-8000-000000000002';
select pg_temp.patient();
select extensions.throws_ok($q$select public.eva_patient_clinic_trial_status(pg_temp.trial_id())$q$,'42501','trial_scope_denied','deleted Auth session denies status');
select pg_temp.service();
select extensions.throws_ok($q$select pg_temp.claim(true)$q$,'42501','trial_scope_denied','deleted session denies service reconciliation');
select * from extensions.finish();
rollback;
