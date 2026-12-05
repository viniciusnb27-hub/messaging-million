-- Troca de número com código duplo (20261031232930) e login do chat (20261031232920).
-- Sintético, só rollback, sem provedor: flag desligada não muda nada; portal com dois
-- códigos e aparelho destravado; WhatsApp do número seguro com PIN antes e código no novo;
-- número digitado por outra pessoa não vira seguro; avisos aos dois números; registro de
-- canal, quem e quando sem número nem código no ledger.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

insert into auth.users(id,aud,role,phone,phone_confirmed_at,email,raw_app_meta_data,created_at,updated_at) values
 ('f3a00000-0000-4000-8000-000000000001','authenticated','authenticated','5511999000301',now(),null,'{}',now(),now()),
 ('f3a00000-0000-4000-8000-000000000002','authenticated','authenticated','5511999000311',now(),null,'{}',now(),now()),
 ('f3a00000-0000-4000-8000-000000000003','authenticated','authenticated',null,null,'staff.f3@example.invalid','{}',now(),now()),
 ('f3a00000-0000-4000-8000-000000000004','authenticated','authenticated','5511999000399',now(),null,'{}',now(),now());
insert into public.crm_empresas(id,name,slug) values
 ('f3a10000-0000-4000-8000-000000000001','Phone change test','phone-change-test');
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled)
 values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active';
update public.eva_clinic_product_config
   set metadata=coalesce(metadata,'{}'::jsonb)-'patientRegistrationAgentId'-'patientRegistrationDeviceId'
 where provider_key='MOBIMEDICAL' and metadata ? 'patientRegistrationDeviceId';
insert into public.profiles(id,name,active) values('f3a00000-0000-4000-8000-000000000001','Synthetic sender owner',true)
 on conflict(id) do update set active=true;
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('f3a10000-0000-4000-8000-000000000001', 'f3a00000-0000-4000-8000-000000000001', 'operator'),
  ('f3a10000-0000-4000-8000-000000000001', 'f3a00000-0000-4000-8000-000000000003', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status,restrictions,crm_enabled,followup_max) values
 ('f3a30000-0000-4000-8000-000000000001','f3a00000-0000-4000-8000-000000000001',
  'f3a10000-0000-4000-8000-000000000001','Synthetic registration sender','receptive','active',
  'PATIENT_SELF_REGISTRATION_OTP_ONLY',false,0),
 ('f3a30000-0000-4000-8000-000000000002','f3a00000-0000-4000-8000-000000000001',
  'f3a10000-0000-4000-8000-000000000001','Synthetic sales agent','receptive','active',null,false,0);
insert into public.devices(id,user_id,name,instance_name,provider,status,api_url) values
 ('f3a20000-0000-4000-8000-000000000001','f3a00000-0000-4000-8000-000000000001',
  'Synthetic sender','phone-change-test','uazapi','connected','https://provider.invalid'),
 ('f3a20000-0000-4000-8000-000000000002','f3a00000-0000-4000-8000-000000000001',
  'Synthetic sales chip','phone-change-sales-test','uazapi','connected','https://provider.invalid');
insert into public.device_empresa_assignments(device_id,empresa_id) values
 ('f3a20000-0000-4000-8000-000000000001','f3a10000-0000-4000-8000-000000000001'),
 ('f3a20000-0000-4000-8000-000000000002','f3a10000-0000-4000-8000-000000000001');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
select 'f3a10000-0000-4000-8000-000000000001',id,'MOBIMEDICAL','f3a30000-0000-4000-8000-000000000002','https://clinic.invalid',true,'ACTIVE',
       jsonb_build_object('patientRegistrationAgentId','f3a30000-0000-4000-8000-000000000001',
                          'patientRegistrationDeviceId','f3a20000-0000-4000-8000-000000000001')
  from public.eva_products where code='MOBIMEDICAL';
