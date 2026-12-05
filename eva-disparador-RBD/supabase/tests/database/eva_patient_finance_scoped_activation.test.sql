-- Synthetic mixed inbox only; no provider, scheduler or credential writes.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();
select set_config('request.jwt.claim.role','service_role',true);
select set_config('eva.asaas_inbox_scope','',true);

select extensions.ok(pg_catalog.has_function_privilege('service_role',
 'public.eva_finance_asaas_payment_inbox_process_scoped(uuid,uuid,text,integer)','EXECUTE'),'service can use scoped worker');
select extensions.ok(not pg_catalog.has_function_privilege('authenticated',
 'public.eva_finance_asaas_payment_inbox_process_scoped(uuid,uuid,text,integer)','EXECUTE'),'patient cannot invoke scoped worker');
select extensions.ok(not pg_catalog.has_function_privilege('anon',
 'public.eva_finance_asaas_payment_inbox_process_scoped(uuid,uuid,text,integer)','EXECUTE'),'anonymous cannot invoke scoped worker');
select extensions.ok(not pg_catalog.has_function_privilege('service_role',
 'private.eva_finance_asaas_worker_scope()','EXECUTE'),'scope parser is not a new public service API');
select extensions.ok(pg_catalog.has_function_privilege('service_role',
 'public.eva_finance_asaas_payment_inbox_process(integer)','EXECUTE'),'legacy service worker permission remains');
select extensions.ok(not pg_catalog.has_function_privilege('authenticated',
 'public.eva_finance_asaas_payment_inbox_process(integer)','EXECUTE'),'legacy worker remains denied to browsers');
select extensions.ok(strpos(pg_get_functiondef('public.eva_finance_asaas_payment_inbox_process(integer)'::regprocedure),
 'pg_try_advisory_xact_lock(pg_catalog.hashtextextended(''finance:asaas_payment_inbox_process'',0))')>0,'same nonblocking global finance lock remains');
select extensions.ok(strpos(pg_get_functiondef('public.eva_finance_asaas_payment_inbox_process(integer)'::regprocedure),
 'for update skip locked limit p_limit loop')>0,'bounded skip-locked claim remains inside canonical worker');
select extensions.ok(strpos(pg_get_functiondef('public.eva_finance_asaas_payment_inbox_process_scoped(uuid,uuid,text,integer)'::regprocedure),
 'result:=public.eva_finance_asaas_payment_inbox_process(p_limit)')>0,'scoped entry calls the single canonical finance authority');

insert into auth.users(id,email) values('d0000000-0000-4000-8000-000000000001','finance-scope@example.invalid');
insert into public.profiles(id,active) values('d0000000-0000-4000-8000-000000000001',true)
 on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active) values
 ('8669ed16-61bf-41e1-a95a-35d27ea2972e','Synthetic allowed scope','synthetic-allowed-scope',true),
 ('d1000000-0000-4000-8000-000000000002','Synthetic foreign scope','synthetic-foreign-scope',true)
 on conflict(id) do nothing;
-- Exact production IDs are synthetic routing fixtures, not live product data.
insert into public.eva_products(id,code,name,status,sales_enabled,billing_enabled) values
 ('60b8234a-cc43-4976-81ed-2919b3fde541','SCOPED_MOBI_FIXTURE','Synthetic MobiMedical','active',true,true),
 ('d2000000-0000-4000-8000-000000000002','SCOPED_OTHER_FIXTURE','Synthetic other product','active',true,true)
 on conflict(id) do nothing;
insert into public.pipelines(id,name,owner_id,empresa_id)
 select md5('scope-pipeline:'||e.id)::uuid,'Synthetic scope pipeline','d0000000-0000-4000-8000-000000000001',e.id
 from public.crm_empresas e where e.id in ('8669ed16-61bf-41e1-a95a-35d27ea2972e','d1000000-0000-4000-8000-000000000002');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id)
 select md5('scope-stage:'||e.id)::uuid,md5('scope-pipeline:'||e.id)::uuid,'Synthetic patients',e.id
 from public.crm_empresas e where e.id in ('8669ed16-61bf-41e1-a95a-35d27ea2972e','d1000000-0000-4000-8000-000000000002');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name)
 select md5('scope-client:'||e.id)::uuid,e.id,md5('scope-pipeline:'||e.id)::uuid,md5('scope-stage:'||e.id)::uuid,'Synthetic beneficiary'
 from public.crm_empresas e where e.id in ('8669ed16-61bf-41e1-a95a-35d27ea2972e','d1000000-0000-4000-8000-000000000002');
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,source_lead_id,legacy_source,legacy_id)
 select md5('scope-customer:'||e.id)::uuid,e.id,'person','Synthetic beneficiary',md5('scope-client:'||e.id)::uuid,'scope-fixture',e.id::text
 from public.crm_empresas e where e.id in ('8669ed16-61bf-41e1-a95a-35d27ea2972e','d1000000-0000-4000-8000-000000000002');
