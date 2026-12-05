begin;

create extension if not exists pgtap with schema extensions;

select plan(49);

select has_table(
  'private','eva_patient_self_registration_challenges',
  'self-registration challenge data is isolated in the private schema'
);
select has_table(
  'private','eva_patient_self_registration_consents',
  'consent version and timestamp have a private receipt'
);
select ok(
  (select relrowsecurity from pg_class where oid='private.eva_patient_self_registration_challenges'::regclass),
  'challenge table has row-level security enabled'
);
select ok(
  (select relrowsecurity from pg_class where oid='private.eva_patient_self_registration_consents'::regclass),
  'consent table has row-level security enabled'
);
select ok(
  not has_table_privilege('anon','private.eva_patient_self_registration_challenges','select')
  and not has_table_privilege('authenticated','private.eva_patient_self_registration_challenges','select')
  and not has_table_privilege('service_role','private.eva_patient_self_registration_challenges','select'),
  'private challenge table is not directly readable by API roles'
);
select ok(
  not has_table_privilege('anon','private.eva_patient_self_registration_consents','select')
  and not has_table_privilege('authenticated','private.eva_patient_self_registration_consents','select')
  and not has_table_privilege('service_role','private.eva_patient_self_registration_consents','select'),
  'consent receipt is not directly readable by API roles'
);
select ok(
  has_function_privilege('service_role','public.eva_patient_self_registration_request(uuid,text,text,text,text,text,text,text,text,boolean)','execute')
  and not has_function_privilege('anon','public.eva_patient_self_registration_request(uuid,text,text,text,text,text,text,text,text,boolean)','execute')
  and not has_function_privilege('authenticated','public.eva_patient_self_registration_request(uuid,text,text,text,text,text,text,text,text,boolean)','execute'),
  'request RPC is server-only'
);
select ok(
  has_function_privilege('service_role','public.eva_patient_self_registration_otp_candidates(integer)','execute')
  and has_function_privilege('service_role','public.eva_patient_self_registration_otp_issue(uuid,text)','execute')
  and has_function_privilege('service_role','public.eva_patient_self_registration_otp_claim_outbox(uuid,uuid)','execute')
  and has_function_privilege('service_role','public.eva_patient_self_registration_otp_delivered(uuid,uuid)','execute')
  and has_function_privilege('service_role','public.eva_patient_self_registration_otp_delivery_failed(uuid)','execute')
  and has_function_privilege('service_role','public.eva_patient_self_registration_expire_and_scrub(integer)','execute'),
  'OTP worker and expiry RPCs are callable by service role'
);
select ok(
  not has_function_privilege('anon','public.eva_patient_self_registration_otp_candidates(integer)','execute')
  and not has_function_privilege('authenticated','public.eva_patient_self_registration_otp_candidates(integer)','execute')
  and not has_function_privilege('anon','public.eva_patient_self_registration_otp_issue(uuid,text)','execute')
  and not has_function_privilege('authenticated','public.eva_patient_self_registration_otp_issue(uuid,text)','execute'),
  'OTP candidate and issue RPCs deny browser roles'
);
select ok(
  has_function_privilege('service_role','public.eva_patient_self_registration_verify(uuid,text,text,text,text)','execute')
  and has_function_privilege('service_role','public.eva_patient_self_registration_find_auth_user(uuid,text,text,text)','execute')
  and has_function_privilege('service_role','public.eva_patient_self_registration_bind_account(uuid,uuid,text,text,text)','execute')
  and not has_function_privilege('anon','public.eva_patient_self_registration_bind_account(uuid,uuid,text,text,text)','execute')
  and not has_function_privilege('authenticated','public.eva_patient_self_registration_bind_account(uuid,uuid,text,text,text)','execute'),
  'verification, reconciliation, and binding are server-only'
);
select ok(
  has_function_privilege('authenticated','public.eva_patient_portal_self_registration_status()','execute')
  and not has_function_privilege('anon','public.eva_patient_portal_self_registration_status()','execute'),
  'portal status RPC is authenticated and not public'
);
select ok(
  (select is_nullable='YES' from information_schema.columns
    where table_schema='public' and table_name='eva_identity_profiles' and column_name='email'),
  'phone-native identity schema permits a NULL e-mail'
);
select ok(
  exists(select 1 from pg_indexes where schemaname='private' and indexname='eva_patient_self_registration_one_live_phone_idx')
  and not exists(select 1 from pg_indexes where schemaname='private' and indexname='eva_patient_self_registration_one_live_cpf_idx'),
  'only verified phone reserves a live challenge; an unverified CPF claim cannot preempt another account'
);

