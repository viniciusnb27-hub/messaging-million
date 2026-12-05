-- MobiMedical pelo WhatsApp (20261028560000, flag eva.whatsapp_cadastro_chat).
-- Sintético, só rollback, sem provedor: cadastro pelo chat pelas mesmas peças do portal,
-- CPF/PIN/nascimento nunca fora das tabelas private e nunca no ledger, PIN com o mesmo
-- hash do portal, dispositivo nativo de 10 minutos aceito pelo portão do checkout,
-- pagamento confirmado, follow-up e limpeza. Rota do autocadastro como em
-- eva_patient_registration_cpf_in_use.test.sql.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

insert into auth.users(id,aud,role,phone,phone_confirmed_at,email,raw_app_meta_data,created_at,updated_at) values
 ('c1a00000-0000-4000-8000-000000000001','authenticated','authenticated','5511999000201',now(),null,'{}',now(),now());
insert into public.crm_empresas(id,name,slug) values
 ('c1a10000-0000-4000-8000-000000000001','WhatsApp chat registration test','whatsapp-chat-registration-test');
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled)
 values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active';
update public.eva_clinic_product_config
   set metadata=coalesce(metadata,'{}'::jsonb)-'patientRegistrationAgentId'-'patientRegistrationDeviceId'
 where provider_key='MOBIMEDICAL' and metadata ? 'patientRegistrationDeviceId';
insert into public.profiles(id,name,active) values('c1a00000-0000-4000-8000-000000000001','Synthetic sender owner',true)
 on conflict(id) do update set active=true;
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('c1a10000-0000-4000-8000-000000000001', 'c1a00000-0000-4000-8000-000000000001', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status,restrictions,crm_enabled,followup_max) values
 ('c1a30000-0000-4000-8000-000000000001','c1a00000-0000-4000-8000-000000000001',
  'c1a10000-0000-4000-8000-000000000001','Synthetic registration sender','receptive','active',
  'PATIENT_SELF_REGISTRATION_OTP_ONLY',false,0),
 ('c1a30000-0000-4000-8000-000000000002','c1a00000-0000-4000-8000-000000000001',
  'c1a10000-0000-4000-8000-000000000001','Synthetic sales agent','receptive','active',null,false,0);
insert into public.devices(id,user_id,name,instance_name,provider,status,api_url) values
 ('c1a20000-0000-4000-8000-000000000001','c1a00000-0000-4000-8000-000000000001',
  'Synthetic sender','whatsapp-chat-registration-test','uazapi','connected','https://provider.invalid'),
 ('c1a20000-0000-4000-8000-000000000002','c1a00000-0000-4000-8000-000000000001',
  'Synthetic sales chip','whatsapp-chat-sales-test','uazapi','connected','https://provider.invalid');
insert into public.device_empresa_assignments(device_id,empresa_id) values
 ('c1a20000-0000-4000-8000-000000000001','c1a10000-0000-4000-8000-000000000001'),
 ('c1a20000-0000-4000-8000-000000000002','c1a10000-0000-4000-8000-000000000001');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
select 'c1a10000-0000-4000-8000-000000000001',id,'MOBIMEDICAL','c1a30000-0000-4000-8000-000000000002','https://clinic.invalid',true,'ACTIVE',
       jsonb_build_object('patientRegistrationAgentId','c1a30000-0000-4000-8000-000000000001',
                          'patientRegistrationDeviceId','c1a20000-0000-4000-8000-000000000001')
  from public.eva_products where code='MOBIMEDICAL';
insert into private.eva_patient_auth_rollout(singleton,enabled_at,release_sha,actor_user_id)
 values(true,now(),repeat('a',40),'c1a00000-0000-4000-8000-000000000001')
 on conflict(singleton) do update set enabled_at=excluded.enabled_at,
   release_sha=excluded.release_sha,actor_user_id=excluded.actor_user_id;
insert into public.conversations(id,agent_id,device_id,empresa_id,contact_number,status) values
 ('c1a40000-0000-4000-8000-000000000001','c1a30000-0000-4000-8000-000000000002','c1a20000-0000-4000-8000-000000000002',
  'c1a10000-0000-4000-8000-000000000001','5511999000211','active'),
 ('c1a40000-0000-4000-8000-000000000002','c1a30000-0000-4000-8000-000000000002','c1a20000-0000-4000-8000-000000000002',
  'c1a10000-0000-4000-8000-000000000001','5511999000212','active');
insert into public.messages(id,conversation_id,role,content) values
 ('c1a50000-0000-4000-8000-000000000001','c1a40000-0000-4000-8000-000000000001','user','[CPF recebido]'),
 ('c1a50000-0000-4000-8000-000000000002','c1a40000-0000-4000-8000-000000000001','assistant','Olá');

