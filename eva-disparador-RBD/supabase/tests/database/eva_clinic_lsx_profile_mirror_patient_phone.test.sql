-- EVA -> LSX patient profile mirror, two users per client (20261025210000): the canonical
-- identity (auth link) gives name and e-mail, the patient user of the ACTIVE principal binding
-- gives the OTP-confirmed phone; the worker accepts that patient user; its phone change queues
-- the client; an unconfirmed patient phone never leaves the EVA. Synthetic, rolled back.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

select extensions.ok(not has_function_privilege(r,'private.eva_clinic_lsx_profile_mirror_source(uuid,uuid)','EXECUTE'),
 format('%s cannot execute the two-user source',r)) from unnest(array['anon','authenticated','service_role']) r;
select extensions.ok(not (select prosecdef from pg_proc where oid='private.eva_clinic_lsx_profile_mirror_source(uuid,uuid)'::regprocedure),
 'the two-user source is security invoker');

-- ── Fixture ──────────────────────────────────────────────────────────────────────────────
-- Client 1 (real case): canonical 01 without a confirmed phone, patient 02 with the OTP phone.
-- Client 2: canonical 03 with its own confirmed phone, patient 04 never confirmed its phone.
insert into auth.users(id,aud,role,email,phone,phone_confirmed_at,email_confirmed_at,raw_user_meta_data,created_at,updated_at) values
 ('c9000000-0000-4000-8000-000000000001','authenticated','authenticated','dono.canonico@mirror.com.br',null,null,now(),
  '{"full_name":"Dono Canonico"}',now(),now()),
 ('c9000000-0000-4000-8000-000000000002','authenticated','authenticated',null,'5541992340000',now(),null,'{}',now(),now()),
 ('c9000000-0000-4000-8000-000000000003','authenticated','authenticated','outro.canonico@mirror.com.br','5541993330000',now(),now(),
  '{"full_name":"Outro Canonico"}',now(),now()),
 ('c9000000-0000-4000-8000-000000000004','authenticated','authenticated',null,'5541994440000',null,null,'{}',now(),now());
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source) values
 ('c9000000-0000-4000-8000-000000000001','Dono Perfil','dono.canonico@mirror.com.br','5541999990000','11144477735','client','active','portal_self_registration'),
 ('c9000000-0000-4000-8000-000000000003','Outro Perfil','outro.canonico@mirror.com.br','5541993330000','52998224725','client','active','portal_self_registration');
insert into public.crm_empresas(id,name,slug,active) values ('c9100000-0000-4000-8000-000000000001','Mirror Two Users','mirror-two-users',true);
insert into auth.users(id,aud,role,email,email_confirmed_at,raw_user_meta_data,created_at,updated_at)
 values ('c9000000-0000-4000-8000-000000000009','authenticated','authenticated','staff.two.users@example.invalid',now(),'{}',now(),now());
insert into public.profiles(id,name,active) values ('c9000000-0000-4000-8000-000000000009','Synthetic staff',true)
 on conflict(id) do update set active=true;
insert into public.crm_empresa_members(empresa_id,user_id,role,active)
 values ('c9100000-0000-4000-8000-000000000001','c9000000-0000-4000-8000-000000000009','admin',true);
insert into public.eva_products(code,name,status) values('MOBIMEDICAL','MobiMedical','active') on conflict(code) do update set status='active';
select set_config('test.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
select set_config('test.empresa','c9100000-0000-4000-8000-000000000001',true);
insert into public.agents(id,user_id,empresa_id,name,type,status)
 values ('c9300000-0000-4000-8000-000000000001','c9000000-0000-4000-8000-000000000009','c9100000-0000-4000-8000-000000000001','Synthetic clinic agent','receptive','active');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
 values ('c9100000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'MOBIMEDICAL','c9300000-0000-4000-8000-000000000001','https://clinic.invalid',true,'ACTIVE','{}');
insert into public.pipelines(id,name,owner_id,empresa_id) values ('c9400000-0000-4000-8000-000000000001','Synthetic Two Users','c9000000-0000-4000-8000-000000000009','c9100000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values ('c9500000-0000-4000-8000-000000000001','c9400000-0000-4000-8000-000000000001','Synthetic','c9100000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name) values
 ('c9600000-0000-4000-8000-000000000001','c9100000-0000-4000-8000-000000000001','c9400000-0000-4000-8000-000000000001','c9500000-0000-4000-8000-000000000001','Dono'),
 ('c9600000-0000-4000-8000-000000000002','c9100000-0000-4000-8000-000000000001','c9400000-0000-4000-8000-000000000001','c9500000-0000-4000-8000-000000000001','Outro');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status) values
 ('c9100000-0000-4000-8000-000000000001','c9600000-0000-4000-8000-000000000001','c9000000-0000-4000-8000-000000000001','ACTIVE'),
 ('c9100000-0000-4000-8000-000000000001','c9600000-0000-4000-8000-000000000002','c9000000-0000-4000-8000-000000000003','ACTIVE');
insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code)
 select ('c9700000-0000-4000-8000-00000000000'||n)::uuid,current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,
  'patient.clinic.financial.consent','patient.clinic.financial',('c9600000-0000-4000-8000-00000000000'||n)::uuid,'mirror-two-users-bind-'||n,'{}','EXECUTED',
  'patient.plan.self','HIGH',false,'CLINIC_LSX_PROFILE_MIRROR' from generate_series(1,2) n;