insert into private.eva_patient_auth_rollout(singleton,enabled_at,release_sha,actor_user_id)
 values(true,now(),repeat('a',40),'f3a00000-0000-4000-8000-000000000001')
 on conflict(singleton) do update set enabled_at=excluded.enabled_at,
   release_sha=excluded.release_sha,actor_user_id=excluded.actor_user_id;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source) values
 ('f3a00000-0000-4000-8000-000000000002','Synthetic patient','patient.f3@example.invalid','5511999000311','52998224725','client','active','supabase'),
 ('f3a00000-0000-4000-8000-000000000003','Synthetic staff','staff.f3@example.invalid',null,'11144477735','operator','active','supabase')
on conflict(user_id) do update set phone=excluded.phone,cpf_digits=excluded.cpf_digits,eva_role=excluded.eva_role,status='active';
insert into private.eva_patient_auth_accounts(user_id,empresa_id) values
 ('f3a00000-0000-4000-8000-000000000002','f3a10000-0000-4000-8000-000000000001');
update private.eva_patient_auth_accounts set pin_hash=extensions.crypt(repeat('a',64),extensions.gen_salt('bf',4))
 where user_id='f3a00000-0000-4000-8000-000000000002';
insert into auth.sessions(id,user_id,aal,created_at,updated_at) values
 ('f3a60000-0000-4000-8000-000000000001','f3a00000-0000-4000-8000-000000000002','aal1',now(),now()),
 ('f3a60000-0000-4000-8000-000000000002','f3a00000-0000-4000-8000-000000000002','aal1',now(),now());
insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash,pin_hash) values
 (repeat('d',64),'f3a00000-0000-4000-8000-000000000002','f3a60000-0000-4000-8000-000000000001',repeat('1',64),repeat('e',64)),
 (repeat('c',64),'f3a00000-0000-4000-8000-000000000002','f3a60000-0000-4000-8000-000000000002',repeat('2',64),repeat('e',64));
insert into public.conversations(id,agent_id,device_id,empresa_id,contact_number,status) values
 ('f3a40000-0000-4000-8000-000000000001','f3a30000-0000-4000-8000-000000000002','f3a20000-0000-4000-8000-000000000002',
  'f3a10000-0000-4000-8000-000000000001','5511999000311','active'),
 ('f3a40000-0000-4000-8000-000000000002','f3a30000-0000-4000-8000-000000000002','f3a20000-0000-4000-8000-000000000002',
  'f3a10000-0000-4000-8000-000000000001','5511999000312','active');
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled)
values('f3a10000-0000-4000-8000-000000000001','eva.whatsapp_cadastro_chat',true);
insert into private.eva_whatsapp_chat_sessions(empresa_id,conversation_id,contact_phone,flow,step,user_id) values
 ('f3a10000-0000-4000-8000-000000000001','f3a40000-0000-4000-8000-000000000001','5511999000311','MENU','MENU',
  'f3a00000-0000-4000-8000-000000000002'),
 ('f3a10000-0000-4000-8000-000000000001','f3a40000-0000-4000-8000-000000000002','5511999000312','MENU','MENU',
  'f3a00000-0000-4000-8000-000000000002');
select set_config('request.jwt.claims','{"role":"service_role"}',true);

-- 1. Desenho: flag nasce desligada; tabelas private fechadas; RPCs só service_role.
select is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.troca_numero_otp_duplo'),false,
  'the flag is born off');
select ok((select bool_and(c.relrowsecurity) from pg_class c where c.oid in (
    'private.eva_phone_change_requests'::regclass,'private.eva_phone_change_deliveries'::regclass,
    'private.eva_phone_unverified'::regclass))
  and not has_table_privilege('service_role','private.eva_phone_change_requests','select')
  and not has_table_privilege('authenticated','private.eva_phone_unverified','select'),
  'requests, deliveries and unverified marks are private, with RLS and no grant');
select ok(not exists(select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
   where n.nspname='public' and p.proname like 'eva_phone_change_%'
     and (has_function_privilege('anon',p.oid,'execute') or has_function_privilege('authenticated',p.oid,'execute')
       or not has_function_privilege('service_role',p.oid,'execute') or not p.prosecdef
       or coalesce(array_to_string(p.proconfig,','),'') not like '%search_path=%')),
  'every public phone change RPC is DEFINER with search_path and runs only for service_role');