-- 1. Desenho: flag OFF, tabelas fechadas, RPCs só service_role.
select is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.whatsapp_cadastro_chat'),
  false,'the flag is born off');
select ok(not has_table_privilege('authenticated','private.eva_whatsapp_chat_sessions','select')
  and not has_table_privilege('service_role','private.eva_whatsapp_chat_sessions','select')
  and not has_table_privilege('service_role','private.eva_whatsapp_chat_sealed_inputs','select')
  and (select relrowsecurity from pg_class where oid='private.eva_whatsapp_chat_sessions'::regclass)
  and (select relrowsecurity from pg_class where oid='private.eva_whatsapp_chat_sealed_inputs'::regclass),
  'session and sealed inputs are private, with RLS and no grant');
select ok(not exists(
  select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
   where n.nspname='public' and p.proname like 'eva_whatsapp_chat_%'
     and (has_function_privilege('anon',p.oid,'execute') or has_function_privilege('authenticated',p.oid,'execute')
       or not has_function_privilege('service_role',p.oid,'execute'))),
  'every public chat RPC runs only for service_role');
select ok((select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace
   where n.nspname='public' and p.proname like 'eva_whatsapp_chat_%' and p.prosecdef
     and coalesce(array_to_string(p.proconfig,','),'') like '%search_path=%')=23,
  'the 23 chat RPCs (20 + eva_whatsapp_chat_account_status, F13 forward-fix, + eva_whatsapp_chat_aceite_fidelidade, + eva_whatsapp_chat_venda_pix) are SECURITY DEFINER with a fixed search_path');

select set_config('request.jwt.claims','{"role":"authenticated"}',true);
select throws_ok($$select public.eva_whatsapp_chat_session_load('c1a40000-0000-4000-8000-000000000001')$$,
  '42501','whatsapp_chat_denied','a patient session cannot read the chat state');
select set_config('request.jwt.claims','{"role":"service_role"}',true);

select is(public.eva_whatsapp_chat_intercept_context('c1a20000-0000-4000-8000-000000000002','5511999000211'),
  '{"enabled": false}'::jsonb,'flag off: the webhook leaves the text untouched');
select is(public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000001','{"step":"ASK_NAME"}'),
  '{"enabled": false}'::jsonb,'flag off: nothing is saved');
select is(public.eva_whatsapp_chat_seal('c1a50000-0000-4000-8000-000000000001','CPF','52998224725'),
  false,'flag off: nothing is sealed');
select is((select count(*)::integer from private.eva_whatsapp_chat_sessions),0,'flag off: no session row');

insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled)
values('c1a10000-0000-4000-8000-000000000001','eva.whatsapp_cadastro_chat',true);

-- 2. Valor lacrado: só mensagem do cliente, lido uma vez.
select is(public.eva_whatsapp_chat_seal('c1a50000-0000-4000-8000-000000000002','CPF','52998224725'),
  false,'an assistant message is never sealed');
select is(public.eva_whatsapp_chat_seal('c1a50000-0000-4000-8000-000000000001','CPF','529.982.247-25'),
  true,'the CPF taken out of a customer message is sealed');
select is(public.eva_whatsapp_chat_unseal('c1a50000-0000-4000-8000-000000000001'),
  '{"kind": "CPF", "value": "529.982.247-25"}'::jsonb,'the step reads it once');
select is(public.eva_whatsapp_chat_unseal('c1a50000-0000-4000-8000-000000000001'),
  null,'and it is gone after the read');

-- 3. Passos do cadastro.
select is(public.eva_whatsapp_chat_intercept_context('c1a20000-0000-4000-8000-000000000002','5511999000211'),
  '{"step": null, "active": false, "enabled": true}'::jsonb,'flag on, no registration yet');
select is(public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000001',
  '{"flow":"REGISTRATION","step":"ASK_NAME","touch":true}')#>>'{session,step}','ASK_NAME','the registration starts');
select is(public.eva_whatsapp_chat_intercept_context('c1a20000-0000-4000-8000-000000000002','11999000211')->>'step',
  'ASK_NAME','the webhook finds the step by the canonical phone');
select is((select count(*)::integer from public.eva_event_ledger where event_type='whatsapp.chat.session.started'
  and payload->>'channel'='whatsapp' and empresa_id='c1a10000-0000-4000-8000-000000000001'),1,
  'the Flow sees "cadastro pelo chat" (channel whatsapp)');
select throws_ok($$select public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000001','{"fullName":"M4ria"}')$$,
  '22023','whatsapp_chat_name_invalid','a name with digits is refused');
