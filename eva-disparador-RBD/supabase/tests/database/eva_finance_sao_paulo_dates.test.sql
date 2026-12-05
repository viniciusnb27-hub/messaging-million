-- Money and access dates in São Paulo time (20261019230100). Synthetic only;
-- no provider endpoint is invoked. The session runs in UTC like Supabase.
\set ON_ERROR_STOP on
begin;
set local timezone to 'UTC';
select plan(16);
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled)
values('MOBIMEDICAL','MobiMedical','active',true,true)
on conflict(code) do update set status=excluded.status,sales_enabled=excluded.sales_enabled,billing_enabled=excluded.billing_enabled;
select set_config('test.joint_product_id',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);

-- Fully synthetic accepted-sale fixture; no runner seed or provider is needed.
insert into auth.users(id,email) values ('11000000-0000-4000-8000-000000000001','checkout-e2e@example.invalid') on conflict(id) do nothing;
insert into public.profiles(id,active) values ('11000000-0000-4000-8000-000000000001',true) on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values ('11000000-0000-4000-8000-000000000001','c_level') on conflict do nothing;
insert into private.eva_c_level_owner(singleton,user_id,appointment_reason) values(true,'11000000-0000-4000-8000-000000000001','synthetic checkout e2e') on conflict(singleton) do update set user_id=excluded.user_id;
insert into public.crm_empresas(id,name,slug) values ('21000000-0000-4000-8000-000000000001','Checkout E2E','checkout-e2e') on conflict(id) do nothing;
insert into public.crm_empresa_members(empresa_id,user_id,role,active,permissions) values ('21000000-0000-4000-8000-000000000001','11000000-0000-4000-8000-000000000001','admin',true,'{"financialGovernance":true}'::jsonb) on conflict do nothing;
insert into public.eva_finance_tenant_legal_identities(empresa_id,cnpj,legal_name,verified_at,verified_by) values('21000000-0000-4000-8000-000000000001','12345678000190','Checkout E2E Ltda',now(),'11000000-0000-4000-8000-000000000001') on conflict(empresa_id) do update set verified_at=excluded.verified_at,verified_by=excluded.verified_by;
insert into public.eva_finance_settings(empresa_id,gateway_provider,gateway_mode,tax_rate_bps) values('21000000-0000-4000-8000-000000000001','asaas','live',0) on conflict(empresa_id) do update set gateway_provider='asaas',gateway_mode='live',tax_rate_bps=0;
insert into public.eva_finance_offers(id,empresa_id,name,billing_interval,amount_cents,active) values('41000000-0000-4000-8000-000000000001','21000000-0000-4000-8000-000000000001','MobiMedical Individual','monthly',3990,true);
insert into public.agents(id,user_id,empresa_id,name,type,status) values('51000000-0000-4000-8000-000000000001','11000000-0000-4000-8000-000000000001','21000000-0000-4000-8000-000000000001','E2E','prospecting','active');
insert into public.conversations(id,agent_id,empresa_id,contact_number) values('61000000-0000-4000-8000-000000000001','51000000-0000-4000-8000-000000000001','21000000-0000-4000-8000-000000000001','5511999999999');
insert into public.pipelines(id,name,owner_id,empresa_id) values('71000000-0000-4000-8000-000000000001','E2E','11000000-0000-4000-8000-000000000001','21000000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values('72000000-0000-4000-8000-000000000001','71000000-0000-4000-8000-000000000001','Qualified','21000000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,conversation_id,contact_name,contact_number) values('73000000-0000-4000-8000-000000000001','21000000-0000-4000-8000-000000000001','71000000-0000-4000-8000-000000000001','72000000-0000-4000-8000-000000000001','61000000-0000-4000-8000-000000000001','Synthetic customer','5511999999999');
insert into public.messages(id,conversation_id,role,content,created_at) values
 ('81000000-0000-4000-8000-000000000001','61000000-0000-4000-8000-000000000001','assistant','Offer',now()-interval '3 minutes'),('81000000-0000-4000-8000-000000000002','61000000-0000-4000-8000-000000000001','user','Accept',now()-interval '2 minutes'),('81000000-0000-4000-8000-000000000003','61000000-0000-4000-8000-000000000001','user','Identity',now()-interval '1 minute');
