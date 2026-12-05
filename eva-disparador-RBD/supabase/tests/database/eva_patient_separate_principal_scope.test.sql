-- Adapter behavioral contract, isolated from the separately tested core state
-- machine. Core classification/scope and its mutation-lock boundary are stubbed
-- inside this rollback; this test does not claim concurrency validation.
-- No network, provider, real identities, activation or production data.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
select ok(not has_function_privilege('authenticated','private.eva_patient_identity_cpf(uuid)','EXECUTE'),'browser cannot call canonical CPF helper');
select ok(not has_function_privilege('anon','private.eva_patient_identity_for_scope(uuid)','EXECUTE'),'anonymous cannot read transient identity projection');
select ok(not has_function_privilege('service_role','private.eva_patient_identity_for_scope(uuid)','EXECUTE'),'service role has no generic identity projection RPC');
select ok(not has_function_privilege('authenticated','private.eva_patient_principal_for_client(uuid,uuid)','EXECUTE'),'browser cannot enumerate principal by CLIENT');
select ok(to_regprocedure('private.eva_patient_scope_patch(regprocedure,text,text,text,text)') is null,'migration patch helper is removed');
create temp table adapter_scope_fixture(status text not null);
insert into adapter_scope_fixture values ('PENDING');
create or replace function private.eva_patient_principal_classified(p_user uuid)
returns boolean language sql stable security definer set search_path='' as $$
 select p_user='a1210000-0000-4000-8000-000000000002'::uuid;
$$;
create or replace function private.eva_patient_principal_scope(p_user uuid,p_empresa uuid default null)
returns table(canonical_identity_user_id uuid,empresa_id uuid,client_id uuid,product_id uuid,cpf_digits text)
language sql stable security definer set search_path='' as $$
 select 'a1210000-0000-4000-8000-000000000001'::uuid,
 'a1220000-0000-4000-8000-000000000001'::uuid,
 'a1270000-0000-4000-8000-000000000001'::uuid,p.id,'52998224725'::text
 from public.eva_products p where p.code='MOBIMEDICAL'
 and p_user='a1210000-0000-4000-8000-000000000002'::uuid
 and (p_empresa is null or p_empresa='a1220000-0000-4000-8000-000000000001'::uuid)
 and (select status from pg_temp.adapter_scope_fixture)='ACTIVE';
$$;
create or replace function private.eva_patient_principal_mutation_allowed(p_user uuid)
returns boolean language plpgsql security definer set search_path='' as $$
begin
 return not private.eva_patient_principal_classified(p_user)
  or exists(select 1 from private.eva_patient_principal_scope(p_user));
end; $$;
insert into auth.users(id,aud,role,phone,phone_confirmed_at,created_at,updated_at) values
 ('a1210000-0000-4000-8000-000000000001','authenticated','authenticated','5511999000121',now(),now(),now()),
 ('a1210000-0000-4000-8000-000000000002','authenticated','authenticated','5511999000122',now(),now(),now());
insert into public.profiles(id,name,active) values
 ('a1210000-0000-4000-8000-000000000001','Canonical adapter fixture',true),
 ('a1210000-0000-4000-8000-000000000002','Patient adapter fixture',true);
insert into public.eva_identity_profiles(user_id,display_name,phone,cpf_digits,eva_role,status,identity_source) values
 ('a1210000-0000-4000-8000-000000000001','Canonical adapter fixture','5511999000121','52998224725','client','active','supabase'),
 ('a1210000-0000-4000-8000-000000000002','Patient adapter fixture','5511999000122',null,'client','active','patient_separate_principal');
insert into public.crm_empresas(id,name,slug) values
 ('a1220000-0000-4000-8000-000000000001','Adapter fixture','adapter-scope-test');
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled)
 values('MOBIMEDICAL','MobiMedical','active',true,true) on conflict(code) do update set status='active';
create temp table adapter_baseline as select
 (select count(*) from public.crm_leads) as leads,
 (select count(*) from public.eva_client_auth_links) as links,
 (select to_jsonb(i) from public.eva_identity_profiles i where i.user_id='a1210000-0000-4000-8000-000000000001') as canonical;

select set_config('request.jwt.claims','{"role":"authenticated","sub":"a1210000-0000-4000-8000-000000000002","session_id":"a1230000-0000-4000-8000-000000000001"}',true);
select ok(not private.eva_patient_auth_eligible(auth.uid()),'PENDING is not eligible before account exists');
select ok(not private.eva_patient_auth_scoped(auth.uid(),'a1220000-0000-4000-8000-000000000001'),'PENDING has no enterprise scope');
select ok(not private.eva_patient_auth_session_allowed(),'PENDING cannot take legacy no-account session bypass');
select ok(not private.eva_patient_plan_actor(auth.uid()),'PENDING cannot become plan actor');
select is(private.eva_current_client_id('a1220000-0000-4000-8000-000000000001',auth.uid()),null::uuid,'PENDING has no CLIENT');
select throws_ok($$select private.eva_patient_plan_scope(auth.uid(),true)$$,'42501','patient_plan_access_denied','PENDING cannot materialize a CLIENT');
select throws_ok($$select public.eva_clinic_patient_self_context()$$,'42501','Clinical access denied','PENDING cannot read self context');

