-- Read-only activation facts use existing approval commands and guards.
-- Fixtures and approval receipts are synthetic and rolled back in full.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();
select set_config('request.jwt.claim.role','service_role',true);
select extensions.ok(has_function_privilege('service_role','public.eva_mobimedical_finance_activation_preflight(uuid,uuid,text)','EXECUTE'),'service may request database preflight');
select extensions.ok(not has_function_privilege('authenticated','public.eva_mobimedical_finance_activation_preflight(uuid,uuid,text)','EXECUTE'),'browser cannot read legal preflight');
select extensions.ok(not has_function_privilege('anon','public.eva_mobimedical_finance_activation_preflight(uuid,uuid,text)','EXECUTE'),'anonymous cannot read legal preflight');
select extensions.is((select provolatile::text from pg_proc where oid='public.eva_mobimedical_finance_activation_preflight(uuid,uuid,text)'::regprocedure),'s','preflight is a stable read-only function');

insert into auth.users(id,email) values('d0100000-0000-4000-8000-000000000001','finance-preflight-owner@example.invalid');
insert into public.profiles(id,active) values('d0100000-0000-4000-8000-000000000001',true) on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values('d0100000-0000-4000-8000-000000000001','c_level') on conflict do nothing;
insert into private.eva_c_level_owner(singleton,user_id,appointed_by,appointment_reason)
 values(true,'d0100000-0000-4000-8000-000000000001','d0100000-0000-4000-8000-000000000001','Synthetic preflight rollback fixture')
 on conflict(singleton) do update set user_id=excluded.user_id,appointed_by=excluded.appointed_by,appointment_reason=excluded.appointment_reason;
insert into public.crm_empresas(id,name,slug,active)
 values('8669ed16-61bf-41e1-a95a-35d27ea2972e','Synthetic activation preflight','synthetic-activation-preflight',true)
 on conflict(id) do update set active=true;
-- Isolate the exact production routing UUID even when a local seed uses a
-- random UUID for MOBIMEDICAL. No historical row is deleted; rollback restores.
update public.eva_products set code='PREFLIGHT_ORIGINAL_MOBI' where code='MOBIMEDICAL' and id<>'60b8234a-cc43-4976-81ed-2919b3fde541';
insert into public.eva_products(id,code,name,status,sales_enabled,billing_enabled)
 values('60b8234a-cc43-4976-81ed-2919b3fde541','MOBIMEDICAL','Synthetic MobiMedical','active',true,false)
 on conflict(id) do update set code='MOBIMEDICAL',status='active',sales_enabled=true,billing_enabled=false;
insert into public.eva_finance_settings(empresa_id,gateway_provider,gateway_mode,tax_rate_bps)
 values('8669ed16-61bf-41e1-a95a-35d27ea2972e','asaas','live',0)
 on conflict(empresa_id) do update set gateway_provider='asaas',gateway_mode='live',tax_rate_bps=0;
insert into public.eva_finance_tenant_legal_identities(empresa_id,cnpj,legal_name,verified_at,verified_by)
 values('8669ed16-61bf-41e1-a95a-35d27ea2972e','00000000000191','Synthetic legal company',now(),'d0100000-0000-4000-8000-000000000001')
 on conflict(empresa_id) do update set cnpj=excluded.cnpj,legal_name=excluded.legal_name,verified_at=excluded.verified_at,verified_by=excluded.verified_by;
insert into public.eva_product_catalog(product_key,name) values('mobimedical','MobiMedical') on conflict do nothing;
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'd0100000-0000-4000-8000-000000000001', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status)
 values('d0300000-0000-4000-8000-000000000001','d0100000-0000-4000-8000-000000000001','8669ed16-61bf-41e1-a95a-35d27ea2972e','Synthetic clinical scope','receptive','active');
