-- 20261109110004 (trem vender, frente cobranca, 2.4-G): 1º pagamento atrasado ancora o ciclo na data
-- do pagamento. Fixtures sintéticas, desfeitas no rollback; nenhum provedor é chamado.
-- Cobre: flag desligada, pagamento em dia, cobertura e direito EXPIRED, período seguinte, cobrança do
-- ciclo antigo, idempotência, fila com flag desligada e ligada, e alerta no desfecho manual.
\set ON_ERROR_STOP on
begin;
set local timezone to 'America/Sao_Paulo';
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();
select set_config('request.jwt.claim.role', 'service_role', true);

select extensions.ok((select not enabled from private.eva_feature_flag_defaults
  where flag_key = 'eva.cobranca_ancora_pagamento'), 'the flag is born off');
select extensions.ok((select c.relrowsecurity from pg_class c where c.oid = 'private.eva_patient_plan_subscription_anchors'::regclass)
  and not has_table_privilege('service_role', 'private.eva_patient_plan_subscription_anchors', 'SELECT')
  and not has_table_privilege('authenticated', 'private.eva_patient_plan_subscription_anchors', 'SELECT'),
  'the queue keeps RLS on and no API role reads it');
select extensions.ok(has_function_privilege('service_role', 'public.eva_patient_plan_subscription_anchor_claim(uuid,text,integer)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_patient_plan_subscription_anchor_claim(uuid,text,integer)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.eva_patient_plan_subscription_anchor_finish(uuid,text,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_patient_plan_subscription_anchor_finish(uuid,text,text)', 'EXECUTE'),
  'only the service role runs the queue');
select extensions.ok(strpos(pg_get_functiondef('private.eva_patient_plan_subscription_project_receipts(uuid[])'::regprocedure),
    'private.eva_patient_plan_subscription_anchor(item.id,item.inbox_id)') > 0,
  'the anchor runs in the receipt projection, after the posting');