create temporary table self_registration_test_subject (
  user_id uuid not null,
  challenge_id uuid not null,
  phone text not null,
  cpf text not null
) on commit drop;
insert into self_registration_test_subject values (
  gen_random_uuid(),gen_random_uuid(),
  '5511'||lpad((floor(random()*100000000)::bigint)::text,8,'0'),
  '52998224725'
);

insert into auth.users(id,aud,role,phone,phone_confirmed_at,raw_app_meta_data,created_at,updated_at)
select subject.user_id,'authenticated','authenticated',subject.phone,now(),
       jsonb_build_object('eva_patient_self_registration_challenge_id',subject.challenge_id::text),now(),now()
  from self_registration_test_subject subject;

insert into private.eva_patient_self_registration_challenges(
  id,challenge_sha256,full_name,phone,cpf_key_hash,phone_key_hash,request_ip_hash,
  consent_version,status,delivery_generation,verified_at,expires_at
)
select subject.challenge_id,repeat('a',64),'pgTAP Self Registration',subject.phone,
       repeat('b',64),repeat('c',64),repeat('d',64),'portal-patient-registration-v1',
       'VERIFIED',1,now(),now()+interval '10 minutes'
  from self_registration_test_subject subject;
insert into private.eva_patient_self_registration_consents(challenge_id,consent_version,request_ip_hash)
select subject.challenge_id,'portal-patient-registration-v1',repeat('d',64)
  from self_registration_test_subject subject;

select set_config('request.jwt.claim.role','service_role',true);
select set_config('request.jwt.claims','{"role":"service_role"}',true);

select is(
  (select result->>'outcome' from (
    select public.eva_patient_self_registration_find_auth_user(
      subject.challenge_id,repeat('c',64),subject.cpf,repeat('b',64)
    ) as result from self_registration_test_subject subject
  ) lookup),
  'COMPLETED',
  'partial Auth-create retry recovers only the same challenge marker and phone'
);

select is(
  (select result->>'outcome' from (
    select public.eva_patient_self_registration_bind_account(
      subject.challenge_id,subject.user_id,subject.cpf,repeat('b',64),repeat('c',64)
    ) as result from self_registration_test_subject subject
  ) bind_result),
  'COMPLETED',
  'verified phone registration binds one account-only EVA identity'
);