update public.eva_clinic_product_config set enabled=false where enabled and effect_mode='ACTIVE';
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,enabled,effect_mode,default_agent_id,base_url)
 values('8669ed16-61bf-41e1-a95a-35d27ea2972e','60b8234a-cc43-4976-81ed-2919b3fde541','MOBIMEDICAL',true,'ACTIVE','d0300000-0000-4000-8000-000000000001','https://clinic.invalid')
 on conflict(empresa_id,product_id,provider_key) do update set enabled=true,effect_mode='ACTIVE',default_agent_id=excluded.default_agent_id,base_url=excluded.base_url;
create function pg_temp.preflight() returns jsonb language sql as $$
 select public.eva_mobimedical_finance_activation_preflight('8669ed16-61bf-41e1-a95a-35d27ea2972e','60b8234a-cc43-4976-81ed-2919b3fde541','synthetic-account'); $$;
select extensions.is(pg_temp.preflight()->>'databaseReady','false','unapproved catalog is not database-ready');
select extensions.ok(pg_temp.preflight()->'blockers' ? 'billing_acknowledgement_unverified','billing flag is not an owner acknowledgement');

do $$declare plan record; begin
 for plan in select * from (values ('INDIVIDUAL',3990,'pa_individual'),('DUAL',5990,'pa_duplo'),('FAMILY',8990,'pa_familiar')) as p(code,amount,legacy) loop
  insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id,sale_product_id)
  values(md5('preflight-offer:'||plan.code)::uuid,'8669ed16-61bf-41e1-a95a-35d27ea2972e','mobimedical','Synthetic '||plan.code,
   'monthly',plan.amount,true,'eva_mobimedical_plan_control',plan.legacy,'60b8234a-cc43-4976-81ed-2919b3fde541');
  perform public.eva_finance_approve_patient_plan_offer('8669ed16-61bf-41e1-a95a-35d27ea2972e','d0100000-0000-4000-8000-000000000001',
   md5('preflight-offer:'||plan.code)::uuid,'60b8234a-cc43-4976-81ed-2919b3fde541',plan.code,'Synthetic preflight','preflight-v1',
   now()-interval '1 day',now()+interval '1 month','preflight-approval:'||plan.code,'Synthetic approval in rollback fixture');
 end loop;
end; $$;
select set_config('test.preflight.billing',public.eva_mobimedical_billing_set('8669ed16-61bf-41e1-a95a-35d27ea2972e',
 'd0100000-0000-4000-8000-000000000001',true,true,'preflight-billing-ack','Synthetic billing in rollback fixture')::text,true);
select set_config('test.preflight.commands',(select count(*)::text from public.eva_commands),true);
select set_config('test.preflight.events',(select count(*)::text from public.eva_event_ledger),true);
select set_config('test.preflight.result',pg_temp.preflight()::text,true);
select extensions.is(current_setting('test.preflight.result')::jsonb->>'databaseReady','true','approved catalog, current billing receipt and clinic config pass database-only gates');
select extensions.is(current_setting('test.preflight.result')::jsonb->'blockers','[]'::jsonb,'complete database fixture has no database blockers');
select extensions.is(current_setting('test.preflight.result')::jsonb->>'providerAccountVerified','false','database-ready never fabricates Asaas account verification');
select extensions.is(current_setting('test.preflight.result')::jsonb->>'requiredExternally','true','live provider identity remains an explicit external prerequisite');
select extensions.is(current_setting('test.preflight.result')::jsonb->>'externalEffects','false','preflight does not invoke a provider');
select extensions.is(current_setting('test.preflight.result')::jsonb->>'billingAcknowledgementCommandId',
 current_setting('test.preflight.billing')::jsonb->>'commandId','preflight cites the canonical C-Level billing command');
select extensions.is(jsonb_array_length(current_setting('test.preflight.result')::jsonb->'catalog'),3,'all three approved catalog bindings are returned');
select extensions.is((select string_agg((value->>'amountCents'),',' order by (value->>'amountCents')::integer)
 from jsonb_array_elements(current_setting('test.preflight.result')::jsonb->'catalog')),'3990,5990,8990','current catalog prices are verified exactly');