insert into public.eva_finance_settings(empresa_id,gateway_provider,gateway_mode,tax_rate_bps)
 select e.id,'asaas','live',0 from public.crm_empresas e
 where e.id in ('8669ed16-61bf-41e1-a95a-35d27ea2972e','d1000000-0000-4000-8000-000000000002')
 on conflict(empresa_id) do update set gateway_provider='asaas',gateway_mode='live',tax_rate_bps=0;

create function pg_temp.scope_process(p_account text default 'scope-account',p_limit integer default 25)
returns jsonb language sql as $$
 select public.eva_finance_asaas_payment_inbox_process_scoped(
  '8669ed16-61bf-41e1-a95a-35d27ea2972e','60b8234a-cc43-4976-81ed-2919b3fde541',p_account,p_limit);
$$;
create function pg_temp.scope_payment(p_key text,p_empresa uuid,p_product uuid,p_account text,p_age integer default 0)
returns uuid language plpgsql as $$
declare contract_id uuid:=md5('scope-contract:'||p_key)::uuid;
 installment_id uuid:=md5('scope-installment:'||p_key)::uuid;
 command_id uuid:=md5('scope-command:'||p_key)::uuid; inbox_id uuid;
begin
 insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents,legacy_source,legacy_id)
 values(contract_id,p_empresa,md5('scope-customer:'||p_empresa)::uuid,md5('scope-client:'||p_empresa)::uuid,
  'SCOPE-'||p_key,'active',5990,'scope-fixture',p_key);
 insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,external_charge_id,legacy_source,legacy_id)
 values(installment_id,p_empresa,contract_id,1,current_date,5990,'pending','scope-pay-'||p_key,'scope-fixture',p_key);
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,
  required_capability,risk_class,external_effect,reason_code,actor_user_id)
 values(command_id,p_empresa,p_product,'patient.plan.subscription.transition','finance.contract',contract_id,'scope-command:'||p_key,
  '{}','EXECUTED','patient.plan.self','HIGH',false,'FINANCE_CONTROL','d0000000-0000-4000-8000-000000000001');
 insert into private.eva_finance_asaas_payment_correlations(empresa_id,account_ref,provider_payment_id,external_reference,installment_id,
  product_id,beneficiary_client_id,entitlement_type,remaining_uses,valid_until,source_contract_id,expected_amount_cents,command_id)
 values(p_empresa,p_account,'scope-pay-'||p_key,'scope-ref-'||p_key,installment_id,p_product,md5('scope-client:'||p_empresa)::uuid,
  'PA',null,now()+interval '1 month',contract_id,5990,command_id);
 insert into private.eva_finance_asaas_event_inbox(empresa_id,account_ref,event_id,normalized_event,received_at)
 values(p_empresa,p_account,'scope-event-'||p_key,jsonb_build_object('eventId','scope-event-'||p_key,'eventType','PAYMENT_RECEIVED',
  'paymentId','scope-pay-'||p_key,'paymentStatus','RECEIVED','category','RECEIVED','grossAmountCents',5990,'netAmountCents',5990,
  'externalReference','scope-ref-'||p_key,'paymentDate',current_date::text),now()-make_interval(secs=>p_age)) returning id into inbox_id;
 return inbox_id;
end; $$;

select pg_temp.scope_payment('foreign-tenant','d1000000-0000-4000-8000-000000000002','60b8234a-cc43-4976-81ed-2919b3fde541','scope-account',900);
select pg_temp.scope_payment('foreign-product','8669ed16-61bf-41e1-a95a-35d27ea2972e','d2000000-0000-4000-8000-000000000002','scope-account',800);
select pg_temp.scope_payment('foreign-account','8669ed16-61bf-41e1-a95a-35d27ea2972e','60b8234a-cc43-4976-81ed-2919b3fde541','other-account',700);
select pg_temp.scope_payment('allowed-1','8669ed16-61bf-41e1-a95a-35d27ea2972e','60b8234a-cc43-4976-81ed-2919b3fde541','scope-account',600);
select pg_temp.scope_payment('allowed-2','8669ed16-61bf-41e1-a95a-35d27ea2972e','60b8234a-cc43-4976-81ed-2919b3fde541','scope-account',500);
-- Contaminated event scope is not authority, even when matching the allowlist.
update private.eva_finance_asaas_event_inbox set normalized_event=normalized_event||
 '{"empresaId":"8669ed16-61bf-41e1-a95a-35d27ea2972e","productId":"60b8234a-cc43-4976-81ed-2919b3fde541","accountRef":"scope-account"}'
 where event_id like 'scope-event-foreign%';