select ok(
  (select profile.email is null and identity.email is null and auth_user.email is null
      and profile.name='pgTAP Self Registration' and identity.phone=subject.phone
      and auth_user.phone_confirmed_at is not null
      and identity.cpf_digits=subject.cpf and identity.login_name is null
   from self_registration_test_subject subject
   join public.profiles profile on profile.id=subject.user_id
   join public.eva_identity_profiles identity on identity.user_id=subject.user_id
   join auth.users auth_user on auth_user.id=subject.user_id),
  'portal account has verified phone and a stored unverified CPF, but no e-mail or login name'
);
select is(
  (select result->>'outcome' from (
    select public.eva_patient_self_registration_find_auth_user(
      subject.challenge_id,repeat('c',64),subject.cpf,repeat('b',64)
    ) as result from self_registration_test_subject subject
  ) lookup),
  'COMPLETED',
  'completed-account recovery uses challenge marker and verified phone after canonical CPF binding'
);
select is(
  (select count(*) from public.user_roles role_row
    join self_registration_test_subject subject on subject.user_id=role_row.user_id
   where role_row.role='client'::public.app_role),
  1::bigint,
  'only the basic client role is attached'
);
select ok(
  not exists(select 1 from public.user_roles role_row
    join self_registration_test_subject subject on subject.user_id=role_row.user_id
   where role_row.role<>'client'::public.app_role),
  'self-registration grants no elevated role'
);
select is(
  (select count(*) from public.eva_client_auth_links link
    join self_registration_test_subject subject on subject.user_id=link.user_id),
  0::bigint,
  'account creation does not create a clinic/CRM client link'
);
select is(
  (select count(*) from public.crm_leads lead
    join self_registration_test_subject subject
      on regexp_replace(coalesce(lead.contact_number,''),'[^0-9]','','g')=subject.phone),
  0::bigint,
  'account-only registration does not create a CRM lead'
);
select is(
  (select count(*) from public.eva_user_product_access access_row
    join self_registration_test_subject subject on subject.user_id=access_row.user_id),
  0::bigint,
  'account creation does not grant MobiMedical product access'
);
select is(
  (select count(*) from public.eva_product_access access_row
    join self_registration_test_subject subject on subject.user_id=access_row.user_id),
  0::bigint,
  'account creation does not grant product entitlements'
);
select is(
  (select count(*) from private.eva_clinic_emergency_sessions session
    join self_registration_test_subject subject on subject.user_id=session.actor_user_id),
  0::bigint,
  'account creation does not start a clinical session or P.A. trial'
);
select ok(
  (select challenge.status='COMPLETED' and challenge.full_name is null
      and challenge.phone is null and challenge.otp_sha256 is null
      and challenge.cpf_key_hash is null
      and challenge.completed_at is not null and challenge.scrubbed_at is not null
      and receipt.user_id=subject.user_id and receipt.completed_at is not null
      and receipt.consent_version='portal-patient-registration-v1'
   from self_registration_test_subject subject
   join private.eva_patient_self_registration_challenges challenge on challenge.id=subject.challenge_id
   join private.eva_patient_self_registration_consents receipt on receipt.challenge_id=subject.challenge_id),
  'completed challenge PII is scrubbed and consent version/time remain receipted'
);

select set_config('request.jwt.claim.role','authenticated',true);
select set_config('request.jwt.claims',
  (select jsonb_build_object('role','authenticated','sub',user_id)::text from self_registration_test_subject),true);
select set_config('request.jwt.claim.sub',(select user_id::text from self_registration_test_subject),true);
select is(
  (select status->>'accountOnly' from (
    select public.eva_patient_portal_self_registration_status() as status
  ) response),
  'true',
  'self-scoped status distinguishes an account from pending clinic linkage'
);

select set_config('request.jwt.claim.role','service_role',true);
select set_config('request.jwt.claims','{"role":"service_role"}',true);
-- A second confirmed phone cannot take over the CPF already associated with
-- the first account. Storing a CPF still does not verify document ownership.
create temporary table duplicate_cpf_subject(user_id uuid,challenge_id uuid,phone text) on commit drop;
insert into duplicate_cpf_subject values(gen_random_uuid(),gen_random_uuid(),'5512'||lpad((floor(random()*100000000)::bigint)::text,8,'0'));
insert into auth.users(id,aud,role,phone,phone_confirmed_at,raw_app_meta_data,created_at,updated_at)
 select user_id,'authenticated','authenticated',phone,now(),jsonb_build_object('eva_patient_self_registration_challenge_id',challenge_id::text),now(),now()
 from duplicate_cpf_subject;
insert into private.eva_patient_self_registration_challenges(id,challenge_sha256,full_name,phone,cpf_key_hash,phone_key_hash,request_ip_hash,consent_version,status,delivery_generation,verified_at,expires_at)
 select challenge_id,encode(extensions.digest(challenge_id::text,'sha256'),'hex'),'Duplicate CPF fixture',phone,repeat('b',64),repeat('5',64),repeat('6',64),'portal-patient-registration-v1','VERIFIED',1,now(),now()+interval '10 minutes'
 from duplicate_cpf_subject;
