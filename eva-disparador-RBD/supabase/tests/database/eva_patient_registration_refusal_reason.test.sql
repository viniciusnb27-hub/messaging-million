-- Synthetic, rollback-only: the reason of a refused patient self-registration
-- (20261024270700) and the attempt log. Fixture follows
-- eva_patient_registration_cpf_in_use.test.sql; it never calls a provider.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

insert into auth.users(id,aud,role,phone,phone_confirmed_at,email,raw_app_meta_data,created_at,updated_at) values
 ('a0c70000-0000-4000-8000-000000000001','authenticated','authenticated','5511999000210',now(),null,'{}',now(),now()),
 ('a0c70000-0000-4000-8000-000000000009','authenticated','authenticated',null,null,'staff.refusal@example.invalid','{}',now(),now());
insert into public.crm_empresas(id,name,slug) values
 ('a0c71000-0000-4000-8000-000000000001','Refusal reason registration test','refusal-reason-registration-test');
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled)
 values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active';
-- Hide any other synthetic registration sender a reused lab may still hold.
update public.eva_clinic_product_config
   set metadata=coalesce(metadata,'{}'::jsonb)-'patientRegistrationAgentId'-'patientRegistrationDeviceId'
 where provider_key='MOBIMEDICAL' and metadata ? 'patientRegistrationDeviceId';
-- Production only accepts agent owners with an active EVA profile
-- (private.crm_agent_company_access -> private.eva_profile_is_active).
insert into public.profiles(id,name,active) values('a0c70000-0000-4000-8000-000000000001','Synthetic sender owner',true)
 on conflict(id) do update set active=true;
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('a0c71000-0000-4000-8000-000000000001', 'a0c70000-0000-4000-8000-000000000001', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status,restrictions,crm_enabled,followup_max)
 values('a0c73000-0000-4000-8000-000000000001','a0c70000-0000-4000-8000-000000000001',
        'a0c71000-0000-4000-8000-000000000001','Synthetic refusal-reason sender','receptive','active',
        'PATIENT_SELF_REGISTRATION_OTP_ONLY',false,0);
insert into public.devices(id,user_id,name,instance_name,provider,status,api_url)
 values('a0c72000-0000-4000-8000-000000000001','a0c70000-0000-4000-8000-000000000001',
        'Synthetic refusal-reason sender','refusal-reason-registration-test','uazapi','connected','https://provider.invalid');
insert into public.device_empresa_assignments(device_id,empresa_id)
 values('a0c72000-0000-4000-8000-000000000001','a0c71000-0000-4000-8000-000000000001');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
select 'a0c71000-0000-4000-8000-000000000001',id,'MOBIMEDICAL','a0c73000-0000-4000-8000-000000000001','https://clinic.invalid',true,'ACTIVE',
       jsonb_build_object('patientRegistrationAgentId','a0c73000-0000-4000-8000-000000000001',
                          'patientRegistrationDeviceId','a0c72000-0000-4000-8000-000000000001')
  from public.eva_products where code='MOBIMEDICAL';
insert into private.eva_patient_auth_rollout(singleton,enabled_at,release_sha,actor_user_id)
 values(true,now(),repeat('a',40),'a0c70000-0000-4000-8000-000000000001')
 on conflict(singleton) do update set enabled_at=excluded.enabled_at,
   release_sha=excluded.release_sha,actor_user_id=excluded.actor_user_id;

select set_config('request.jwt.claims','{"role":"service_role"}',true);

create function pg_temp.payload(p_phone text, p_cpf text, p_token text, p_extra jsonb default '{}'::jsonb)
returns jsonb language sql as $$
  select jsonb_build_object(
    'challenge_id',gen_random_uuid(),'token_hash',repeat(p_token,64),'browser_hash',repeat('b',64),
    'challenge_sha256',encode(sha256(convert_to(p_token||':'||p_phone,'UTF8')),'hex'),
    'full_name','Synthetic Patient','phone',p_phone,
    'cpf_digits',p_cpf,'cpf_key_hash',encode(sha256(convert_to(p_cpf,'UTF8')),'hex'),
    'phone_key_hash',encode(sha256(convert_to(p_phone,'UTF8')),'hex'),
    'ip_hash',repeat('d',64),'consent_version','portal-patient-registration-v1')||p_extra;
$$;
-- The reservation answer, then (only for a refusal) why, as the Edge asks.
create function pg_temp.refusal(p_phone text, p_cpf text, p_token text, p_extra jsonb default '{}'::jsonb)
returns text language plpgsql as $$
declare v_payload jsonb:=pg_temp.payload(p_phone,p_cpf,p_token,p_extra); v_answer jsonb;
begin
  v_answer:=public.eva_patient_auth_command('registration_reserve',v_payload);
  -- registration_reserve itself is unchanged: every refusal is still exactly {}.
  if v_answer is distinct from '{}'::jsonb then return 'not_refused:'||v_answer::text; end if;
  return public.eva_patient_auth_command('registration_refusal_reason',v_payload)->>'reason';