select throws_ok($$select public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000001','{"secret":"x"}')$$,
  '22023','whatsapp_chat_patch_invalid','unknown keys are refused');
select is(public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000001',
  '{"fullName":"  Maria   Souza ","step":"ASK_BIRTH_DATE"}')#>>'{session,fullName}','Maria Souza','the name is normalized');
select throws_ok(format($$select public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000001','{"birthDate":"%s"}')$$,
  ((now() at time zone 'America/Sao_Paulo')::date - interval '17 years')::date),
  '22023','whatsapp_chat_birth_date_invalid','the account holder must be 18 or older');
select is(public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000001',
  '{"birthDate":"1983-07-14","step":"ASK_CPF"}')#>>'{session,hasBirthDate}','true','the birth date is kept only as a draft');
select throws_ok($$select public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000001','{"cpf":"52998224726"}')$$,
  '22023','whatsapp_chat_cpf_invalid','an invalid CPF is refused');
create temp table chat_saved as select public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000001',
  '{"cpf":"529.982.247-25","step":"ASK_DEPENDENTS"}') as value;
select is((select value->>'cpfStatus' from chat_saved),'FREE','a new CPF is free');
select ok((select value::text not like '%52998224725%' and value::text not like '%1983%' from chat_saved),
  'the state given back to the Edge has no CPF and no birth date');
select is(public.eva_whatsapp_chat_intercept_context('c1a20000-0000-4000-8000-000000000002','5511999000211')->>'step',
  'ASK_DEPENDENTS','the step advanced');
select throws_ok($$select public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000001','{"draftDependentCpf":"11144477735"}')$$,
  '22023','whatsapp_chat_cpf_invalid','a dependent CPF needs the dependent name first');
select is(public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000001',
  '{"draftDependent":{"name":"João Souza","birthDate":"2015-10-10"},"step":"DEP_CPF"}')#>>'{session,draftDependentName}',
  'João Souza','the dependent name is kept; the birth date is only checked');
select ok((select draft_dependent::text not like '%2015%' from private.eva_whatsapp_chat_sessions
  where conversation_id='c1a40000-0000-4000-8000-000000000001'),'the dependent birth date is not stored');
select throws_ok($$select public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000001','{"draftDependentCpf":"52998224725"}')$$,
  '22023','whatsapp_chat_dependent_duplicate','the holder CPF is not a dependent');
select is(public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000001',
  '{"draftDependentCpf":"111.444.777-35","step":"DEP_PHONE"}')#>>'{session,step}','DEP_PHONE','the dependent CPF waits for the phone');
select throws_ok($$select public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000001','{"addDependent":{"phone":""}}')$$,
  '22023','patient_dependent_phone_required','every dependent has a mobile phone (owner''s rule)');
select throws_ok($$select public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000001','{"addDependent":{"phone":"1133334444"}}')$$,
  '22023','patient_dependent_phone_invalid','a landline is not a mobile phone');
select is(jsonb_array_length(public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000001',
  '{"addDependent":{"phone":"SAME"},"step":"ASK_DEPENDENTS"}')#>'{session,dependents}'),1,
  'a minor without a phone uses the holder''s mobile');
select is((select dependents->0->>'phone' from private.eva_whatsapp_chat_sessions
  where conversation_id='c1a40000-0000-4000-8000-000000000001'),'5511999000211','stored as the canonical mobile');
select is(public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000001',
  jsonb_build_object('consentTextSha256',repeat('d',64),'step','PIN_CREATE'))#>>'{session,consentAccepted}','true','"Autorizo" is recorded');
select is((select payload->>'consentVersion'||':'||(payload->>'consentTextSha256') from public.eva_event_ledger
  where event_type='whatsapp.chat.consent.accepted'),'portal-patient-registration-v2:'||repeat('d',64),
  'the acceptance carries the consent version and the hash of the text shown');
select is(public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000001',
  jsonb_build_object('pinPendingSecret',repeat('a',64),'step','PIN_CONFIRM'))#>>'{session,pinPending}','true','the first PIN is kept hashed');
select ok((select pin_pending_hash ~ '^[$]2[abxy][$]10[$]' from private.eva_whatsapp_chat_sessions
  where conversation_id='c1a40000-0000-4000-8000-000000000001'),'as bcrypt cost 10');
select is(public.eva_whatsapp_chat_pin_pending_matches('c1a40000-0000-4000-8000-000000000001',repeat('b',64)),false,
  'a different confirmation does not match');
select is(public.eva_whatsapp_chat_pin_pending_matches('c1a40000-0000-4000-8000-000000000001',repeat('a',64)),true,
  'the same PIN matches');