insert into private.eva_patient_self_registration_consents(challenge_id,consent_version,request_ip_hash)
 select challenge_id,'portal-patient-registration-v1',repeat('6',64) from duplicate_cpf_subject;
select is((select public.eva_patient_self_registration_bind_account(challenge_id,user_id,'52998224725',repeat('b',64),repeat('5',64))->>'outcome' from duplicate_cpf_subject),
 'UNAVAILABLE','second verified phone cannot bind an existing canonical CPF');
select ok(not exists(select 1 from public.eva_identity_profiles identity join duplicate_cpf_subject subject on identity.user_id=subject.user_id),
 'denied duplicate CPF creates no patient identity or replaces the original account');
insert into private.eva_patient_self_registration_challenges(
  id,challenge_sha256,full_name,phone,cpf_key_hash,phone_key_hash,request_ip_hash,
  consent_version,status,otp_sha256,verification_attempts,delivery_generation,expires_at
) values(
  gen_random_uuid(),repeat('e',64),'OTP Attempt Test','551188887777',repeat('f',64),repeat('1',64),repeat('2',64),
  'portal-patient-registration-v1','OTP_DELIVERED',repeat('3',64),0,1,now()+interval '10 minutes'
);
select throws_ok(
  $$insert into private.eva_patient_self_registration_challenges(
      id,challenge_sha256,full_name,phone,cpf_key_hash,phone_key_hash,request_ip_hash,
      consent_version,status,expires_at
    ) values(
      gen_random_uuid(),repeat('9',64),'Duplicate Active Challenge','551199999999',
      repeat('f',64),repeat('1',64),repeat('2',64),'portal-patient-registration-v1',
      'PENDING_DELIVERY',now()+interval '10 minutes'
    )$$,
  '23505',
  null,
  'partial unique indexes reject a parallel live challenge for the same phone and CPF keys'
);
select is(
  (select count(*) from generate_series(1,5) attempt
    cross join lateral (
      select public.eva_patient_self_registration_verify(
        challenge.id,challenge.challenge_sha256,repeat('4',64),challenge.cpf_key_hash,challenge.phone_key_hash
      )
      from private.eva_patient_self_registration_challenges challenge
      where challenge.phone='551188887777'
        and attempt is not null
    ) result),
  5::bigint,
  'five wrong OTP attempts are processed'
);
select ok(
  (select challenge.status='REVOKED' and challenge.verification_attempts=5
      and challenge.otp_sha256 is null and challenge.full_name is null and challenge.phone is null
   from private.eva_patient_self_registration_challenges challenge
   where challenge.phone_key_hash=repeat('1',64)),
  'fifth wrong OTP is one-use exhausted and transient PII is scrubbed'
);

insert into private.eva_patient_self_registration_challenges(
  id,challenge_sha256,full_name,phone,cpf_key_hash,phone_key_hash,request_ip_hash,
  consent_version,status,expires_at
) values(
  gen_random_uuid(),repeat('6',64),'Expired Challenge','551177776666',repeat('7',64),repeat('8',64),repeat('9',64),
  'portal-patient-registration-v1','PENDING_DELIVERY',now()-interval '1 minute'
);
select is(public.eva_patient_self_registration_expire_and_scrub(10),1,'expired challenges are scrubbed in bounded batches');
select ok(
  (select status='EXPIRED' and full_name is null and phone is null and device_id is null
   from private.eva_patient_self_registration_challenges where phone_key_hash=repeat('8',64)),
  'expiration clears temporary PII and route data'
);
insert into private.eva_patient_self_registration_challenges(
  id,challenge_sha256,full_name,phone,cpf_key_hash,phone_key_hash,request_ip_hash,
  consent_version,status,expires_at
) values(
  gen_random_uuid(),repeat('0',64),'Replacement Challenge','551177776666',repeat('7',64),repeat('8',64),repeat('9',64),
  'portal-patient-registration-v1','PENDING_DELIVERY',now()+interval '10 minutes'
);
select ok(
  (select count(*)=1 from private.eva_patient_self_registration_challenges
    where cpf_key_hash=repeat('7',64) and phone_key_hash=repeat('8',64)
      and status='PENDING_DELIVERY'),
  'scrubbing expired challenge releases its partial unique phone/CPF slot'
);