update adapter_scope_fixture set status='ACTIVE';
select ok(private.eva_patient_auth_eligible(auth.uid()),'ACTIVE scope is eligible');
select ok(private.eva_patient_auth_scoped(auth.uid(),'a1220000-0000-4000-8000-000000000001'),'ACTIVE exact enterprise accepted');
select ok(not private.eva_patient_auth_scoped(auth.uid(),'a1220000-0000-4000-8000-000000000099'),'ACTIVE other enterprise denied');
select ok(not private.eva_patient_auth_session_allowed(),'ACTIVE still requires enrolled account and native proof');
select is(private.eva_patient_identity_cpf(auth.uid()),'52998224725','CPF is resolved privately');
select is((private.eva_patient_identity_for_scope(auth.uid())).user_id,auth.uid(),'private CPF projection keeps actual patient actor');
select is((select cpf_digits from public.eva_identity_profiles where user_id=auth.uid()),null::text,'private projection does not persist CPF');
select is(private.eva_patient_plan_scope(auth.uid(),true)->>'clientId','a1270000-0000-4000-8000-000000000001','materialize=true returns exact existing CLIENT');
select ok(private.eva_patient_scope_client_owned(auth.uid(),'a1220000-0000-4000-8000-000000000001','a1270000-0000-4000-8000-000000000001'),'ACTIVE exact ownership accepted');
select ok(not private.eva_patient_scope_client_owned(auth.uid(),'a1220000-0000-4000-8000-000000000001','a1270000-0000-4000-8000-000000000099'),'ACTIVE other CLIENT denied');

insert into private.eva_patient_auth_accounts(user_id,empresa_id) values
 ('a1210000-0000-4000-8000-000000000002','a1220000-0000-4000-8000-000000000001');
insert into auth.sessions(id,user_id,aal,created_at,updated_at) values
 ('a1230000-0000-4000-8000-000000000001','a1210000-0000-4000-8000-000000000002','aal1',now(),now());
insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash,ciphertext,pin_hash,unlocked_until)
 values(repeat('a',64),'a1210000-0000-4000-8000-000000000002','a1230000-0000-4000-8000-000000000001',
 encode(extensions.digest(repeat('b',64),'sha256'),'hex'),'v1.synthetic-test-only',repeat('1',64),now()+interval '5 minutes');
select ok(not private.eva_patient_auth_session_allowed(),'native account/session without BFF proof denied');
select set_config('request.headers',jsonb_build_object('x-eva-patient-proof',repeat('b',64))::text,true);
select ok(private.eva_patient_auth_session_allowed(),'ACTIVE with current native session and BFF proof accepted');
select is(public.eva_clinic_patient_self_context()#>>'{contexts,0,beneficiaryClientId}','a1270000-0000-4000-8000-000000000001','self context emits bound CLIENT');
select is(public.eva_patient_plan_identity_confirm('52998224725')->>'confirmed','true','canonical CPF confirmation succeeds without copying CPF');
select throws_ok($$select public.eva_patient_plan_identity_confirm('39053344705')$$,'42501','patient_plan_identity_denied','other CPF cannot change binding identity');
select is((select cpf_digits from public.eva_identity_profiles where user_id=auth.uid()),null::text,'confirmation leaves patient CPF null');
select throws_ok($$select public.eva_patient_plan_claim_dependent()$$,'42501','patient_dependent_principal_not_supported','dependent association remains outside this first cut');

update adapter_scope_fixture set status='SUSPENDED';
select ok(not private.eva_patient_auth_session_allowed(),'SUSPENDED denies existing valid native device proof immediately');
select ok(not private.eva_patient_auth_eligible(auth.uid()),'SUSPENDED denies eligibility');
select is(private.eva_patient_identity_cpf(auth.uid()),null::text,'SUSPENDED cannot resolve canonical CPF');
select throws_ok($$select private.eva_patient_plan_scope(auth.uid(),true)$$,'42501','patient_plan_access_denied','SUSPENDED cannot materialize');
update adapter_scope_fixture set status='REVOKED';
select ok(not private.eva_patient_auth_session_allowed(),'REVOKED denies existing native device proof immediately');
select ok(not private.eva_patient_plan_actor(auth.uid()),'REVOKED cannot become financial actor');
delete from private.eva_patient_auth_devices where user_id=auth.uid();
delete from private.eva_patient_auth_accounts where user_id=auth.uid();
select ok(not private.eva_patient_auth_session_allowed(),'REVOKED remains denied after account removal');
select is((select count(*) from public.crm_leads),(select leads from adapter_baseline),'adapters never create CRM leads');
select is((select count(*) from public.eva_client_auth_links),(select links from adapter_baseline),'adapters never create auth links');
select is((select to_jsonb(i) from public.eva_identity_profiles i where i.user_id='a1210000-0000-4000-8000-000000000001'),
 (select canonical from adapter_baseline),'canonical identity is unchanged');
select * from finish();
rollback;
