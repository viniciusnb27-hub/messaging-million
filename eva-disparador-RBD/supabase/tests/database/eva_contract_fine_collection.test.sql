-- Synthetic database contract only: no patient, provider, or production data.
-- Unpaid cancellation fine (20261023110500): up to 3 automatic rounds, then
-- the finance team; the retries flag starts off.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- Grants, RLS and definer settings.
select ok(not has_table_privilege('authenticated','private.eva_finance_contract_fine_collections','select')
  and not has_table_privilege('service_role','private.eva_finance_contract_fine_collections','select')
  and not has_table_privilege('anon','private.eva_finance_contract_fine_collections','select'),
  'fine collections have no direct API access');
select ok((select relrowsecurity from pg_class where oid='private.eva_finance_contract_fine_collections'::regclass),'RLS is on');
select ok(has_function_privilege('service_role','public.eva_finance_contract_fine_collection_claim(uuid,text,integer)','execute')
  and has_function_privilege('service_role','public.eva_finance_contract_fine_collection_finish(uuid,uuid,text,jsonb,text)','execute')
  and not has_function_privilege('authenticated','public.eva_finance_contract_fine_collection_claim(uuid,text,integer)','execute')
  and not has_function_privilege('authenticated','public.eva_finance_contract_fine_collection_finish(uuid,uuid,text,jsonb,text)','execute')
  and not has_function_privilege('anon','public.eva_finance_contract_fine_collection_claim(uuid,text,integer)','execute'),
  'only the service role runs the collection');
select ok(has_function_privilege('authenticated','public.eva_finance_contract_fines_manual_collection(uuid)','execute')
  and not has_function_privilege('anon','public.eva_finance_contract_fines_manual_collection(uuid)','execute')
  and not has_function_privilege('service_role','public.eva_finance_contract_fines_manual_collection(uuid)','execute'),
  'the finance list is for signed-in staff');
select ok((select bool_and(prosecdef and proconfig=array['search_path=""']) from pg_proc where oid in (
  'public.eva_finance_contract_fine_collection_claim(uuid,text,integer)'::regprocedure,
  'public.eva_finance_contract_fine_collection_finish(uuid,uuid,text,jsonb,text)'::regprocedure,
  'public.eva_finance_contract_fines_manual_collection(uuid)'::regprocedure)),
  'collection RPCs are definers with an empty search_path');
select ok(not (select prosecdef from pg_proc where oid='private.eva_contract_fine_collection_retries_enabled(uuid)'::regprocedure),
  'the flag reader is an invoker');
select is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.contract_fine_collection_retries'),
  false,'automatic retries start off');

-- Fixture: one company, staff with finance read, two cancelled contracts with a fine PIX each.
insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('a0b10000-0000-4000-8000-000000000001','authenticated','authenticated','fine-finance@example.test',now(),now()),
 ('a0b10000-0000-4000-8000-000000000002','authenticated','authenticated','fine-other@example.test',now(),now());
insert into public.profiles(id,name,active) values
 ('a0b10000-0000-4000-8000-000000000001','Synthetic finance',true),
 ('a0b10000-0000-4000-8000-000000000002','Synthetic other',true)
 on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active) values ('a0b20000-0000-4000-8000-000000000001','Fine Test','fine-test',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,permissions,active) values
 ('a0b20000-0000-4000-8000-000000000001','a0b10000-0000-4000-8000-000000000001','admin','{}'::jsonb,true)
 on conflict(empresa_id,user_id) do update set active=true;