-- ── Fixtures ──
insert into auth.users(id,email) values ('a6c00000-0000-4000-8000-000000000001','ancora@example.invalid');
insert into public.profiles(id,active) values ('a6c00000-0000-4000-8000-000000000001',true) on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active) values ('a6c10000-0000-4000-8000-000000000001','Ancora fixture','ancora-fixture',true);
insert into public.eva_products(id,code,name,status) values ('a6c20000-0000-4000-8000-000000000001','MOBIMEDICAL','MobiMedical','active')
on conflict(code) do update set status='active';
select set_config('test.product_id',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.pipelines(id,name,owner_id,empresa_id)
values ('a6c21000-0000-4000-8000-000000000001','Ancora','a6c00000-0000-4000-8000-000000000001','a6c10000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id)
values ('a6c22000-0000-4000-8000-000000000001','a6c21000-0000-4000-8000-000000000001','Patients','a6c10000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name)
values ('a6c30000-0000-4000-8000-000000000001','a6c10000-0000-4000-8000-000000000001','a6c21000-0000-4000-8000-000000000001',
  'a6c22000-0000-4000-8000-000000000001','Synthetic holder');
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,document,source_lead_id)
values ('a6c40000-0000-4000-8000-000000000001','a6c10000-0000-4000-8000-000000000001','person','Synthetic holder','52998224725',
  'a6c30000-0000-4000-8000-000000000001');

create function pg_temp.d(p_days integer) returns date language sql as $$
  select (now() at time zone 'America/Sao_Paulo')::date + p_days
$$;
create function pg_temp.u(p_block text, p_n integer) returns uuid language sql immutable as $$
  select ('a6c' || p_block || '000-0000-4000-8000-' || lpad(p_n::text, 12, '0'))::uuid
$$;
-- Venda com 1ª cobrança vencida há p_due_ago dias e paga há p_paid_ago dias.
create function pg_temp.sale(p_n integer, p_due_ago integer, p_paid_ago integer) returns void language plpgsql as $$
declare v_empresa uuid := 'a6c10000-0000-4000-8000-000000000001'; v_product uuid := current_setting('test.product_id')::uuid;
  v_actor uuid := 'a6c00000-0000-4000-8000-000000000001'; v_end timestamptz;
begin
  v_end := ((pg_temp.d(-p_due_ago) + interval '1 month')::date)::timestamp at time zone 'America/Sao_Paulo';
  insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents,commercial_snapshot,legacy_source,legacy_id)
  values (pg_temp.u('50', p_n),v_empresa,'a6c40000-0000-4000-8000-000000000001','a6c30000-0000-4000-8000-000000000001','ancora-'||p_n,'active',3990,
   jsonb_build_object('patientPlan',jsonb_build_object('planCode','INDIVIDUAL','providerPlanId',203),
    'offer',jsonb_build_object('sale_product_id',v_product,'billing_interval','monthly')),'fixture_ancora','c'||p_n);
  insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id)
  values (pg_temp.u('60', p_n),v_empresa,pg_temp.u('50', p_n),1,pg_temp.d(-p_due_ago),3990,'paid','fixture_ancora','i'||p_n);
  insert into public.eva_finance_payments(id,empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at,raw_event_id)
  values (pg_temp.u('70', p_n),v_empresa,pg_temp.u('60', p_n),'asaas','ancora-pay-'||p_n,'confirmed',3990,
    (pg_temp.d(-p_paid_ago)::timestamp at time zone 'America/Sao_Paulo') + interval '12 hours','ancora-event-'||p_n);
  insert into private.eva_finance_asaas_event_inbox(id,empresa_id,account_ref,event_id,normalized_event)
  values (pg_temp.u('80', p_n),v_empresa,'fixture-account','ancora-event-'||p_n,
   jsonb_build_object('eventType','PAYMENT_RECEIVED','paymentStatus','RECEIVED','paymentId','ancora-pay-'||p_n,'grossAmountCents',3990,'category','RECEIVED'));
  insert into public.eva_clinic_entitlements(id,empresa_id,product_id,client_id,entitlement_type,status,valid_from,valid_until,source_ref)
  values (pg_temp.u('90', p_n),v_empresa,v_product,'a6c30000-0000-4000-8000-000000000001','PA',
    case when v_end <= now() then 'EXPIRED' else 'ACTIVE' end,v_end - interval '1 month',v_end,'fixture:ancora-'||p_n);
  insert into private.eva_clinic_received_entitlements(entitlement_id,payment_id,inbox_id)
  values (pg_temp.u('90', p_n),pg_temp.u('70', p_n),pg_temp.u('80', p_n));
  insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,
    payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id)
  values (pg_temp.u('b0', p_n),v_empresa,v_product,'patient.plan.subscription.transition','finance.contract',pg_temp.u('50', p_n),
    'ancora-command-'||p_n,'{}','EXECUTED','patient.plan.self','HIGH',false,'FINANCE_CONTROL',v_actor);
  insert into private.eva_finance_accepted_sale_checkout_intents(id,empresa_id,contract_id,installment_id,product_id,
    actor_user_id,preparation_command_id,idempotency_key,request_hash,external_reference,status)
  values (pg_temp.u('c0', p_n),v_empresa,pg_temp.u('50', p_n),pg_temp.u('60', p_n),v_product,v_actor,pg_temp.u('b0', p_n),
    'ancora-intent-'||p_n,repeat('a',64),'ancora-ref-'||p_n,'CREATED');
  insert into private.eva_patient_plan_subscriptions(id,contract_id,intent_id,empresa_id,product_id,actor_user_id,account_ref,
    provider_subscription_id,provider_customer_id,external_reference,amount_cents,first_due_date,status)
  values (pg_temp.u('d0', p_n),pg_temp.u('50', p_n),pg_temp.u('c0', p_n),v_empresa,v_product,v_actor,'fixture-account',
    'sub_ancora_'||p_n,'cus_ancora_'||p_n,'ancora-ref-'||p_n,3990,pg_temp.d(-p_due_ago),'CREATED');
  insert into private.eva_patient_plan_subscription_periods(id,subscription_id,installment_id,account_ref,provider_payment_id,
    period_no,due_date,coverage_until,status)
  values (pg_temp.u('e0', p_n),pg_temp.u('d0', p_n),pg_temp.u('60', p_n),'fixture-account','ancora-pay-'||p_n,0,
    pg_temp.d(-p_due_ago),v_end,'RECEIVED');
end; $$;
create function pg_temp.anchor(p_n integer) returns boolean language sql as $$
  select private.eva_patient_plan_subscription_anchor(pg_temp.u('e0', p_n), pg_temp.u('80', p_n))
$$;
create function pg_temp.claim() returns jsonb language sql as $$
  select public.eva_patient_plan_subscription_anchor_claim('a6c10000-0000-4000-8000-000000000001', 'fixture-account', 10)
$$;
create function pg_temp.paid_month(p_paid_ago integer) returns date language sql as $$
  select (pg_temp.d(-p_paid_ago) + interval '1 month')::date
$$;

-- Vencida há 40 dias, paga há 2: pelo ciclo antigo o direito já nasceu EXPIRED.
select pg_temp.sale(1, 40, 2);
-- Paga no próprio vencimento.
select pg_temp.sale(2, 5, 5);

-- ── 1. Flag desligada ──
select extensions.ok(not pg_temp.anchor(1), 'flag off: nothing is anchored');
select extensions.ok((select anchor_due_date is null from private.eva_patient_plan_subscriptions where id = pg_temp.u('d0', 1)),
  'flag off: the subscription keeps the old cycle');
select extensions.is(pg_temp.claim(), '[]'::jsonb, 'flag off: the queue answers empty');

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('a6c10000-0000-4000-8000-000000000001', 'eva.cobranca_ancora_pagamento', true);