create temp table scope_untouched as select * from private.eva_finance_asaas_event_inbox where event_id like 'scope-event-foreign%';

select extensions.throws_ok($q$select pg_temp.scope_process(null)$q$,'42501','asaas_inbox_scope_denied','missing account is denied before claim');
select extensions.throws_ok($q$select pg_temp.scope_process('')$q$,'42501','asaas_inbox_scope_denied','empty account is denied');
select extensions.throws_ok($q$select pg_temp.scope_process(' scope-account')$q$,'42501','asaas_inbox_scope_denied','whitespace account is denied rather than trimmed');
select extensions.throws_ok($q$select pg_temp.scope_process(repeat('a',256))$q$,'42501','asaas_inbox_scope_denied','oversized account is denied');
select extensions.throws_ok($q$select public.eva_finance_asaas_payment_inbox_process_scoped(null,'60b8234a-cc43-4976-81ed-2919b3fde541','scope-account')$q$,
 '42501','asaas_inbox_scope_denied','missing company is denied');
select extensions.throws_ok($q$select public.eva_finance_asaas_payment_inbox_process_scoped('d1000000-0000-4000-8000-000000000002','60b8234a-cc43-4976-81ed-2919b3fde541','scope-account')$q$,
 '42501','asaas_inbox_scope_denied','foreign company cannot select its own queue');
select extensions.throws_ok($q$select public.eva_finance_asaas_payment_inbox_process_scoped('8669ed16-61bf-41e1-a95a-35d27ea2972e','d2000000-0000-4000-8000-000000000002','scope-account')$q$,
 '42501','asaas_inbox_scope_denied','foreign product cannot select its own queue');
select extensions.throws_ok($q$select pg_temp.scope_process('scope-account',0)$q$,'22023','Invalid inbox worker limit','zero batch limit is denied');
select extensions.throws_ok($q$select pg_temp.scope_process('scope-account',101)$q$,'22023','Invalid inbox worker limit','unbounded batch is denied');
select extensions.throws_ok($q$select pg_temp.scope_process('scope-account',null)$q$,'22023','Invalid inbox worker limit','null limit is denied');
select set_config('request.jwt.claim.role','authenticated',true);
select extensions.throws_ok($q$select pg_temp.scope_process()$q$,'42501','Service role required','authenticated claim is denied even through postgres fixture');
select set_config('request.jwt.claim.role','service_role',true);
select extensions.is((select sum(processing_attempts)::integer from private.eva_finance_asaas_event_inbox where event_id like 'scope-event-%'),0,'all rejected scopes left attempts at zero');

