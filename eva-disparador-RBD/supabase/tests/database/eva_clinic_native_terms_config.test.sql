\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled)
values('MOBIMEDICAL','MobiMedical','active',true,true)
on conflict(code) do update set status=excluded.status,sales_enabled=excluded.sales_enabled,billing_enabled=excluded.billing_enabled;
select set_config('test.joint_product_id',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into auth.users(id,email) values('97000000-0000-4000-8000-000000000001','terms-owner@example.invalid'),('97000000-0000-4000-8000-000000000002','terms-user@example.invalid');
insert into public.profiles(id,active) values('97000000-0000-4000-8000-000000000001',true),('97000000-0000-4000-8000-000000000002',true);
insert into public.user_roles(user_id,role) values('97000000-0000-4000-8000-000000000001','c_level');
insert into private.eva_c_level_owner(singleton,user_id,appointment_reason) values(true,'97000000-0000-4000-8000-000000000001','Synthetic terms test') on conflict(singleton) do update set user_id=excluded.user_id;
insert into public.crm_empresas(id,name,slug) values('97000000-0000-4000-8000-000000000003','Terms fixture','terms-fixture');
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values('97000000-0000-4000-8000-000000000003','97000000-0000-4000-8000-000000000001','admin',true);
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,enabled,effect_mode,metadata)
values('97000000-0000-4000-8000-000000000003',current_setting('test.joint_product_id')::uuid,'MOBIMEDICAL',false,'OFF','{"preserved":"yes"}');
insert into public.eva_reason_codes(code,domain,title,risk_class) values('CLEVEL_DECISION','GOVERNANCE','Synthetic','HIGH') on conflict do nothing;
select set_config('request.jwt.claims','{"role":"authenticated","sub":"97000000-0000-4000-8000-000000000001"}',true);
set local role authenticated;
select is(public.eva_clinic_native_terms_get('97000000-0000-4000-8000-000000000003',current_setting('test.joint_product_id')::uuid)->>'version',null,'no invented default terms');
select is(public.eva_clinic_native_terms_configure('97000000-0000-4000-8000-000000000003',current_setting('test.joint_product_id')::uuid,'v1','https://example.invalid/terms-v1','Approved synthetic test','terms-test-key')->>'externalEffects','false','owner configures approved reference with no effect');
select is(public.eva_clinic_native_terms_get('97000000-0000-4000-8000-000000000003',current_setting('test.joint_product_id')::uuid)->>'version','v1','read reflects saved version');
select lives_ok($$select public.eva_clinic_native_terms_configure('97000000-0000-4000-8000-000000000003',current_setting('test.joint_product_id')::uuid,'v1','https://example.invalid/terms-v1','Approved synthetic test','terms-test-key')$$,'same request replay is safe');
select throws_ok($$select public.eva_clinic_native_terms_configure('97000000-0000-4000-8000-000000000003',current_setting('test.joint_product_id')::uuid,'v2','https://example.invalid/terms-v2','Approved synthetic test','terms-test-key')$$,'22023','clinic_native_terms_idempotency_conflict','divergent replay denied');
select throws_ok($$select public.eva_clinic_native_terms_configure('97000000-0000-4000-8000-000000000003',current_setting('test.joint_product_id')::uuid,'v1','https://example.invalid/other','Approved synthetic test','terms-second-key')$$,'22023','clinic_native_terms_new_version_required','version cannot point at different document');
select throws_ok($$select public.eva_clinic_native_terms_configure('97000000-0000-4000-8000-000000000003',current_setting('test.joint_product_id')::uuid,'v2','https://user:pass@example.invalid/terms','Approved synthetic test','terms-bad-url')$$,'22023','clinic_native_terms_invalid','credential URL denied');
reset role;
select is((select count(*)::integer from public.eva_commands where empresa_id='97000000-0000-4000-8000-000000000003' and command_type='clinic.native_terms.configure'),1,'one canonical command after replay');
select is((select count(*)::integer from public.eva_event_ledger where empresa_id='97000000-0000-4000-8000-000000000003' and event_type='clinic.native_terms.configured'),1,'one linked audit event');
select ok((select not enabled and effect_mode='OFF' and metadata->>'preserved'='yes' from public.eva_clinic_product_config where empresa_id='97000000-0000-4000-8000-000000000003'),'provider gates and unrelated metadata preserved');
select set_config('request.jwt.claims','{"role":"authenticated","sub":"97000000-0000-4000-8000-000000000002"}',true);
set local role authenticated;
select throws_ok($$select public.eva_clinic_native_terms_get('97000000-0000-4000-8000-000000000003',current_setting('test.joint_product_id')::uuid)$$,'42501','clinic_native_terms_owner_required','ordinary user denied');
select throws_ok($$select public.eva_clinic_native_terms_configure('97000000-0000-4000-8000-000000000003',current_setting('test.joint_product_id')::uuid,'v2','https://example.invalid/terms-v2','Approved synthetic test','terms-user-key')$$,'42501','clinic_native_terms_owner_required','ordinary user cannot mutate terms');
reset role;
select ok(not has_function_privilege('anon','public.eva_clinic_native_terms_get(uuid,uuid)','execute'),'anonymous denied');
select ok(not has_function_privilege('service_role','public.eva_clinic_native_terms_configure(uuid,uuid,text,text,text,text)','execute'),'service is not owner approval');
select * from finish();
rollback;