-- 4. Cadastro pelas peças do portal.
create temp table chat_reserved as select public.eva_whatsapp_chat_registration_reserve('c1a40000-0000-4000-8000-000000000001') as value;
select is((select value->>'outcome' from chat_reserved),'RESERVED','the verified challenge is reserved');
select is((select value->>'phone' from chat_reserved),'+5511999000211','for the phone of this conversation');
select is((select status||':'||consent_version from private.eva_patient_self_registration_challenges
  where id=(select (value->>'challengeId')::uuid from chat_reserved)),'VERIFIED:portal-patient-registration-v2',
  'a VERIFIED challenge, consent v2');
select is((select channel||':'||consent_version from private.eva_patient_self_registration_consents
  where challenge_id=(select (value->>'challengeId')::uuid from chat_reserved)),'WHATSAPP_CHAT:portal-patient-registration-v2',
  'the consent row of the portal, channel WHATSAPP_CHAT');
select is((select value->>'challengeId' from (select public.eva_whatsapp_chat_registration_reserve('c1a40000-0000-4000-8000-000000000001') as value) r),
  (select value->>'challengeId' from chat_reserved),'reserving again replays the same challenge');
select is(public.eva_patient_auth_before_user_created(jsonb_build_object('user',jsonb_build_object(
  'phone','+5511999000211','app_metadata',jsonb_build_object('eva_patient_self_registration_challenge_id',
  (select value->>'challengeId' from chat_reserved))))),'{}'::jsonb,'the Auth hook accepts the WhatsApp phone of this challenge');
select ok(public.eva_patient_auth_before_user_created(jsonb_build_object('user',jsonb_build_object(
  'phone','+5511999000299','app_metadata',jsonb_build_object('eva_patient_self_registration_challenge_id',
  (select value->>'challengeId' from chat_reserved))))) ? 'error','and refuses any other phone');

insert into auth.users(id,aud,role,phone,phone_confirmed_at,raw_app_meta_data,created_at,updated_at)
select 'c1a00000-0000-4000-8000-000000000002','authenticated','authenticated','5511999000211',now(),
  jsonb_build_object('eva_patient_native_registration',true,'eva_patient_self_registration_challenge_id',value->>'challengeId',
    'eva_whatsapp_chat_session_id',value->>'sessionId'),now(),now()
  from chat_reserved;
select is(public.eva_whatsapp_chat_registration_complete('c1a40000-0000-4000-8000-000000000001',
  'c1a00000-0000-4000-8000-000000000002',repeat('b',64))->>'outcome','UNAVAILABLE','a PIN other than the confirmed one is refused');
create temp table chat_done as select public.eva_whatsapp_chat_registration_complete('c1a40000-0000-4000-8000-000000000001',
  'c1a00000-0000-4000-8000-000000000002',repeat('a',64)) as value;
select is((select value->>'outcome' from chat_done),'COMPLETED','the patient is created');
select is((select cpf_digits||':'||identity_source||':'||regexp_replace(phone,'[^0-9]','','g') from public.eva_identity_profiles
  where user_id='c1a00000-0000-4000-8000-000000000002'),'52998224725:portal_self_registration:5511999000211',
  'by the same function as the portal: the CPF lives only in the patient identity');
select ok((select extensions.crypt(repeat('a',64),pin_hash)=pin_hash and pin_version=1 and empresa_id='c1a10000-0000-4000-8000-000000000001'
  from private.eva_patient_auth_accounts where user_id='c1a00000-0000-4000-8000-000000000002'),
  'the account PIN uses the portal hash (bcrypt of the PIN secret)');
select ok(private.eva_patient_auth_eligible('c1a00000-0000-4000-8000-000000000002')
  and private.eva_patient_auth_scoped('c1a00000-0000-4000-8000-000000000002','c1a10000-0000-4000-8000-000000000001'),
  'the new account is a regular portal account (CPF + PIN login works)');
select is((select count(*)::integer from private.eva_patient_self_registration_consents
  where user_id='c1a00000-0000-4000-8000-000000000002' and completed_at is not null and channel='WHATSAPP_CHAT'),1,
  'the registration consent is closed with the user');
select is((select string_agg(channel,',') from (
  select a.channel from private.eva_patient_privacy_acceptances a where a.user_id='c1a00000-0000-4000-8000-000000000002'
  union all select t.channel from private.eva_patient_terms_acceptances t where t.user_id='c1a00000-0000-4000-8000-000000000002') x),
  'WHATSAPP_CHAT,WHATSAPP_CHAT','the current Privacy Policy and Terms of Use are accepted, with version and hash');
select ok((select a.version_id=v.version_id and a.content_sha256=v.content_sha256
  from private.eva_patient_terms_acceptances a,
   lateral (select * from private.eva_patient_terms_versions where effective_at<=now() order by effective_at desc, version_id desc limit 1) v
  where a.user_id='c1a00000-0000-4000-8000-000000000002'),'the accepted terms are the current version');