select ok(not has_function_privilege('authenticated','private.eva_patient_auth_command(text,jsonb)','execute')
  and has_function_privilege('service_role','private.eva_patient_auth_command(text,jsonb)','execute'),
  'the patient BFF command stays service_role only');

-- 2. Flag desligada: nada começa, o número seguro segue a regra de antes.
select is(public.eva_phone_change_chat_start('f3a40000-0000-4000-8000-000000000001','11988887777')->>'outcome','DISABLED',
  'flag off: the chat does not start a change');
select is(private.eva_patient_auth_command('phone_change_status',jsonb_build_object('device_hash',repeat('d',64)))->>'enabled','false',
  'flag off: the portal hides the button');
select is(private.eva_patient_auth_command('phone_change_request',jsonb_build_object('device_hash',repeat('d',64),
  'token_hash',repeat('7',64),'new_phone','5511988887777','otp_hmac_old',repeat('8',64),'otp_hmac_new',repeat('9',64)))->>'state',
  'disabled','flag off: the portal refuses');
select is((select count(*)::integer from private.eva_phone_change_requests),0,'flag off: no request row');

-- 3. Login do chat (232920): sessão nativa pelo telefone do Auth, destino do código normalizado.
update public.eva_identity_profiles set phone='11999000311' where user_id='f3a00000-0000-4000-8000-000000000002';
select ok(coalesce(public.eva_whatsapp_chat_native_context('f3a40000-0000-4000-8000-000000000001')->>'phone','+5511999000311')
  ='+5511999000311','the native session never signs in with the raw profile phone');
select ok((select v->>'outcome'='ISSUED' and v->>'destination'='+5511999000311' from
  (select public.eva_whatsapp_chat_otp_issue('f3a40000-0000-4000-8000-000000000002') v) x),
  'a profile phone without 55 still gets the code (55 + 9th digit)');
update public.eva_identity_profiles set phone='5511999000311' where user_id='f3a00000-0000-4000-8000-000000000002';
-- Mesmo com a flag desligada, um número digitado por outra pessoa nunca recebe o código da conta.
update auth.users set phone=null,phone_confirmed_at=null where id='f3a00000-0000-4000-8000-000000000002';
insert into private.eva_phone_unverified(user_id,phone,source) values('f3a00000-0000-4000-8000-000000000002','5511999000311','ADMIN_EDIT');
select is(public.eva_whatsapp_chat_otp_issue('f3a40000-0000-4000-8000-000000000002')->>'outcome','UNAVAILABLE',
  'flag off: a phone typed by an admin never gets the login code');
select is(public.eva_whatsapp_chat_session_load('f3a40000-0000-4000-8000-000000000001')#>>'{session,holderPhone}','false',
  'flag off: nor counts as the safe number in the chat');
delete from private.eva_phone_unverified where user_id='f3a00000-0000-4000-8000-000000000002';
update auth.users set phone='5511999000311',phone_confirmed_at=now() where id='f3a00000-0000-4000-8000-000000000002';

insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled)
values('f3a10000-0000-4000-8000-000000000001','eva.troca_numero_otp_duplo',true);

-- 4. Número digitado por outra pessoa não vira seguro sem o código do dono.
select set_config('request.jwt.claims','{"role":"authenticated","sub":"f3a00000-0000-4000-8000-000000000001"}',true);
update public.eva_identity_profiles set phone='5511977776666' where user_id='f3a00000-0000-4000-8000-000000000003';
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is((select source from private.eva_phone_unverified where user_id='f3a00000-0000-4000-8000-000000000003'),'ADMIN_EDIT',
  'a phone typed by someone else is marked unverified');
select is(private.eva_phone_safe('f3a00000-0000-4000-8000-000000000003'),null,
  'and is never the safe number');
select is(private.eva_phone_safe('f3a00000-0000-4000-8000-000000000002'),'5511999000311',
  'the confirmed Auth phone is the safe number');