end; $$;

-- A new phone and a new CPF: accepted exactly as before.
create temp table fresh as
  select public.eva_patient_auth_command('registration_reserve',
    pg_temp.payload('5511999000211','52998224725','1')) as value;
select is((select value->>'accepted' from fresh),'true','a new registration is still accepted');
select ok(not ((select value from fresh) ? 'reason'),'an accepted reservation carries no reason');

-- The phone already belongs to an EVA identity: still refused with {}, and
-- the separate read-only lookup says why.
insert into public.profiles(id,name,active) values('a0c70000-0000-4000-8000-000000000009','Synthetic staff',true)
 on conflict(id) do update set active=true;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source)
 values('a0c70000-0000-4000-8000-000000000009','Synthetic staff','staff.refusal@example.invalid',
        '+55 11 99900-0212','11144477735','admin','active','supabase');
select is(pg_temp.refusal('5511999000212','39053344705','2'),'phone_has_account',
  'a phone with an account is refused with {} and classified phone_has_account');

-- The CPF already has an identity and the request is refused (a resend with
-- no reservation): cpf_has_account. A CPF alone never refuses a reservation.
select is(pg_temp.refusal('5511999000213','11144477735','3',jsonb_build_object('resend',true)),'cpf_has_account',
  'a refused request for a CPF with an identity is classified cpf_has_account');
select is(public.eva_patient_auth_command('registration_reserve',
  pg_temp.payload('5511999000214','11144477735','4'))->>'accepted','true',
  'a CPF with an identity and a new phone is still accepted (no anonymous CPF lookup)');

-- Same token with other data, a resend of nothing, a phone already pending.
select is(pg_temp.refusal('5511999000299','52998224725','1'),'reservation_mismatch',
  'other data on an existing reservation is classified reservation_mismatch');
select is(pg_temp.refusal('5511999000215','39053344705','5',jsonb_build_object('resend',true)),'resend_refused',
  'a resend without a reservation is classified resend_refused');
select is(pg_temp.refusal('5511999000211','39053344705','6'),'phone_pending',
  'a phone with a registration in progress is classified phone_pending');
select is(pg_temp.refusal('551199900','39053344705','7'),'invalid_payload',
  'a malformed phone is classified invalid_payload');
select is((select count(*)::integer from private.eva_patient_self_registration_challenges
  where phone in ('5511999000212','5511999000213','5511999000299','5511999000215','551199900')),0,
  'the lookup reserves nothing');

-- Attempt log: step, reason and time only; anything else is ignored.
select is(public.eva_patient_auth_command('registration_attempt_log',
  jsonb_build_object('step','start','reason','reserve_refused_phone_has_account')),'{}'::jsonb,'the log answers empty');
select public.eva_patient_auth_command('registration_attempt_log',
  jsonb_build_object('step','start','reason','Nome Do Paciente 529.982.247-25'));
select public.eva_patient_auth_command('registration_attempt_log',
  jsonb_build_object('step','other','reason','refused'));
select is((select array_agg(step||':'||reason) from private.eva_patient_registration_attempts),
  array['start:reserve_refused_phone_has_account'],'only a well-formed step and reason code is stored');
select is((select count(*)::integer from information_schema.columns
  where table_schema='private' and table_name='eva_patient_registration_attempts'),4,
  'the log has no column for request data');
select ok((select relrowsecurity from pg_class where oid='private.eva_patient_registration_attempts'::regclass),
  'the attempt log has row level security');

select set_config('request.jwt.claims','{"role":"authenticated"}',true);
select throws_ok($$select private.eva_patient_auth_command('registration_attempt_log','{"step":"start","reason":"x_y"}'::jsonb)$$,
  '42501',null,'only the service role writes the attempt log');
select throws_ok($$select private.eva_patient_auth_command('registration_refusal_reason',pg_temp.payload('5511999000212','39053344705','8'))$$,
  '42501',null,'only the service role may ask why a registration was refused');
select set_config('request.jwt.claims','{"role":"service_role"}',true);

select ok((select prosecdef and proconfig=array['search_path=""'] from pg_proc
  where oid='private.eva_patient_auth_command(text,jsonb)'::regprocedure),'the wrapper is a definer with an empty search_path');
select ok(has_function_privilege('service_role','private.eva_patient_auth_command(text,jsonb)','execute')
  and not has_function_privilege('authenticated','private.eva_patient_auth_command(text,jsonb)','execute')
  and not has_function_privilege('service_role','private.eva_patient_auth_command_pre_refusal_reason(text,jsonb)','execute')
  and not has_function_privilege('service_role','private.eva_patient_registration_refusal_reason(jsonb)','execute'),
  'only the service role reaches the wrapper; the wrapped body and the helper have no grant');

select * from finish();
rollback;
