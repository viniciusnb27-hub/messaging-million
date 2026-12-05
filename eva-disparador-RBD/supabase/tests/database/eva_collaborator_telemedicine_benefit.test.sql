-- Synthetic database contract only: no patient, provider, or production data.
-- Collaborator telemedicine benefit (20261019210000): one C-Level click links a
-- collaborator's staff identity to their own MobiMedical lead and makes it
-- PAGANTE (LSX 203) while they are an active collaborator, with no contract,
-- charge, receivable, commission or franchise share.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

select ok(not has_table_privilege('authenticated','private.eva_collaborator_benefits','select')
  and not has_table_privilege('service_role','private.eva_collaborator_benefits','insert'),'the benefit table has no API access');
select ok((select relrowsecurity from pg_class where oid='private.eva_collaborator_benefits'::regclass),'the benefit table keeps RLS');
select ok((select bool_and(has_function_privilege('authenticated',p.oid,'execute') and not has_function_privilege('anon',p.oid,'execute')
    and not has_function_privilege('service_role',p.oid,'execute') and p.prosecdef and p.proconfig=array['search_path=""'])
  from pg_proc p where p.oid in ('public.eva_collaborator_benefit_overview(uuid)'::regprocedure,
    'public.eva_collaborator_benefit_grant(uuid,uuid,text,text)'::regprocedure,
    'public.eva_collaborator_benefit_grant_all(uuid,text)'::regprocedure,
    'public.eva_collaborator_benefit_revoke(uuid,uuid,text)'::regprocedure)),
  'C-Level RPCs are signed-in definers with an empty search_path');
select is((select count(*)::integer from pg_proc where proname='eva_collaborator_benefit_patch'),0,'the patch helper is removed');

-- Owner (C-Level), a staff collaborator with CPF and no phone (like the
-- C-Level of 2026-10-17), a staff collaborator without CPF.
insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('c1b10000-0000-4000-8000-000000000001','authenticated','authenticated','owner.benefit@example.invalid',now(),now()),
 ('c1b10000-0000-4000-8000-000000000002','authenticated','authenticated','staff.benefit@example.invalid',now(),now()),
 ('c1b10000-0000-4000-8000-000000000003','authenticated','authenticated','nocpf.benefit@example.invalid',now(),now());
insert into public.profiles(id,name,active) values
 ('c1b10000-0000-4000-8000-000000000001','Synthetic owner',true),
 ('c1b10000-0000-4000-8000-000000000002','Synthetic staff',true),
 ('c1b10000-0000-4000-8000-000000000003','Synthetic seller',true) on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values
 ('c1b10000-0000-4000-8000-000000000001','c_level'),('c1b10000-0000-4000-8000-000000000002','c_level'),
 ('c1b10000-0000-4000-8000-000000000003','seller') on conflict do nothing;
insert into private.eva_c_level_owner(singleton,user_id,appointed_by,appointment_reason)
 values(true,'c1b10000-0000-4000-8000-000000000001','c1b10000-0000-4000-8000-000000000001','Synthetic benefit certification; rollback')
 on conflict(singleton) do update set user_id=excluded.user_id,appointed_by=excluded.appointed_by,appointment_reason=excluded.appointment_reason;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source) values
 ('c1b10000-0000-4000-8000-000000000001','Synthetic owner','owner.benefit@example.invalid',null,null,'c_level','active','supabase'),
 ('c1b10000-0000-4000-8000-000000000002','Synthetic staff','staff.benefit@example.invalid',null,'52998224725','c_level','active','supabase'),
 ('c1b10000-0000-4000-8000-000000000003','Synthetic seller','nocpf.benefit@example.invalid','5511999002003',null,'seller','active','supabase');
