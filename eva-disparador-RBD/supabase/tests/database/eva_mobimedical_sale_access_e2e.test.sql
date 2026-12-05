-- Synthetic-only integration contract. The isolated runner loads the finance
-- accepted-sale fixture first; no provider endpoint is invoked by this file.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select plan(34);
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled)
values('MOBIMEDICAL','MobiMedical','active',true,true)
on conflict(code) do update set status=excluded.status,sales_enabled=excluded.sales_enabled,billing_enabled=excluded.billing_enabled;
select set_config('test.joint_product_id',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);

-- The checkout bridge must be the only producer of the canonical correlation.
select has_table('private','eva_finance_accepted_sale_checkout_intents','checkout intents are durable and private');
select has_function('public','eva_finance_accepted_sale_checkout_claim',array['uuid','uuid','uuid','uuid','text','boolean','text'],'checkout claim command exists');
select has_function('public','eva_finance_accepted_sale_checkout_finish',array['uuid','uuid','uuid','text','text','text','text','bigint','text','text','text'],'checkout finalize command exists');
select ok(not has_function_privilege('authenticated','public.eva_finance_accepted_sale_checkout_claim(uuid,uuid,uuid,uuid,text,boolean,text)','EXECUTE'),'browser cannot claim checkout directly');
select ok(not has_function_privilege('authenticated','public.eva_finance_accepted_sale_checkout_finish(uuid,uuid,uuid,text,text,text,text,bigint,text,text,text)','EXECUTE'),'browser cannot finalize checkout directly');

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
select is(
  (select public.eva_finance_accepted_sale_checkout_authorization_context(
    empresa_id,actor_user_id,contract_id,installment_id
  )->>'productCode' from checkout_fixture),
  'MOBIMEDICAL',
  'service-only authorization context resolves the canonical contract product'
);
create temp table checkout_claim as select public.eva_finance_accepted_sale_checkout_claim(empresa_id,actor_user_id,contract_id,installment_id,'e2e-checkout-key',true,'Synthetic E2E receipt') result from checkout_fixture;
select is((select result->>'outcome' from checkout_claim),'claimed','checkout claim is durable before provider receipt');
select lives_ok($$select public.eva_finance_accepted_sale_checkout_failed_before_dispatch(f.empresa_id,(q.result->>'intentId')::uuid,'pre_dispatch_failed') from checkout_fixture f cross join checkout_claim q$$,'pre-POST failure is durable without an UNKNOWN reconciliation lock');
select is((select status from private.eva_finance_accepted_sale_checkout_intents where id=(select (result->>'intentId')::uuid from checkout_claim)),'FAILED','pre-POST failure is explicitly retryable');
update public.eva_products set billing_enabled=false where id=current_setting('test.joint_product_id')::uuid;
select throws_ok($$select public.eva_finance_accepted_sale_checkout_claim(empresa_id,actor_user_id,contract_id,installment_id,'e2e-new-page-key',true,'Synthetic E2E blocked retry') from checkout_fixture$$,'22023','sale_checkout_billing_not_enabled','FAILED retry revalidates billing before reopening dispatch');
update public.eva_products set billing_enabled=true where id=current_setting('test.joint_product_id')::uuid;
create temp table checkout_retry as select public.eva_finance_accepted_sale_checkout_claim(empresa_id,actor_user_id,contract_id,installment_id,'e2e-new-page-key',true,'Synthetic E2E retry') result from checkout_fixture;
select is((select result->>'outcome' from checkout_retry),'claimed','same checkout intent retries only after known pre-dispatch failure');
select ok((select (result->>'retried')::boolean from checkout_retry),'retry keeps the existing intent rather than creating another external dispatch');
select is((select public.eva_finance_accepted_sale_checkout_context(f.empresa_id,f.actor_user_id,(q.result->>'intentId')::uuid)->>'status' from checkout_fixture f cross join checkout_claim q),'IN_PROGRESS','active invocation remains in progress');
update private.eva_finance_accepted_sale_checkout_intents set updated_at=now()-interval '3 minutes' where id=(select (result->>'intentId')::uuid from checkout_claim);
select is((select public.eva_finance_accepted_sale_checkout_context(f.empresa_id,f.actor_user_id,(q.result->>'intentId')::uuid)->>'status' from checkout_fixture f cross join checkout_claim q),'UNKNOWN','read context makes an expired invocation reconcilable without another POST');
select is((select status from private.eva_finance_accepted_sale_checkout_intents where id=(select (result->>'intentId')::uuid from checkout_claim)),'UNKNOWN','expired uncertainty is durable');
select lives_ok($$select public.eva_finance_accepted_sale_checkout_unknown(f.empresa_id,(q.result->>'intentId')::uuid,'provider_outcome_unknown') from checkout_fixture f cross join checkout_claim q$$,'post-dispatch uncertainty is retained as UNKNOWN');
select is((select result->>'outcome' from (select public.eva_finance_accepted_sale_checkout_claim(empresa_id,actor_user_id,contract_id,installment_id,'e2e-checkout-key',true,'Synthetic E2E retry') result from checkout_fixture) q),'unknown','UNKNOWN is not automatically retried');
select throws_ok($$select public.eva_finance_accepted_sale_checkout_finish(f.empresa_id,f.actor_user_id,(q.result->>'intentId')::uuid,'account','customer','payment','https://www.asaas.com/i/payment',1,'BRL',q.result->>'externalReference','wrong amount') from checkout_fixture f cross join checkout_claim q$$,'22023','sale_checkout_provider_receipt_invalid','amount mismatch is denied');
select lives_ok($$select public.eva_finance_accepted_sale_checkout_finish(f.empresa_id,f.actor_user_id,(q.result->>'intentId')::uuid,'account','customer','payment','https://www.asaas.com/i/payment',3990,'BRL',q.result->>'externalReference','synthetic receipt') from checkout_fixture f cross join checkout_claim q$$,'synthetic receipt finalizes checkout');
select is((select status from public.eva_finance_contracts where id=(select contract_id from checkout_fixture)),'active','receipt activates contract');
select is((select external_charge_id from public.eva_finance_installments where id=(select installment_id from checkout_fixture)),'payment','receipt binds charge');
select ok((select entitlement_type='PA' and remaining_uses is null and valid_until>now() from private.eva_finance_asaas_payment_correlations where installment_id=(select installment_id from checkout_fixture)),'monthly PA is time-bounded without invented per-visit quota');
insert into private.eva_finance_asaas_event_inbox(empresa_id,account_ref,event_id,normalized_event)
select f.empresa_id,'account','confirmed-e2e',jsonb_build_object('eventId','confirmed-e2e','eventType','PAYMENT_CONFIRMED','paymentId','payment','paymentStatus','CONFIRMED','category','CONFIRMED','grossAmountCents','3990','netAmountCents','3990') from checkout_fixture f;
select lives_ok($$select public.eva_finance_asaas_payment_inbox_process(10)$$,'CONFIRMED is observed without creating a paid benefit');
select is((select count(*)::integer from public.eva_clinic_entitlements),0,'CONFIRMED alone creates no entitlement');
insert into private.eva_finance_asaas_event_inbox(empresa_id,account_ref,event_id,normalized_event,received_at)
select f.empresa_id,'account','received-e2e',jsonb_build_object('eventId','received-e2e','eventType','PAYMENT_RECEIVED','paymentId','payment','paymentStatus','RECEIVED','category','RECEIVED','grossAmountCents','3990','netAmountCents','3990','externalReference',q.result->>'externalReference','paymentDate',current_date::text),now()-interval '2 days' from checkout_fixture f cross join checkout_claim q;
select lives_ok($$select public.eva_finance_asaas_payment_inbox_process(10)$$,'RECEIVED is processed by the canonical inbox');
select is((select count(*)::integer from public.eva_clinic_entitlements where source_ref like 'asaas:%'),1,'RECEIVED creates exactly one paid entitlement');
select ok((select remaining_uses is null and valid_from=(select received_at from private.eva_finance_asaas_event_inbox where event_id='received-e2e') and valid_until=valid_from+interval '1 month' from public.eva_clinic_entitlements where source_ref like 'asaas:%'),'benefit window starts at durable RECEIVED instant, not checkout/worker now');
select is((select count(*)::integer from public.eva_finance_payments where provider_payment_id='payment'),1,'RECEIVED creates one canonical payment');
insert into private.eva_finance_asaas_event_inbox(empresa_id,account_ref,event_id,normalized_event)
select f.empresa_id,'account','received-replay-e2e',jsonb_build_object('eventId','received-replay-e2e','eventType','PAYMENT_RECEIVED','paymentId','payment','paymentStatus','RECEIVED','category','RECEIVED','grossAmountCents','3990','netAmountCents','3990','externalReference',q.result->>'externalReference','paymentDate',current_date::text) from checkout_fixture f cross join checkout_claim q;
select lives_ok($$select public.eva_finance_asaas_payment_inbox_process(10)$$,'replayed RECEIVED is consumed without duplicate payment');
select is((select count(*)::integer from public.eva_finance_payments where provider_payment_id='payment'),1,'RECEIVED replay creates no duplicate payment');
select is((select count(*)::integer from public.eva_clinic_entitlements where source_ref like 'asaas:%'),1,'RECEIVED replay creates no duplicate entitlement');
insert into private.eva_finance_asaas_event_inbox(empresa_id,account_ref,event_id,normalized_event)
select f.empresa_id,'account','refund-e2e',jsonb_build_object('eventId','refund-e2e','eventType','PAYMENT_REFUNDED','paymentId','payment','paymentStatus','REFUNDED','category','REVIEW_REQUIRED','grossAmountCents','3990') from checkout_fixture f;
select lives_ok($$select public.eva_finance_asaas_payment_inbox_process(10)$$,'verified full refund is processed');
select is((select status from public.eva_clinic_entitlements where source_ref like 'asaas:%'),'SUSPENDED','refund suspends paid entitlement');
select * from finish();
rollback;