select extensions.is(current_setting('test.preflight.result')::jsonb->>'cnpj','00000000000191','server receives canonical CNPJ for independent provider comparison');
select extensions.is(current_setting('test.preflight.result')::jsonb->>'legalIdentityHash',
 (select encode(extensions.digest(to_jsonb(l)::text,'sha256'),'hex') from public.eva_finance_tenant_legal_identities l where empresa_id='8669ed16-61bf-41e1-a95a-35d27ea2972e'),'legal hash reuses the approval authority');
select extensions.is(current_setting('test.preflight.result')::jsonb->>'clinicConfigHash',
 private.eva_clinic_trial_config_hash('8669ed16-61bf-41e1-a95a-35d27ea2972e','60b8234a-cc43-4976-81ed-2919b3fde541'),'clinical fingerprint reuses existing queue context authority');
select extensions.is(current_setting('test.preflight.result')::jsonb->>'scopedWorkerReady','true','preflight verifies private scoped worker boundary');
select extensions.is(current_setting('test.preflight.result')::jsonb->>'clinicProviderBaseUrl','https://clinic.invalid','server receives existing clinical origin for independent allowlist validation');
select extensions.is((select count(*)::text from public.eva_commands),current_setting('test.preflight.commands'),'preflight does not create or forge commands');
select extensions.is((select count(*)::text from public.eva_event_ledger),current_setting('test.preflight.events'),'preflight does not create or forge events');

savepoint drift;
update public.eva_finance_offers set amount_cents=9990 where id=md5('preflight-offer:FAMILY')::uuid;
select extensions.ok(pg_temp.preflight()->'blockers' ? 'catalog_family_unverified','price drift invalidates existing approved catalog guard');
rollback to drift;
update public.profiles set active=false where id='d0100000-0000-4000-8000-000000000001';
select extensions.ok(pg_temp.preflight()->'blockers' ? 'billing_acknowledgement_unverified','inactive owner cannot provide current live-billing authority');
rollback to drift;
update public.eva_clinic_product_config set enabled=false where empresa_id='8669ed16-61bf-41e1-a95a-35d27ea2972e' and product_id='60b8234a-cc43-4976-81ed-2919b3fde541';
select extensions.ok(pg_temp.preflight()->'blockers' ? 'clinic_configuration_unverified','disabled clinical configuration is blocked');
rollback to drift;
update public.agents set status='inactive' where id='d0300000-0000-4000-8000-000000000001';
select extensions.ok(pg_temp.preflight()->'blockers' ? 'clinic_configuration_unverified','inactive clinical agent blocks activation facts');
rollback to drift;
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,enabled,effect_mode,default_agent_id,base_url)
 values('8669ed16-61bf-41e1-a95a-35d27ea2972e','60b8234a-cc43-4976-81ed-2919b3fde541','OTHER_SCOPE',true,'ACTIVE','d0300000-0000-4000-8000-000000000001','https://other.invalid');
select extensions.ok(pg_temp.preflight()->'blockers' ? 'clinic_scope_ambiguous','global clinical effects cannot enable another active provider scope');
rollback to drift;
update public.eva_finance_tenant_legal_identities set verified_at=null where empresa_id='8669ed16-61bf-41e1-a95a-35d27ea2972e';
select extensions.ok(pg_temp.preflight()->'blockers' ? 'legal_identity_unverified','unverified legal identity blocks activation facts');
rollback to drift;
select extensions.throws_ok($q$select public.eva_mobimedical_finance_activation_preflight('8669ed16-61bf-41e1-a95a-35d27ea2972e','60b8234a-cc43-4976-81ed-2919b3fde541',null)$q$,
 '42501','finance_activation_scope_denied','preflight requires resolved account identifier');
select extensions.throws_ok($q$select public.eva_mobimedical_finance_activation_preflight('d1000000-0000-4000-8000-000000000002','60b8234a-cc43-4976-81ed-2919b3fde541','synthetic-account')$q$,
 '42501','finance_activation_scope_denied','preflight rejects foreign company');
select set_config('request.jwt.claim.role','authenticated',true);
select extensions.throws_ok($q$select pg_temp.preflight()$q$,'42501','Service role required','non-service runtime is denied independently of grants');
select * from extensions.finish();
rollback;
