-- Synthetic database contract only: no patient, provider, or production data.
-- Asaas provider steps of the contract rules (20261019160000): subscription
-- cancel outcome, one-off PIX per fine/post-paid invoice, inbox receipts as
-- receivables only, and the daily post-paid issue.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- 1. Grants, RLS and definer settings.
select ok(not has_table_privilege('service_role','private.eva_finance_contract_provider_cancels','select')
  and not has_table_privilege('authenticated','private.eva_finance_contract_provider_cancels','select')
  and not has_table_privilege('service_role','private.eva_finance_contract_provider_charges','select')
  and not has_table_privilege('authenticated','private.eva_finance_contract_provider_charges','select')
  and not has_table_privilege('service_role','private.eva_finance_postpaid_issue_runs','insert'),
  'provider records have no direct API access');
select ok((select bool_and(relrowsecurity) from pg_class where oid in ('private.eva_finance_contract_provider_cancels'::regclass,
  'private.eva_finance_contract_provider_charges'::regclass,'private.eva_finance_postpaid_issue_runs'::regclass)),
  'provider records keep RLS enabled');
select ok((select bool_and(has_function_privilege('service_role',p.oid,'execute')
    and not has_function_privilege('authenticated',p.oid,'execute') and not has_function_privilege('anon',p.oid,'execute')
    and p.prosecdef and p.proconfig=array['search_path=""'])
  from pg_proc p where p.oid in ('public.eva_finance_contract_provider_claim(uuid,uuid,text,integer)'::regprocedure,
    'public.eva_finance_contract_provider_cancel_finish(uuid,uuid,text,text)'::regprocedure,
    'public.eva_finance_contract_provider_charge_finish(uuid,uuid,text,jsonb,text)'::regprocedure,
    'public.eva_finance_contract_receivables_inbox_process(uuid,text,integer)'::regprocedure,
    'public.eva_finance_postpaid_invoices_issue_daily()'::regprocedure)),
  'provider RPCs are service-role-only definers with an empty search_path');
select ok(has_function_privilege('authenticated','public.eva_patient_plan_contract_terms()','execute')
  and not has_function_privilege('service_role','public.eva_patient_plan_contract_terms()','execute'),
  'the replaced contract terms read keeps its grants');

-- Synthetic enrolled patient with an unlocked device and a known server proof.
insert into auth.users(id,aud,role,phone,phone_confirmed_at,created_at,updated_at) values
 ('a0910000-0000-4000-8000-000000000001','authenticated','authenticated','5511999000091',now(),now(),now()),
 ('a0910000-0000-4000-8000-000000000002','authenticated','authenticated','5511999000092',now(),now(),now());
insert into public.profiles(id,name,active) values
 ('a0910000-0000-4000-8000-000000000001','Synthetic provider patient',true),
 ('a0910000-0000-4000-8000-000000000002','Synthetic provider staff',true)
 on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values
 ('a0910000-0000-4000-8000-000000000001','client'),('a0910000-0000-4000-8000-000000000002','admin') on conflict do nothing;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source)
 values ('a0910000-0000-4000-8000-000000000001','Synthetic provider patient',null,'5511999000091','52998224725','client','active','supabase');