-- Exercise recovery of a stale claim without ever dispatching to a provider.
insert into public.crm_empresas(id,name,slug) values
 ('a4444444-4444-4444-8444-444444444444','Patient OTP recovery test','patient-otp-recovery-test');
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled)
values('MOBIMEDICAL','MobiMedical','active',true,true)
on conflict(code) do update set status='active';
insert into public.devices(id,user_id,name,instance_name,provider,status)
select 'a2222222-2222-4222-8222-222222222222',user_id,'OTP recovery device','otp-recovery-test','uazapi','connected'
  from self_registration_test_subject;
insert into public.device_empresa_assignments(device_id,empresa_id)
values('a2222222-2222-4222-8222-222222222222','a4444444-4444-4444-8444-444444444444');
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members(empresa_id,user_id,role)
select 'a4444444-4444-4444-8444-444444444444',user_id,'operator'
  from self_registration_test_subject
on conflict (empresa_id,user_id) do update set active=true;
insert into public.agents(id,user_id,empresa_id,name,type,status)
select 'a3333333-3333-4333-8333-333333333333',user_id,'a4444444-4444-4444-8444-444444444444',
       'OTP recovery route','receptive','active'
  from self_registration_test_subject;
insert into public.agent_devices(agent_id,device_id,lifecycle)
values('a3333333-3333-4333-8333-333333333333','a2222222-2222-4222-8222-222222222222','active');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode)
select 'a4444444-4444-4444-8444-444444444444',id,'MOBIMEDICAL',
       'a3333333-3333-4333-8333-333333333333','https://clinic.invalid',true,'ACTIVE'
  from public.eva_products where code='MOBIMEDICAL';

insert into public.message_delivery_outbox(id,device_id,source,idempotency_key,content,status,provider_message_id)
values
 ('a5555555-5555-4555-8555-555555555555','a2222222-2222-4222-8222-222222222222',
  'clinic_self_registration_otp','patient-self-registration:a1111111-1111-4111-8111-111111111111:1','synthetic OTP', 'pending',null),
 ('a7777777-7777-4777-8777-777777777777','a2222222-2222-4222-8222-222222222222',
  'clinic_self_registration_otp','patient-self-registration:a6666666-6666-4666-8666-666666666666:1','synthetic OTP', 'sending',null),
 ('a9999999-9999-4999-8999-999999999999','a2222222-2222-4222-8222-222222222222',
  'clinic_self_registration_otp','patient-self-registration:aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa:1','synthetic OTP', 'pending',null),
 ('b5555555-b555-4555-8555-555555555555','a2222222-2222-4222-8222-222222222222',
  'clinic_self_registration_otp','patient-self-registration:b1111111-b111-4111-8111-111111111111:1','synthetic OTP', 'sent','synthetic-provider-message'),
 ('c5555555-c555-4555-8555-555555555555','a2222222-2222-4222-8222-222222222222',
  'clinic_self_registration_otp','patient-self-registration:c1111111-c111-4111-8111-111111111111:1','synthetic OTP', 'delivery_unknown',null);