-- 5. WhatsApp: só a conversa do número seguro, PIN antes, código no número novo.
select is(public.eva_phone_change_chat_start('f3a40000-0000-4000-8000-000000000002','11988887777')->>'outcome','NOT_SAFE_PHONE',
  'another number cannot change the phone');
select is(public.eva_phone_change_chat_start('f3a40000-0000-4000-8000-000000000001','11988887777')->>'outcome','PIN_REQUIRED',
  'an account with PIN must type it first');
select is(public.eva_whatsapp_chat_pin_verify('f3a40000-0000-4000-8000-000000000001',repeat('a',64))->>'outcome','OK','PIN typed');
update private.eva_patient_auth_accounts set pin_set_at=now()-interval '1 hour' where user_id='f3a00000-0000-4000-8000-000000000002';
select is(public.eva_phone_change_chat_start('f3a40000-0000-4000-8000-000000000001','')->>'outcome','PIN_RECENT',
  'no change within 24 hours of a PIN created or reset (forgot PIN on the registered number)');
update private.eva_patient_auth_accounts set pin_set_at=now()-interval '25 hours' where user_id='f3a00000-0000-4000-8000-000000000002';
select is(public.eva_phone_change_chat_start('f3a40000-0000-4000-8000-000000000001','')->>'outcome','PHONE_INVALID',
  'the probe without a number creates nothing');
select is(public.eva_phone_change_chat_start('f3a40000-0000-4000-8000-000000000001','11999000311')->>'outcome','SAME_PHONE',
  'the same number is refused');
select is(public.eva_phone_change_chat_start('f3a40000-0000-4000-8000-000000000001','11999000399')->>'outcome','PHONE_IN_USE',
  'a number of another account is refused');
create temp table chat_issued as select public.eva_phone_change_chat_start('f3a40000-0000-4000-8000-000000000001','(11) 98888-7777') v;
select ok((select v->>'outcome'='ISSUED' and v->>'code' ~ '^[0-9]{6}$' and v->>'destination'='+5511988887777'
  and v->>'destinationHint'='7777' and not v ? 'token' from chat_issued),'the code goes to the new number only');
select ok(private.eva_phone_change_destination_pending('+55 11 98888-7777')
  and not private.eva_phone_change_destination_pending('5511977770000'),
  'the F7 lane can tell the new number of an open request from any other number');
select ok((select new_otp_hash<>(select v->>'code' from chat_issued) and old_otp_hash is null and channel='WHATSAPP'
  and pin_checked and old_phone='5511999000311' and new_phone='5511988887777'
  from private.eva_phone_change_requests where status='REQUESTED'),'only a digest is stored, with the PIN check recorded');
select is(public.eva_phone_change_chat_verify('f3a40000-0000-4000-8000-000000000002',(select v->>'code' from chat_issued))->>'outcome',
  'EXPIRED','the code only counts in the conversation of the old number');
select is(public.eva_phone_change_chat_verify('f3a40000-0000-4000-8000-000000000001',
  case when (select v->>'code' from chat_issued)='000000' then '000001' else '000000' end)->>'outcome','WRONG','a wrong code counts');
create temp table chat_done as select public.eva_phone_change_chat_verify('f3a40000-0000-4000-8000-000000000001',(select v->>'code' from chat_issued)) v;
select ok((select v->>'outcome'='OK' and v->>'newHint'='7777' and v->>'oldHint'='0311' and v->>'destination'='+5511988887777' from chat_done),
  'the right code changes the number');
select ok((select u.phone='5511988887777' and u.phone_confirmed_at is not null from auth.users u
  where u.id='f3a00000-0000-4000-8000-000000000002')
  and (select phone='5511988887777' from public.eva_identity_profiles where user_id='f3a00000-0000-4000-8000-000000000002'),
  'Auth and the profile now hold the new number');
select is((select count(*)::integer from private.eva_patient_auth_devices where user_id='f3a00000-0000-4000-8000-000000000002'
  and revoked_at is null),0,'the portal devices are signed out');
