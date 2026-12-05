begin;
create extension if not exists pgtap with schema extensions;
select plan(23);

select has_table('private', 'eva_product_broker_entitlements', 'private entitlement authority exists');
select has_table('private', 'eva_product_broker_provisions', 'private provisioning authority exists');
select has_table('private', 'eva_product_broker_idempotency', 'private idempotency receipt ledger exists');
select has_table('private', 'eva_product_broker_handoffs', 'private single-use handoff ledger exists');

select has_function('private', 'eva_cardapio_broker_entitlement_get', array['uuid'], 'private entitlement helper exists');
select has_function('private', 'eva_cardapio_broker_entitlement_upsert', array['uuid','text','text','text','jsonb'], 'private entitlement writer exists');
select has_function('private', 'eva_cardapio_broker_provision', array['uuid','text'], 'private idempotent provision helper exists');
select has_function('private', 'eva_cardapio_broker_issue_handoff', array['uuid','uuid','text','integer'], 'private handoff issue helper exists');
select has_function('private', 'eva_cardapio_broker_consume_handoff', array['text'], 'private handoff consume helper exists');

select has_function('public', 'eva_product_control_entitlement_get', array['text','uuid'], 'stable broker entitlement RPC exists');
select has_function('public', 'eva_product_control_provision', array['text','uuid','text'], 'stable broker provision RPC exists');
select has_function('public', 'eva_product_control_handoff_issue', array['text','uuid','uuid','text','integer'], 'stable broker handoff issue RPC exists');
select has_function('public', 'eva_product_control_handoff_consume', array['text','text'], 'stable broker handoff consume RPC exists');

select ok((select relrowsecurity from pg_catalog.pg_class where oid = 'private.eva_product_broker_entitlements'::regclass), 'entitlements have RLS enabled');
select ok((select relrowsecurity from pg_catalog.pg_class where oid = 'private.eva_product_broker_provisions'::regclass), 'provisions have RLS enabled');
select ok((select relrowsecurity from pg_catalog.pg_class where oid = 'private.eva_product_broker_idempotency'::regclass), 'idempotency receipts have RLS enabled');
select ok((select relrowsecurity from pg_catalog.pg_class where oid = 'private.eva_product_broker_handoffs'::regclass), 'handoffs have RLS enabled');

select ok(not has_table_privilege('authenticated', 'private.eva_product_broker_entitlements', 'SELECT'), 'browser cannot read private entitlements');
select ok(not has_table_privilege('service_role', 'private.eva_product_broker_handoffs', 'SELECT'), 'service role cannot bypass handoff RPC through direct table read');
select ok(not has_function_privilege('authenticated', 'public.eva_product_control_provision(text,uuid,text)', 'EXECUTE'), 'browser cannot call broker provision RPC');
select ok(not has_function_privilege('anon', 'public.eva_product_control_handoff_consume(text,text)', 'EXECUTE'), 'anonymous caller cannot consume a handoff');

select is((select status from public.eva_products where code='CARDAPIO_DIGITAL'), 'planned', 'Cardapio remains planned by default');
select is((select billing_enabled from public.eva_products where code='CARDAPIO_DIGITAL'), false, 'Cardapio billing remains disabled');

select * from finish();
rollback;