insert into private.eva_user_capability_overrides(empresa_id,user_id,capability,effect,scope,reason) values
 ('a0b20000-0000-4000-8000-000000000001','a0b10000-0000-4000-8000-000000000001','finance.management.read','grant','{}'::jsonb,'fine collection pgTAP')
 on conflict(empresa_id,user_id,capability) do update set effect=excluded.effect;
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active';
select set_config('test.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,document,legacy_source,legacy_id) values
 ('a0b30000-0000-4000-8000-000000000001','a0b20000-0000-4000-8000-000000000001','person','Synthetic fine patient','52998224725','fine-fixture','person');
select set_config('request.jwt.claim.role','service_role',true);
insert into public.eva_product_catalog(product_key,name) values('mobimedical','MobiMedical') on conflict do nothing;
insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id,sale_product_id)
 values('a0b40000-0000-4000-8000-000000000001','a0b20000-0000-4000-8000-000000000001','mobimedical','Synthetic','monthly',5990,true,'fine-fixture','plan',current_setting('test.product')::uuid);
select set_config('request.jwt.claim.role','',true);
insert into public.eva_finance_contracts(id,empresa_id,customer_id,offer_id,contract_number,status,gross_amount_cents,legacy_source,legacy_id,commercial_snapshot) values
 ('a0b50000-0000-4000-8000-000000000001','a0b20000-0000-4000-8000-000000000001','a0b30000-0000-4000-8000-000000000001','a0b40000-0000-4000-8000-000000000001','fine-fixture-1','active',5990,'fine-fixture','contract-1','{}'),
 ('a0b50000-0000-4000-8000-000000000002','a0b20000-0000-4000-8000-000000000001','a0b30000-0000-4000-8000-000000000001','a0b40000-0000-4000-8000-000000000001','fine-fixture-2','active',5990,'fine-fixture','contract-2','{}');
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id,external_charge_id) values
 ('a0b60000-0000-4000-8000-000000000001','a0b20000-0000-4000-8000-000000000001','a0b50000-0000-4000-8000-000000000001',2,current_date+5,19767,'pending','eva_contract_fine','fine-1','pay_fine_1'),
 ('a0b60000-0000-4000-8000-000000000002','a0b20000-0000-4000-8000-000000000001','a0b50000-0000-4000-8000-000000000002',2,current_date+5,12579,'pending','eva_contract_fine','fine-2','pay_fine_2');
insert into private.eva_finance_contract_provider_charges(id,empresa_id,contract_id,installment_id,kind,account_ref,external_reference,amount_cents,due_date,
  status,provider_customer_id,provider_payment_id,payment_url) values
 ('a0b70000-0000-4000-8000-000000000001','a0b20000-0000-4000-8000-000000000001','a0b50000-0000-4000-8000-000000000001','a0b60000-0000-4000-8000-000000000001',
  'CONTRACT_FINE','acct-fine','eva-contract-charge:a0b60000-0000-4000-8000-000000000001',19767,current_date+5,'CREATED','cus_fine','pay_fine_1','https://www.asaas.com/i/pay_fine_1'),
 ('a0b70000-0000-4000-8000-000000000002','a0b20000-0000-4000-8000-000000000001','a0b50000-0000-4000-8000-000000000002','a0b60000-0000-4000-8000-000000000002',
  'CONTRACT_FINE','acct-fine','eva-contract-charge:a0b60000-0000-4000-8000-000000000002',12579,current_date+5,'CREATED','cus_fine','pay_fine_2','https://www.asaas.com/i/pay_fine_2');

create function pg_temp.claim() returns jsonb language sql as $$
 select public.eva_finance_contract_fine_collection_claim('a0b20000-0000-4000-8000-000000000001','acct-fine',10); $$;
create function pg_temp.k(p_installment uuid) returns private.eva_finance_contract_fine_collections language sql as $$
 select * from private.eva_finance_contract_fine_collections where installment_id=p_installment; $$;
create function pg_temp.miss(p_installment uuid) returns void language sql as $$
 update private.eva_finance_contract_fine_collections set due_date=current_date-2 where installment_id=p_installment; $$;

-- 1. Only the service role claims.
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a0b10000-0000-4000-8000-000000000001"}',true);
select throws_ok($$select pg_temp.claim()$$,'42501',null,'staff cannot run the collection');
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select throws_ok($$select public.eva_finance_contract_fine_collection_claim('a0b20000-0000-4000-8000-000000000001',' ',10)$$,
  '22023',null,'the account is validated');