insert into private.eva_patient_auth_challenges(token_hash,user_id,empresa_id,identifier_hash,browser_hash,ip_hash,status)
 select repeat(n::text,64),('c9000000-0000-4000-8000-00000000000'||(n*2))::uuid,current_setting('test.empresa')::uuid,
  repeat('a',64),repeat('b',64),repeat('c',64),'CONSUMED' from generate_series(1,2) n;
insert into private.eva_patient_principal_bindings(canonical_identity_user_id,patient_auth_user_id,empresa_id,client_id,product_id,status,
  decision_command_id,decision_fingerprint,reviewed_registration_ids,registration_challenge_id,native_session_id,phone_verified_at,created_by,reason_code)
 select ('c9000000-0000-4000-8000-00000000000'||(n*2-1))::uuid,('c9000000-0000-4000-8000-00000000000'||(n*2))::uuid,
  current_setting('test.empresa')::uuid,('c9600000-0000-4000-8000-00000000000'||n)::uuid,current_setting('test.product')::uuid,'ACTIVE',
  ('c9700000-0000-4000-8000-00000000000'||n)::uuid,repeat('d',64),'{}',repeat(n::text,64),gen_random_uuid(),now(),
  'c9000000-0000-4000-8000-000000000001','CLINIC_LSX_PROFILE_MIRROR' from generate_series(1,2) n;

create function pg_temp.as_service() returns void language plpgsql as $$ begin
 perform set_config('request.jwt.claims','{"role":"service_role"}',true);
 perform set_config('request.jwt.claim.role','service_role',true);
 perform set_config('request.jwt.claim.sub','',true);
end; $$;
create function pg_temp.as_postgres() returns void language plpgsql as $$ begin
 perform set_config('request.jwt.claims','',true);
 perform set_config('request.jwt.claim.role','',true);
end; $$;
create function pg_temp.claim() returns jsonb language sql as $$
 select public.eva_clinic_lsx_profile_mirror_claim(current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,10);
$$;
create function pg_temp.rec(p_claim jsonb,p_client uuid) returns jsonb language sql as $$
 select r from jsonb_array_elements(p_claim->'records') r where r->>'clientId'=p_client::text;
$$;

-- ── Source: phone from the patient user, name and e-mail from the canonical identity ──────
select extensions.is(private.eva_clinic_lsx_profile_mirror_source('c9000000-0000-4000-8000-000000000001','c9600000-0000-4000-8000-000000000001')->>'phone',
 '5541992340000','the phone comes from the patient user of the ACTIVE principal binding');
select extensions.is(private.eva_clinic_lsx_profile_mirror_source('c9000000-0000-4000-8000-000000000001')->>'phone',
 '5541992340000','the one-argument source (batch) finds the binding through the canonical identity');
select extensions.is(private.eva_clinic_lsx_profile_mirror_source('c9000000-0000-4000-8000-000000000003','c9600000-0000-4000-8000-000000000002')->>'phone',
 null,'an unconfirmed patient phone is never sent, not even the canonical one');

-- ── Trigger: the patient phone change queues the client ──────────────────────────────────
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled) values(current_setting('test.empresa')::uuid,'eva.clinic_lsx_phone_mirror',true);
update auth.users set phone='5541992345678',phone_confirmed_at=now() where id='c9000000-0000-4000-8000-000000000002';
select extensions.is((select count(*)::integer from private.eva_clinic_lsx_profile_mirror_jobs where client_id='c9600000-0000-4000-8000-000000000001'
 and status='PENDING' and source='AUTO'),1,'a phone change on the patient user queues its client');
