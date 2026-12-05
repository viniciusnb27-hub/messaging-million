begin;
create extension if not exists pgtap with schema extensions;
select plan(26);
select has_table('private','aiqfome_base_references','base references are private');
select has_table('private','aiqfome_enrichment_versions','versions are private');
select has_table('private','aiqfome_enrichment_review_queue','reviews are private');
select policies_are('private','aiqfome_base_references',array[]::name[],'no browser policy for base references');
select policies_are('private','aiqfome_enrichment_versions',array[]::name[],'no browser policy for enrichment versions');
select ok(not has_function_privilege('anon','public.eva_aiqfome_base_enrichment_write(text,jsonb)','EXECUTE'),'anon cannot enrich');
select ok(not has_function_privilege('authenticated','public.eva_aiqfome_base_enrichment_write(text,jsonb)','EXECUTE'),'authenticated cannot enrich');
select ok(has_function_privilege('service_role','public.eva_aiqfome_base_enrichment_write(text,jsonb)','EXECUTE'),'service role only writer');
select ok((select relrowsecurity from pg_class where oid='private.aiqfome_base_references'::regclass),'base references enforce RLS');
select ok((select relrowsecurity from pg_class where oid='private.aiqfome_enrichment_versions'::regclass),'versions enforce RLS');
select has_index('private','aiqfome_base_references','aiqfome_base_references_confirmed_source_idx','confirmed source identity is unique');
select col_has_default('private','aiqfome_enrichment_versions','external_effects','version has no external effect');
select ok(not exists(select 1 from pg_constraint where conrelid in ('private.aiqfome_base_references'::regclass,'private.aiqfome_enrichment_versions'::regclass) and confrelid=to_regclass('public.crm_leads')),'no CRM foreign key');
select throws_ok($$insert into private.aiqfome_enrichment_versions(base_reference_id,observation_id,observed_at,attributes,source_hash) values(gen_random_uuid(),gen_random_uuid(),now(),'{}','bad')$$,null,null,'invalid hash/source reference cannot be inserted');
set local request.jwt.claim.role='service_role';
set local request.jwt.claims='{"role":"service_role"}';
select lives_ok($$select public.eva_aiqfome_catalog_write('ingest_observations', '{
  "receipt_id":"11111111-1111-4111-8111-111111111111","cycle_date":"2026-09-06","observations":[{
    "city":{"source_key":"irati-pr","display_name":"Irati fixture","source_url":"https://aiqfome.com/restaurantes/irati-PR"},
    "source_store_id":"123456","display_name":"Fixture","source_url":"https://aiqfome.com/PR/irati/fixture",
    "source_status":"OPEN","observed_at":"2026-09-06T00:00:00Z","html_sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  }]}')$$,'real ingest RPC accepts canonical source');
create temporary table aiqfome_test_payload as select '{"base_key":"fixture","record_ref":"source-original","base_revision":"v1","city_source_key":"irati-pr","source_store_id":"123456","source_url":"https://aiqfome.com/PR/irati/fixture","provenance":{"fixture":true}}'::jsonb as payload;
select is((public.eva_aiqfome_base_enrichment_write('upsert_base_reference',(select payload from aiqfome_test_payload))->>'appended')::integer,1,'real reference RPC appends one version');
select is((public.eva_aiqfome_base_enrichment_write('upsert_base_reference',(select payload from aiqfome_test_payload))->>'appended')::integer,0,'retry truthfully appends zero');
select is(public.eva_aiqfome_base_enrichment_write('upsert_base_reference',(select payload||'{"record_ref":"conflicting"}'::jsonb from aiqfome_test_payload))->>'outcome','REVIEW_REQUIRED','duplicate authoritative source requires review');
select is((select count(*)::integer from private.aiqfome_base_references where base_key='fixture'),1,'conflict does not create another reference');
select lives_ok($$select public.eva_aiqfome_base_enrichment_write('upsert_base_reference',(select payload||'{"base_revision":"v2"}'::jsonb from aiqfome_test_payload))$$,'revision ledger accepts new revision');
select is((select base_revision from private.aiqfome_base_references where base_key='fixture'),'v1','original reference revision is preserved');
select is((select count(*)::integer from private.aiqfome_base_reference_revisions r join private.aiqfome_base_references b on b.id=r.base_reference_id where b.base_key='fixture'),2,'both revisions remain in ledger');
select throws_ok($$update private.aiqfome_base_references set base_revision='tamper' where base_key='fixture'$$,'55000','Aiqfome ledger is immutable','reference update is blocked');
select throws_ok($$delete from private.aiqfome_enrichment_versions$$,'55000','Aiqfome ledger is immutable','version deletion is blocked');
select throws_ok($$select public.eva_aiqfome_base_enrichment_write(null,'{}')$$,'22023','Invalid Aiqfome base enrichment request','null operation fails closed');
select throws_ok($$select public.eva_aiqfome_base_enrichment_write('upsert_base_reference',null)$$,'22023','Invalid Aiqfome base enrichment request','null payload fails closed');
select * from finish();
rollback;