-- ── 2. Pagou no vencimento: nada muda ──
select extensions.ok(not pg_temp.anchor(2), 'paid on the due date: the cycle does not move');
select extensions.is((select count(*)::integer from private.eva_patient_plan_subscription_anchors), 0, 'and no Asaas call is queued');

-- ── 3. Pagou atrasado ──
select extensions.ok((select status = 'EXPIRED' from public.eva_clinic_entitlements where id = pg_temp.u('90', 1)),
  'before: the late payment left an expired right');
select extensions.ok(pg_temp.anchor(1), 'paid late: the cycle is anchored');
select extensions.is((select anchor_due_date from private.eva_patient_plan_subscriptions where id = pg_temp.u('d0', 1)),
  pg_temp.paid_month(2), 'the new due date is the payment date plus one month');
select extensions.is((select coverage_until from private.eva_patient_plan_subscription_periods where id = pg_temp.u('e0', 1)),
  pg_temp.paid_month(2)::timestamp at time zone 'America/Sao_Paulo', 'the paid month covers a full month from the payment');
select extensions.is((select status || '/' || (valid_until = (pg_temp.paid_month(2)::timestamp at time zone 'America/Sao_Paulo'))::text
    from public.eva_clinic_entitlements where id = pg_temp.u('90', 1)), 'ACTIVE/true', 'the expired right is valid again until the new date');
select extensions.is((select count(*)::integer from public.eva_event_ledger
  where event_type = 'patient.plan.subscription.anchored' and aggregate_id = pg_temp.u('50', 1)), 1, 'the anchor is in the ledger');

-- ── 4. Idempotente ──
select extensions.ok(not pg_temp.anchor(1), 'a second run does nothing');
select extensions.is((select count(*)::integer from private.eva_patient_plan_subscription_anchors), 1, 'only one row in the queue');

-- ── 5. Períodos seguintes ──
select extensions.throws_ok(format($q$select private.eva_patient_plan_subscription_period(%L,'ancora-old',%L)$q$,
    pg_temp.u('d0', 1), (pg_temp.d(-40) + interval '1 month')::date),
  '22023', 'patient_subscription_period_invalid', 'a charge of the old cycle is refused');
select extensions.ok(private.eva_patient_plan_subscription_period(pg_temp.u('d0', 1), 'ancora-next', pg_temp.paid_month(2)) is not null,
  'the charge on the new date becomes a period');
select extensions.is((select period_no || '/' || (coverage_until = (((pg_temp.paid_month(2) + interval '1 month')::date)::timestamp at time zone 'America/Sao_Paulo'))::text
    from private.eva_patient_plan_subscription_periods where provider_payment_id = 'ancora-next'), '1/true',
  'it is period 1 and covers one month from the new date');
select extensions.ok(private.eva_patient_plan_subscription_period(pg_temp.u('d0', 1), 'ancora-next-2', (pg_temp.paid_month(2) + interval '1 month')::date) is not null,
  'the cycle keeps counting from the new date');
select extensions.throws_ok(format($q$select private.eva_patient_plan_subscription_period(%L,'ancora-off',%L)$q$,
    pg_temp.u('d0', 1), pg_temp.paid_month(2) + 3),
  '22023', 'patient_subscription_period_invalid', 'a date off the new cycle is refused');

-- ── 6. Fila ──
create temporary table a6c_claim on commit drop as select pg_temp.claim() as r;
grant all on a6c_claim to public;
select extensions.is((select r->0->>'nextDueDate' from a6c_claim), pg_temp.paid_month(2)::text, 'the queue hands the new date to the worker');
select extensions.is((select r->0->>'providerSubscriptionId' from a6c_claim), 'sub_ancora_1', 'with the provider subscription');
select extensions.is(pg_temp.claim(), '[]'::jsonb, 'a claimed row waits for its next attempt');
select extensions.is(public.eva_patient_plan_subscription_anchor_finish(pg_temp.u('d0', 1), 'MANUAL', 'old_cycle_charge_open')->>'status',
  'MANUAL', 'an old charge left open goes to a person');
select extensions.is((select count(*)::integer from public.eva_data_quality_issues
  where entity_id = pg_temp.u('d0', 1) and issue_code = 'cobranca_travada' and status = 'OPEN'), 1, 'and raises the stuck charge alert');
select extensions.throws_ok(format($q$select public.eva_patient_plan_subscription_anchor_finish(%L,'APPLIED','late')$q$, pg_temp.u('d0', 1)),
  '22023', 'subscription_anchor_invalid', 'a closed row is not reopened');

-- ── 7. Só service_role ──
select set_config('request.jwt.claim.role', 'authenticated', true);
select extensions.throws_ok($q$select pg_temp.claim()$q$, '42501', null, 'the queue refuses anyone but the service role');

select * from extensions.finish();
rollback;