-- 2. Every created fine PIX starts round 1; nothing is due yet.
select is(pg_temp.claim()->'reschedules','[]'::jsonb,'nothing to reschedule before the due date');
select ok((pg_temp.k('a0b60000-0000-4000-8000-000000000001')).status='WAITING'
  and (pg_temp.k('a0b60000-0000-4000-8000-000000000001')).round=1
  and (pg_temp.k('a0b60000-0000-4000-8000-000000000002')).status='WAITING','both fines start their first round');

-- 3. Retries off (default): a missed due date goes straight to the finance team.
select pg_temp.miss('a0b60000-0000-4000-8000-000000000002');
select set_config('test.r',pg_temp.claim()::text,true);
select is(current_setting('test.r')::jsonb->>'handedToFinance','1','retries off: the missed fine is handed over');
select is(current_setting('test.r')::jsonb->'reschedules','[]'::jsonb,'retries off: Asaas is never asked');
select is((pg_temp.k('a0b60000-0000-4000-8000-000000000002')).status,'MANUAL','fine 2 is with the finance team');
select is((select status from public.eva_finance_installments where id='a0b60000-0000-4000-8000-000000000002'),'overdue','its installment is overdue');
select is((select status from public.eva_data_quality_issues where issue_code='contract_fine_collection_manual'
  and entity_id=(pg_temp.k('a0b60000-0000-4000-8000-000000000002')).id),'OPEN','a finance issue is opened');
select is(pg_temp.claim()->>'handedToFinance','0','handing over is idempotent');

-- 4. Retries on: three rounds of the same PIX.
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled)
 values('a0b20000-0000-4000-8000-000000000001','eva.contract_fine_collection_retries',true);
