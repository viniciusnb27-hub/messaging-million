begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(19);

select extensions.has_table('private','eva_finance_accepted_sale_checkout_intents','checkout intents are private');
select extensions.ok((select relrowsecurity from pg_class where oid='private.eva_finance_accepted_sale_checkout_intents'::regclass),'checkout intents have RLS');
select extensions.ok(not has_table_privilege('authenticated','private.eva_finance_accepted_sale_checkout_intents','SELECT'),'browser cannot read checkout intent PII');
select extensions.has_function('public','eva_finance_accepted_sale_checkout_claim',array['uuid','uuid','uuid','uuid','text','boolean','text'],'claim RPC exists');
select extensions.has_function('public','eva_finance_accepted_sale_checkout_finish',array['uuid','uuid','uuid','text','text','text','text','bigint','text','text','text'],'receipt finish RPC exists');
select extensions.has_function('public','eva_finance_accepted_sale_checkout_unknown',array['uuid','uuid','text'],'UNKNOWN receipt RPC exists');
select extensions.has_function('public','eva_finance_accepted_sale_checkout_failed_before_dispatch',array['uuid','uuid','text'],'pre-dispatch failure RPC exists');
select extensions.has_function('public','eva_finance_accepted_sale_checkout_context',array['uuid','uuid','uuid'],'protected context RPC exists');
select extensions.has_function('public','eva_finance_accepted_sale_checkout_find',array['uuid','uuid','uuid','uuid'],'contract/installment lookup RPC exists');
select extensions.ok(not has_function_privilege('authenticated','public.eva_finance_accepted_sale_checkout_claim(uuid,uuid,uuid,uuid,text,boolean,text)','EXECUTE'),'browser cannot claim checkout directly');
select extensions.ok(has_function_privilege('service_role','public.eva_finance_accepted_sale_checkout_claim(uuid,uuid,uuid,uuid,text,boolean,text)','EXECUTE'),'edge service transport can claim checkout');
select extensions.ok(not has_function_privilege('authenticated','public.eva_finance_accepted_sale_checkout_failed_before_dispatch(uuid,uuid,text)','EXECUTE'),'browser cannot mark a dispatch failure retryable');
select extensions.ok(has_function_privilege('service_role','public.eva_finance_accepted_sale_checkout_failed_before_dispatch(uuid,uuid,text)','EXECUTE'),'edge service transport can mark only pre-dispatch failure retryable');
select extensions.ok(position('billing_enabled' in pg_get_functiondef('public.eva_finance_accepted_sale_checkout_claim(uuid,uuid,uuid,uuid,text,boolean,text)'::regprocedure))>0,'claim fail-closes when billing is disabled');
select extensions.ok(position('p_acknowledge_external_effect is not true' in pg_get_functiondef('public.eva_finance_accepted_sale_checkout_claim(uuid,uuid,uuid,uuid,text,boolean,text)'::regprocedure))>0,'claim requires explicit acknowledgement');
select extensions.ok(position('sale_actor_allowed(p_empresa_id,v_actor,true)' in pg_get_functiondef('public.eva_finance_accepted_sale_checkout_claim(uuid,uuid,uuid,uuid,text,boolean,text)'::regprocedure))>0,'claim requires named active owner');
select extensions.ok(position('provider_outcome_unknown' in pg_get_functiondef('public.eva_finance_accepted_sale_checkout_claim(uuid,uuid,uuid,uuid,text,boolean,text)'::regprocedure))>0,'stale dispatch is held UNKNOWN');
select extensions.ok(position('external_charge_id' in pg_get_functiondef('public.eva_finance_accepted_sale_checkout_finish(uuid,uuid,uuid,text,text,text,text,bigint,text,text,text)'::regprocedure))>0 and position('eva_finance_register_asaas_payment_correlation' in pg_get_functiondef('public.eva_finance_accepted_sale_checkout_finish(uuid,uuid,uuid,text,text,text,text,bigint,text,text,text)'::regprocedure))>0,'receipt atomically binds charge before canonical correlation');
select extensions.ok(position('sale_checkout_receipt_conflict' in pg_get_functiondef('public.eva_finance_accepted_sale_checkout_finish(uuid,uuid,uuid,text,text,text,text,bigint,text,text,text)'::regprocedure))>0,'divergent replay receipt is denied');

select * from extensions.finish();
rollback;