select extensions.is((select user_id from private.eva_clinic_lsx_profile_mirror_jobs where client_id='c9600000-0000-4000-8000-000000000001'),
 'c9000000-0000-4000-8000-000000000002'::uuid,'the job carries the patient user');
update auth.users set last_sign_in_at=now() where id='c9000000-0000-4000-8000-000000000002';
select extensions.is((select count(*)::integer from private.eva_clinic_lsx_profile_mirror_jobs where client_id='c9600000-0000-4000-8000-000000000001'),
 1,'an unrelated patient-user update queues nothing more');
update public.eva_identity_profiles set display_name='Outro Perfil Novo' where user_id='c9000000-0000-4000-8000-000000000003';

-- ── Claim: the patient user is accepted, the record merges both users ────────────────────
select pg_temp.as_service();
select set_config('test.claim',pg_temp.claim()::text,true);
select set_config('test.rec',pg_temp.rec(current_setting('test.claim')::jsonb,'c9600000-0000-4000-8000-000000000001')::text,true);
select extensions.isnt(current_setting('test.rec'),'','the job of the patient user is claimed, not skipped as auth_link_missing');
select extensions.is(current_setting('test.rec')::jsonb#>>'{profile,phone}','5541992345678','the verified patient phone goes to the LSX');
select extensions.is(current_setting('test.rec')::jsonb#>>'{profile,name}','Dono Canonico','the name comes from the canonical identity');
select extensions.is(current_setting('test.rec')::jsonb#>>'{profile,email}','dono.canonico@mirror.com.br','the e-mail comes from the canonical identity');
select extensions.is(current_setting('test.rec')::jsonb->>'cpf','11144477735','the CPF key comes from the canonical identity');
select extensions.ok(pg_temp.rec(current_setting('test.claim')::jsonb,'c9600000-0000-4000-8000-000000000002') is not null
 and not (pg_temp.rec(current_setting('test.claim')::jsonb,'c9600000-0000-4000-8000-000000000002')->'profile' ? 'phone'),
 'client 2 is mirrored without a phone while its patient phone is unconfirmed');
select extensions.is(public.eva_clinic_lsx_profile_mirror_finish((current_setting('test.rec')::jsonb->>'jobId')::uuid,
 (current_setting('test.rec')::jsonb->>'leaseId')::uuid,'SUCCEEDED','updated','101',array['phone'])->>'status','SUCCEEDED','the mirror closes');

-- ── A user with no auth link and no binding for the client is still refused ───────────────
select pg_temp.as_postgres();
insert into private.eva_clinic_lsx_profile_mirror_jobs(empresa_id,product_id,client_id,user_id,source)
 values(current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,'c9600000-0000-4000-8000-000000000001',
  'c9000000-0000-4000-8000-000000000004','AUTO');
select pg_temp.as_service();
select extensions.is(pg_temp.rec(pg_temp.claim(),'c9600000-0000-4000-8000-000000000001'),null,'the patient user of another client is not accepted');
select extensions.is((select last_code from private.eva_clinic_lsx_profile_mirror_jobs where client_id='c9600000-0000-4000-8000-000000000001'
 and user_id='c9000000-0000-4000-8000-000000000004'),'auth_link_missing','the skip says why');

-- ── Binding no longer ACTIVE: back to the #782 rule ──────────────────────────────────────
select pg_temp.as_postgres();
update private.eva_patient_principal_bindings set status='REVOKED',revoked_at=now() where client_id='c9600000-0000-4000-8000-000000000001';
select extensions.is(private.eva_clinic_lsx_profile_mirror_source('c9000000-0000-4000-8000-000000000001','c9600000-0000-4000-8000-000000000001')->>'phone',
 null,'a revoked binding no longer supplies the phone (the canonical one is unconfirmed)');
update public.eva_client_auth_links set status='REVOKED' where client_id='c9600000-0000-4000-8000-000000000001';
insert into private.eva_clinic_lsx_profile_mirror_jobs(empresa_id,product_id,client_id,user_id,source)
 values(current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,'c9600000-0000-4000-8000-000000000001',
  'c9000000-0000-4000-8000-000000000002','AUTO');
select pg_temp.as_service();
select extensions.is(pg_temp.rec(pg_temp.claim(),'c9600000-0000-4000-8000-000000000001'),null,'a revoked binding no longer authorizes the patient user');

select * from extensions.finish();
rollback;
