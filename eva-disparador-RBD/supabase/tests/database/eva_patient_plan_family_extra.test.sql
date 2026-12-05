-- Familiar + pessoa adicional (20261023142100): catalogue, fourth vacancy,
-- extra person marked for LSX, activation behind its flag. Synthetic data,
-- rolled back; no provider call.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();
insert into auth.users(id,email) values
 ('e0000000-0000-4000-8000-000000000001','extra-holder@example.invalid'),
 ('e0000000-0000-4000-8000-000000000002','extra-dependent@example.invalid'),
 ('e0000000-0000-4000-8000-000000000003','extra-person@example.invalid');
insert into public.profiles(id,active)
 select id,true from auth.users where id::text like 'e0000000-%'
on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active)
values ('e1000000-0000-4000-8000-000000000001','Family extra fixture','family-extra-fixture',true);
insert into public.eva_products(id,code,name,status)
values ('e2000000-0000-4000-8000-000000000001','MOBIMEDICAL','MobiMedical','active')
on conflict(code) do update set status='active';
select set_config('test.product_id',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.pipelines(id,name,owner_id,empresa_id)
values ('e2100000-0000-4000-8000-000000000001','Extra pipeline','e0000000-0000-4000-8000-000000000001','e1000000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id)
values ('e2200000-0000-4000-8000-000000000001','e2100000-0000-4000-8000-000000000001','Patients','e1000000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name) values
 ('e3000000-0000-4000-8000-000000000001','e1000000-0000-4000-8000-000000000001','e2100000-0000-4000-8000-000000000001','e2200000-0000-4000-8000-000000000001','Holder'),
 ('e3000000-0000-4000-8000-000000000002','e1000000-0000-4000-8000-000000000001','e2100000-0000-4000-8000-000000000001','e2200000-0000-4000-8000-000000000001','Included dependent'),
 ('e3000000-0000-4000-8000-000000000003','e1000000-0000-4000-8000-000000000001','e2100000-0000-4000-8000-000000000001','e2200000-0000-4000-8000-000000000001','Extra person');
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,document,source_lead_id,legacy_source,legacy_id)
values ('e4000000-0000-4000-8000-000000000001','e1000000-0000-4000-8000-000000000001','person','Holder','52998224725','e3000000-0000-4000-8000-000000000001','family-extra-fixture','customer');
insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents,billing_interval,commercial_snapshot,legacy_source,legacy_id)
values ('e5000000-0000-4000-8000-000000000001','e1000000-0000-4000-8000-000000000001','e4000000-0000-4000-8000-000000000001','e3000000-0000-4000-8000-000000000001',
 'family-extra-plan','active',10890,'monthly',
 jsonb_build_object('offer',jsonb_build_object('sale_product_id',current_setting('test.product_id')),
  'patientPlan',jsonb_build_object('planCode','FAMILY_PLUS_1','totalLives',4,'providerPlanId',206)),
 'family-extra-fixture','contract');
insert into private.eva_patient_plan_slots(contract_id,empresa_id,product_id,holder_client_id,slot_no,cpf_sha256,claimed_user_id,beneficiary_client_id) values
 ('e5000000-0000-4000-8000-000000000001','e1000000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,'e3000000-0000-4000-8000-000000000001',1,
  encode(extensions.digest('11144477735','sha256'),'hex'),'e0000000-0000-4000-8000-000000000002','e3000000-0000-4000-8000-000000000002'),
 ('e5000000-0000-4000-8000-000000000001','e1000000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,'e3000000-0000-4000-8000-000000000001',3,
  encode(extensions.digest('39053344705','sha256'),'hex'),'e0000000-0000-4000-8000-000000000003','e3000000-0000-4000-8000-000000000003');
insert into public.eva_client_relationships(empresa_id,product_id,responsible_client_id,beneficiary_client_id,relationship_type,status,metadata,valid_from)
 select 'e1000000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,'e3000000-0000-4000-8000-000000000001',b,
  'DEPENDENT','ACTIVE',jsonb_build_object('patientPlanContractId','e5000000-0000-4000-8000-000000000001'),now()-interval '1 day'
 from unnest(array['e3000000-0000-4000-8000-000000000002','e3000000-0000-4000-8000-000000000003']::uuid[]) b;

create function pg_temp.state(p_client uuid) returns jsonb language sql as $$
 select private.eva_patient_plan_financial_state('e1000000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,p_client); $$;
select extensions.is(pg_temp.state('e3000000-0000-4000-8000-000000000003')->>'role','dependent','extra person is a dependent of the holder');
select extensions.is(pg_temp.state('e3000000-0000-4000-8000-000000000003')->>'extraLife','true','vacancy 3 of Familiar + 1 pessoa is the extra person');
select extensions.is(pg_temp.state('e3000000-0000-4000-8000-000000000003')->>'providerPlanId','206','extra person goes to LSX on the Familiar plan 206');
select extensions.ok(not (pg_temp.state('e3000000-0000-4000-8000-000000000002') ? 'extraLife'),'an included Familiar dependent is not an extra person');
select extensions.ok(not (pg_temp.state('e3000000-0000-4000-8000-000000000001') ? 'extraLife'),'the holder is not an extra person');

-- Catalogue: the two plans, their price and LSX route; nothing else.
select extensions.lives_ok($q$insert into private.eva_patient_plan_slots(contract_id,empresa_id,product_id,holder_client_id,slot_no,cpf_sha256)
 values('e5000000-0000-4000-8000-000000000001','e1000000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,
 'e3000000-0000-4000-8000-000000000001',4,encode(extensions.digest('87748248800','sha256'),'hex'))$q$,'a fourth vacancy exists for Familiar + 2 pessoas');
select extensions.throws_ok($q$insert into private.eva_patient_plan_slots(contract_id,empresa_id,product_id,holder_client_id,slot_no,cpf_sha256)
 values('e5000000-0000-4000-8000-000000000001','e1000000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,
 'e3000000-0000-4000-8000-000000000001',5,encode(extensions.digest('12345678909','sha256'),'hex'))$q$,'23514',null,'no fifth vacancy');
select extensions.ok(pg_catalog.pg_get_constraintdef((select oid from pg_catalog.pg_constraint where conname='eva_patient_plan_offer_terms_provider_catalog_check'))
 like '%FAMILY_PLUS_1%10890%206%','Familiar + 1 pessoa is R$ 108,90 on LSX 206');
select extensions.ok(pg_catalog.pg_get_constraintdef((select oid from pg_catalog.pg_constraint where conname='eva_patient_plan_offer_terms_provider_catalog_check'))
 like '%FAMILY_PLUS_2%12790%206%','Familiar + 2 pessoas is R$ 127,90 on LSX 206');

-- Flags start off; activation of the extra person waits for the LSX flag.
select extensions.is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.patient_plan_family_extra'),false,'sale flag starts off');
select extensions.is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.patient_plan_family_extra_lsx'),false,'LSX activation flag starts off');
select extensions.ok(pg_catalog.pg_get_functiondef('public.eva_patient_clinic_paid_prepare(boolean)'::regprocedure) like '%patient_extra_life_activation_pending%','PA consent refuses an extra person until the LSX flag is on');
select extensions.ok(pg_catalog.pg_get_functiondef('public.eva_clinic_financial_sync_command(uuid,uuid,text,jsonb)'::regprocedure) like '%''extraLife''%','sync claim tells the Edge Function it enrolls an extra person');
select extensions.is((select prosecdef from pg_catalog.pg_proc where oid='public.eva_patient_clinic_paid_prepare(boolean)'::regprocedure),true,'PA consent stays SECURITY DEFINER');
select extensions.is(pg_catalog.has_function_privilege('authenticated','private.eva_patient_plan_flag(uuid,text)','EXECUTE'),false,'flag reader is private');
select extensions.is(pg_catalog.to_regprocedure('private.eva_patient_plan_family_extra_patch(regprocedure,text,text)'),null::regprocedure,'patch helper is dropped');
-- 20261024200100: the public plans page hides Familiar + 1/+2 while the sale flag is off.
select extensions.ok(pg_catalog.pg_get_functiondef('public.eva_patient_public_plan_catalog()'::regprocedure)
 like '%FAMILY_PLUS_%eva.patient_plan_family_extra%','public catalogue applies the sale flag to Familiar + 1/+2');
select * from extensions.finish();
rollback;
