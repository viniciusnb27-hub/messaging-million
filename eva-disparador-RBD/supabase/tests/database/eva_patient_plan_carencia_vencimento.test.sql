-- 20261109110003 (trem vender, frente cobranca, 2.4-F): PA até o fim de D+2, bloqueio à 00:00 de D+3.
-- Fixtures sintéticas, desfeitas no rollback; nenhum provedor é chamado.
-- Cobre: flag desligada (estado igual ao de dentro), dia do vencimento, OVERDUE em D+1 com direito
-- SUSPENDED, fim da carência, contrato suspenso, estorno, prazo da regra do dono e isolamento.
\set ON_ERROR_STOP on
begin;
set local timezone to 'America/Sao_Paulo';
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

select extensions.ok((select not enabled from private.eva_feature_flag_defaults
  where flag_key = 'eva.cobertura_carencia_vencimento'), 'the flag is born off');
select extensions.ok((select bool_and(not has_function_privilege(r.rolname, p.oid, 'EXECUTE'))
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  cross join (values ('anon'), ('authenticated'), ('service_role')) r(rolname)
  where n.nspname = 'private' and p.proname in ('eva_patient_plan_financial_state', 'eva_patient_plan_financial_state_before_grace')),
  'no API role executes either layer');

-- ── Fixtures ──
insert into auth.users(id,email) values ('c6a00000-0000-4000-8000-000000000001','carencia@example.invalid');
insert into public.profiles(id,active) values ('c6a00000-0000-4000-8000-000000000001',true) on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active) values
  ('c6a10000-0000-4000-8000-000000000001','Carencia fixture','carencia-fixture',true),
  ('c6a10000-0000-4000-8000-000000000002','Carencia outra','carencia-outra',true);
insert into public.eva_products(id,code,name,status) values ('c6a20000-0000-4000-8000-000000000001','MOBIMEDICAL','MobiMedical','active')
on conflict(code) do update set status='active';
select set_config('test.product_id',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.pipelines(id,name,owner_id,empresa_id)
values ('c6a21000-0000-4000-8000-000000000001','Carencia','c6a00000-0000-4000-8000-000000000001','c6a10000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id)
values ('c6a22000-0000-4000-8000-000000000001','c6a21000-0000-4000-8000-000000000001','Patients','c6a10000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name)
values ('c6a30000-0000-4000-8000-000000000001','c6a10000-0000-4000-8000-000000000001','c6a21000-0000-4000-8000-000000000001',
  'c6a22000-0000-4000-8000-000000000001','Synthetic holder');
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,document,source_lead_id)
values ('c6a40000-0000-4000-8000-000000000001','c6a10000-0000-4000-8000-000000000001','person','Synthetic holder','52998224725',
  'c6a30000-0000-4000-8000-000000000001');
insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents,commercial_snapshot)
values ('c6a50000-0000-4000-8000-000000000001','c6a10000-0000-4000-8000-000000000001','c6a40000-0000-4000-8000-000000000001',
  'c6a30000-0000-4000-8000-000000000001','carencia-1','active',3990,
 jsonb_build_object('patientPlan',jsonb_build_object('planCode','INDIVIDUAL','providerPlanId',203),
  'offer',jsonb_build_object('sale_product_id',current_setting('test.product_id'),'billing_interval','monthly')));

create function pg_temp.d(p_days integer) returns date language sql as $$
  select (now() at time zone 'America/Sao_Paulo')::date + p_days
$$;
create function pg_temp.midnight(p_days integer) returns timestamptz language sql as $$
  select pg_temp.d(p_days)::timestamp at time zone 'America/Sao_Paulo'
$$;

-- Mês pago: termina à 00:00 do vencimento D, que começa como hoje.
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id)
values ('c6a60000-0000-4000-8000-000000000001','c6a10000-0000-4000-8000-000000000001','c6a50000-0000-4000-8000-000000000001',1,
  pg_temp.d(-31),3990,'paid','fixture_carencia','i1');
insert into public.eva_finance_payments(id,empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at,raw_event_id)
values ('c6a70000-0000-4000-8000-000000000001','c6a10000-0000-4000-8000-000000000001','c6a60000-0000-4000-8000-000000000001',
  'asaas','carencia-pay-1','confirmed',3990,now(),'carencia-event-1');