select set_config('eva.asaas_inbox_scope','not-json',true);
select extensions.throws_ok($q$select public.eva_finance_asaas_payment_inbox_process(25)$q$,'42501','asaas_inbox_scope_denied','poisoned legacy context cannot become unscoped');
select extensions.throws_ok($q$select pg_temp.scope_process()$q$,'42501','asaas_inbox_scope_denied','wrapper cannot erase a poisoned preexisting context');
select extensions.is(current_setting('eva.asaas_inbox_scope'),'not-json','denied wrapper preserves poisoned context unchanged');
select set_config('eva.asaas_inbox_scope','{}',true);
select extensions.throws_ok($q$select public.eva_finance_asaas_payment_inbox_process(25)$q$,'42501','asaas_inbox_scope_denied','empty scope object is not legacy authority');
select set_config('eva.asaas_inbox_scope','null',true);
select extensions.throws_ok($q$select public.eva_finance_asaas_payment_inbox_process(25)$q$,'42501','asaas_inbox_scope_denied','JSON null is not an absent context');
select set_config('eva.asaas_inbox_scope','',true);
-- The dedicated two-session harness inserts the global-lock contention probe
-- here, before this transaction has acquired Finance V11's advisory lock.
-- SCOPED_CONCURRENCY_PROBE
select extensions.is(pg_temp.scope_process('unmapped-account')->>'claimed','0','unmapped server account never falls back to another account');
select extensions.is(pg_temp.scope_process('scope-account',1),'{"claimed":1,"processed":1,"held":0,"externalEffects":false}'::jsonb,'bounded scope processes only its first RECEIVED');
select extensions.is(current_setting('eva.asaas_inbox_scope'),'','successful scoped call restores legacy empty context');
select extensions.is((select count(*)::integer from public.eva_finance_payments where provider_payment_id='scope-pay-allowed-1'),1,'RECEIVED is posted once to existing Finance payment table');
select extensions.is((select count(*)::integer from public.eva_finance_receivables r join public.eva_finance_payments p on p.id=r.payment_id where p.provider_payment_id='scope-pay-allowed-1'),1,'same canonical receivable is created');
select extensions.is((select count(*)::integer from private.eva_clinic_received_entitlements r join public.eva_finance_payments p on p.id=r.payment_id where p.provider_payment_id='scope-pay-allowed-1'),1,'same canonical RECEIVED entitlement receipt is created');
select extensions.is((select processing_attempts from private.eva_finance_asaas_event_inbox where event_id='scope-event-allowed-2'),0,'limit leaves second allowed row unclaimed');
select extensions.ok(not exists(select 1 from scope_untouched original join private.eva_finance_asaas_event_inbox current_row using(id)
 where to_jsonb(original) is distinct from to_jsonb(current_row)),'older foreign tenant/product/account rows remain byte-for-byte unchanged');
select extensions.is((select count(*)::integer from public.eva_finance_payments where provider_payment_id like 'scope-pay-foreign%'),0,'foreign payload scope cannot post money');

select set_config('eva.asaas_inbox_scope','{"empresaId":"8669ed16-61bf-41e1-a95a-35d27ea2972e","productId":"60b8234a-cc43-4976-81ed-2919b3fde541","accountRef":"prior-account"}',true);
select set_config('test.scope.previous',current_setting('eva.asaas_inbox_scope'),true);
select extensions.is(pg_temp.scope_process()->>'processed','1','nested valid server scope still processes only requested account');
select extensions.is(current_setting('eva.asaas_inbox_scope'),current_setting('test.scope.previous'),'prior valid context restored after success');
select set_config('eva.asaas_inbox_scope','',true);
select extensions.is(pg_temp.scope_process()->>'claimed','0','repeated scoped batch is idempotent');

-- A new renewal has no correlation yet, but the existing verified subscription
-- is sufficient scope authority. Build only synthetic canonical mapping rows.
select pg_temp.scope_payment('renewal-seed','8669ed16-61bf-41e1-a95a-35d27ea2972e','60b8234a-cc43-4976-81ed-2919b3fde541','scope-account',400);
update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='synthetic_seed_not_for_dispatch' where event_id='scope-event-renewal-seed';
insert into private.eva_finance_accepted_sale_checkout_intents(id,empresa_id,contract_id,installment_id,product_id,actor_user_id,preparation_command_id,
 idempotency_key,request_hash,external_reference,account_ref,provider_customer_id,provider_payment_id,status)
 values(md5('scope-intent:renewal')::uuid,'8669ed16-61bf-41e1-a95a-35d27ea2972e',md5('scope-contract:renewal-seed')::uuid,
 md5('scope-installment:renewal-seed')::uuid,'60b8234a-cc43-4976-81ed-2919b3fde541','d0000000-0000-4000-8000-000000000001',md5('scope-command:renewal-seed')::uuid,
 'scope-intent:renewal',repeat('a',64),'scope-ref-renewal','scope-account','scope-customer','scope-pay-renewal-seed','CREATED');
insert into private.eva_patient_plan_subscriptions(id,contract_id,intent_id,empresa_id,product_id,actor_user_id,external_reference,
 amount_cents,first_due_date,account_ref,provider_subscription_id,provider_customer_id,status)
 values(md5('scope-subscription:renewal')::uuid,md5('scope-contract:renewal-seed')::uuid,md5('scope-intent:renewal')::uuid,
 '8669ed16-61bf-41e1-a95a-35d27ea2972e','60b8234a-cc43-4976-81ed-2919b3fde541','d0000000-0000-4000-8000-000000000001',
 'scope-ref-renewal',5990,current_date,'scope-account','scope-subscription','scope-customer','CREATED');