select ok((select full_name is null and birth_date is null and cpf_digits is null and pin_pending_hash is null
  and user_id='c1a00000-0000-4000-8000-000000000002' from private.eva_whatsapp_chat_sessions
  where conversation_id='c1a40000-0000-4000-8000-000000000001'),'the chat draft is erased once the patient exists');
select is((select status from private.eva_patient_self_registration_challenges
  where id=(select (value->>'challengeId')::uuid from chat_reserved)),'COMPLETED','the challenge is completed and scrubbed');
select is((select count(*)::integer from public.eva_event_ledger where event_type in
  ('whatsapp.chat.registration.completed','whatsapp.chat.pin.created')),2,'the Flow sees registration and PIN created');
select ok(not exists(select 1 from public.eva_event_ledger where event_type like 'whatsapp.chat.%'
  and (payload::text like '%52998224725%' or payload::text like '%11144477735%' or payload::text like '%1983%'
    or payload::text like '%5511999000211%' or payload::text like '%Maria%')),
  'no CPF, birth date, phone or name ever reaches the ledger');
select is(public.eva_whatsapp_chat_session_load('c1a40000-0000-4000-8000-000000000001')#>>'{session,authorized}','true',
  'the holder phone authorizes sensitive actions');

-- 5. Deduplicação: o mesmo CPF em outra conversa liga à conta e pede o PIN.
select is(public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000002','{"cpf":"52998224725","step":"ASK_DEPENDENTS"}')->>'cpfStatus',
  'OTHER_ACCOUNT','a CPF that already has an account is recognised');
select ok((select cpf_digits is null and user_id='c1a00000-0000-4000-8000-000000000002' from private.eva_whatsapp_chat_sessions
  where conversation_id='c1a40000-0000-4000-8000-000000000002'),'and is not stored again');
select is(public.eva_whatsapp_chat_session_load('c1a40000-0000-4000-8000-000000000002')#>>'{session,authorized}','false',
  'another phone is not authorized without the PIN');
select is(public.eva_whatsapp_chat_registration_reserve('c1a40000-0000-4000-8000-000000000002')->>'outcome','INCOMPLETE',
  'and cannot register again');
select is(public.eva_whatsapp_chat_pin_verify('c1a40000-0000-4000-8000-000000000002',repeat('9',64)),
  '{"outcome": "WRONG", "remaining": 4}'::jsonb,'a wrong PIN counts');
select is(public.eva_whatsapp_chat_pin_verify('c1a40000-0000-4000-8000-000000000002',repeat('a',64))->>'outcome','OK','the right PIN');
select is(public.eva_whatsapp_chat_session_load('c1a40000-0000-4000-8000-000000000002')#>>'{session,authorized}','true',
  'authorizes for 15 minutes');
select is(public.eva_whatsapp_chat_otp_issue('c1a40000-0000-4000-8000-000000000001')->>'outcome','HOLDER_PHONE',
  'the registered WhatsApp (safe number) never needs a code');
select is((select x from (select public.eva_whatsapp_chat_pin_verify('c1a40000-0000-4000-8000-000000000002',repeat('9',64))->>'outcome' x
  from generate_series(1,5)) r order by x limit 1),'LOCKED','five wrong PINs lock');
select is((select failed_pin_attempts from private.eva_patient_auth_accounts where user_id='c1a00000-0000-4000-8000-000000000002'),
  5,'the lock is kept on the account (the same counter as the portal)');
select public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000002','{"cancel":true}');
select is(public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000002','{"cpf":"52998224725","step":"ASK_DEPENDENTS"}')->>'cpfStatus',
  'OTHER_ACCOUNT','a new chat session finds the same account');
select is(public.eva_whatsapp_chat_pin_verify('c1a40000-0000-4000-8000-000000000002',repeat('a',64))->>'outcome','LOCKED',
  'starting over never gives more attempts, not even with the right PIN');
select public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000002','{"cpf":"52998224725"}');
select public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000002','{"cpf":"52998224725"}');
select public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000002','{"cpf":"52998224725"}');
select throws_ok($$select public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000002','{"cpf":"52998224725"}')$$,
  '22023','whatsapp_chat_cpf_rate_limited','at most 5 CPF lookups per conversation in 24 hours, across sessions');

-- 6. Outro número: código no WhatsApp cadastrado. Número seguro: PIN novo direto, sem código.
select is(public.eva_whatsapp_chat_pin_reset('c1a40000-0000-4000-8000-000000000002',repeat('c',64))->>'outcome','UNAVAILABLE',
  'another number cannot set a new PIN without the code');
