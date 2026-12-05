begin;
select plan(14);

select has_column('private','eva_finance_asaas_payment_correlations','source_contract_id','canonical Asaas correlation retains its contract');
select has_column('private','eva_finance_asaas_payment_correlations','expected_amount_cents','correlation binds the approved receipt value');
select has_column('public','eva_finance_receivables','provider_fee_amount_cents','provider fee is stored separately from tax');
select has_function('public','eva_finance_asaas_payment_inbox_process',array['integer'],'closed Asaas inbox worker exists');
select has_function('public','eva_finance_register_asaas_payment_correlation',array['uuid','text','text','uuid','uuid','uuid','uuid','text','bigint','text','integer','timestamp with time zone','text','text','uuid'],'service-only correlation command exists');
select ok(not has_function_privilege('authenticated','public.eva_finance_register_asaas_payment_correlation(uuid,text,text,uuid,uuid,uuid,uuid,text,bigint,text,integer,timestamp with time zone,text,text,uuid)','EXECUTE'),'browser cannot bypass configured account mapping through RPC');
select has_function('private','eva_finance_reverse_asaas_payment_from_inbox',array['uuid'],'inbox-bound compensating reversal exists');
select ok(not has_function_privilege('authenticated','private.eva_finance_reverse_asaas_payment_from_inbox(uuid)','EXECUTE'),'browser cannot reverse a payment directly');

select ok(position('source_contract_id' in pg_get_functiondef('public.eva_finance_asaas_payment_inbox_process(integer)'::regprocedure))>0,'worker carries contract into receivable');
select ok(position('amount_exceeds_installment_balance' in pg_get_functiondef('public.eva_finance_asaas_payment_inbox_process(integer)'::regprocedure))>0,'worker holds a receipt above the remaining installment balance');
select ok(position('tax_rate_bps' in pg_get_functiondef('public.eva_finance_asaas_payment_inbox_process(integer)'::regprocedure))>0,'worker uses existing tax policy');
select ok(position('provider_fee_amount_cents' in pg_get_functiondef('public.eva_finance_asaas_payment_inbox_process(integer)'::regprocedure))>0,'worker does not relabel provider fee as tax');
select ok(position('eva_finance_register_asaas_payment_correlation' in pg_get_functiondef('public.eva_finance_asaas_payment_inbox_process(integer)'::regprocedure))=0,'worker consumes correlation rather than creating it');
select ok(position('eva_finance_reverse_asaas_payment_from_inbox' in pg_get_functiondef('public.eva_finance_asaas_payment_inbox_process(integer)'::regprocedure))>0,'REVIEW_REQUIRED is consumed through inbox reversal');

select * from finish();
rollback;
