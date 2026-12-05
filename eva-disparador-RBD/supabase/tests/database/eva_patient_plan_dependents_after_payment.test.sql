-- Dependents only after payment (20261023110300): links made on an unpaid
-- contract are released, paid ones are kept. Synthetic data, rolled back.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();
insert into auth.users(id,email) values
 ('b0000000-0000-4000-8000-000000000001','unpaid-holder@example.invalid'),
 ('b0000000-0000-4000-8000-000000000002','unpaid-dependent@example.invalid'),
 ('b0000000-0000-4000-8000-000000000003','paid-holder@example.invalid'),
 ('b0000000-0000-4000-8000-000000000004','paid-dependent@example.invalid');
insert into public.profiles(id,active)
 select id,true from auth.users where id::text like 'b0000000-%'
on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active)
values ('b1000000-0000-4000-8000-000000000001','Dependents after payment fixture','dependents-after-payment-fixture',true);
insert into public.eva_products(id,code,name,status)
values ('b2000000-0000-4000-8000-000000000001','MOBIMEDICAL','MobiMedical','active')
on conflict(code) do update set status='active';
select set_config('test.product_id',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.pipelines(id,name,owner_id,empresa_id)
values ('b2100000-0000-4000-8000-000000000001','Dependents pipeline','b0000000-0000-4000-8000-000000000001','b1000000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id)
values ('b2200000-0000-4000-8000-000000000001','b2100000-0000-4000-8000-000000000001','Patients','b1000000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name) values
 ('b3000000-0000-4000-8000-000000000001','b1000000-0000-4000-8000-000000000001','b2100000-0000-4000-8000-000000000001','b2200000-0000-4000-8000-000000000001','Unpaid holder'),
 ('b3000000-0000-4000-8000-000000000002','b1000000-0000-4000-8000-000000000001','b2100000-0000-4000-8000-000000000001','b2200000-0000-4000-8000-000000000001','Unpaid dependent'),
 ('b3000000-0000-4000-8000-000000000003','b1000000-0000-4000-8000-000000000001','b2100000-0000-4000-8000-000000000001','b2200000-0000-4000-8000-000000000001','Paid holder'),
 ('b3000000-0000-4000-8000-000000000004','b1000000-0000-4000-8000-000000000001','b2100000-0000-4000-8000-000000000001','b2200000-0000-4000-8000-000000000001','Paid dependent');
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,document,source_lead_id,legacy_source,legacy_id) values
 ('b4000000-0000-4000-8000-000000000001','b1000000-0000-4000-8000-000000000001','person','Unpaid holder','52998224725','b3000000-0000-4000-8000-000000000001','dependents-fixture','customer-1'),
 ('b4000000-0000-4000-8000-000000000003','b1000000-0000-4000-8000-000000000001','person','Paid holder','39053344705','b3000000-0000-4000-8000-000000000003','dependents-fixture','customer-3');
insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents,commercial_snapshot,legacy_source,legacy_id) values
 ('b5000000-0000-4000-8000-000000000001','b1000000-0000-4000-8000-000000000001','b4000000-0000-4000-8000-000000000001','b3000000-0000-4000-8000-000000000001','unpaid-plan','active',5990,'{"patientPlan":{"planCode":"DUAL","totalLives":2}}','dependents-fixture','contract-1'),
 ('b5000000-0000-4000-8000-000000000003','b1000000-0000-4000-8000-000000000001','b4000000-0000-4000-8000-000000000003','b3000000-0000-4000-8000-000000000003','paid-plan','active',5990,'{"patientPlan":{"planCode":"DUAL","totalLives":2}}','dependents-fixture','contract-3');
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id) values
 ('b6000000-0000-4000-8000-000000000001','b1000000-0000-4000-8000-000000000001','b5000000-0000-4000-8000-000000000001',1,current_date,5990,'pending','dependents-fixture','installment-1'),
 ('b6000000-0000-4000-8000-000000000003','b1000000-0000-4000-8000-000000000001','b5000000-0000-4000-8000-000000000003',1,current_date,5990,'paid','dependents-fixture','installment-3');
insert into public.eva_finance_payments(id,empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at,raw_event_id)
values ('b7000000-0000-4000-8000-000000000003','b1000000-0000-4000-8000-000000000001','b6000000-0000-4000-8000-000000000003','asaas','dependents-paid-payment','confirmed',5990,now(),'dependents-paid-event');
-- One link per contract, as the old claim made them (unpaid contract included).
insert into private.eva_patient_plan_slots(contract_id,empresa_id,product_id,holder_client_id,slot_no,cpf_sha256,claimed_user_id,beneficiary_client_id) values
 ('b5000000-0000-4000-8000-000000000001','b1000000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,'b3000000-0000-4000-8000-000000000001',1,
  encode(extensions.digest('11144477735','sha256'),'hex'),'b0000000-0000-4000-8000-000000000002','b3000000-0000-4000-8000-000000000002'),
 ('b5000000-0000-4000-8000-000000000003','b1000000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,'b3000000-0000-4000-8000-000000000003',1,
  encode(extensions.digest('87748248800','sha256'),'hex'),'b0000000-0000-4000-8000-000000000004','b3000000-0000-4000-8000-000000000004');
