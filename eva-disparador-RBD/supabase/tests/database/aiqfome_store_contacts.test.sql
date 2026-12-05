begin;
create extension if not exists pgtap with schema extensions;
select plan(9);

select ok(to_regclass('private.aiqfome_catalog_store_contacts') is not null, 'contacts table exists');
select policies_are('private', 'aiqfome_catalog_store_contacts', array[]::name[], 'contacts have no browser policies');
select ok((select relrowsecurity from pg_class where oid = 'private.aiqfome_catalog_store_contacts'::regclass), 'contacts enforce RLS');
select ok(not has_table_privilege('anon', 'private.aiqfome_catalog_store_contacts', 'SELECT,INSERT,UPDATE,DELETE'), 'anon cannot access contacts');
select ok(not has_table_privilege('authenticated', 'private.aiqfome_catalog_store_contacts', 'SELECT,INSERT,UPDATE,DELETE'), 'authenticated cannot access contacts');
select ok(not has_function_privilege('anon', 'public.eva_aiqfome_catalog_contacts_write(jsonb)', 'EXECUTE'), 'anon cannot write contacts');
select ok(not has_function_privilege('authenticated', 'public.eva_aiqfome_catalog_contacts_write(jsonb)', 'EXECUTE'), 'authenticated cannot write contacts');
select ok(has_function_privilege('service_role', 'public.eva_aiqfome_catalog_contacts_write(jsonb)', 'EXECUTE'), 'service_role can write contacts');
select col_has_default('private', 'aiqfome_catalog_store_contacts', 'external_effects', 'contacts default to no external effects');

select * from finish();
rollback;