insert into private.eva_patient_self_registration_challenges(
  id,challenge_sha256,full_name,phone,cpf_key_hash,phone_key_hash,request_ip_hash,
  consent_version,status,otp_sha256,delivery_generation,route_empresa_id,route_agent_id,device_id,
  delivery_outbox_id,expires_at,otp_issued_at,updated_at
) values
 ('a1111111-1111-4111-8111-111111111111',md5('stale-pending')||md5('stale-pending-2'),'Stale pending claim','5511999911111',repeat('1',64),repeat('2',64),repeat('3',64),
  'portal-patient-registration-v1','OTP_ISSUED',repeat('4',64),1,'a4444444-4444-4444-8444-444444444444','a3333333-3333-4333-8333-333333333333','a2222222-2222-4222-8222-222222222222',
  'a5555555-5555-4555-8555-555555555555',now()+interval '10 minutes',now()-interval '2 minutes',now()-interval '2 minutes'),
 ('a6666666-6666-4666-8666-666666666666',md5('ambiguous-sending')||md5('ambiguous-sending-2'),'Ambiguous sending claim','5511999922222',repeat('5',64),repeat('6',64),repeat('7',64),
  'portal-patient-registration-v1','OTP_ISSUED',repeat('8',64),1,'a4444444-4444-4444-8444-444444444444','a3333333-3333-4333-8333-333333333333','a2222222-2222-4222-8222-222222222222',
  'a7777777-7777-4777-8777-777777777777',now()+interval '10 minutes',now()-interval '2 minutes',now()-interval '2 minutes'),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',md5('recent-pending')||md5('recent-pending-2'),'Recent pending claim','5511999933333',repeat('9',64),repeat('a',64),repeat('b',64),
  'portal-patient-registration-v1','OTP_ISSUED',repeat('c',64),1,'a4444444-4444-4444-8444-444444444444','a3333333-3333-4333-8333-333333333333','a2222222-2222-4222-8222-222222222222',
  'a9999999-9999-4999-8999-999999999999',now()+interval '10 minutes',now(),now()),
 ('b1111111-b111-4111-8111-111111111111',md5('confirmed-sent')||md5('confirmed-sent-2'),'Confirmed sent claim','5511999944444',repeat('d',64),repeat('e',64),repeat('f',64),
  'portal-patient-registration-v1','OTP_ISSUED',repeat('1',64),1,'a4444444-4444-4444-8444-444444444444','a3333333-3333-4333-8333-333333333333','a2222222-2222-4222-8222-222222222222',
  'b5555555-b555-4555-8555-555555555555',now()+interval '10 minutes',now()-interval '2 minutes',now()-interval '2 minutes'),
 ('c1111111-c111-4111-8111-111111111111',md5('unknown-delivery')||md5('unknown-delivery-2'),'Unknown delivery claim','5511999955555',repeat('2',64),repeat('3',64),repeat('4',64),
  'portal-patient-registration-v1','OTP_ISSUED',repeat('5',64),1,'a4444444-4444-4444-8444-444444444444','a3333333-3333-4333-8333-333333333333','a2222222-2222-4222-8222-222222222222',
  'c5555555-c555-4555-8555-555555555555',now()+interval '10 minutes',now()-interval '2 minutes',now()-interval '2 minutes');

select has_function('public','eva_patient_self_registration_otp_recover_pending',array['uuid','text'],
  'stale, never-sent OTP claims have a dedicated recovery command');
select ok(
  has_function_privilege('service_role','public.eva_patient_self_registration_otp_recover_pending(uuid,text)','execute')
  and not has_function_privilege('anon','public.eva_patient_self_registration_otp_recover_pending(uuid,text)','execute')
  and not has_function_privilege('authenticated','public.eva_patient_self_registration_otp_recover_pending(uuid,text)','execute'),
  'OTP pending recovery remains server-only'
);
create temp table stale_otp_candidate as
select candidate from public.eva_patient_self_registration_otp_candidates(10) as candidates(candidate)
where candidate->>'challenge_id'='a1111111-1111-4111-8111-111111111111';
select is((select (candidate->>'recover_pending')::boolean from stale_otp_candidate),true,
  'only an aged linked pending outbox is offered for safe OTP recovery');
create temp table stale_otp_recovery as
select public.eva_patient_self_registration_otp_recover_pending(
  'a1111111-1111-4111-8111-111111111111',repeat('d',64)
) as result;
select is((select result->>'outcome' from stale_otp_recovery),'READY',
  'stale pending claim is atomically replaced with a fresh OTP and outbox');
