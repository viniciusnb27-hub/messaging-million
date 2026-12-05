-- 20261023151000: the resume moves a stale draft due date to today only while
-- nothing reached the provider. Synthetic rows, transaction rollback.
\set ON_ERROR_STOP on
begin;
-- Fixtures use current_date; the code uses the São Paulo calendar (20261024220100).
-- Pin the session so the suite does not depend on the UTC hour.
set local timezone to 'America/Sao_Paulo';
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id,email) values ('b0000000-0000-4000-8000-000000000001','due-refresh@example.invalid');
insert into public.profiles(id,active) values ('b0000000-0000-4000-8000-000000000001',true)
on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active)
values ('b1000000-0000-4000-8000-000000000001','Due refresh fixture','due-refresh-fixture',true);
insert into public.eva_products(id,code,name,status)
values ('b2000000-0000-4000-8000-000000000001','MOBIMEDICAL','MobiMedical','active')
on conflict(code) do update set status='active';
select set_config('test.product_id',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.pipelines(id,name,owner_id,empresa_id)
values ('b2100000-0000-4000-8000-000000000001','Due refresh pipeline','b0000000-0000-4000-8000-000000000001','b1000000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id)
values ('b2200000-0000-4000-8000-000000000001','b2100000-0000-4000-8000-000000000001','Patients','b1000000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name)
values ('b3000000-0000-4000-8000-000000000001','b1000000-0000-4000-8000-000000000001','b2100000-0000-4000-8000-000000000001','b2200000-0000-4000-8000-000000000001','Synthetic holder');
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,document,source_lead_id)
values ('b4000000-0000-4000-8000-000000000001','b1000000-0000-4000-8000-000000000001','person','Synthetic holder','52998224725','b3000000-0000-4000-8000-000000000001');

-- c1 stale draft; c2 future due date; c3 active; c4 external charge; c5 checkout intent.
-- Own legacy keys: (empresa_id, legacy_source, legacy_id) is unique NULLS NOT DISTINCT, as in production.
insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents,commercial_snapshot,legacy_source,legacy_id)
select ('b500000' || n || '-0000-4000-8000-000000000001')::uuid,'b1000000-0000-4000-8000-000000000001','b4000000-0000-4000-8000-000000000001',
 'b3000000-0000-4000-8000-000000000001','due-refresh-' || n,case when n=3 then 'active' else 'draft' end,3990,
 '{"patientPlan":{"planCode":"INDIVIDUAL"}}'::jsonb,'pgtap-due-refresh','due-refresh-' || n
from generate_series(1,5) n;
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,external_charge_id,legacy_source,legacy_id)
select ('b600000' || n || '-0000-4000-8000-000000000001')::uuid,'b1000000-0000-4000-8000-000000000001',
 ('b500000' || n || '-0000-4000-8000-000000000001')::uuid,1,
 case when n=2 then current_date+3 else current_date-1 end,3990,'pending',case when n=4 then 'pay_synthetic_existing' end,
 'pgtap-due-refresh','due-refresh-installment-' || n
from generate_series(1,5) n;
insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id)
values ('b7000000-0000-4000-8000-000000000001','b1000000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,
 'patient.plan.checkout.issue','finance.contract','b5000005-0000-4000-8000-000000000001','due-refresh-issue','{}'::jsonb,'EXECUTED',
 'patient.plan.self','HIGH',true,'FINANCE_CONTROL','b0000000-0000-4000-8000-000000000001');
insert into private.eva_finance_accepted_sale_checkout_intents(empresa_id,contract_id,installment_id,product_id,actor_user_id,preparation_command_id,idempotency_key,request_hash,external_reference,status)
values ('b1000000-0000-4000-8000-000000000001','b5000005-0000-4000-8000-000000000001','b6000005-0000-4000-8000-000000000001',
 current_setting('test.product_id')::uuid,'b0000000-0000-4000-8000-000000000001','b7000000-0000-4000-8000-000000000001',
 'due-refresh-intent',repeat('a',64),'eva_sale:due-refresh:5','FAILED');

create function pg_temp.refresh(n int) returns date language sql as $$
 select private.eva_patient_plan_refresh_draft_due_date(('b500000' || n || '-0000-4000-8000-000000000001')::uuid,
  'b0000000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid) $$;
create function pg_temp.due(n int) returns date language sql as $$
 select due_date from public.eva_finance_installments where id=('b600000' || n || '-0000-4000-8000-000000000001')::uuid $$;
create function pg_temp.events() returns bigint language sql as $$
 select count(*) from public.eva_event_ledger where event_type='PATIENT_PLAN_DRAFT_DUE_DATE_REFRESHED'
  and empresa_id='b1000000-0000-4000-8000-000000000001' $$;

select extensions.is(pg_temp.refresh(1),current_date,'stale draft moves to today');
select extensions.is(pg_temp.due(1),current_date,'installment 1 due date is today');
select extensions.is(pg_temp.events(),1::bigint,'the move is recorded in the ledger');
select extensions.ok((select payload->>'previousDueDate'=(current_date-1)::text and payload->>'newDueDate'=current_date::text
 and actor_user_id='b0000000-0000-4000-8000-000000000001' from public.eva_event_ledger
 where event_type='PATIENT_PLAN_DRAFT_DUE_DATE_REFRESHED' and aggregate_id='b5000001-0000-4000-8000-000000000001'),
 'ledger keeps previous and new date and the actor');
select extensions.is(pg_temp.refresh(1),current_date,'a second resume is a no-op');
select extensions.is(pg_temp.events(),1::bigint,'no second ledger row');

select extensions.is(pg_temp.refresh(2),current_date+3,'a future due date is kept');
select extensions.is(pg_temp.refresh(3),null::date,'an active contract is never touched');
select extensions.is(pg_temp.due(3),current_date-1,'active contract keeps its date');
select extensions.is(pg_temp.refresh(4),current_date-1,'an installment with an external charge keeps its date');
select extensions.is(pg_temp.refresh(5),current_date-1,'an installment with a checkout intent keeps its date');
select extensions.is(pg_temp.events(),1::bigint,'refused cases write no ledger row');

select extensions.is((select provolatile::text from pg_proc where oid='public.eva_patient_plan_resume(uuid)'::regprocedure),'v',
 'resume is volatile so it may refresh the date');
select extensions.ok(position('eva_patient_plan_refresh_draft_due_date' in
 (select prosrc from pg_proc where oid='public.eva_patient_plan_resume(uuid)'::regprocedure))>0,'resume calls the refresh');
select extensions.ok(not has_function_privilege('authenticated','private.eva_patient_plan_refresh_draft_due_date(uuid,uuid,uuid)','execute')
 and not has_function_privilege('anon','private.eva_patient_plan_refresh_draft_due_date(uuid,uuid,uuid)','execute')
 and not has_function_privilege('service_role','private.eva_patient_plan_refresh_draft_due_date(uuid,uuid,uuid)','execute'),
 'only the resume (definer) reaches the refresh');
select extensions.ok(has_function_privilege('authenticated','public.eva_patient_plan_resume(uuid)','execute')
 and not has_function_privilege('anon','public.eva_patient_plan_resume(uuid)','execute'),'resume grants unchanged');

select * from extensions.finish();
rollback;