select set_config('request.jwt.claims','{"role":"service_role"}',true);
insert into public.eva_reason_codes(code,domain,title,risk_class) values ('CLEVEL_DECISION','GOVERNANCE','Synthetic C-Level decision','HIGH'),('FINANCE_CONTROL','FINANCE','Synthetic finance control','HIGH'),('SYSTEM_RECONCILIATION','FINANCE','Synthetic reconciliation','HIGH') on conflict(code) do nothing;
select public.eva_finance_approve_offer_sale_binding('21000000-0000-4000-8000-000000000001','11000000-0000-4000-8000-000000000001','41000000-0000-4000-8000-000000000001',current_setting('test.joint_product_id')::uuid,'e2e','v1',now()-interval '1 hour',now()+interval '1 day','e2e-bind','synthetic');
select public.eva_finance_prepare_accepted_sale('21000000-0000-4000-8000-000000000001','11000000-0000-4000-8000-000000000001',jsonb_build_object('leadId','73000000-0000-4000-8000-000000000001','conversationId','61000000-0000-4000-8000-000000000001','offerId','41000000-0000-4000-8000-000000000001','expectedApprovalVersion','v1','offerMessageId','81000000-0000-4000-8000-000000000001','acceptanceMessageId','81000000-0000-4000-8000-000000000002','identityMessageId','81000000-0000-4000-8000-000000000003','dueDate',current_date+1,'idempotencyKey','e2e-prep','reason','synthetic','acceptanceVerified',true,'identityVerified',true,'customer',jsonb_build_object('personKind','person','legalName','Synthetic customer','document','52998224725','email','e2e@example.invalid','phone','5511999999999')));
create temp table checkout_fixture as
select c.empresa_id,c.actor_user_id,c.aggregate_id contract_id,(c.result->>'installmentId')::uuid installment_id
from public.eva_commands c where c.command_type='finance.accepted-sale.prepare' and c.status='EXECUTED'
order by c.approved_at desc nulls last limit 1;
select ok((select count(*)=1 from checkout_fixture),'accepted-sale fixture exists');
create temp table checkout_claim as select public.eva_finance_accepted_sale_checkout_claim(empresa_id,actor_user_id,contract_id,installment_id,'sp-dates-key',true,'Synthetic SP dates receipt') result from checkout_fixture;
select lives_ok($$select public.eva_finance_accepted_sale_checkout_finish(f.empresa_id,f.actor_user_id,(q.result->>'intentId')::uuid,'account','customer','payment-sp','https://www.asaas.com/i/payment-sp',3990,'BRL',q.result->>'externalReference','synthetic receipt') from checkout_fixture f cross join checkout_claim q$$,'synthetic receipt finalizes checkout');

-- Asaas reports the payment day 01/03 (a calendar date in São Paulo).
insert into private.eva_finance_asaas_event_inbox(empresa_id,account_ref,event_id,normalized_event)
select f.empresa_id,'account','received-sp-dates',jsonb_build_object('eventId','received-sp-dates','eventType','PAYMENT_RECEIVED','paymentId','payment-sp','paymentStatus','RECEIVED','category','RECEIVED','grossAmountCents','3990','netAmountCents','3990','externalReference',q.result->>'externalReference','paymentDate','2026-03-01') from checkout_fixture f cross join checkout_claim q;
select lives_ok($$select public.eva_finance_asaas_payment_inbox_process(10)$$,'RECEIVED is processed');
select is((select (paid_at at time zone 'America/Sao_Paulo')::date from public.eva_finance_payments where provider_payment_id='payment-sp'),
  '2026-03-01'::date,'paid on 01/03 in São Paulo, not 28/02 21:00 (fidelity start, withdrawal day 1)');