create temp table chat_otp as select public.eva_whatsapp_chat_otp_issue('c1a40000-0000-4000-8000-000000000002') as value;
select ok((select value->>'outcome'='ISSUED' and value->>'code' ~ '^[0-9]{6}$' and value->>'destination'='+5511999000211'
  and value->>'destinationHint'='0211' from chat_otp),'from another number, a 6-digit code goes to the registered WhatsApp');
select ok((select otp_sha256<>(select value->>'code' from chat_otp) from private.eva_whatsapp_chat_sessions
  where conversation_id='c1a40000-0000-4000-8000-000000000002'),'only its digest is stored');
select is(public.eva_whatsapp_chat_otp_verify('c1a40000-0000-4000-8000-000000000002','000000')->>'outcome',
  case when (select value->>'code' from chat_otp)='000000' then 'OK' else 'WRONG' end,'a wrong code counts');
select is(public.eva_whatsapp_chat_otp_verify('c1a40000-0000-4000-8000-000000000002',(select value->>'code' from chat_otp))->>'outcome',
  case when (select value->>'code' from chat_otp)='000000' then 'EXPIRED' else 'OK' end,'the right code is accepted');
select is(public.eva_whatsapp_chat_session_load('c1a40000-0000-4000-8000-000000000002')#>>'{session,authorized}','true',
  'the code from the registered WhatsApp authorizes like the PIN');
select is(public.eva_whatsapp_chat_pin_reset('c1a40000-0000-4000-8000-000000000001',repeat('c',64))->>'outcome','UNAVAILABLE',
  'the new PIN must be confirmed first');
select public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000001',
  jsonb_build_object('pinPendingSecret',repeat('c',64),'step','PIN_NEW_CONFIRM','flow','PIN_RESET'));
select is(public.eva_whatsapp_chat_pin_reset('c1a40000-0000-4000-8000-000000000001',repeat('c',64))->>'outcome','OK',
  'on the safe number the PIN is reset with no code');
select ok((select extensions.crypt(repeat('c',64),pin_hash)=pin_hash and pin_version=2
  from private.eva_patient_auth_accounts where user_id='c1a00000-0000-4000-8000-000000000002'),'with the portal hash');
select is((select count(*)::integer from public.eva_event_ledger where event_type='whatsapp.chat.pin.reset'),1,'and the Flow sees it');

-- 6b. Regressão (produção, trem 31): contas do portal/chat têm auth.users.phone VAZIO; o telefone
-- cadastrado mora em eva_identity_profiles.phone. O número cadastrado continua sendo o número
-- seguro e o código de outro número sai para o telefone do perfil.
update auth.users set phone=null where id='c1a00000-0000-4000-8000-000000000002';
select is(public.eva_whatsapp_chat_session_load('c1a40000-0000-4000-8000-000000000001')#>>'{session,holderPhone}','true',
  'with an empty Auth phone, the registered WhatsApp is still the safe number (no PIN, no code)');
select is(public.eva_whatsapp_chat_otp_issue('c1a40000-0000-4000-8000-000000000001')->>'outcome','HOLDER_PHONE',
  'and it never needs a code');
select is(public.eva_whatsapp_chat_session_load('c1a40000-0000-4000-8000-000000000002')#>>'{session,holderPhone}','false',
  'another number is still not the safe number');
create temp table chat_otp_profile as select public.eva_whatsapp_chat_otp_issue('c1a40000-0000-4000-8000-000000000002') as value;
select ok((select value->>'outcome'='ISSUED' and value->>'code' ~ '^[0-9]{6}$' and value->>'destination'='+5511999000211'
  from chat_otp_profile),'from another number the code is issued to the phone of the patient profile, not the empty Auth phone');
update auth.users set phone='5511999000211' where id='c1a00000-0000-4000-8000-000000000002';

-- 7. Sessão nativa do titular aceita pelo portão do checkout do portal.
select is(public.eva_whatsapp_chat_native_context('c1a40000-0000-4000-8000-000000000001')->>'needsCredential','true',
  'the first native sign-in sets the server credential');
select is(public.eva_whatsapp_chat_native_credential_mark('c1a40000-0000-4000-8000-000000000001'),true,'version marked');
select is((select native_credential_version from private.eva_patient_auth_accounts where user_id='c1a00000-0000-4000-8000-000000000002'),
  1,'credential version 1, as the portal sets it');
insert into auth.sessions(id,user_id,aal,created_at,updated_at) values
 ('c1a60000-0000-4000-8000-000000000001','c1a00000-0000-4000-8000-000000000002','aal1',now(),now()),
 ('c1a60000-0000-4000-8000-000000000002','c1a00000-0000-4000-8000-000000000002','aal1',now()-interval '10 minutes',now());
