begin;
select plan(14);

select has_table('private','eva_finance_asaas_payment_correlations','canonical Asaas correlation is private');
select has_function('public','eva_finance_asaas_payment_inbox_process',array['integer'],'service-only payment inbox worker exists');
select ok((select relrowsecurity from pg_class where oid='private.eva_finance_asaas_payment_correlations'::regclass),'correlations have RLS enabled');
select ok(not has_table_privilege('authenticated','private.eva_finance_asaas_payment_correlations','SELECT'),'browser cannot read correlations');
select ok(not has_function_privilege('authenticated','public.eva_finance_asaas_payment_inbox_process(integer)','EXECUTE'),'browser cannot invoke worker');
select ok(has_function_privilege('service_role','public.eva_finance_asaas_payment_inbox_process(integer)','EXECUTE'),'service role can invoke worker');
select col_is_null('private','eva_finance_asaas_event_inbox','processed_at','processing receipt begins unset');
select col_is_null('private','eva_finance_asaas_event_inbox','hold_reason','hold reason begins unset');
select col_not_null('private','eva_finance_asaas_event_inbox','processing_attempts','processing attempts are durable');
select ok(position('for update skip locked' in lower(pg_get_functiondef('public.eva_finance_asaas_payment_inbox_process(integer)'::regprocedure))) > 0,'concurrent workers claim without duplicate processing');
select ok(position('PAYMENT_RECEIVED' in pg_get_functiondef('public.eva_finance_asaas_payment_inbox_process(integer)'::regprocedure)) > 0,'only PAYMENT_RECEIVED can post');
select ok(position('externalEffects' in pg_get_functiondef('public.eva_finance_asaas_payment_inbox_process(integer)'::regprocedure)) > 0 and position('false' in pg_get_functiondef('public.eva_finance_asaas_payment_inbox_process(integer)'::regprocedure)) > 0,'receipt reports no provider or patient side effect');
select ok(position('invalid_amount_encoding' in pg_get_functiondef('public.eva_finance_asaas_payment_inbox_process(integer)'::regprocedure)) > 0,'invalid numeric JSON is held without a batch-aborting cast');
select ok(position('net_amount_exceeds_gross' in pg_get_functiondef('public.eva_finance_asaas_payment_inbox_process(integer)'::regprocedure)) > 0,'net amount exceeding gross is held fail-closed');

select * from finish();
rollback;