insert into public.crm_empresas(id,name,slug,active) values ('c1b20000-0000-4000-8000-000000000001','Benefit Test','benefit-test',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
 ('c1b20000-0000-4000-8000-000000000001','c1b10000-0000-4000-8000-000000000001','admin',true),
 ('c1b20000-0000-4000-8000-000000000001','c1b10000-0000-4000-8000-000000000002','admin',true),
 ('c1b20000-0000-4000-8000-000000000001','c1b10000-0000-4000-8000-000000000003','admin',true);
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active',sales_enabled=true,billing_enabled=true;
select set_config('test.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.agents(id,user_id,empresa_id,name,type,status)
 values ('c1b30000-0000-4000-8000-000000000001','c1b10000-0000-4000-8000-000000000001','c1b20000-0000-4000-8000-000000000001','Synthetic clinic agent','receptive','active');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
 values ('c1b20000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'MOBIMEDICAL','c1b30000-0000-4000-8000-000000000001','https://clinic.invalid',true,'ACTIVE','{}');
insert into public.pipelines(id,name,owner_id,empresa_id) values ('c1b40000-0000-4000-8000-000000000001','Synthetic Benefit','c1b10000-0000-4000-8000-000000000001','c1b20000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values ('c1b50000-0000-4000-8000-000000000001','c1b40000-0000-4000-8000-000000000001','Synthetic','c1b20000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('c1b60000-0000-4000-8000-000000000001','c1b20000-0000-4000-8000-000000000001','c1b40000-0000-4000-8000-000000000001','c1b50000-0000-4000-8000-000000000001','Synthetic staff','5511999002002');

-- Catalog binds LSX Individual 203 (as in the post-paid lives test).
insert into public.eva_finance_tenant_legal_identities(empresa_id,cnpj,legal_name,verified_at,verified_by)
 values('c1b20000-0000-4000-8000-000000000001','00000000000191','Synthetic seller',now(),'c1b10000-0000-4000-8000-000000000001');
insert into public.eva_finance_settings(empresa_id,gateway_provider,gateway_mode,tax_rate_bps)
 values('c1b20000-0000-4000-8000-000000000001','asaas','live',0)
 on conflict(empresa_id) do update set gateway_provider='asaas',gateway_mode='live',tax_rate_bps=0;
insert into public.eva_product_catalog(product_key,name) values('mobimedical','MobiMedical') on conflict do nothing;
insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id) values
 ('c1b70000-0000-4000-8000-000000000001','c1b20000-0000-4000-8000-000000000001','mobimedical','Individual','monthly',3990,true,'benefit-fixture','pa_individual');
select set_config('request.jwt.claim.role','service_role',true);
select is(public.eva_finance_approve_patient_plan_offer('c1b20000-0000-4000-8000-000000000001','c1b10000-0000-4000-8000-000000000001',
  'c1b70000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'INDIVIDUAL','synthetic laboratory','benefit-individual',
  now()-interval '1 day',now()+interval '1 year','benefit-approval-1','Synthetic approval; no provider effects')->>'totalLives','1','Individual offer approved');
select ok(private.eva_finance_postpaid_provider_plan_bound('c1b20000-0000-4000-8000-000000000001',current_setting('test.product')::uuid),
  'the tenant catalog binds LSX 203');
select set_config('request.jwt.claim.role','',true);

create function pg_temp.state() returns jsonb language sql as $$
  select private.eva_patient_plan_financial_state('c1b20000-0000-4000-8000-000000000001',
    (select id from public.eva_products where code='MOBIMEDICAL'),'c1b60000-0000-4000-8000-000000000001') $$;

-- Only the C-Level reaches the benefit.
select set_config('request.jwt.claims','{"role":"authenticated","sub":"c1b10000-0000-4000-8000-000000000003"}',true);
set local role authenticated;
select throws_ok($$select public.eva_collaborator_benefit_overview('c1b20000-0000-4000-8000-000000000001')$$,'42501',null,
  'a seller cannot read or grant the benefit');
reset role;

select set_config('request.jwt.claims','{"role":"authenticated","sub":"c1b10000-0000-4000-8000-000000000001"}',true);
set local role authenticated;
select is((select x->'blockers' from jsonb_array_elements(public.eva_collaborator_benefit_overview('c1b20000-0000-4000-8000-000000000001')->'collaborators') x
  where x->>'userId'='c1b10000-0000-4000-8000-000000000002'),'["PHONE_MISSING"]'::jsonb,'the overview says the staff identity needs a phone');
select is((select x->>'status' from jsonb_array_elements(public.eva_collaborator_benefit_overview('c1b20000-0000-4000-8000-000000000001')->'collaborators') x
  where x->>'userId'='c1b10000-0000-4000-8000-000000000003'),'NOT_GRANTED','the seller is listed as a collaborator');
select throws_ok($$select public.eva_collaborator_benefit_grant('c1b20000-0000-4000-8000-000000000001','c1b10000-0000-4000-8000-000000000002','x')$$,
  '22023','collaborator_benefit_reason_required','a reason is required');
select is(public.eva_collaborator_benefit_grant('c1b20000-0000-4000-8000-000000000001','c1b10000-0000-4000-8000-000000000002',
  'Cortesia — equipe interna de teste')->>'status','BLOCKED','without a phone nothing is granted');
-- 20261117400100: p_phone never stands in for a missing identity phone (the portal needs it) and is not written.
select is(public.eva_collaborator_benefit_grant('c1b20000-0000-4000-8000-000000000001','c1b10000-0000-4000-8000-000000000002',
  'Cortesia — equipe interna de teste','(11) 99900-2002')->'blockers','["PHONE_MISSING"]'::jsonb,
  'a typed mobile does not replace the identity phone');
reset role;
select ok((select phone is null from public.eva_identity_profiles where user_id='c1b10000-0000-4000-8000-000000000002'),
  'the staff identity phone is not written from p_phone');
-- The collaborator saves their own mobile on their account.
update public.eva_identity_profiles set phone='5511999002002' where user_id='c1b10000-0000-4000-8000-000000000002';
set local role authenticated;
select is(public.eva_collaborator_benefit_grant('c1b20000-0000-4000-8000-000000000001','c1b10000-0000-4000-8000-000000000002',
  'Cortesia — equipe interna de teste','(11) 99900-2002')->>'status','GRANTED','one click grants once the identity has the mobile');
select is(public.eva_collaborator_benefit_grant('c1b20000-0000-4000-8000-000000000001','c1b10000-0000-4000-8000-000000000002',
  'Cortesia — equipe interna de teste')->>'replayed','true','granting again is a replay');
create temp table grant_all as select public.eva_collaborator_benefit_grant_all('c1b20000-0000-4000-8000-000000000001','Cortesia para toda a equipe') as value;
select is((select x->'blockers' from jsonb_array_elements((select value->'results' from grant_all)) x
  where x->>'userId'='c1b10000-0000-4000-8000-000000000003'),'["CPF_MISSING", "LEAD_MISSING"]'::jsonb,
  'grant-all reports why a collaborator without CPF or lead is blocked');
reset role;

select is((select status from public.eva_client_auth_links where user_id='c1b10000-0000-4000-8000-000000000002'
  and client_id='c1b60000-0000-4000-8000-000000000001'),'ACTIVE','the staff identity is linked to their own lead');
select is(pg_temp.state()->>'financialStatus','PAGANTE','the collaborator lead is PAGANTE');
select is(pg_temp.state()->>'providerPlanId','203','as an LSX Individual');
select is(pg_temp.state()->>'billingMode','COURTESY','paid by EVA');
select is(pg_temp.state()->>'planLabel','Cortesia — equipe interna','shown as Cortesia — equipe interna');
select is((select count(*)::integer from private.eva_clinic_received_pa_entitlement_ids('c1b20000-0000-4000-8000-000000000001',
  current_setting('test.product')::uuid,'c1b60000-0000-4000-8000-000000000001')),1,'the PA entitlement is evidence while PAGANTE');
select is((select count(*)::integer from public.eva_finance_contracts where empresa_id='c1b20000-0000-4000-8000-000000000001')
  +(select count(*)::integer from public.eva_finance_installments where empresa_id='c1b20000-0000-4000-8000-000000000001')
  +(select count(*)::integer from public.eva_finance_receivables where empresa_id='c1b20000-0000-4000-8000-000000000001'),0,
  'no contract, charge or receivable: no revenue, commission or franchise share');
select is((select count(*)::integer from public.eva_commands where command_type='patient.collaborator_benefit.change'
  and aggregate_id='c1b10000-0000-4000-8000-000000000002'),1,'the grant is one audited command');

-- Leaving the team takes the benefit away live; returning restores it.
update public.crm_empresa_members set active=false where user_id='c1b10000-0000-4000-8000-000000000002';
select is(pg_temp.state()->>'benefitReason','COLLABORATOR_INACTIVE','a collaborator who left is CANCELADO');
select is((select count(*)::integer from private.eva_clinic_received_pa_entitlement_ids('c1b20000-0000-4000-8000-000000000001',
  current_setting('test.product')::uuid,'c1b60000-0000-4000-8000-000000000001')),0,'and has no PA evidence');
update public.crm_empresa_members set active=true where user_id='c1b10000-0000-4000-8000-000000000002';
select is(pg_temp.state()->>'financialStatus','PAGANTE','an active collaborator again is PAGANTE');

-- Explicit revocation.
select set_config('request.jwt.claims','{"role":"authenticated","sub":"c1b10000-0000-4000-8000-000000000001"}',true);
set local role authenticated;
select is(public.eva_collaborator_benefit_revoke('c1b20000-0000-4000-8000-000000000001',
  (select x->>'benefitId' from jsonb_array_elements(public.eva_collaborator_benefit_overview('c1b20000-0000-4000-8000-000000000001')->'collaborators') x
    where x->>'userId'='c1b10000-0000-4000-8000-000000000002')::uuid,'Saiu da empresa no teste')->>'status','REVOKED','the C-Level revokes');
reset role;
select is(pg_temp.state()->>'benefitReason','BENEFIT_REVOKED','a revoked benefit is CANCELADO');
select is((select status from public.eva_clinic_entitlements where source_ref like 'collaborator-benefit:%'
  and client_id='c1b60000-0000-4000-8000-000000000001'),'EXPIRED','its PA entitlement expires');
select throws_ok($$update private.eva_collaborator_benefits set revoked_at=null$$,'42501',null,'a revoked benefit cannot be reopened');

select * from finish();
rollback;