insert into private.eva_finance_asaas_event_inbox(id,empresa_id,account_ref,event_id,normalized_event)
values ('c6a80000-0000-4000-8000-000000000001','c6a10000-0000-4000-8000-000000000001','fixture-account','carencia-event-1',
 jsonb_build_object('eventType','PAYMENT_RECEIVED','paymentStatus','RECEIVED','paymentId','carencia-pay-1','grossAmountCents',3990,'category','RECEIVED'));
insert into public.eva_clinic_entitlements(id,empresa_id,product_id,client_id,entitlement_type,status,valid_from,valid_until,source_ref)
values ('c6a90000-0000-4000-8000-000000000001','c6a10000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,
 'c6a30000-0000-4000-8000-000000000001','PA','ACTIVE',pg_temp.midnight(-31),pg_temp.midnight(0),'fixture:carencia-1');
insert into private.eva_clinic_received_entitlements(entitlement_id,payment_id,inbox_id)
values ('c6a90000-0000-4000-8000-000000000001','c6a70000-0000-4000-8000-000000000001','c6a80000-0000-4000-8000-000000000001');

-- Assinatura e período pago.
insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,
  payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id)
values ('c6ab0000-0000-4000-8000-000000000001','c6a10000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,
  'patient.plan.subscription.transition','finance.contract','c6a50000-0000-4000-8000-000000000001','carencia-command-1','{}',
  'EXECUTED','patient.plan.self','HIGH',false,'FINANCE_CONTROL','c6a00000-0000-4000-8000-000000000001');
insert into private.eva_finance_accepted_sale_checkout_intents(id,empresa_id,contract_id,installment_id,product_id,
  actor_user_id,preparation_command_id,idempotency_key,request_hash,external_reference,status)
values ('c6ac0000-0000-4000-8000-000000000001','c6a10000-0000-4000-8000-000000000001','c6a50000-0000-4000-8000-000000000001',
  'c6a60000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,'c6a00000-0000-4000-8000-000000000001',
  'c6ab0000-0000-4000-8000-000000000001','carencia-intent-1',repeat('a',64),'carencia-ref-1','CREATED');
insert into private.eva_patient_plan_subscriptions(id,contract_id,intent_id,empresa_id,product_id,actor_user_id,account_ref,
  provider_subscription_id,provider_customer_id,external_reference,amount_cents,first_due_date,status)
values ('c6ad0000-0000-4000-8000-000000000001','c6a50000-0000-4000-8000-000000000001','c6ac0000-0000-4000-8000-000000000001',
  'c6a10000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,'c6a00000-0000-4000-8000-000000000001',
  'fixture-account','sub_carencia','cus_carencia','carencia-ref-1',3990,pg_temp.d(-31),'CREATED');
insert into private.eva_patient_plan_subscription_periods(id,subscription_id,installment_id,account_ref,provider_payment_id,
  period_no,due_date,coverage_until,status)
values ('c6ae0000-0000-4000-8000-000000000001','c6ad0000-0000-4000-8000-000000000001','c6a60000-0000-4000-8000-000000000001',
  'fixture-account','carencia-pay-1',0,pg_temp.d(-31),pg_temp.midnight(0),'RECEIVED');

create function pg_temp.state() returns jsonb language sql as $$
  select private.eva_patient_plan_financial_state('c6a10000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,
    'c6a30000-0000-4000-8000-000000000001')
$$;
create function pg_temp.inner_state() returns jsonb language sql as $$
  select private.eva_patient_plan_financial_state_before_grace('c6a10000-0000-4000-8000-000000000001',current_setting('test.product_id')::uuid,
    'c6a30000-0000-4000-8000-000000000001')
$$;
-- Move o vencimento: p_days é quantos dias atrás foi D.
create function pg_temp.due_days_ago(p_days integer) returns void language sql as $$
  update public.eva_clinic_entitlements set valid_until = pg_temp.midnight(-p_days)
   where id = 'c6a90000-0000-4000-8000-000000000001'
$$;

-- ── 1. Flag desligada: nada muda ──
select extensions.is(pg_temp.state()->>'financialStatus', 'ATRASADO', 'flag off: blocked at 00:00 of the due date, as today');
select extensions.is(pg_temp.state(), pg_temp.inner_state(), 'flag off: the state is exactly the inner layer');

-- ── 2. Dia do vencimento (D) ──
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('c6a10000-0000-4000-8000-000000000001', 'eva.cobertura_carencia_vencimento', true);
select extensions.is(pg_temp.state()->>'financialStatus', 'PAGANTE', 'flag on: covered on the due date');
select extensions.is(pg_temp.state()->>'canConsultPaid', 'true', 'flag on: PA stays open on the due date');
select extensions.is((pg_temp.state()->>'coverageUntil')::timestamptz, pg_temp.midnight(3),
  'coverage ends at 00:00 of D+3, the day the written rule suspends');
