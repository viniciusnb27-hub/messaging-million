-- Synthetic, rollback-only: a paid cancellation fine never counts for seller
-- commission nor franchise 30% share (20261019200000). No provider call, no production data.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

insert into auth.users(id,aud,role,created_at,updated_at) values
 ('a0c10000-0000-4000-8000-000000000001','authenticated','authenticated',now(),now());
insert into public.profiles(id,name,active) values ('a0c10000-0000-4000-8000-000000000001','Synthetic fine seller',true)
 on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active) values ('a0c20000-0000-4000-8000-000000000001','Fine commission test','fine-commission-test',true);
insert into public.eva_finance_settings(empresa_id,gateway_provider,gateway_mode,tax_rate_bps)
 values ('a0c20000-0000-4000-8000-000000000001','asaas','live',0)
 on conflict(empresa_id) do update set tax_rate_bps=0;
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active';
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,document,legacy_source,legacy_id) values
 ('a0c30000-0000-4000-8000-000000000001','a0c20000-0000-4000-8000-000000000001','company','Synthetic Fine Ltda','11222333000181','fine-fixture','company');
select set_config('request.jwt.claim.role','service_role',true);
insert into public.eva_product_catalog(product_key,name) values('mobimedical','MobiMedical') on conflict do nothing;
insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id,sale_product_id)
 values('a0c40000-0000-4000-8000-000000000001','a0c20000-0000-4000-8000-000000000001','mobimedical','Synthetic monthly','monthly',10000,true,
  'fine-fixture','monthly',(select id from public.eva_products where code='MOBIMEDICAL'));
select set_config('request.jwt.claim.role','',true);
insert into public.eva_finance_contracts(id,empresa_id,customer_id,offer_id,contract_number,status,gross_amount_cents,seller_user_id,legacy_source,legacy_id)
 values('a0c50000-0000-4000-8000-000000000001','a0c20000-0000-4000-8000-000000000001','a0c30000-0000-4000-8000-000000000001',
  'a0c40000-0000-4000-8000-000000000001','fine-fixture-1','active',10000,'a0c10000-0000-4000-8000-000000000001','fine-fixture','contract:1');

-- Two plan receipts, then a fine receipt between them in time order.
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id) values
 ('a0c60000-0000-4000-8000-000000000001','a0c20000-0000-4000-8000-000000000001','a0c50000-0000-4000-8000-000000000001',1,current_date-60,10000,'paid','fine-fixture','plan:1'),
 ('a0c60000-0000-4000-8000-000000000002','a0c20000-0000-4000-8000-000000000001','a0c50000-0000-4000-8000-000000000001',2,current_date-10,27000,'paid','eva_contract_fine','a0c60000-0000-4000-8000-0000000000f1'),
 ('a0c60000-0000-4000-8000-000000000003','a0c20000-0000-4000-8000-000000000001','a0c50000-0000-4000-8000-000000000001',3,current_date-5,10000,'paid','fine-fixture','plan:2');
insert into public.eva_finance_payments(id,empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at) values
 ('a0c70000-0000-4000-8000-000000000001','a0c20000-0000-4000-8000-000000000001','a0c60000-0000-4000-8000-000000000001','asaas','fine-fixture-pay-1','confirmed',10000,now()-interval '60 days'),
 ('a0c70000-0000-4000-8000-000000000002','a0c20000-0000-4000-8000-000000000001','a0c60000-0000-4000-8000-000000000002','asaas','fine-fixture-pay-2','confirmed',27000,now()-interval '10 days'),
 ('a0c70000-0000-4000-8000-000000000003','a0c20000-0000-4000-8000-000000000001','a0c60000-0000-4000-8000-000000000003','asaas','fine-fixture-pay-3','confirmed',10000,now()-interval '5 days');
insert into public.eva_finance_receivables(empresa_id,payment_id,source_contract_id,gross_amount_cents,tax_amount_cents,provider_fee_amount_cents,net_amount_cents,status,available_at) values
 ('a0c20000-0000-4000-8000-000000000001','a0c70000-0000-4000-8000-000000000001','a0c50000-0000-4000-8000-000000000001',10000,0,0,10000,'available',now()-interval '60 days'),
 ('a0c20000-0000-4000-8000-000000000001','a0c70000-0000-4000-8000-000000000002','a0c50000-0000-4000-8000-000000000001',27000,0,0,27000,'available',now()-interval '10 days'),
 ('a0c20000-0000-4000-8000-000000000001','a0c70000-0000-4000-8000-000000000003','a0c50000-0000-4000-8000-000000000001',10000,0,0,10000,'available',now()-interval '5 days');

select ok(private.eva_finance_payment_is_contract_fine('a0c70000-0000-4000-8000-000000000002')
  and not private.eva_finance_payment_is_contract_fine('a0c70000-0000-4000-8000-000000000001'),
  'only the fine installment payment is a contract fine');