select pg_temp.miss('a0b60000-0000-4000-8000-000000000001');
select set_config('test.r',pg_temp.claim()::text,true);
select is(jsonb_array_length(current_setting('test.r')::jsonb->'reschedules'),1,'round 1 missed: one reschedule is leased');
select is(current_setting('test.r')::jsonb#>>'{reschedules,0,providerPaymentId}','pay_fine_1','the same PIX is rescheduled');
select is(current_setting('test.r')::jsonb#>>'{reschedules,0,dueDate}',
  private.eva_br_add_business_days((now() at time zone 'America/Sao_Paulo')::date,5)::text,'the new due date is 5 business days ahead');
select is(current_setting('test.r')::jsonb#>>'{reschedules,0,round}','2','it is the second round');
select set_config('test.task',current_setting('test.r')::jsonb#>>'{reschedules,0,taskId}',true);
select set_config('test.lease',current_setting('test.r')::jsonb#>>'{reschedules,0,leaseId}',true);
select set_config('test.due',current_setting('test.r')::jsonb#>>'{reschedules,0,dueDate}',true);
select throws_ok($$select public.eva_finance_contract_fine_collection_finish(current_setting('test.task')::uuid,gen_random_uuid(),'RETRY')$$,
  '42501','contract_fine_collection_lease_lost','another lease cannot finish');
select throws_ok($$select public.eva_finance_contract_fine_collection_finish(current_setting('test.task')::uuid,current_setting('test.lease')::uuid,'RESCHEDULED',
  jsonb_build_object('paymentId','pay_fine_1','amountCents','100','dueDate',current_setting('test.due'),'status','PENDING'))$$,
  '22023','contract_fine_collection_receipt_invalid','a receipt with another amount is refused');
select is(public.eva_finance_contract_fine_collection_finish(current_setting('test.task')::uuid,current_setting('test.lease')::uuid,'RESCHEDULED',
  jsonb_build_object('paymentId','pay_fine_1','amountCents','19767','dueDate',current_setting('test.due'),'status','OVERDUE'))->>'round',
  '2','the confirmed reschedule starts round 2');
select ok((select due_date::text=current_setting('test.due') and status='pending' from public.eva_finance_installments
  where id='a0b60000-0000-4000-8000-000000000001'),'the portal shows the new due date');
select is((select due_date::text from private.eva_finance_contract_provider_charges where id='a0b70000-0000-4000-8000-000000000001'),
  current_setting('test.due'),'the charge keeps the new due date');

-- Round 2 missed; a lost answer is retried with the same due date.
select pg_temp.miss('a0b60000-0000-4000-8000-000000000001');
select set_config('test.r',pg_temp.claim()::text,true);
select set_config('test.task',current_setting('test.r')::jsonb#>>'{reschedules,0,taskId}',true);
select is(public.eva_finance_contract_fine_collection_finish(current_setting('test.task')::uuid,
  (current_setting('test.r')::jsonb#>>'{reschedules,0,leaseId}')::uuid,'RETRY',null,'unavailable')->>'status','PENDING','a lost answer is retried');
select set_config('test.r',pg_temp.claim()::text,true);
select is(current_setting('test.r')::jsonb#>>'{reschedules,0,round}','3','the retry is still the third round');
select is(public.eva_finance_contract_fine_collection_finish(current_setting('test.task')::uuid,
  (current_setting('test.r')::jsonb#>>'{reschedules,0,leaseId}')::uuid,'RESCHEDULED',
  jsonb_build_object('paymentId','pay_fine_1','amountCents','19767','dueDate',current_setting('test.r')::jsonb#>>'{reschedules,0,dueDate}','status','PENDING'))->>'round',
  '3','round 3 starts');

-- Round 3 missed: the finance team takes over.
select pg_temp.miss('a0b60000-0000-4000-8000-000000000001');
select set_config('test.r',pg_temp.claim()::text,true);
select is(current_setting('test.r')::jsonb->>'handedToFinance','1','after 3 rounds the fine is handed over');
select is(current_setting('test.r')::jsonb->'reschedules','[]'::jsonb,'no fourth round');
select ok((pg_temp.k('a0b60000-0000-4000-8000-000000000001')).status='MANUAL'
  and (pg_temp.k('a0b60000-0000-4000-8000-000000000001')).round=3,'fine 1 is with the finance team after round 3');

-- 5. The finance team sees both; other staff cannot read.
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a0b10000-0000-4000-8000-000000000001"}',true);
set local role authenticated;
select is(jsonb_array_length(public.eva_finance_contract_fines_manual_collection('a0b20000-0000-4000-8000-000000000001')->'items'),2,
  'the finance notice lists both fines');
select is(public.eva_finance_contract_fines_manual_collection('a0b20000-0000-4000-8000-000000000001')->>'totalCents','32346',
  'the notice totals 197,67 + 125,79');
reset role;
select set_config('request.jwt.claims','{"role":"authenticated","sub":"a0b10000-0000-4000-8000-000000000002"}',true);
set local role authenticated;
select throws_ok($$select public.eva_finance_contract_fines_manual_collection('a0b20000-0000-4000-8000-000000000001')$$,
  '42501',null,'staff without finance read is refused');
reset role;

-- 6. Paid by hand: the collection closes and the issue resolves.
update public.eva_finance_installments set status='paid' where id='a0b60000-0000-4000-8000-000000000002';
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select pg_temp.claim();
select is((pg_temp.k('a0b60000-0000-4000-8000-000000000002')).status,'CLOSED','a paid fine closes');
select ok(not exists(select 1 from public.eva_data_quality_issues where issue_code='contract_fine_collection_manual'
  and entity_id=(pg_temp.k('a0b60000-0000-4000-8000-000000000002')).id and status='OPEN'),'its finance issue is resolved');
select throws_ok($$select public.eva_finance_contract_fine_collection_finish(gen_random_uuid(),gen_random_uuid(),'DONE')$$,
  '22023','contract_fine_collection_finish_invalid','unknown outcomes are refused');

select * from finish();
rollback;