select extensions.is((pg_temp.state()->>'paidUntil')::timestamptz, pg_temp.midnight(0), 'the paid period stays visible');
select extensions.isnt(pg_temp.state()->>'version', pg_temp.inner_state()->>'version', 'the version changes, so the sync sees it');

-- ── 3. D+1: PAYMENT_OVERDUE marcou o período e suspendeu o direito ──
select pg_temp.due_days_ago(1);
update public.eva_clinic_entitlements set status = 'SUSPENDED' where id = 'c6a90000-0000-4000-8000-000000000001';
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id)
values ('c6a60000-0000-4000-8000-000000000002','c6a10000-0000-4000-8000-000000000001','c6a50000-0000-4000-8000-000000000001',2,
  pg_temp.d(-1),3990,'overdue','fixture_carencia','i2');
insert into private.eva_patient_plan_subscription_periods(id,subscription_id,installment_id,account_ref,provider_payment_id,
  period_no,due_date,coverage_until,status)
values ('c6ae0000-0000-4000-8000-000000000002','c6ad0000-0000-4000-8000-000000000001','c6a60000-0000-4000-8000-000000000002',
  'fixture-account','carencia-pay-2',1,pg_temp.d(-1),pg_temp.midnight(29),'OVERDUE');
select extensions.is(pg_temp.inner_state()->>'financialStatus', 'ATRASADO', 'D+1: the inner state is blocked by the overdue event');
select extensions.is(pg_temp.state()->>'financialStatus', 'PAGANTE', 'D+1: the grace survives the overdue event and the suspended right');
select extensions.is((pg_temp.state()->>'coverageUntil')::timestamptz, pg_temp.midnight(2), 'D+1: the end of the grace does not move');

-- ── 4. D+2 ainda coberto; D+3 bloqueado ──
select pg_temp.due_days_ago(2);
select extensions.is(pg_temp.state()->>'financialStatus', 'PAGANTE', 'D+2: last covered day');
select pg_temp.due_days_ago(3);
select extensions.is(pg_temp.state()->>'financialStatus', 'ATRASADO', 'D+3: blocked, as the written rule says');
select extensions.is(pg_temp.state(), pg_temp.inner_state(), 'after the grace the state is exactly the inner one');

-- ── 5. Prazo da regra do dono ──
select pg_temp.due_days_ago(1);
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('c6a10000-0000-4000-8000-000000000001', 'eva.cobranca_regras_dono', true);
select extensions.is((pg_temp.state()->>'coverageUntil')::timestamptz, pg_temp.midnight(2), 'the owner rule keeps 3 days');
delete from private.eva_feature_flag_overrides
 where empresa_id = 'c6a10000-0000-4000-8000-000000000001' and flag_key = 'eva.cobranca_regras_dono';
select extensions.is((pg_temp.state()->>'coverageUntil')::timestamptz, pg_temp.midnight(2),
  'without the owner rule the old 15 days never apply');

-- ── 6. Quem não ganha carência ──
update public.eva_finance_contracts set status = 'suspended' where id = 'c6a50000-0000-4000-8000-000000000001';
select extensions.is(pg_temp.state()->>'financialStatus', 'ATRASADO', 'a contract suspended by the dunning gets no grace');
update public.eva_finance_contracts set status = 'active' where id = 'c6a50000-0000-4000-8000-000000000001';
update private.eva_patient_plan_subscription_periods set status = 'REFUNDED' where id = 'c6ae0000-0000-4000-8000-000000000001';
select extensions.is(pg_temp.state()->>'financialStatus', 'ATRASADO', 'a refunded month gives no grace');
update private.eva_patient_plan_subscription_periods set status = 'RECEIVED' where id = 'c6ae0000-0000-4000-8000-000000000001';

-- ── 7. Flag por empresa ──
delete from private.eva_feature_flag_overrides
 where empresa_id = 'c6a10000-0000-4000-8000-000000000001' and flag_key = 'eva.cobertura_carencia_vencimento';
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('c6a10000-0000-4000-8000-000000000002', 'eva.cobertura_carencia_vencimento', true);
select extensions.is(pg_temp.state()->>'financialStatus', 'ATRASADO', 'the flag of another company does not reach this one');

select * from extensions.finish();
rollback;