select is(private.eva_sales_payment_sequence('a0c50000-0000-4000-8000-000000000001','a0c70000-0000-4000-8000-000000000002'),
  null::integer,'a fine takes no commission settlement slot');
select is(private.eva_sales_payment_sequence('a0c50000-0000-4000-8000-000000000001','a0c70000-0000-4000-8000-000000000003'),
  2,'the plan receipt after the fine is still the second commissionable receipt');
select is(private.eva_sales_accrue_settlement_for_payment('a0c70000-0000-4000-8000-000000000002')->>'accrued','false',
  'accruing a fine payment releases no commission');

-- A contract whose only receipt is a fine has no first sale.
insert into public.eva_finance_contracts(id,empresa_id,customer_id,offer_id,contract_number,status,gross_amount_cents,seller_user_id,legacy_source,legacy_id)
 values('a0c50000-0000-4000-8000-000000000002','a0c20000-0000-4000-8000-000000000001','a0c30000-0000-4000-8000-000000000001',
  'a0c40000-0000-4000-8000-000000000001','fine-fixture-2','active',10000,'a0c10000-0000-4000-8000-000000000001','fine-fixture','contract:2');
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id)
 values('a0c60000-0000-4000-8000-000000000004','a0c20000-0000-4000-8000-000000000001','a0c50000-0000-4000-8000-000000000002',1,current_date-3,33000,'paid','eva_contract_fine','a0c60000-0000-4000-8000-0000000000f2');
insert into public.eva_finance_payments(id,empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at)
 values('a0c70000-0000-4000-8000-000000000004','a0c20000-0000-4000-8000-000000000001','a0c60000-0000-4000-8000-000000000004','asaas','fine-fixture-pay-4','confirmed',33000,now()-interval '3 days');
insert into public.eva_finance_receivables(empresa_id,payment_id,source_contract_id,gross_amount_cents,tax_amount_cents,provider_fee_amount_cents,net_amount_cents,status,available_at)
 values('a0c20000-0000-4000-8000-000000000001','a0c70000-0000-4000-8000-000000000004','a0c50000-0000-4000-8000-000000000002',33000,0,0,33000,'available',now()-interval '3 days');
select is((select count(*)::integer from private.eva_sales_first_available_receivable('a0c50000-0000-4000-8000-000000000002')),0,
  'a fine is never the first sale of a contract');
select is((select payment_id from private.eva_sales_first_available_receivable('a0c50000-0000-4000-8000-000000000001')),
  'a0c70000-0000-4000-8000-000000000001'::uuid,'the first plan receipt is still the first sale');

-- The weekly closure and the reseller seller commission carry the same guard.
select ok(strpos(pg_get_functiondef('private.eva_finance_weekly_commission_snapshot(uuid,uuid,date,date,jsonb)'::regprocedure),
  'and not private.eva_finance_payment_is_contract_fine(r.payment_id);')>0,'the weekly suspended basis skips fines');
select ok(strpos(pg_get_functiondef('private.eva_revenda_seller_commission(uuid,private.eva_business_units,uuid,date)'::regprocedure),
  'r.source_contract_id=c.id and not private.eva_finance_payment_is_contract_fine(r.payment_id)')>0,
  'the reseller seller commission never takes a fine as the first receipt');
select is(private.eva_franchise_accrue_share_for_payment('a0c70000-0000-4000-8000-000000000002'),null::uuid,
  'a fine never accrues a franchise share entry');
select ok(strpos(pg_get_functiondef('private.eva_franchise_accrue_share_for_payment(uuid)'::regprocedure),
  'if private.eva_finance_payment_is_contract_fine(p_payment_id) then return null; end if;')>0,
  'the franchise share accrual refuses fines explicitly');
select ok(strpos(pg_get_functiondef('public.eva_revenda_share_statement(uuid,uuid,date)'::regprocedure),
  'and not private.eva_finance_payment_is_contract_fine(r.payment_id)')>0,
  'the reseller share statement never lists a fine');
select is((select count(*)::integer from private.eva_franchise_share_entries
  where payment_id in ('a0c70000-0000-4000-8000-000000000002','a0c70000-0000-4000-8000-000000000004')),0,
  'no franchise share entry exists for the fines');
select ok(not has_function_privilege('authenticated','private.eva_finance_payment_is_contract_fine(uuid)','execute')
  and not has_function_privilege('service_role','private.eva_finance_payment_is_contract_fine(uuid)','execute'),
  'the fine helper has no API grant');
select is((select count(*)::integer from pg_proc where proname='eva_fine_commission_patch'),0,'the patch helper was dropped');

select * from finish();
rollback;