select is((select count(*)::integer from private.eva_whatsapp_chat_sessions where user_id='f3a00000-0000-4000-8000-000000000002'
  and (pin_verified_until is not null or otp_verified_at is not null)),0,'no chat of the user stays authorized, not even the old number');
select ok(private.eva_phone_change_destination_pending('5511999000311'),'the old number may still get the notice for 10 minutes');
select is(public.eva_phone_change_chat_notice_failed('f3a40000-0000-4000-8000-000000000001')->>'recorded','true',
  'a notice to the new number that did not go out is recorded');
select is((select payload->>'target' from public.eva_event_ledger where event_type='identity.phone.change_notice_failed'),'NOTICE_NEW',
  'as an alert event, without any number');
select is((select string_agg(target,',' order by target) from private.eva_phone_change_deliveries d
  join private.eva_phone_change_requests r on r.id=d.request_id where r.channel='WHATSAPP'),'CODE_NEW,NOTICE_NEW,NOTICE_OLD',
  'both numbers get the notice');
select ok((select payload->>'channel'='WHATSAPP' and payload->>'subjectKind'='PATIENT' and actor_user_id='f3a00000-0000-4000-8000-000000000002'
  and payload::text not like '%5511988887777%' and payload::text not like '%5511999000311%'
  from public.eva_event_ledger where event_type='identity.phone.changed'),
  'the ledger records channel, who and when, without any number');
select is(public.eva_phone_change_chat_verify('f3a40000-0000-4000-8000-000000000001',(select v->>'code' from chat_issued))->>'outcome',
  'EXPIRED','the code works once');

-- 6. Portal: aparelho destravado, dois códigos (HMAC do BFF), avisos aos dois números.
update private.eva_patient_auth_devices set revoked_at=null,unlocked_until=now()+interval '15 minutes'
 where token_hash=repeat('d',64);
select is(private.eva_patient_auth_command('phone_change_status',jsonb_build_object('device_hash',repeat('d',64)))->>'phoneHint','7777',
  'flag on: the portal shows the button with the last digits');
update private.eva_patient_auth_devices set unlocked_until=now()-interval '1 second' where token_hash=repeat('d',64);
select is(private.eva_patient_auth_command('phone_change_request',jsonb_build_object('device_hash',repeat('d',64),
  'token_hash',repeat('7',64),'new_phone','+5511966665555','otp_hmac_old',repeat('8',64),'otp_hmac_new',repeat('9',64)))->>'state',
  'authentication_required','a device not unlocked by the PIN cannot start');
update private.eva_patient_auth_devices set unlocked_until=now()+interval '15 minutes' where token_hash=repeat('d',64);
select is(private.eva_patient_auth_command('phone_change_request',jsonb_build_object('device_hash',repeat('d',64),
  'token_hash',repeat('7',64),'new_phone','+5511966665555','otp_hmac_old',repeat('8',64),'otp_hmac_new',repeat('8',64)))->>'state',
  'invalid_request','the two codes must differ');
select ok((select v->>'state'='requested' and v->>'oldHint'='7777' and v->>'newHint'='5555' from
  (select private.eva_patient_auth_command('phone_change_request',jsonb_build_object('device_hash',repeat('d',64),
  'token_hash',repeat('7',64),'new_phone','+5511966665555','otp_hmac_old',repeat('8',64),'otp_hmac_new',repeat('9',64))) v) x),
  'a code to the current safe number and another to the new one');
select ok((select v->>'phone'='+5511988887777' and v->>'device_id'='f3a20000-0000-4000-8000-000000000001' from
  (select private.eva_patient_auth_command('phone_change_claim',jsonb_build_object('token_hash',repeat('7',64),'target','code_old')) v) x),
  'the Edge sends the old code to the safe number from the registration chip');
select ok((select v->>'phone'='+5511966665555' from
  (select private.eva_patient_auth_command('phone_change_claim',jsonb_build_object('token_hash',repeat('7',64),'target','CODE_NEW')) v) x),
  'and the new code to the new number');