insert into public.crm_empresas(id,name,slug,active) values ('a0920000-0000-4000-8000-000000000001','Provider Test','provider-test',true);
insert into public.eva_finance_settings(empresa_id,gateway_provider,gateway_mode,tax_rate_bps)
 values ('a0920000-0000-4000-8000-000000000001','asaas','live',600)
 on conflict(empresa_id) do update set gateway_provider='asaas',gateway_mode='live',tax_rate_bps=600;
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active';
select set_config('test.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
select set_config('test.terms_sha',(select content_sha256 from private.eva_patient_terms_versions where version_id='portal-paciente-termos-v3'),true);
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('a0920000-0000-4000-8000-000000000001', 'a0910000-0000-4000-8000-000000000002', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status,restrictions,crm_enabled,followup_max)
 values ('a0930000-0000-4000-8000-000000000001','a0910000-0000-4000-8000-000000000002','a0920000-0000-4000-8000-000000000001','Synthetic provider agent','receptive','active','PATIENT_SELF_REGISTRATION_OTP_ONLY',false,0);
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
 values ('a0920000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'MOBIMEDICAL','a0930000-0000-4000-8000-000000000001','https://clinic.invalid',false,'SHADOW','{}');
insert into public.pipelines(id,name,owner_id,empresa_id) values ('a0970000-0000-4000-8000-000000000001','Synthetic Provider','a0910000-0000-4000-8000-000000000002','a0920000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values ('a0980000-0000-4000-8000-000000000001','a0970000-0000-4000-8000-000000000001','Synthetic','a0920000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('a0990000-0000-4000-8000-000000000001','a0920000-0000-4000-8000-000000000001','a0970000-0000-4000-8000-000000000001','a0980000-0000-4000-8000-000000000001','Synthetic provider patient','5511999000091');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status)
 values ('a0920000-0000-4000-8000-000000000001','a0990000-0000-4000-8000-000000000001','a0910000-0000-4000-8000-000000000001','ACTIVE');
insert into auth.sessions(id,user_id,aal,created_at,updated_at)
 values ('a0950000-0000-4000-8000-000000000001','a0910000-0000-4000-8000-000000000001','aal1',now(),now());
insert into private.eva_patient_auth_accounts(user_id,empresa_id)
 values ('a0910000-0000-4000-8000-000000000001','a0920000-0000-4000-8000-000000000001');
insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash,ciphertext,pin_hash)
 values (repeat('9',64),'a0910000-0000-4000-8000-000000000001','a0950000-0000-4000-8000-000000000001',
  encode(extensions.digest(repeat('1',64),'sha256'),'hex'),'v1.synthetic-test-only',repeat('2',64));

insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,document,source_lead_id,legacy_source,legacy_id) values
 ('a09a0000-0000-4000-8000-000000000001','a0920000-0000-4000-8000-000000000001','person','Synthetic provider patient','529.982.247-25','a0990000-0000-4000-8000-000000000001','provider-fixture','person'),
 ('a09a0000-0000-4000-8000-000000000002','a0920000-0000-4000-8000-000000000001','company','Synthetic Provider Ltda','11222333000181','a0990000-0000-4000-8000-000000000001','provider-fixture','company');
select set_config('request.jwt.claim.role','service_role',true);
insert into public.eva_product_catalog(product_key,name) values('mobimedical','MobiMedical') on conflict do nothing;
insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id,sale_product_id)
 values('a09b0000-0000-4000-8000-000000000001','a0920000-0000-4000-8000-000000000001','mobimedical','Synthetic B2B','monthly',49900,true,'provider-fixture','b2b_10',current_setting('test.product')::uuid);
select set_config('request.jwt.claim.role','',true);
select set_config('test.snapshot',jsonb_build_object('patientPlan',jsonb_build_object('planCode','DUAL','totalLives',2),
  'offer',jsonb_build_object('sale_product_id',current_setting('test.product')))::text,true);

select set_config('request.jwt.claims','{"role":"authenticated","sub":"a0910000-0000-4000-8000-000000000001","session_id":"a0950000-0000-4000-8000-000000000001"}',true);
select set_config('request.headers',jsonb_build_object('x-eva-patient-proof',repeat('1',64))::text,true);
set local role authenticated;
select is(public.eva_patient_terms_accept('portal-paciente-termos-v3',current_setting('test.terms_sha'),'UA',null)->>'accepted','true','fixture accepts the Terms');
reset role;

-- Prepaid contract with a mapped Asaas subscription, fidelity started 40 days ago.
insert into public.eva_finance_contracts(id,empresa_id,customer_id,offer_id,source_lead_id,contract_number,status,gross_amount_cents,legacy_source,commercial_snapshot)
 values('a09c0000-0000-4000-8000-000000000001','a0920000-0000-4000-8000-000000000001','a09a0000-0000-4000-8000-000000000001','a09b0000-0000-4000-8000-000000000001',
 'a0990000-0000-4000-8000-000000000001','provider-fixture-1','draft',5990,'eva_patient_plan',current_setting('test.snapshot')::jsonb);
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id)
 values('a09d0000-0000-4000-8000-000000000001','a0920000-0000-4000-8000-000000000001','a09c0000-0000-4000-8000-000000000001',1,current_date-40,5990,'paid','provider-fixture','prepaid:1');
insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,
  required_capability,risk_class,external_effect,reason_code,actor_user_id)
 values('a09e0000-0000-4000-8000-000000000001','a0920000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,
  'patient.plan.subscription.transition','finance.contract','a09c0000-0000-4000-8000-000000000001','provider-fixture-command','{}','EXECUTED',
  'patient.plan.self','HIGH',false,'FINANCE_CONTROL','a0910000-0000-4000-8000-000000000001');
