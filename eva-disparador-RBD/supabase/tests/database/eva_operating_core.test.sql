begin;
create extension if not exists pgtap with schema extensions;
select plan(24);

select has_table('public','eva_products','product registry exists');
select has_table('public','eva_event_ledger','append-only event ledger exists');
select has_table('public','eva_commands','command bus persistence exists');
select has_table('public','eva_reason_codes','reason code registry exists');
select has_table('public','eva_operational_records','operating record plane exists');
select has_table('public','eva_action_items','action center storage exists');
select has_table('public','eva_customer_identity_aliases','customer identity alias registry exists');

select has_function('public','eva_command_submit',array['uuid','text','text','uuid','uuid','jsonb','text','text','boolean'],'command submit RPC exists');
select has_function('public','eva_command_approve',array['uuid','text'],'command approval RPC exists');
select has_function('public','eva_context_snapshot',array['uuid','uuid','uuid'],'context engine snapshot exists');
select has_function('public','eva_customer_360',array['uuid','uuid'],'Customer360 read model exists');
select has_function('public','eva_operating_workspace_snapshot',array['uuid','text','integer'],'operating workspace read model exists');
select has_function('public','eva_product_by_code',array['text'],'product read model exists');

select ok(not has_table_privilege('authenticated','public.eva_event_ledger','INSERT'),'[HIGH_RISK:product_not_tenant_partner_no_tenant_grant] browser cannot insert event ledger directly');
select ok(not has_table_privilege('authenticated','public.eva_commands','INSERT'),'browser cannot insert commands directly');
select ok(not has_table_privilege('authenticated','public.eva_operational_records','UPDATE'),'browser cannot update operating records directly');
select ok(not has_table_privilege('authenticated','public.eva_action_items','DELETE'),'browser cannot delete action items directly');
select ok(not has_function_privilege('authenticated','private.eva_apply_record_command(uuid)','EXECUTE'),'browser cannot call private command writer');
select ok(not has_function_privilege('authenticated','private.eva_emit_event_for_command(uuid,jsonb)','EXECUTE'),'browser cannot emit events directly');

select is((select code from public.eva_products where code='MOBIMEDICAL'),'MOBIMEDICAL','[HIGH_RISK:product_not_tenant_partner_no_tenant_grant] MobiMedical seeded in product registry');
select is((select status from public.eva_products where code='MOBIMEDICAL'),'active','MobiMedical active');
select is((select status from public.eva_products where code='FREEMOBI'),'planned','Freemobi prepared but not commercially activated');
select is((select status from public.eva_products where code='CARDAPIO_DIGITAL'),'planned','Cardapio prepared but not commercially activated');
select is((select external_effect from public.eva_command_catalog where command_type='crm.proposal.upsert'),false,'standard operating command has no external effect');

select * from finish();
rollback;