select is(private.eva_patient_auth_command('phone_change_claim',jsonb_build_object('token_hash',repeat('7',64),'target','CODE_NEW')),
  '{}'::jsonb,'each delivery is claimed once');
select is(private.eva_patient_auth_command('phone_change_finish',jsonb_build_object('token_hash',repeat('7',64),'target','CODE_NEW',
  'confirmed',true,'message_id','m1'))->>'completed','true','the send is recorded');
select is(private.eva_patient_auth_command('phone_change_verify',jsonb_build_object('device_hash',repeat('d',64),
  'token_hash',repeat('7',64),'otp_hmac_old',repeat('8',64),'otp_hmac_new',repeat('0',64)))->>'state','wrong_code',
  'both codes must be right');
select is(private.eva_patient_auth_command('phone_change_verify',jsonb_build_object('device_hash',repeat('c',64),
  'token_hash',repeat('7',64),'otp_hmac_old',repeat('8',64),'otp_hmac_new',repeat('9',64)))->>'state','authentication_required',
  'another device cannot finish it');
select is(private.eva_patient_auth_command('phone_change_verify',jsonb_build_object('device_hash',repeat('d',64),
  'token_hash',repeat('7',64),'otp_hmac_old',repeat('8',64),'otp_hmac_new',repeat('9',64)))->>'state','completed',
  'the two right codes change the number');
select ok((select phone='5511966665555' from auth.users where id='f3a00000-0000-4000-8000-000000000002')
  and (select revoked_at is null from private.eva_patient_auth_devices where token_hash=repeat('d',64)),
  'Auth has the new number and this device stays signed in');
select ok((select v->>'phone'='+5511988887777' from
  (select private.eva_patient_auth_command('phone_change_claim',jsonb_build_object('token_hash',repeat('7',64),'target','NOTICE_OLD')) v) x)
  and (select v->>'phone'='+5511966665555' from
  (select private.eva_patient_auth_command('phone_change_claim',jsonb_build_object('token_hash',repeat('7',64),'target','NOTICE_NEW')) v) x),
  'the notice goes to the old and to the new number');
select is(private.eva_patient_auth_command('phone_change_finish',jsonb_build_object('token_hash',repeat('7',64),'target','NOTICE_OLD',
  'confirmed',false))->>'completed','true','a notice that failed is recorded');
select is((select count(*)::integer from public.eva_event_ledger where event_type='identity.phone.change_notice_failed'
  and payload->>'channel'='PORTAL' and payload->>'target'='NOTICE_OLD'),1,'and raises an alert for the old number');
select is((select count(*)::integer from public.eva_event_ledger where event_type='identity.phone.changed'
  and payload->>'channel'='PORTAL' and (payload->>'doubleOtp')::boolean),1,'the portal change is recorded as double code');
select ok(not exists(select 1 from public.message_delivery_outbox o where o.idempotency_key like 'patient-phone-change:%'
  and (o.content ~ '[0-9]{6}' or o.content like '%5511%')),'the outbox never holds a code or a number');

-- 7. Limite: no máximo 3 pedidos por hora por conta.
select is((select v->>'state' from (select private.eva_patient_auth_command('phone_change_request',jsonb_build_object('device_hash',repeat('d',64),
  'token_hash',repeat('6',64),'new_phone','+5511955554444','otp_hmac_old',repeat('8',64),'otp_hmac_new',repeat('9',64))) v) x),'requested',
  'a third request in the hour is still accepted');
select is((select v->>'state' from (select private.eva_patient_auth_command('phone_change_request',jsonb_build_object('device_hash',repeat('d',64),
  'token_hash',repeat('5',64),'new_phone','+5511955554443','otp_hmac_old',repeat('8',64),'otp_hmac_new',repeat('9',64))) v) x),'rate_limited',
  'the fourth is refused');
select is((select count(*)::integer from private.eva_phone_change_requests where status='CANCELED'),0,
  'a refused request never cancels the open one');

select * from finish();
rollback;