insert into private.eva_finance_accepted_sale_checkout_intents(id,empresa_id,contract_id,installment_id,product_id,actor_user_id,preparation_command_id,
  idempotency_key,request_hash,external_reference,account_ref,provider_customer_id,provider_payment_id,status)
 values('a09f0000-0000-4000-8000-000000000001','a0920000-0000-4000-8000-000000000001','a09c0000-0000-4000-8000-000000000001',
  'a09d0000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'a0910000-0000-4000-8000-000000000001',
  'a09e0000-0000-4000-8000-000000000001','provider-fixture-intent',repeat('a',64),'provider-fixture-ref','acct-test','cus_test','pay_first','CREATED');
insert into private.eva_patient_plan_subscriptions(id,contract_id,intent_id,empresa_id,product_id,actor_user_id,external_reference,
  amount_cents,first_due_date,account_ref,provider_subscription_id,provider_customer_id,status)
 values('a0900000-0000-4000-8000-000000000001','a09c0000-0000-4000-8000-000000000001','a09f0000-0000-4000-8000-000000000001',
  'a0920000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'a0910000-0000-4000-8000-000000000001',
  'provider-fixture-ref',5990,current_date-40,'acct-test','sub_test','cus_test','CREATED');
select set_config('eva.contract_fidelity_writer','on',true);
update public.eva_finance_contracts set fidelity_months=12,fidelity_starts_on=(now() at time zone 'America/Sao_Paulo')::date-40,
  fidelity_ends_on=((now() at time zone 'America/Sao_Paulo')::date-40+interval '12 months')::date
 where id='a09c0000-0000-4000-8000-000000000001';
select set_config('eva.contract_fidelity_writer','off',true);

-- The patient cancels: a fine installment and a pending provider cancel.
set local role authenticated;
select set_config('test.quote',public.eva_patient_plan_cancellation_quote('a09c0000-0000-4000-8000-000000000001')::text,true);
select ok((current_setting('test.quote')::jsonb->>'fineCents')::bigint>0,'the early cancellation has a fine');
select is(public.eva_patient_plan_cancel('a09c0000-0000-4000-8000-000000000001',current_setting('test.quote')::jsonb->>'quoteSha256')->>'providerCancellationPending',
  'true','the cancel leaves the Asaas subscription pending');
select is(public.eva_patient_plan_contract_terms()#>>'{contracts,0,cancellation,providerCancellationStatus}','PENDING',
  'the portal shows the provider cancel as pending');
select ok(public.eva_patient_plan_contract_terms()#>'{contracts,0,cancellation,fineInstallment,paymentUrl}'='null'::jsonb,
  'no PIX link before Eva issues it');
reset role;
select set_config('test.fine',(select fine_installment_id::text from private.eva_finance_contract_cancellations
  where contract_id='a09c0000-0000-4000-8000-000000000001'),true);

-- Faturado autorizado por um C-Level para este CNPJ (20261031230000).
set local session_replication_role = replica;
insert into private.eva_postpaid_billing_authorizations(empresa_id,company_cnpj_digits,company_legal_name,status,contract_reference,
  max_lives,due_business_day,valid_from,valid_until,requested_by,request_reason,decided_by,decided_at,decision_reason)
 values('a0920000-0000-4000-8000-000000000001','11222333000181','Synthetic Provider Ltda','APPROVED','CT-fixture',10,5,current_date-1,current_date+365,
  gen_random_uuid(),'Synthetic request',gen_random_uuid(),now(),'Synthetic C-Level approval');
set local session_replication_role = origin;
-- Post-paid company with its billing acceptance and first invoice.
insert into public.eva_finance_contracts(id,empresa_id,customer_id,offer_id,source_lead_id,contract_number,status,gross_amount_cents,billing_mode,commercial_snapshot)
 values('a09c0000-0000-4000-8000-000000000002','a0920000-0000-4000-8000-000000000001','a09a0000-0000-4000-8000-000000000002','a09b0000-0000-4000-8000-000000000001',
 'a0990000-0000-4000-8000-000000000001','provider-fixture-2','draft',49900,'POSTPAID','{"lives":10}');