select is((select paid_at from public.eva_finance_payments where provider_payment_id='payment-sp'),
  '2026-03-01 03:00:00+00'::timestamptz,'the instant is São Paulo midnight of the payment day');
select is((select date_trunc('month',paid_at at time zone 'America/Sao_Paulo')::date from public.eva_finance_payments where provider_payment_id='payment-sp'),
  '2026-03-01'::date,'the sale month of the seller commission is March, not February');

-- The contract fine / post-paid invoice worker builds paid_at the same way.
select ok(position($$((i.normalized_event->>'paymentDate')::date::timestamp at time zone 'America/Sao_Paulo')$$ in
  pg_get_functiondef('public.eva_finance_contract_receivables_inbox_process(uuid,text,integer)'::regprocedure))>0
  and position($$::date::timestamptz$$ in pg_get_functiondef('public.eva_finance_contract_receivables_inbox_process(uuid,text,integer)'::regprocedure))=0,
  'fine and post-paid invoice receipts are dated in São Paulo');
-- Monthly coverage ends at São Paulo midnight of the next due date, not 21:00 the day before.
select ok(position($$at time zone 'America/Sao_Paulo')$$ in pg_get_functiondef('private.eva_patient_plan_subscription_period(uuid,text,date)'::regprocedure))>0
  and position($$at time zone 'UTC'$$ in pg_get_functiondef('private.eva_patient_plan_subscription_period(uuid,text,date)'::regprocedure))=0,
  'monthly coverage deadline is São Paulo midnight');
-- "Today" for overdue is the São Paulo date in the prepaid state and in the period restriction.
select ok(position('current_date' in pg_get_functiondef('private.eva_patient_plan_financial_state_base(uuid,uuid,uuid)'::regprocedure))=0
  and position('current_date' in pg_get_functiondef('private.eva_patient_plan_subscription_restrict(uuid)'::regprocedure))=0,
  'prepaid overdue uses the São Paulo date');
-- C-Level "contas a pagar vencidas" counts from the São Paulo date.
select ok(position($$due_date<(pg_catalog.now() at time zone 'America/Sao_Paulo')::date$$ in pg_get_functiondef('public.eva_finance_command_center(uuid,date,date)'::regprocedure))>0,
  'overdue payables use the São Paulo date');

-- One-off correction of rows written before the fix (owner runs it in the SQL editor).
select ok(not has_function_privilege('authenticated','public.eva_finance_sao_paulo_dates_correction(boolean)','execute')
  and not has_function_privilege('service_role','public.eva_finance_sao_paulo_dates_correction(boolean)','execute'),
  'only the database owner runs the correction');
-- Recreate the old shape: 01/03 00:00 UTC.
update public.eva_finance_payments set paid_at='2026-03-01 00:00:00+00' where provider_payment_id='payment-sp';
update public.eva_finance_receivables set available_at='2026-03-01 00:00:00+00'
 where payment_id=(select id from public.eva_finance_payments where provider_payment_id='payment-sp');
select is(jsonb_array_length(public.eva_finance_sao_paulo_dates_correction()->'payments'),1,'the dry run lists the shifted payment');
select is((select paid_at from public.eva_finance_payments where provider_payment_id='payment-sp'),'2026-03-01 00:00:00+00'::timestamptz,'the dry run changes nothing');
select lives_ok($q$select public.eva_finance_sao_paulo_dates_correction(true)$q$,'the correction applies');
select is((select p.paid_at::text||'|'||r.available_at::text from public.eva_finance_payments p join public.eva_finance_receivables r on r.payment_id=p.id
 where p.provider_payment_id='payment-sp'),'2026-03-01 03:00:00+00|2026-03-01 03:00:00+00','payment and receivable move to São Paulo midnight');
select is(jsonb_array_length(public.eva_finance_sao_paulo_dates_correction(true)->'payments'),0,'running it again changes nothing (idempotent)');

select * from finish();
rollback;
