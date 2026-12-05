-- Prepaid access ends exactly when the paid period ends, no grace days (already on main),
-- and coverageUntil follows a paid renewal that starts there (20261031230100, rebuilt
-- from PR #607). Without a chain the state is exactly the inner layer's (same version).
-- Synthetic only; no provider endpoint is invoked.
\set ON_ERROR_STOP on
begin;
set local timezone to 'America/Sao_Paulo';
create extension if not exists pgtap with schema extensions;
select extensions.plan(13);

insert into auth.users(id,email) values ('c0000000-0000-4000-8000-000000000001','paid-exact@example.invalid');
insert into public.profiles(id,active) values ('c0000000-0000-4000-8000-000000000001',true) on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active) values ('c1000000-0000-4000-8000-000000000001','Paid exact fixture','paid-exact-fixture',true);
insert into public.eva_products(id,code,name,status) values ('c2000000-0000-4000-8000-000000000001','MOBIMEDICAL','MobiMedical','active')
on conflict(code) do update set status='active';
select set_config('test.product_id',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.pipelines(id,name,owner_id,empresa_id)
values ('c2100000-0000-4000-8000-000000000001','Paid exact','c0000000-0000-4000-8000-000000000001','c1000000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id)
values ('c2200000-0000-4000-8000-000000000001','c2100000-0000-4000-8000-000000000001','Patients','c1000000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name)
values ('c3000000-0000-4000-8000-000000000001','c1000000-0000-4000-8000-000000000001','c2100000-0000-4000-8000-000000000001','c2200000-0000-4000-8000-000000000001','Synthetic holder');
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,document,source_lead_id)
values ('c4000000-0000-4000-8000-000000000001','c1000000-0000-4000-8000-000000000001','person','Synthetic holder','52998224725','c3000000-0000-4000-8000-000000000001');
insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents,commercial_snapshot)
values ('c5000000-0000-4000-8000-000000000001','c1000000-0000-4000-8000-000000000001','c4000000-0000-4000-8000-000000000001','c3000000-0000-4000-8000-000000000001','paid-exact','active',3990,
 jsonb_build_object('patientPlan',jsonb_build_object('planCode','INDIVIDUAL','providerPlanId',203),
  'offer',jsonb_build_object('sale_product_id',current_setting('test.product_id'),'billing_interval','monthly')));

-- Three paid months. Month 1 ends at T1; month 2 starts exactly at T1; month 3
-- starts one day after month 2 ends (a gap), so it is not part of the chain.
create temp table fixture_month(n integer,valid_from timestamptz,valid_until timestamptz);
insert into fixture_month values
 (1,now()-interval '20 days',((current_date+1)::timestamp at time zone 'America/Sao_Paulo')),
 (2,((current_date+1)::timestamp at time zone 'America/Sao_Paulo'),(((current_date+1)+interval '1 month')::date::timestamp at time zone 'America/Sao_Paulo')),
 (3,((((current_date+1)+interval '1 month')::date+1)::timestamp at time zone 'America/Sao_Paulo'),
  (((((current_date+1)+interval '1 month')::date+1)+interval '1 month')::date::timestamp at time zone 'America/Sao_Paulo'));
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id)
select ('c6000000-0000-4000-8000-00000000000'||n)::uuid,'c1000000-0000-4000-8000-000000000001','c5000000-0000-4000-8000-000000000001',n,
 (valid_from at time zone 'America/Sao_Paulo')::date,3990,'paid','fixture_paid_chain','paid-chain-'||n from fixture_month;
insert into public.eva_finance_payments(id,empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at,raw_event_id)
select ('c7000000-0000-4000-8000-00000000000'||n)::uuid,'c1000000-0000-4000-8000-000000000001',('c6000000-0000-4000-8000-00000000000'||n)::uuid,
 'asaas','paid-exact-'||n,'confirmed',3990,now(),'paid-exact-event-'||n from fixture_month;
insert into private.eva_finance_asaas_event_inbox(id,empresa_id,account_ref,event_id,normalized_event)
select ('c8000000-0000-4000-8000-00000000000'||n)::uuid,'c1000000-0000-4000-8000-000000000001','fixture-account','paid-exact-event-'||n,
 jsonb_build_object('eventType','PAYMENT_RECEIVED','paymentStatus','RECEIVED','paymentId','paid-exact-'||n,'grossAmountCents',3990,'category','RECEIVED')
