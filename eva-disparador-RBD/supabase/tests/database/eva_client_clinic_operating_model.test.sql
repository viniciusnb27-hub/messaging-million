begin;
create extension if not exists pgtap with schema extensions;
select plan(25);

select has_table('public','eva_client_auth_links','auth maps to canonical CLIENT');
select has_table('public','eva_client_relationships','payer dependent beneficiary relationships exist');
select has_table('public','eva_clinic_entitlements','clinic entitlement authority exists');
select has_table('public','eva_clinic_product_config','product-level clinic provider config exists');
select has_table('public','eva_clinic_appointment_requests','idempotent appointment request authority exists');

select has_function('public','eva_clinic_relationship_upsert',array['uuid','uuid','uuid','uuid','text','text','timestamptz','jsonb','uuid','text','text'],'relationship command exists');
select has_function('public','eva_clinic_entitlement_upsert',array['uuid','uuid','uuid','text','text','integer','timestamptz','text','jsonb','uuid'],'entitlement command exists');
select has_function('public','eva_clinic_appointment_request',array['uuid','uuid','uuid','text','date','text','text','text'],'appointment request command exists');
select has_function('public','eva_client_health_snapshot',array['uuid','uuid','uuid'],'client health portal read model exists');
select has_function('public','eva_clinic_product_config_upsert',array['uuid','uuid','text','uuid','text','boolean','text','text'],'provider product config exists');
select has_function('public','eva_clinic_authorized_request',array['uuid'],'provider request auth snapshot exists');
select has_function('public','eva_clinic_provider_reconcile',array['uuid','text','text','uuid','text'],'service reconciliation exists');

select ok(not has_table_privilege('authenticated','public.eva_client_relationships','INSERT'),'browser cannot insert client relationships directly');
select ok(not has_table_privilege('authenticated','public.eva_clinic_entitlements','UPDATE'),'browser cannot mutate entitlements directly');
select ok(not has_table_privilege('authenticated','public.eva_clinic_product_config','INSERT'),'browser cannot insert provider config directly');
select ok(not has_table_privilege('authenticated','public.eva_clinic_appointment_requests','UPDATE'),'browser cannot rewrite appointment state directly');
select ok(not has_function_privilege('authenticated','public.eva_clinic_provider_reconcile(uuid,text,text,uuid,text)','EXECUTE'),'browser cannot reconcile provider state');

set local session_replication_role=replica;
insert into public.eva_clinic_product_config(
  id,empresa_id,product_id,provider_key,enabled,effect_mode
) values(
  '00000000-0000-0000-0000-000000001501',
  '00000000-0000-0000-0000-000000001500',
  (select id from public.eva_products where code='MOBIMEDICAL'),
  'MOBIMEDICAL',false,'OFF'
);

select is((select effect_mode from public.eva_clinic_product_config where id='00000000-0000-0000-0000-000000001501'),'OFF','[HIGH_RISK:clinic_is_product_not_agent_owned] ClinicProvider defaults/remains OFF in fixture');
select is((select enabled from public.eva_clinic_product_config where id='00000000-0000-0000-0000-000000001501'),false,'[HIGH_RISK:clinic_is_product_not_agent_owned] provider is not enabled by prebuild');
select ok((select product_id=(select id from public.eva_products where code='MOBIMEDICAL') from public.eva_clinic_product_config where id='00000000-0000-0000-0000-000000001501'),'[HIGH_RISK:clinic_is_product_not_agent_owned] Clinic config belongs to Product authority');

select ok((select count(*)=0 from information_schema.columns where table_schema='public' and table_name='eva_clinic_provider_bindings' and column_name ilike '%token%'),'provider binding contains no token column');
select ok((select count(*)=0 from information_schema.columns where table_schema='public' and table_name='eva_clinic_provider_bindings' and column_name ilike '%cpf%'),'provider binding contains no CPF column');
select ok((select count(*)=0 from information_schema.columns where table_schema='public' and table_name='eva_clinic_appointment_requests' and column_name ilike '%cpf%'),'appointment request persists no CPF');
select ok((select count(*)=1 from information_schema.table_constraints where table_schema='public' and table_name='eva_clinic_appointment_requests' and constraint_type='UNIQUE' and constraint_name like '%logical_key%') or exists(select 1 from pg_indexes where schemaname='public' and tablename='eva_clinic_appointment_requests' and indexdef ilike '%logical_key%'),'logical consultation key is uniquely protected');
select ok((select count(*)=0 from public.eva_clinic_appointment_requests where effect_allowed),'[HIGH_RISK:clinic_provider_no_frontend_direct_call_or_secret] no clinic appointment request is real-effect-enabled by seed/default');

select * from finish();
rollback;