select is((select result->>'idempotency_key' from stale_otp_recovery),
  'patient-self-registration:a1111111-1111-4111-8111-111111111111:2',
  'recovery advances to a new generation and idempotency key');
select is((select status from public.message_delivery_outbox where id='a5555555-5555-4555-8555-555555555555'),
  'cancelled','old pending outbox is cancelled before retry');
select ok(
  (select challenge.delivery_generation=2 and challenge.otp_sha256=repeat('d',64)
      and old_outbox.status='cancelled' and new_outbox.status='pending'
      and new_outbox.idempotency_key='patient-self-registration:'||challenge.id::text||':2'
   from private.eva_patient_self_registration_challenges challenge
   join public.message_delivery_outbox old_outbox on old_outbox.id='a5555555-5555-4555-8555-555555555555'
   join public.message_delivery_outbox new_outbox on new_outbox.id=challenge.delivery_outbox_id
   where challenge.id='a1111111-1111-4111-8111-111111111111'),
  'challenge and fresh pending outbox commit together while no message is dispatched'
);
create temp table ambiguous_otp_recovery as
select public.eva_patient_self_registration_otp_recover_pending(
  'a6666666-6666-4666-8666-666666666666',repeat('e',64)
) as result;
select is((select result->>'outcome' from ambiguous_otp_recovery),'UNAVAILABLE',
  'sending status is never treated as safe to resend');
select ok(
  (select challenge.delivery_generation=1 and challenge.otp_sha256=repeat('8',64)
      and outbox.status='sending'
   from private.eva_patient_self_registration_challenges challenge
   join public.message_delivery_outbox outbox on outbox.id=challenge.delivery_outbox_id
   where challenge.id='a6666666-6666-4666-8666-666666666666'),
  'ambiguous sending claim is unchanged by recovery'
);
create temp table recent_otp_recovery as
select public.eva_patient_self_registration_otp_recover_pending(
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',repeat('f',64)
) as result;
select is((select result->>'outcome' from recent_otp_recovery),'UNAVAILABLE',
  'recent pending claim is not concurrently rotated');
select ok(
  (select challenge.delivery_generation=1 and challenge.otp_sha256=repeat('c',64)
      and outbox.status='pending'
   from private.eva_patient_self_registration_challenges challenge
   join public.message_delivery_outbox outbox on outbox.id=challenge.delivery_outbox_id
   where challenge.id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'),
  'recent claim and pending outbox are unchanged by recovery'
);
create temp table sent_otp_recovery as
select public.eva_patient_self_registration_otp_recover_pending(
  'b1111111-b111-4111-8111-111111111111',repeat('6',64)
) as result;
select is((select result->>'outcome' from sent_otp_recovery),'UNAVAILABLE',
  'confirmed sent OTP is never sent a second time');
select ok(
  (select challenge.delivery_generation=1 and challenge.otp_sha256=repeat('1',64)
      and outbox.status='sent' and outbox.provider_message_id='synthetic-provider-message'
   from private.eva_patient_self_registration_challenges challenge
   join public.message_delivery_outbox outbox on outbox.id=challenge.delivery_outbox_id
   where challenge.id='b1111111-b111-4111-8111-111111111111'),
  'confirmed sent claim remains unchanged by recovery'
);
create temp table unknown_otp_recovery as
select public.eva_patient_self_registration_otp_recover_pending(
  'c1111111-c111-4111-8111-111111111111',repeat('7',64)
) as result;
select is((select result->>'outcome' from unknown_otp_recovery),'UNAVAILABLE',
  'unknown delivery is never assumed safe to resend');
select ok(
  (select challenge.delivery_generation=1 and challenge.otp_sha256=repeat('5',64)
      and outbox.status='delivery_unknown'
   from private.eva_patient_self_registration_challenges challenge
   join public.message_delivery_outbox outbox on outbox.id=challenge.delivery_outbox_id
   where challenge.id='c1111111-c111-4111-8111-111111111111'),
  'unknown delivery claim remains unchanged by recovery'
);

select * from finish();
rollback;