from fixture_month;
insert into public.eva_clinic_entitlements(id,empresa_id,product_id,client_id,entitlement_type,status,valid_from,valid_until,source_ref)
select ('c9000000-0000-4000-8000-00000000000'||n)::uuid,'c1000000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,
 'c3000000-0000-4000-8000-000000000001','PA','ACTIVE',valid_from,valid_until,'fixture:paid-exact-'||n from fixture_month;
insert into private.eva_clinic_received_entitlements(entitlement_id,payment_id,inbox_id)
select ('c9000000-0000-4000-8000-00000000000'||n)::uuid,('c7000000-0000-4000-8000-00000000000'||n)::uuid,('c8000000-0000-4000-8000-00000000000'||n)::uuid
from fixture_month;

create function pg_temp.state() returns jsonb language sql as $$
 select private.eva_patient_plan_financial_state('c1000000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,'c3000000-0000-4000-8000-000000000001'); $$;
create function pg_temp.inner_state() returns jsonb language sql as $$
 select private.eva_patient_plan_financial_state_before_paid_chain('c1000000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,'c3000000-0000-4000-8000-000000000001'); $$;

-- Trem 47: flag off (default) = exactly the inner state, nothing new goes to the clinic.
select extensions.is(pg_temp.state(), pg_temp.inner_state(), 'flag off: the state is exactly the inner layer');
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('c1000000-0000-4000-8000-000000000001', 'eva.cobertura_paga_encadeada', true);

-- Renewal paid in advance: no gap at midnight, and the date already shows it.
select extensions.is(pg_temp.state()->>'financialStatus','PAGANTE','paid month is PAGANTE');
select extensions.is((pg_temp.state()->>'coverageUntil')::timestamptz,(select valid_until from fixture_month where n=2),
 'coverage follows the renewal that starts where month 1 ends');
select extensions.isnt((pg_temp.state()->>'coverageUntil')::timestamptz,(select valid_until from fixture_month where n=3),
 'a paid month after a gap is not chained');
select extensions.isnt(pg_temp.state()->>'version',
 private.eva_patient_plan_financial_state_before_paid_chain('c1000000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,'c3000000-0000-4000-8000-000000000001')->>'version',
 'a chained renewal changes the version, so the LSX expiry is synced again');

select extensions.is(pg_temp.state()-'coverageUntil'-'version',pg_temp.inner_state()-'coverageUntil'-'version',
 'the chain changes only coverageUntil and version');

-- Without the renewal, coverage is month 1 only.
update public.eva_clinic_entitlements set status='SUSPENDED' where id='c9000000-0000-4000-8000-000000000002';
select extensions.is((pg_temp.state()->>'coverageUntil')::timestamptz,(select valid_until from fixture_month where n=1),
 'without a renewal, coverage ends at month 1');
select extensions.is((((pg_temp.state()->>'coverageUntil')::timestamptz-interval '1 microsecond') at time zone 'America/Sao_Paulo')::date,current_date,
 'the last covered day is today (São Paulo); access ends at the end of today');
select extensions.is(pg_temp.state(),pg_temp.inner_state(),'no chain: the state is exactly the inner one (same version, nothing resent)');

-- Last instant of the paid period: still covered.
update public.eva_clinic_entitlements set valid_until=now()+interval '1 microsecond' where id='c9000000-0000-4000-8000-000000000001';
select extensions.is(pg_temp.state()->>'financialStatus','PAGANTE','covered up to the last instant of the paid period');
-- The paid period has ended: no grace, access stops at that instant.
update public.eva_clinic_entitlements set valid_until=now() where id='c9000000-0000-4000-8000-000000000001';
select extensions.is(pg_temp.state()->>'financialStatus','ATRASADO','no grace days: access stops when the paid period ends');
select extensions.is(pg_temp.state()->>'canConsultPaid','false','no paid consultation after the paid period');
-- ATRASADO passes untouched even with a paid month ahead (the renewal is back).
update public.eva_clinic_entitlements set status='ACTIVE' where id='c9000000-0000-4000-8000-000000000002';
select extensions.is(pg_temp.state(),pg_temp.inner_state(),'ATRASADO is never extended by a later paid month');

select * from extensions.finish();
rollback;