set local role authenticated;
select set_config('test.invoice',public.eva_patient_postpaid_billing_accept('a09c0000-0000-4000-8000-000000000002','portal-paciente-termos-v3')#>>'{firstInvoice,installmentId}',true);
reset role;

-- 2. Claims are service-role only and scoped by company, product and account.
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a0910000-0000-4000-8000-000000000001"}',true);
select throws_ok($$select public.eva_finance_contract_provider_claim('a0920000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'acct-test',10)$$,
  '42501',null,'a patient cannot claim provider work');
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select throws_ok($$select public.eva_finance_contract_provider_claim('a0920000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'acct test',10)$$,
  '22023',null,'an invalid account reference is refused');
select is(public.eva_finance_contract_provider_claim('a0920000-0000-4000-8000-000000000002',current_setting('test.product')::uuid,'acct-test',10)-'externalEffects',
  '{"cancels":[],"charges":[]}'::jsonb,'another company claims no work');
select set_config('test.claim',public.eva_finance_contract_provider_claim('a0920000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'acct-test',10)::text,true);
select is(jsonb_array_length(current_setting('test.claim')::jsonb->'cancels'),1,'one subscription cancel is claimed');
select is(current_setting('test.claim')::jsonb#>>'{cancels,0,mode}','DISPATCH','a new cancel may DELETE');
select is(current_setting('test.claim')::jsonb#>>'{cancels,0,providerSubscriptionId}','sub_test','the cancel names the mapped subscription');
select is(jsonb_array_length(current_setting('test.claim')::jsonb->'charges'),2,'the fine and the post-paid invoice are claimed');
select set_config('test.fine_task',(select x->>'taskId' from jsonb_array_elements(current_setting('test.claim')::jsonb->'charges') x where x->>'kind'='CONTRACT_FINE'),true);
select set_config('test.fine_lease',(select x->>'leaseId' from jsonb_array_elements(current_setting('test.claim')::jsonb->'charges') x where x->>'kind'='CONTRACT_FINE'),true);
select set_config('test.invoice_task',(select x->>'taskId' from jsonb_array_elements(current_setting('test.claim')::jsonb->'charges') x where x->>'kind'='POSTPAID_INVOICE'),true);
select set_config('test.invoice_lease',(select x->>'leaseId' from jsonb_array_elements(current_setting('test.claim')::jsonb->'charges') x where x->>'kind'='POSTPAID_INVOICE'),true);
select ok((select x->'customer'->>'document'='52998224725' and x->'customer'->>'phone'='5511999000091'
  and x->>'externalReference'='eva-contract-charge:'||current_setting('test.fine') and x->>'dueDate'>=current_date::text
  from jsonb_array_elements(current_setting('test.claim')::jsonb->'charges') x where x->>'kind'='CONTRACT_FINE'),
  'the fine charge carries the digits-only document, a phone and an immutable reference');
select is((select count(*)::integer from jsonb_array_elements(public.eva_finance_contract_provider_claim('a0920000-0000-4000-8000-000000000001',
  current_setting('test.product')::uuid,'acct-test',10)->'charges')),0,'leased work is not claimed twice');

-- 3. Subscription cancel: ambiguous answers are reconciled by GET only.
select set_config('test.cancel_task',current_setting('test.claim')::jsonb#>>'{cancels,0,taskId}',true);
select set_config('test.cancel_lease',current_setting('test.claim')::jsonb#>>'{cancels,0,leaseId}',true);
select throws_ok($$select public.eva_finance_contract_provider_cancel_finish(current_setting('test.cancel_task')::uuid,gen_random_uuid(),'CANCELLED')$$,
  '42501','contract_provider_lease_lost','another lease cannot finish the cancel');
select throws_ok($$select public.eva_finance_contract_provider_cancel_finish(current_setting('test.cancel_task')::uuid,current_setting('test.cancel_lease')::uuid,'PENDING')$$,
  '42501','contract_provider_retry_denied','a DELETE is never re-armed without a GET');
select is(public.eva_finance_contract_provider_cancel_finish(current_setting('test.cancel_task')::uuid,current_setting('test.cancel_lease')::uuid,'UNKNOWN','unavailable')->>'status',
  'UNKNOWN','an ambiguous DELETE is UNKNOWN');
select set_config('test.claim',public.eva_finance_contract_provider_claim('a0920000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'acct-test',10)::text,true);
select is(current_setting('test.claim')::jsonb#>>'{cancels,0,mode}','RECONCILE','an UNKNOWN cancel is reconciled, not dispatched');
select is(public.eva_finance_contract_provider_cancel_finish(current_setting('test.cancel_task')::uuid,
  (current_setting('test.claim')::jsonb#>>'{cancels,0,leaseId}')::uuid,'PENDING')->>'status','PENDING','a GET that shows it active re-arms the DELETE');
select set_config('test.claim',public.eva_finance_contract_provider_claim('a0920000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'acct-test',10)::text,true);
select is(current_setting('test.claim')::jsonb#>>'{cancels,0,mode}','DISPATCH','the re-armed cancel may DELETE again');
select is(public.eva_finance_contract_provider_cancel_finish(current_setting('test.cancel_task')::uuid,
  (current_setting('test.claim')::jsonb#>>'{cancels,0,leaseId}')::uuid,'CANCELLED')->>'status','CANCELLED','the DELETE receipt cancels');
select is(public.eva_finance_contract_provider_cancel_finish(current_setting('test.cancel_task')::uuid,gen_random_uuid(),'CANCELLED')->>'replayed',
  'true','a repeated CANCELLED is a replay');
select ok((select status='CANCELLED' and provider_cancelled_at is not null and attempts=3 and last_error_code is null
  from private.eva_finance_contract_provider_cancels where id=current_setting('test.cancel_task')::uuid),'the provider outcome is recorded apart');
select ok((select provider_cancellation_pending from private.eva_finance_contract_cancellations
  where contract_id='a09c0000-0000-4000-8000-000000000001'),'the append-only cancellation record is untouched');
select is((select count(*)::integer from public.eva_commands where aggregate_id='a09c0000-0000-4000-8000-000000000001'
  and payload->>'action' like 'provider-cancel%'),3,'each provider outcome is audited');

-- 4. Charges: receipts are validated before the PIX link is stored.
select throws_ok($$select public.eva_finance_contract_provider_charge_finish(current_setting('test.fine_task')::uuid,current_setting('test.fine_lease')::uuid,'CREATED',
  jsonb_build_object('customerId','cus_test','paymentId','pay_fine','paymentUrl','https://www.asaas.com/i/pay_fine','amountCents',1,
  'dueDate',(select due_date from private.eva_finance_contract_provider_charges where id=current_setting('test.fine_task')::uuid),
  'externalReference','eva-contract-charge:'||current_setting('test.fine')))$$,'22023','contract_provider_receipt_invalid','a receipt with another amount is refused');
select throws_ok($$select public.eva_finance_contract_provider_charge_finish(current_setting('test.fine_task')::uuid,current_setting('test.fine_lease')::uuid,'CREATED',
  jsonb_build_object('customerId','cus_test','paymentId','pay_fine','paymentUrl','https://evil.example/pay','amountCents',
  (select amount_cents from private.eva_finance_contract_provider_charges where id=current_setting('test.fine_task')::uuid),
  'dueDate',(select due_date from private.eva_finance_contract_provider_charges where id=current_setting('test.fine_task')::uuid),
  'externalReference','eva-contract-charge:'||current_setting('test.fine')))$$,'22023','contract_provider_receipt_invalid','a non-Asaas payment URL is refused');
select is(public.eva_finance_contract_provider_charge_finish(current_setting('test.fine_task')::uuid,current_setting('test.fine_lease')::uuid,'CREATED',
  jsonb_build_object('customerId','cus_test','paymentId','pay_fine','paymentUrl','https://www.asaas.com/i/pay_fine','amountCents',
  (select amount_cents from private.eva_finance_contract_provider_charges where id=current_setting('test.fine_task')::uuid),
  'dueDate',(select due_date from private.eva_finance_contract_provider_charges where id=current_setting('test.fine_task')::uuid),
  'externalReference','eva-contract-charge:'||current_setting('test.fine')))->>'status','CREATED','the fine PIX is created');
select is((select external_charge_id from public.eva_finance_installments where id=current_setting('test.fine')::uuid),'pay_fine',
  'the fine installment carries the provider charge');
select is(public.eva_finance_contract_provider_charge_finish(current_setting('test.invoice_task')::uuid,current_setting('test.invoice_lease')::uuid,'UNKNOWN',null,'unavailable')->>'status',
  'UNKNOWN','an ambiguous POST is UNKNOWN');
select throws_ok($$select public.eva_finance_contract_provider_charge_finish(current_setting('test.invoice_task')::uuid,current_setting('test.invoice_lease')::uuid,'UNKNOWN',null,'unavailable')$$,
  '42501','contract_provider_lease_lost','a finished lease cannot finish again');
select set_config('test.claim',public.eva_finance_contract_provider_claim('a0920000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'acct-test',10)::text,true);
select is(current_setting('test.claim')::jsonb#>>'{charges,0,mode}','RECONCILE','an ambiguous POST is reconciled, never re-posted');
select throws_ok($$select public.eva_finance_contract_provider_charge_finish(current_setting('test.invoice_task')::uuid,
  (current_setting('test.claim')::jsonb#>>'{charges,0,leaseId}')::uuid,'PENDING')$$,
  '42501','contract_provider_retry_denied','absence after a POST never re-arms it');
select is(public.eva_finance_contract_provider_charge_finish(current_setting('test.invoice_task')::uuid,
  (current_setting('test.claim')::jsonb#>>'{charges,0,leaseId}')::uuid,'UNKNOWN',null,'reconcile_absent')->>'status','UNKNOWN','absence keeps it UNKNOWN');
update private.eva_finance_contract_provider_charges set attempts=10 where id=current_setting('test.invoice_task')::uuid;
select is(jsonb_array_length(public.eva_finance_contract_provider_claim('a0920000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'acct-test',10)->'charges'),
  0,'exhausted work is not claimed');
select is((select status||':'||last_error_code from private.eva_finance_contract_provider_charges where id=current_setting('test.invoice_task')::uuid),
  'REVIEW:reconcile_absent','exhausted work waits for a person');

-- 5. The portal reads the PIX link and the provider cancel.
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a0910000-0000-4000-8000-000000000001","session_id":"a0950000-0000-4000-8000-000000000001"}',true);
set local role authenticated;
select is((select x#>>'{cancellation,fineInstallment,paymentUrl}' from jsonb_array_elements(public.eva_patient_plan_contract_terms()->'contracts') x
  where x->>'contractId'='a09c0000-0000-4000-8000-000000000001'),'https://www.asaas.com/i/pay_fine','the portal shows the fine PIX');
select is((select x#>>'{cancellation,providerCancellationStatus}' from jsonb_array_elements(public.eva_patient_plan_contract_terms()->'contracts') x
  where x->>'contractId'='a09c0000-0000-4000-8000-000000000001'),'CANCELLED','the portal shows the subscription cancelled in Asaas');
select ok((select x#>'{invoices,0,paymentUrl}'='null'::jsonb from jsonb_array_elements(public.eva_patient_plan_contract_terms()->'contracts') x
  where x->>'contractId'='a09c0000-0000-4000-8000-000000000002'),'an invoice without a created PIX shows no link');
reset role;

-- 6. Inbox receipts become receivables, never entitlements or correlations.
select set_config('request.jwt.claims','{"role":"service_role"}',true);
insert into private.eva_finance_asaas_event_inbox(empresa_id,account_ref,event_id,normalized_event,received_at) values
 ('a0920000-0000-4000-8000-000000000001','acct-test','evt-fine-created',jsonb_build_object('eventId','evt-fine-created','eventType','PAYMENT_CREATED',
  'paymentId','pay_fine','paymentStatus','PENDING','category','OBSERVE','grossAmountCents',(select amount_cents from public.eva_finance_installments where id=current_setting('test.fine')::uuid),
  'externalReference','eva-contract-charge:'||current_setting('test.fine')),now()-interval '3 minutes'),
 ('a0920000-0000-4000-8000-000000000001','acct-test','evt-fine-received',jsonb_build_object('eventId','evt-fine-received','eventType','PAYMENT_RECEIVED',
  'paymentId','pay_fine','paymentStatus','RECEIVED','category','RECEIVED','grossAmountCents',(select amount_cents from public.eva_finance_installments where id=current_setting('test.fine')::uuid),
  'netAmountCents',(select amount_cents-99 from public.eva_finance_installments where id=current_setting('test.fine')::uuid),
  'externalReference','eva-contract-charge:'||current_setting('test.fine'),'paymentDate',current_date::text),now()-interval '2 minutes'),
 ('a0920000-0000-4000-8000-000000000001','acct-test','evt-fine-again',jsonb_build_object('eventId','evt-fine-again','eventType','PAYMENT_RECEIVED',
  'paymentId','pay_fine','paymentStatus','RECEIVED','category','RECEIVED','grossAmountCents',(select amount_cents from public.eva_finance_installments where id=current_setting('test.fine')::uuid),
  'netAmountCents',(select amount_cents from public.eva_finance_installments where id=current_setting('test.fine')::uuid),
  'externalReference','eva-contract-charge:'||current_setting('test.fine'),'paymentDate',current_date::text),now()-interval '1 minute'),
 ('a0920000-0000-4000-8000-000000000001','acct-test','evt-unrelated',jsonb_build_object('eventId','evt-unrelated','eventType','PAYMENT_RECEIVED',
  'paymentId','pay_unrelated','paymentStatus','RECEIVED','category','RECEIVED','grossAmountCents',100,'netAmountCents',100,
  'externalReference','unrelated'),now());
-- The legacy canonical worker held the receipt it has no correlation for.
update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='canonical_correlation_missing_or_mismatched'
 where event_id='evt-fine-received';
select throws_ok($$select public.eva_finance_contract_receivables_inbox_process('a0920000-0000-4000-8000-000000000001','acct test',25)$$,
  '22023',null,'an invalid account reference is refused');
select set_config('test.inbox',public.eva_finance_contract_receivables_inbox_process('a0920000-0000-4000-8000-000000000001','acct-test',25)::text,true);
select is(current_setting('test.inbox')::jsonb->>'claimed','3','only events of Eva charges are claimed');
select is(current_setting('test.inbox')::jsonb->>'processed','1','the receipt is posted once');
select is((select string_agg(event_id||'='||coalesce(hold_reason,status),',' order by event_id) from private.eva_finance_asaas_event_inbox
  where empresa_id='a0920000-0000-4000-8000-000000000001'),
  'evt-fine-again=payment_already_processed,evt-fine-created=contract_receivable_event_not_received,evt-fine-received=PROCESSED,evt-unrelated=PENDING_PROCESSING',
  'non-receipt and duplicate events are held; unrelated events are left to the canonical worker');
select ok((select n.status='paid' and p.status='confirmed' and p.provider_payment_id='pay_fine' and r.source_contract_id='a09c0000-0000-4000-8000-000000000001'
  and r.gross_amount_cents=n.amount_cents and r.provider_fee_amount_cents=99
  and r.tax_amount_cents=round(n.amount_cents*600/10000.0)::bigint
  from public.eva_finance_installments n join public.eva_finance_payments p on p.installment_id=n.id
  join public.eva_finance_receivables r on r.payment_id=p.id where n.id=current_setting('test.fine')::uuid),
  'the fine is paid with a receivable that carries tax and the provider fee');
select is((select count(*)::integer from public.eva_clinic_entitlements where empresa_id='a0920000-0000-4000-8000-000000000001'),0,
  'a fine receipt creates no clinical entitlement');
select is((select count(*)::integer from private.eva_finance_asaas_payment_correlations where empresa_id='a0920000-0000-4000-8000-000000000001'),0,
  'a fine receipt creates no canonical correlation');
select ok((select status='cancelled' and fidelity_starts_on=(now() at time zone 'America/Sao_Paulo')::date-40
  from public.eva_finance_contracts where id='a09c0000-0000-4000-8000-000000000001'),'paying the fine does not reactivate the contract');
set local role authenticated;
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a0910000-0000-4000-8000-000000000001","session_id":"a0950000-0000-4000-8000-000000000001"}',true);
select ok((select x#>'{cancellation,fineInstallment,paymentUrl}'='null'::jsonb and x#>>'{cancellation,fineInstallment,status}'='paid'
  from jsonb_array_elements(public.eva_patient_plan_contract_terms()->'contracts') x
  where x->>'contractId'='a09c0000-0000-4000-8000-000000000001'),'a paid fine no longer shows the PIX link');
reset role;

-- 7. The daily post-paid issue runs once per São Paulo day.
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is(public.eva_finance_postpaid_invoices_issue_daily()->>'ran','true','the first call of the day issues');
select is(public.eva_finance_postpaid_invoices_issue_daily()->>'ran','false','later calls that day do nothing');
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a0910000-0000-4000-8000-000000000001"}',true);
select throws_ok($$select public.eva_finance_postpaid_invoices_issue_daily()$$,'42501',null,'only the service role issues invoices');

select * from finish();
rollback;