select public.eva_finance_asaas_event_receive('8669ed16-61bf-41e1-a95a-35d27ea2972e','scope-account',
 jsonb_build_object('eventId','scope-event-renewal','eventType','PAYMENT_RECEIVED','paymentId','scope-pay-renewal','paymentStatus','RECEIVED',
 'category','RECEIVED','grossAmountCents',5990,'netAmountCents',5990,'paymentDate',current_date::text,'externalReference','scope-ref-renewal',
 'subscriptionId','scope-subscription','customerId','scope-customer','dueDate',(current_date+interval '1 month')::date::text));
select extensions.is((select count(*)::integer from private.eva_finance_asaas_payment_correlations where provider_payment_id='scope-pay-renewal'),0,'renewal starts without payment correlation');
select extensions.is(pg_temp.scope_process()->>'processed','1','canonical subscription scope permits renewal hook before payment correlation');
select extensions.is((select count(*)::integer from public.eva_finance_installments where contract_id=md5('scope-contract:renewal-seed')::uuid),2,'renewal reuses canonical contract and adds one period');
select extensions.is((select status from private.eva_patient_plan_subscription_periods where provider_payment_id='scope-pay-renewal'),'RECEIVED','renewal receives through existing period projection');
select extensions.is((select count(*)::integer from public.eva_finance_payments where provider_payment_id='scope-pay-renewal'),1,'renewal has one canonical financial receipt');

-- Unknown payload-only subscriptions never acquire scope or a processing lease.
insert into private.eva_finance_asaas_event_inbox(empresa_id,account_ref,event_id,normalized_event)
 values('8669ed16-61bf-41e1-a95a-35d27ea2972e','scope-account','scope-event-no-authority',
 '{"eventType":"PAYMENT_RECEIVED","paymentId":"scope-pay-no-authority","subscriptionId":"unknown-sub","productId":"60b8234a-cc43-4976-81ed-2919b3fde541"}');
select extensions.is(pg_temp.scope_process()->>'claimed','0','payload product without canonical mapping cannot claim');
select extensions.is((select processing_attempts from private.eva_finance_asaas_event_inbox where event_id='scope-event-no-authority'),0,'unknown mapping is left untouched, not even held');

-- Force a database failure inside the canonical call: the failing event is
-- rolled back alone (20261024220000), the batch and the locally changed context
-- survive, nothing is partially posted, and the event is retried later.
select pg_temp.scope_payment('forced-error','8669ed16-61bf-41e1-a95a-35d27ea2972e','60b8234a-cc43-4976-81ed-2919b3fde541','scope-account',300);
create function pg_temp.scope_forced_error() returns trigger language plpgsql as $$
begin if new.provider_payment_id='scope-pay-forced-error' then raise exception 'synthetic_scoped_failure' using errcode='P0001'; end if; return new; end; $$;
create trigger scope_forced_error before insert on public.eva_finance_payments for each row execute function pg_temp.scope_forced_error();
select set_config('eva.asaas_inbox_scope',current_setting('test.scope.previous'),true);
select extensions.is(pg_temp.scope_process()->>'held','1','a failing event is held back without aborting the batch');
select extensions.is(current_setting('eva.asaas_inbox_scope'),current_setting('test.scope.previous'),'context restored after canonical exception');
select extensions.is((select status||'|'||processing_attempts from private.eva_finance_asaas_event_inbox where event_id='scope-event-forced-error'),'PENDING_PROCESSING|1','the failed attempt is counted and the event goes back to the queue');
select extensions.is((select count(*)::integer from public.eva_finance_payments where provider_payment_id='scope-pay-forced-error'),0,'failed canonical batch cannot partially post');
drop trigger scope_forced_error on public.eva_finance_payments;
select set_config('eva.asaas_inbox_scope','',true);
select extensions.is(pg_temp.scope_process()->>'processed','1','same durable event safely resumes after local failure');

-- The explicit legacy API remains intentionally global for existing authorized
-- callers; scoping the new consumer must not silently alter those contracts.
select extensions.is(public.eva_finance_asaas_payment_inbox_process(100)->>'processed','3','legacy unscoped worker still processes three canonical foreign rows');
select extensions.is((select count(*)::integer from public.eva_finance_payments where provider_payment_id like 'scope-pay-foreign%'),3,'legacy compatibility retains original ledger behavior');
select extensions.is((select count(*)::integer from public.eva_finance_payments where provider_payment_id in ('scope-pay-allowed-1','scope-pay-allowed-2','scope-pay-renewal')),3,'legacy replay cannot duplicate already scoped receipts');
select * from extensions.finish();
rollback;