select is(public.eva_whatsapp_chat_device_open('c1a40000-0000-4000-8000-000000000001','c1a60000-0000-4000-8000-000000000002',
  repeat('e',64),encode(extensions.digest(repeat('f',64),'sha256'),'hex'))->>'outcome','REFUSED','an old session is refused');
select is(public.eva_whatsapp_chat_device_open('c1a40000-0000-4000-8000-000000000001','c1a60000-0000-4000-8000-000000000001',
  repeat('e',64),encode(extensions.digest(repeat('f',64),'sha256'),'hex'))->>'outcome','OPEN','a fresh session opens a 10-minute device');
select ok(private.eva_patient_plan_native_actor('c1a00000-0000-4000-8000-000000000002',
  jsonb_build_object('nativeSessionId','c1a60000-0000-4000-8000-000000000001','nativeProof',repeat('f',64))),
  'the portal checkout gate accepts the chat device (same proof)');
select ok((select otp_verified_at='epoch'::timestamptz and unlocked_until<=now()+interval '10 minutes'
  from private.eva_patient_auth_devices where token_hash=repeat('e',64)),'without a code: it never changes the PIN in the portal');
select is(public.eva_whatsapp_chat_device_close('c1a40000-0000-4000-8000-000000000001',repeat('e',64)),true,'closed after the call');
select ok(not private.eva_patient_plan_native_actor('c1a00000-0000-4000-8000-000000000002',
  jsonb_build_object('nativeSessionId','c1a60000-0000-4000-8000-000000000001','nativeProof',repeat('f',64))),
  'and no longer accepted');
select is(public.eva_whatsapp_chat_checkout_input('c1a40000-0000-4000-8000-000000000001')->>'outcome','NOT_AUTHORIZED',
  'no checkout without a plan');
select public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000001','{"planCode":"DUAL","flow":"CHECKOUT","step":"PLAN_CONFIRM"}');
select is(public.eva_whatsapp_chat_checkout_input('c1a40000-0000-4000-8000-000000000001'),
  '{"outcome": "READY", "planCode": "DUAL", "dependentCpfs": ["11144477735"], "dependentPhones": ["5511999000211"]}'::jsonb,
  'the plan, the dependent CPFs and phones go only to the portal checkout');
select is(jsonb_typeof(public.eva_whatsapp_chat_plan_options('c1a40000-0000-4000-8000-000000000001')),'array',
  'plan options come from the approved plan terms');

-- 8. Pagamento confirmado e boas-vindas.
select public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000001','{"checkoutStatus":"CREATED","step":"AWAITING_PAYMENT"}');
select is((select count(*)::integer from public.eva_event_ledger where event_type='whatsapp.chat.payment_link.created'),1,
  'the Flow sees the payment link');
insert into public.pipelines(id,name,owner_id,empresa_id)
values ('c1a70000-0000-4000-8000-000000000001','Chat pipeline','c1a00000-0000-4000-8000-000000000001','c1a10000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id)
values ('c1a71000-0000-4000-8000-000000000001','c1a70000-0000-4000-8000-000000000001','Patients','c1a10000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name) values
 ('c1a72000-0000-4000-8000-000000000001','c1a10000-0000-4000-8000-000000000001','c1a70000-0000-4000-8000-000000000001',
  'c1a71000-0000-4000-8000-000000000001','Synthetic holder');
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status) values
 ('c1a10000-0000-4000-8000-000000000001','c1a72000-0000-4000-8000-000000000001','c1a00000-0000-4000-8000-000000000002','ACTIVE');
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,document,source_lead_id)
values ('c1a73000-0000-4000-8000-000000000001','c1a10000-0000-4000-8000-000000000001','person','Synthetic holder','52998224725',
  'c1a72000-0000-4000-8000-000000000001');
insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents)
values ('c1a74000-0000-4000-8000-000000000001','c1a10000-0000-4000-8000-000000000001','c1a73000-0000-4000-8000-000000000001',
  'c1a72000-0000-4000-8000-000000000001','chat-dual','active',5990);
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status)
values ('c1a75000-0000-4000-8000-000000000001','c1a10000-0000-4000-8000-000000000001','c1a74000-0000-4000-8000-000000000001',
  1,current_date,5990,'paid');
insert into public.eva_finance_payments(id,empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at,raw_event_id)
values ('c1a76000-0000-4000-8000-000000000001','c1a10000-0000-4000-8000-000000000001','c1a75000-0000-4000-8000-000000000001',
  'asaas','chat-payment','confirmed',5990,now(),'chat-event');