insert into public.eva_client_relationships(empresa_id,product_id,responsible_client_id,beneficiary_client_id,relationship_type,status,metadata,valid_from) values
 ('b1000000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,'b3000000-0000-4000-8000-000000000001','b3000000-0000-4000-8000-000000000002',
  'DEPENDENT','ACTIVE',jsonb_build_object('patientPlanContractId','b5000000-0000-4000-8000-000000000001'),now()-interval '1 day'),
 ('b1000000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,'b3000000-0000-4000-8000-000000000003','b3000000-0000-4000-8000-000000000004',
  'DEPENDENT','ACTIVE',jsonb_build_object('patientPlanContractId','b5000000-0000-4000-8000-000000000003'),now()-interval '1 day');

select extensions.is(private.eva_patient_plan_contract_received('b5000000-0000-4000-8000-000000000001'),false,'active contract with a PIX issued but not received is unpaid');
select extensions.is(private.eva_patient_plan_contract_received('b5000000-0000-4000-8000-000000000003'),true,'confirmed payment on the contract installment counts as paid');

select extensions.is(private.eva_patient_plan_release_unpaid_dependents(),1,'release frees only the link on the unpaid contract');
select extensions.is((select status from public.eva_client_relationships where beneficiary_client_id='b3000000-0000-4000-8000-000000000002'),'ENDED','unpaid dependent relationship is ended');
select extensions.is((select metadata->>'endedReason' from public.eva_client_relationships where beneficiary_client_id='b3000000-0000-4000-8000-000000000002'),'PATIENT_PLAN_UNPAID_RELEASE','ended relationship records why');
select extensions.is((select claimed_user_id is null and beneficiary_client_id is null from private.eva_patient_plan_slots where contract_id='b5000000-0000-4000-8000-000000000001'),true,'unpaid slot is no longer claimed');
select extensions.is((select cpf_sha256 from private.eva_patient_plan_slots where contract_id='b5000000-0000-4000-8000-000000000001'),encode(extensions.digest('11144477735','sha256'),'hex'),'unpaid slot keeps the CPF reservation for after payment');
select extensions.is((select count(*)::integer from public.eva_event_ledger where aggregate_id='b5000000-0000-4000-8000-000000000001' and event_type='patient.plan.dependent.released'),1,'release is audited once');
select extensions.is((select status from public.eva_client_relationships where beneficiary_client_id='b3000000-0000-4000-8000-000000000004'),'ACTIVE','paid dependent stays linked');
select extensions.is((select claimed_user_id from private.eva_patient_plan_slots where contract_id='b5000000-0000-4000-8000-000000000003'),'b0000000-0000-4000-8000-000000000004'::uuid,'paid slot stays claimed');
select extensions.is(private.eva_patient_plan_release_unpaid_dependents(),0,'release retry changes nothing');

-- A refunded payment no longer counts as paid.
update public.eva_finance_payments set status='refunded' where id='b7000000-0000-4000-8000-000000000003';
select extensions.is(private.eva_patient_plan_contract_received('b5000000-0000-4000-8000-000000000003'),false,'refunded payment is not a paid plan');

-- The patched RPCs keep their security attributes and grants.
select extensions.is((select prosecdef from pg_catalog.pg_proc where oid='public.eva_patient_plan_dependent_slot_assign(uuid,integer,text,text,text)'::regprocedure),true,'slot assign stays SECURITY DEFINER');
select extensions.is((select prosecdef from pg_catalog.pg_proc where oid='public.eva_patient_plan_claim_dependent()'::regprocedure),true,'claim stays SECURITY DEFINER');
select extensions.is(pg_catalog.has_function_privilege('authenticated','public.eva_patient_plan_dependent_slot_assign(uuid,integer,text,text,text)','EXECUTE'),true,'portal can still assign slots');
select extensions.is(pg_catalog.has_function_privilege('anon','public.eva_patient_plan_claim_dependent()','EXECUTE'),false,'anonymous claim stays denied');
select extensions.ok(pg_catalog.pg_get_functiondef('public.eva_patient_plan_dependent_slot_assign(uuid,integer,text,text,text)'::regprocedure) like '%patient_plan_slot_payment_required%','slot assign refuses unpaid contracts');
select extensions.ok(pg_catalog.pg_get_functiondef('public.eva_patient_plan_claim_dependent()'::regprocedure) not like '%''draft'',''active'',''completed''%','claim no longer accepts draft contracts');
select extensions.ok(pg_catalog.pg_get_functiondef('private.eva_finance_postpaid_life_claim(uuid,text)'::regprocedure) not like '%''draft'',''active'',''completed''%','unpaid prepaid slot no longer blocks a company life');
select extensions.is(pg_catalog.has_function_privilege('service_role','private.eva_patient_plan_release_unpaid_dependents()','EXECUTE'),false,'release is migration-only');
select extensions.is(pg_catalog.has_function_privilege('authenticated','private.eva_patient_plan_contract_received(uuid)','EXECUTE'),false,'payment helper is private');
select extensions.is(pg_catalog.to_regprocedure('private.eva_patient_plan_dependents_patch(regprocedure,text,text,integer)'),null::regprocedure,'patch helper is dropped');
select * from extensions.finish();
rollback;
