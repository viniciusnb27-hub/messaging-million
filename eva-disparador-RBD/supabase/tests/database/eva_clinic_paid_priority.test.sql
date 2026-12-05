-- Synthetic, self-contained receipt/beneficiary/claim proof. No provider calls.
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

create function pg_temp.paid_ids(p_beneficiary uuid) returns setof uuid language sql as $$
 select private.eva_clinic_received_pa_entitlement_ids('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,p_beneficiary);
$$;
create function pg_temp.readiness(p_beneficiary uuid default null) returns jsonb language sql as $$
 select public.eva_clinic_patient_readiness('a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,p_beneficiary);
$$;
create function pg_temp.claim(p_actor uuid,p_beneficiary uuid,p_key uuid) returns jsonb language sql as $$
 select public.eva_clinic_emergency_session_claim(p_actor,'a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,p_beneficiary,p_key);
$$;

select extensions.is((select count(*)::integer from pg_temp.paid_ids('a3000000-0000-4000-8000-000000000001')),1,'paid receipt qualifies holder');
select extensions.is((select count(*)::integer from pg_temp.paid_ids('a3000000-0000-4000-8000-000000000002')),0,'relationship alone does not assign paid coverage to dependent');
select extensions.is((select count(*)::integer from private.eva_clinic_received_pa_entitlement_ids('a1000000-0000-4000-8000-000000000002',current_setting('test.paid_product_id')::uuid,'a3000000-0000-4000-8000-000000000001')),0,'foreign tenant cannot reuse payment');

select set_config('request.jwt.claim.sub','a0000000-0000-4000-8000-000000000001',true);
select set_config('request.jwt.claim.role','authenticated',true);
select extensions.is((pg_temp.readiness()->>'trialAvailable')::boolean,true,'paid holder has never consumed trial');
select extensions.is((pg_temp.readiness()->>'paidBenefitRecorded')::boolean,true,'readiness has exact received evidence');
select extensions.is((pg_temp.readiness()->>'canRequest')::boolean,true,'paid holder may request P.A.');
select set_config('request.jwt.claim.role','service_role',true);
select extensions.is(pg_temp.claim('a0000000-0000-4000-8000-000000000001','a3000000-0000-4000-8000-000000000001','aa000000-0000-4000-8000-000000000001')->>'outcome','CLAIMED','paid holder claims session');
select extensions.is((select access_kind from private.eva_clinic_emergency_sessions where empresa_id='a1000000-0000-4000-8000-000000000001' and beneficiary_client_id='a3000000-0000-4000-8000-000000000001'),'PAID','paid wins over unused trial');
select extensions.is((select remaining_uses from public.eva_clinic_entitlements where id='a9000000-0000-4000-8000-000000000001'),1,'only paid quota is reserved');
select extensions.is(pg_temp.claim('a0000000-0000-4000-8000-000000000001','a3000000-0000-4000-8000-000000000001','aa000000-0000-4000-8000-000000000001')->>'outcome','IN_PROGRESS','pending retry does not dispatch twice');
select extensions.is((select remaining_uses from public.eva_clinic_entitlements where id='a9000000-0000-4000-8000-000000000001'),1,'pending retry does not consume another quota');
update private.eva_clinic_emergency_sessions set status='ACTIVE',consultation_code='synthetic-holder-session',magic_link='https://clinic.invalid/session/holder'
where empresa_id='a1000000-0000-4000-8000-000000000001' and beneficiary_client_id='a3000000-0000-4000-8000-000000000001';
select extensions.is(pg_temp.claim('a0000000-0000-4000-8000-000000000001','a3000000-0000-4000-8000-000000000001','aa000000-0000-4000-8000-000000000001')->>'outcome','ACTIVE','own active session is reused');
select extensions.is((select count(*)::integer from private.eva_clinic_emergency_sessions where empresa_id='a1000000-0000-4000-8000-000000000001' and access_kind='TRIAL'),0,'paid holder preserves free trial');
-- Regra do dono: o PA do plano pago mensal é ilimitado (remaining_uses nulo) e cada
-- consulta fica registrada para histórico, sem bloquear a seguinte.
update public.eva_clinic_entitlements set remaining_uses=null where id='a9000000-0000-4000-8000-000000000001';
create function pg_temp.next_paid_visit(p_key uuid,p_code text) returns text language plpgsql as $$
declare r jsonb;
begin
 update private.eva_clinic_emergency_sessions set status='FINISHED',finished_at=now(),magic_link=null
  where empresa_id='a1000000-0000-4000-8000-000000000001' and beneficiary_client_id='a3000000-0000-4000-8000-000000000001' and status='ACTIVE';
 r:=pg_temp.claim('a0000000-0000-4000-8000-000000000001','a3000000-0000-4000-8000-000000000001',p_key);
 if r->>'outcome'<>'CLAIMED' then return r->>'outcome'; end if;
 update private.eva_clinic_emergency_sessions set status='ACTIVE',consultation_code=p_code,magic_link='https://clinic.invalid/session/'||p_code
  where id=(r->>'attemptId')::uuid;
 return 'CLAIMED';
end $$;
select extensions.is(pg_temp.next_paid_visit('aa000000-0000-4000-8000-0000000000b1','synthetic-visit-2'),'CLAIMED','2ª consulta do mesmo pagante funciona');
select extensions.is(pg_temp.next_paid_visit('aa000000-0000-4000-8000-0000000000b2','synthetic-visit-3'),'CLAIMED','3ª consulta seguida do mesmo pagante funciona');
select extensions.is(pg_temp.next_paid_visit('aa000000-0000-4000-8000-0000000000b3','synthetic-visit-4'),'CLAIMED','4ª consulta seguida do mesmo pagante funciona');
select extensions.is((select remaining_uses from public.eva_clinic_entitlements where id='a9000000-0000-4000-8000-000000000001'),null::integer,'plano mensal continua ilimitado depois das consultas');
select extensions.is((select count(*)::integer from private.eva_clinic_emergency_sessions where empresa_id='a1000000-0000-4000-8000-000000000001' and beneficiary_client_id='a3000000-0000-4000-8000-000000000001' and access_kind='PAID'),4,'cada consulta fica registrada no histórico');
select extensions.is((select count(*)::integer from private.eva_clinic_emergency_sessions where empresa_id='a1000000-0000-4000-8000-000000000001' and access_kind='TRIAL'),0,'consultas pagas não gastam a degustação');
update public.eva_clinic_entitlements set remaining_uses=1 where id='a9000000-0000-4000-8000-000000000001';

insert into public.eva_clinic_entitlements(id,empresa_id,product_id,client_id,entitlement_type,status,remaining_uses,valid_until,source_ref)
values ('a9000000-0000-4000-8000-000000000002','a1000000-0000-4000-8000-000000000001',current_setting('test.paid_product_id')::uuid,'a3000000-0000-4000-8000-000000000002','PA','ACTIVE',2,now()+interval '1 month','asaas:paid-priority-dependent');
select extensions.is((select count(*)::integer from pg_temp.paid_ids('a3000000-0000-4000-8000-000000000002')),0,'administrative entitlement without received receipt is not paid');
insert into private.eva_clinic_received_entitlements(entitlement_id,payment_id,inbox_id)
values ('a9000000-0000-4000-8000-000000000002','a7000000-0000-4000-8000-000000000001','a8000000-0000-4000-8000-000000000001');
select set_config('request.jwt.claim.sub','a0000000-0000-4000-8000-000000000002',true);
select set_config('request.jwt.claim.role','authenticated',true);
select extensions.is((pg_temp.readiness()->>'paidBenefitRecorded')::boolean,true,'covered dependent sees own paid coverage from holder payment');
select extensions.is((pg_temp.readiness()->>'canRequest')::boolean,true,'covered dependent may request P.A.');
select extensions.throws_ok($q$select pg_temp.readiness('a3000000-0000-4000-8000-000000000001')$q$,'42501','Clinical access denied','dependent cannot request holder readiness');
select set_config('request.jwt.claim.role','service_role',true);
select extensions.is(pg_temp.claim('a0000000-0000-4000-8000-000000000002','a3000000-0000-4000-8000-000000000002','aa000000-0000-4000-8000-000000000002')->>'outcome','CLAIMED','dependent claims own paid session');
select extensions.is((select access_kind from private.eva_clinic_emergency_sessions where empresa_id='a1000000-0000-4000-8000-000000000001' and beneficiary_client_id='a3000000-0000-4000-8000-000000000002'),'PAID','dependent paid coverage also precedes trial');
select extensions.is((select remaining_uses from public.eva_clinic_entitlements where id='a9000000-0000-4000-8000-000000000001'),1,'dependent does not debit holder quota');
update private.eva_clinic_emergency_sessions set status='UNKNOWN'
where empresa_id='a1000000-0000-4000-8000-000000000001' and beneficiary_client_id='a3000000-0000-4000-8000-000000000002';
select extensions.is(pg_temp.claim('a0000000-0000-4000-8000-000000000002','a3000000-0000-4000-8000-000000000002','aa000000-0000-4000-8000-000000000003')->>'outcome','UNKNOWN','uncertain receipt is not blindly retried');
select extensions.is((select remaining_uses from public.eva_clinic_entitlements where id='a9000000-0000-4000-8000-000000000002'),1,'UNKNOWN retry does not consume more coverage');
select extensions.is((select count(*)::integer from private.eva_clinic_emergency_sessions where empresa_id='a1000000-0000-4000-8000-000000000001' and access_kind='TRIAL'),0,'neither paid patient consumed free trial');

update public.eva_clinic_entitlements set remaining_uses=0 where id='a9000000-0000-4000-8000-000000000001';
select extensions.is((select count(*)::integer from pg_temp.paid_ids('a3000000-0000-4000-8000-000000000001')),0,'depleted entitlement is not paid eligible');
update public.eva_clinic_entitlements set remaining_uses=2,valid_from=now()-interval '2 days',valid_until=now()-interval '1 day'
where id='a9000000-0000-4000-8000-000000000001';
select extensions.is((select count(*)::integer from pg_temp.paid_ids('a3000000-0000-4000-8000-000000000001')),0,'expired entitlement is not paid eligible');
update public.eva_clinic_entitlements set valid_until=now()+interval '1 month' where id='a9000000-0000-4000-8000-000000000001';
update public.eva_finance_payments set status='pending' where id='a7000000-0000-4000-8000-000000000001';
select extensions.is((select count(*)::integer from pg_temp.paid_ids('a3000000-0000-4000-8000-000000000001')),0,'pending payment is not sufficient');
update public.eva_finance_payments set status='confirmed',raw_event_id='foreign-event' where id='a7000000-0000-4000-8000-000000000001';
select extensions.is((select count(*)::integer from pg_temp.paid_ids('a3000000-0000-4000-8000-000000000001')),0,'mismatched raw receipt is rejected');
update public.eva_finance_payments set raw_event_id='paid-priority-event' where id='a7000000-0000-4000-8000-000000000001';
insert into private.eva_finance_asaas_event_inbox(id,empresa_id,account_ref,event_id,normalized_event)
values ('a8000000-0000-4000-8000-000000000002','a1000000-0000-4000-8000-000000000001','fixture-account','paid-priority-refund','{"eventType":"PAYMENT_REFUNDED","paymentStatus":"REFUNDED","paymentId":"paid-priority-payment","category":"REVIEW_REQUIRED"}');
select extensions.is((select count(*)::integer from pg_temp.paid_ids('a3000000-0000-4000-8000-000000000001')),0,'refund blocks holder receipt');
select extensions.is((select count(*)::integer from pg_temp.paid_ids('a3000000-0000-4000-8000-000000000002')),0,'refund also blocks covered dependent receipt');
select set_config('request.jwt.claim.sub','a0000000-0000-4000-8000-000000000001',true);
select set_config('request.jwt.claim.role','authenticated',true);
select extensions.is((pg_temp.readiness()->>'paidBenefitRecorded')::boolean,false,'readiness does not advertise reversed payment');
select extensions.ok(not has_function_privilege('authenticated','private.eva_clinic_received_pa_entitlement_ids(uuid,uuid,uuid)','EXECUTE'),'helper remains private');
select extensions.ok(not has_function_privilege('service_role','private.eva_clinic_received_pa_entitlement_ids(uuid,uuid,uuid)','EXECUTE'),'helper is not directly a service endpoint');
select extensions.ok(not has_function_privilege('authenticated','public.eva_clinic_emergency_session_claim(uuid,uuid,uuid,uuid,uuid)','EXECUTE'),'browser cannot claim paid or trial quota');
select extensions.ok(has_function_privilege('service_role','public.eva_clinic_emergency_session_claim(uuid,uuid,uuid,uuid,uuid)','EXECUTE'),'only existing service claim is callable');
select * from extensions.finish();
rollback;