insert into private.eva_finance_asaas_event_inbox(id,empresa_id,account_ref,event_id,normalized_event)
values ('c1a77000-0000-4000-8000-000000000001','c1a10000-0000-4000-8000-000000000001','fixture-account','chat-event',
  '{"eventType":"PAYMENT_RECEIVED","paymentStatus":"RECEIVED","paymentId":"chat-payment","grossAmountCents":5990,"category":"RECEIVED"}');
insert into public.eva_clinic_entitlements(id,empresa_id,product_id,client_id,entitlement_type,status,remaining_uses,valid_until,source_ref)
select 'c1a78000-0000-4000-8000-000000000001','c1a10000-0000-4000-8000-000000000001',id,'c1a72000-0000-4000-8000-000000000001',
  'PA','ACTIVE',2,now()+interval '1 month','asaas:chat-holder' from public.eva_products where code='MOBIMEDICAL';
insert into private.eva_clinic_received_entitlements(entitlement_id,payment_id,inbox_id)
values ('c1a78000-0000-4000-8000-000000000001','c1a76000-0000-4000-8000-000000000001','c1a77000-0000-4000-8000-000000000001');
select ok((select paid_at is not null and step='PAID' and dependents='[]'::jsonb from private.eva_whatsapp_chat_sessions
  where conversation_id='c1a40000-0000-4000-8000-000000000001'),'the paid benefit marks the chat session (dependent CPFs erased)');
select is((select count(*)::integer from public.eva_event_ledger where event_type='whatsapp.chat.payment.confirmed'),1,
  'the Flow sees the payment');
select is((select kind from public.eva_whatsapp_chat_followup_candidates(50)
  where conversation_id='c1a40000-0000-4000-8000-000000000001'),'WELCOME','the welcome is a follow-up candidate');
select is(public.eva_whatsapp_chat_followup_mark((select id from private.eva_whatsapp_chat_sessions
  where conversation_id='c1a40000-0000-4000-8000-000000000001'),'WELCOME'),true,'marked once');
select is(public.eva_whatsapp_chat_followup_mark((select id from private.eva_whatsapp_chat_sessions
  where conversation_id='c1a40000-0000-4000-8000-000000000001'),'WELCOME'),false,'never twice');

-- 9. Retomada, cancelamento e limpeza.
update private.eva_whatsapp_chat_sessions set flow='REGISTRATION', step='ASK_CPF', last_inbound_at=now()-interval '3 hours',
  user_id=null where conversation_id='c1a40000-0000-4000-8000-000000000002';
select is((select kind||':'||step from public.eva_whatsapp_chat_followup_candidates(50)
  where conversation_id='c1a40000-0000-4000-8000-000000000002'),'RESUME:ASK_CPF','who stopped answering is resumed at the same step');
select is(public.eva_whatsapp_chat_followup_mark((select id from private.eva_whatsapp_chat_sessions
  where conversation_id='c1a40000-0000-4000-8000-000000000002'),'RESUME'),true,'resume marked');
select is((select count(*)::integer from public.eva_whatsapp_chat_followup_candidates(50)
  where conversation_id='c1a40000-0000-4000-8000-000000000002'),0,'not again before 24 hours');
select public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000002','{"fullName":"Ana Lima"}');
select is(public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000002','{"cancel":true}')#>>'{session,status}',
  'CANCELLED','"cancelar" ends the registration');
select ok((select full_name is null and cpf_digits is null and dependents='[]'::jsonb from private.eva_whatsapp_chat_sessions
  where conversation_id='c1a40000-0000-4000-8000-000000000002'),'and erases the draft');
select public.eva_whatsapp_chat_session_save('c1a40000-0000-4000-8000-000000000002','{"fullName":"Ana Lima","step":"ASK_BIRTH_DATE"}');
update private.eva_whatsapp_chat_sessions set expires_at=now()-interval '1 minute' where conversation_id='c1a40000-0000-4000-8000-000000000002';
select public.eva_whatsapp_chat_session_load('c1a40000-0000-4000-8000-000000000002');
select ok((select status='EXPIRED' and full_name is null from private.eva_whatsapp_chat_sessions
  where conversation_id='c1a40000-0000-4000-8000-000000000002'),'an abandoned draft expires and is erased');

-- 10. Sem flag de novo: tudo para.
update private.eva_feature_flag_overrides set enabled=false where flag_key='eva.whatsapp_cadastro_chat';
select is(public.eva_whatsapp_chat_session_load('c1a40000-0000-4000-8000-000000000001'),'{"enabled": false}'::jsonb,
  'turning the flag off stops the chat flow');
select is((select count(*)::integer from public.eva_whatsapp_chat_followup_candidates(50)),0,'and its follow-ups');

select * from finish();
rollback;
