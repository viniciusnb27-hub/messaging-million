-- Fully synthetic two-phase reset contract. Every fixed allowlist UUID below
-- has only transactional fixture rows; rollback leaves no account or auth data.
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id,instance_id,aud,role,email,encrypted_password,email_confirmed_at,phone,phone_confirmed_at,raw_app_meta_data,created_at,updated_at)
values
 ('d9100000-0000-4000-8000-000000000001','00000000-0000-0000-0000-000000000000','authenticated','authenticated','reset-owner@example.test','unused',now(),null,null,'{}',now(),now()),
 ('d9100000-0000-4000-8000-000000000002','00000000-0000-0000-0000-000000000000','authenticated','authenticated','reset-wrong-actor@example.test','unused',now(),null,null,'{}',now(),now()),
 ('642b0f3a-48e5-489c-997f-b3cc9ef6d3a0','00000000-0000-0000-0000-000000000000','authenticated','authenticated','reset-target-one@example.test','unused',now(),'5511999000001',now(),'{}',now(),now()),
 ('25214032-b9b5-4e06-bb38-861ff0965660','00000000-0000-0000-0000-000000000000','authenticated','authenticated','reset-target-two@example.test','unused',now(),'5511999000002',now(),'{}',now(),now()),
 ('1d4c16ba-7a0d-483a-9f48-02e0259243fb','00000000-0000-0000-0000-000000000000','authenticated','authenticated','reset-target-three@example.test','unused',now(),'5511999000003',now(),'{}',now(),now());
insert into public.profiles(id,name,email,active) values
 ('d9100000-0000-4000-8000-000000000001','Reset synthetic owner','reset-owner@example.test',true),
 ('d9100000-0000-4000-8000-000000000002','Reset wrong actor','reset-wrong-actor@example.test',true),
 ('642b0f3a-48e5-489c-997f-b3cc9ef6d3a0','Synthetic patient one','reset-target-one@example.test',true),
 ('25214032-b9b5-4e06-bb38-861ff0965660','Synthetic patient two','reset-target-two@example.test',true),
 ('1d4c16ba-7a0d-483a-9f48-02e0259243fb','Synthetic patient three','reset-target-three@example.test',true)
on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values
 ('d9100000-0000-4000-8000-000000000001','c_level'),
 ('d9100000-0000-4000-8000-000000000002','client'),
 ('642b0f3a-48e5-489c-997f-b3cc9ef6d3a0','client'),
 ('25214032-b9b5-4e06-bb38-861ff0965660','client'),
 ('1d4c16ba-7a0d-483a-9f48-02e0259243fb','client') on conflict do nothing;
insert into private.eva_c_level_owner(singleton,user_id,active,appointed_by,appointment_reason)
values(true,'d9100000-0000-4000-8000-000000000001',true,'d9100000-0000-4000-8000-000000000001','Synthetic patient reset pgTAP owner')
on conflict(singleton) do update set user_id=excluded.user_id,active=true,appointed_by=excluded.appointed_by,
 appointment_reason=excluded.appointment_reason,revoked_at=null,revoked_by=null,revocation_reason=null;
insert into public.crm_empresas(id,name,slug,active)
values('8669ed16-61bf-41e1-a95a-35d27ea2972e','Synthetic reset tenant','reset-fixture-8669',true)
on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active)
values('d9100000-0000-4000-8000-000000000099','Synthetic other tenant','reset-fixture-other',true)
on conflict(id) do update set active=true;
insert into public.crm_empresa_members(empresa_id,user_id,role,active)
values('8669ed16-61bf-41e1-a95a-35d27ea2972e','d9100000-0000-4000-8000-000000000001','admin',true)
on conflict(empresa_id,user_id) do update set active=true,role='admin';
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled)
values('MOBIMEDICAL','Synthetic reset product','active',true,true)
on conflict(code) do update set status='active' returning id;
select set_config('test.reset.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,enabled,effect_mode,base_url)
values('8669ed16-61bf-41e1-a95a-35d27ea2972e',current_setting('test.reset.product')::uuid,'MOBIMEDICAL',false,'OFF','https://synthetic.invalid')
on conflict(empresa_id,product_id,provider_key) do update set provider_key=excluded.provider_key;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source)
values
 ('642b0f3a-48e5-489c-997f-b3cc9ef6d3a0','Synthetic patient one','reset-target-one@example.test','+55 (11) 99900-0001',null,'client','active','portal_self_registration'),
 ('25214032-b9b5-4e06-bb38-861ff0965660','Synthetic patient two','reset-target-two@example.test','5511999000002',null,'client','active','portal_self_registration'),
 ('1d4c16ba-7a0d-483a-9f48-02e0259243fb','Synthetic patient three','reset-target-three@example.test','5511999000003',null,'client','active','portal_self_registration');
insert into auth.identities(id,user_id,identity_data,provider,provider_id,created_at,updated_at)
values
 ('d9110000-0000-4000-8000-000000000001','642b0f3a-48e5-489c-997f-b3cc9ef6d3a0','{"sub":"642b0f3a-48e5-489c-997f-b3cc9ef6d3a0","phone":"5511999000001"}','phone','642b0f3a-48e5-489c-997f-b3cc9ef6d3a0',now(),now()),
 ('d9110000-0000-4000-8000-000000000004','642b0f3a-48e5-489c-997f-b3cc9ef6d3a0','{"sub":"642b0f3a-48e5-489c-997f-b3cc9ef6d3a0","email":"reset-target-one@example.test"}','email','642b0f3a-48e5-489c-997f-b3cc9ef6d3a0',now(),now()),
 ('d9110000-0000-4000-8000-000000000002','25214032-b9b5-4e06-bb38-861ff0965660','{"sub":"25214032-b9b5-4e06-bb38-861ff0965660"}','phone','25214032-b9b5-4e06-bb38-861ff0965660',now(),now()),
 ('d9110000-0000-4000-8000-000000000003','1d4c16ba-7a0d-483a-9f48-02e0259243fb','{"sub":"1d4c16ba-7a0d-483a-9f48-02e0259243fb"}','phone','1d4c16ba-7a0d-483a-9f48-02e0259243fb',now(),now());
insert into auth.sessions(id,user_id,aal,created_at,updated_at) values
 ('d9120000-0000-4000-8000-000000000001','d9100000-0000-4000-8000-000000000001','aal1',now(),now()),
 ('d9120000-0000-4000-8000-000000000002','d9100000-0000-4000-8000-000000000002','aal1',now(),now()),
 ('d9120000-0000-4000-8000-000000000003','642b0f3a-48e5-489c-997f-b3cc9ef6d3a0','aal1',now(),now()),
 ('d9120000-0000-4000-8000-000000000004','25214032-b9b5-4e06-bb38-861ff0965660','aal1',now(),now()),
 ('d9120000-0000-4000-8000-000000000005','1d4c16ba-7a0d-483a-9f48-02e0259243fb','aal1',now(),now());
insert into private.eva_patient_auth_accounts(user_id,empresa_id,failed_pin_attempts)
values('642b0f3a-48e5-489c-997f-b3cc9ef6d3a0','8669ed16-61bf-41e1-a95a-35d27ea2972e',2);
insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash,ciphertext,pin_hash,unlocked_until)
values(repeat('a',64),'642b0f3a-48e5-489c-997f-b3cc9ef6d3a0','d9120000-0000-4000-8000-000000000003',repeat('b',64),'v1.synthetic',repeat('c',64),now()+interval '10 minutes');
insert into private.eva_patient_self_registration_challenges(id,challenge_sha256,full_name,phone,cpf_key_hash,phone_key_hash,request_ip_hash,consent_version,status,bound_user_id,completed_at)
values
 ('d9130000-0000-4000-8000-000000000001',repeat('1',64),null,null,null,repeat('2',64),repeat('3',64),'portal-patient-registration-v1','COMPLETED','642b0f3a-48e5-489c-997f-b3cc9ef6d3a0',now()),
 ('d9130000-0000-4000-8000-000000000002',repeat('4',64),null,null,null,repeat('5',64),repeat('6',64),'portal-patient-registration-v1','COMPLETED','25214032-b9b5-4e06-bb38-861ff0965660',now()),
 ('d9130000-0000-4000-8000-000000000003',repeat('7',64),null,null,null,repeat('8',64),repeat('9',64),'portal-patient-registration-v1','COMPLETED','1d4c16ba-7a0d-483a-9f48-02e0259243fb',now());
insert into private.eva_patient_self_registration_consents(challenge_id,user_id,consent_version,completed_at,request_ip_hash)
values
 ('d9130000-0000-4000-8000-000000000001','642b0f3a-48e5-489c-997f-b3cc9ef6d3a0','portal-patient-registration-v1',now(),repeat('3',64)),
 ('d9130000-0000-4000-8000-000000000002','25214032-b9b5-4e06-bb38-861ff0965660','portal-patient-registration-v1',now(),repeat('6',64)),
 ('d9130000-0000-4000-8000-000000000003','1d4c16ba-7a0d-483a-9f48-02e0259243fb','portal-patient-registration-v1',now(),repeat('9',64));

select set_config('request.jwt.claims','{"sub":"d9100000-0000-4000-8000-000000000001","role":"authenticated","session_id":"d9120000-0000-4000-8000-000000000001"}',true);
select set_config('request.jwt.claim.role','authenticated',true);
select set_config('test.reset.prepare',public.eva_patient_test_reset_prepare('642b0f3a-48e5-489c-997f-b3cc9ef6d3a0','Synthetic lifecycle fixture')::text,true);
select extensions.is(current_setting('test.reset.prepare')::jsonb->>'status','prepared','owner prepares exactly the allowlisted synthetic patient');
select extensions.is(current_setting('request.jwt.claim.role',true),'authenticated','profile trigger role override is restored before RPC returns');
select extensions.ok((select status='pending_reset' from public.eva_identity_profiles where user_id='642b0f3a-48e5-489c-997f-b3cc9ef6d3a0')
 and (select not active from public.profiles where id='642b0f3a-48e5-489c-997f-b3cc9ef6d3a0'),'prepare blocks the profile and stages identity reset');
select extensions.ok((select phone='+55 (11) 99900-0001' from public.eva_identity_profiles where user_id='642b0f3a-48e5-489c-997f-b3cc9ef6d3a0'),'prepare preserves formatted canonical phone until Auth soft-delete is proven');
select extensions.ok((select empresa_id='8669ed16-61bf-41e1-a95a-35d27ea2972e' from private.eva_patient_auth_accounts where user_id='642b0f3a-48e5-489c-997f-b3cc9ef6d3a0'),'prepare retains a same-company auth tombstone');
select extensions.ok((select revoked_at is not null and ciphertext is null and pin_hash is null and unlocked_until<=now() from private.eva_patient_auth_devices where token_hash=repeat('a',64)),'prepare revokes trusted device without deleting its history');
select extensions.ok(exists(select 1 from public.user_roles where user_id='642b0f3a-48e5-489c-997f-b3cc9ef6d3a0' and role::text='client'),'prepare preserves the historical client role');
select extensions.ok(exists(select 1 from private.eva_patient_test_reset_operations o join public.eva_commands c on c.id=o.prepare_command_id join public.eva_event_ledger e on e.causation_id=c.id where o.target_user_id='642b0f3a-48e5-489c-997f-b3cc9ef6d3a0' and c.status='EXECUTED' and c.reason_code='SECURITY_CONTROL' and e.event_type='PATIENT_TEST_RESET_PREPARED' and not e.payload ? 'phone'),'prepare writes governed command/event audit without phone PII');
select set_config('request.jwt.claims','{"sub":"642b0f3a-48e5-489c-997f-b3cc9ef6d3a0","role":"authenticated","session_id":"d9120000-0000-4000-8000-000000000003"}',true);
select extensions.is(private.eva_patient_auth_session_allowed(),false,'auth tombstone plus inactive profile/pending reset denies native patient session');
select set_config('request.jwt.claims','{"sub":"d9100000-0000-4000-8000-000000000001","role":"authenticated","session_id":"d9120000-0000-4000-8000-000000000001"}',true);
select throws_ok($q$select public.eva_patient_test_reset_complete((current_setting('test.reset.prepare')::jsonb->>'operationId')::uuid)$q$,'55000','native_auth_delete_not_proven','completion fails before Auth deletion and session revocation');
select set_config('request.jwt.claims','{"sub":"d9100000-0000-4000-8000-000000000002","role":"authenticated","session_id":"d9120000-0000-4000-8000-000000000002"}',true);
select throws_ok($q$select public.eva_patient_test_reset_prepare('642b0f3a-48e5-489c-997f-b3cc9ef6d3a0','Synthetic lifecycle fixture')$q$,'42501','reset_forbidden','wrong authenticated actor cannot prepare or retry another owner operation');
select set_config('request.jwt.claims','{"sub":"d9100000-0000-4000-8000-000000000001","role":"service_role","session_id":"d9120000-0000-4000-8000-000000000001"}',true);
select set_config('request.jwt.claim.role','service_role',true);
select extensions.is(auth.role(),'service_role','service-role negative fixture isolates the role with a valid owner session');
select throws_ok($q$select public.eva_patient_test_reset_prepare('642b0f3a-48e5-489c-997f-b3cc9ef6d3a0','Synthetic lifecycle fixture')$q$,'42501','reset_forbidden','service-role JWT is explicitly rejected by the end-user command');
select set_config('request.jwt.claim.role','authenticated',true);
select set_config('request.jwt.claims','{"sub":"d9100000-0000-4000-8000-000000000001","role":"authenticated","session_id":"d9120000-0000-4000-8000-000000000001"}',true);
select throws_ok($q$select public.eva_patient_test_reset_prepare('d9100000-0000-4000-8000-000000000099','Synthetic lifecycle fixture')$q$,'22023','target_not_allowlisted','nonallowlisted target is rejected');

-- A PREPARED retry is fail-closed before the caller can soft-delete Auth.
insert into public.user_roles(user_id,role) values('642b0f3a-48e5-489c-997f-b3cc9ef6d3a0','admin');
select throws_ok($q$select public.eva_patient_test_reset_prepare('642b0f3a-48e5-489c-997f-b3cc9ef6d3a0','Synthetic lifecycle fixture')$q$,'55000','prepared_reset_state_drift','pending reset retry detects newly-added staff role before Auth deletion');
delete from public.user_roles where user_id='642b0f3a-48e5-489c-997f-b3cc9ef6d3a0' and role::text='admin';
select is(public.eva_patient_test_reset_prepare('642b0f3a-48e5-489c-997f-b3cc9ef6d3a0','Synthetic lifecycle fixture')->>'operationId',current_setting('test.reset.prepare')::jsonb->>'operationId','unchanged prepared retry reuses its operation id');

-- Other allowlisted records remain untouched when protected drift appears.
insert into public.eva_finance_customers(empresa_id,person_kind,legal_name,phone,email)
values('8669ed16-61bf-41e1-a95a-35d27ea2972e','person','Synthetic drift patient','5511999000002','reset-target-two@example.test');
select throws_ok($q$select public.eva_patient_test_reset_prepare('25214032-b9b5-4e06-bb38-861ff0965660','Synthetic finance drift')$q$,'P0002',null,'financial record drift fails closed before mutation');
delete from public.eva_finance_customers where phone='5511999000002';
insert into public.eva_finance_customers(empresa_id,person_kind,legal_name,phone,email)
values('8669ed16-61bf-41e1-a95a-35d27ea2972e','person','Synthetic normalized phone drift','+55 (11) 99900-0002','unrelated-reset-fixture@example.test');
select throws_ok($q$select public.eva_patient_test_reset_prepare('25214032-b9b5-4e06-bb38-861ff0965660','Synthetic normalized finance drift')$q$,'P0002',null,'formatted finance phone matches normalized target and fails closed');
delete from public.eva_finance_customers where phone='+55 (11) 99900-0002';
insert into public.user_roles(user_id,role) values('1d4c16ba-7a0d-483a-9f48-02e0259243fb','admin');
select throws_ok($q$select public.eva_patient_test_reset_prepare('1d4c16ba-7a0d-483a-9f48-02e0259243fb','Synthetic role drift')$q$,'P0002',null,'non-client role drift fails closed before mutation');
delete from public.user_roles where user_id='1d4c16ba-7a0d-483a-9f48-02e0259243fb' and role::text='admin';
insert into private.eva_patient_auth_accounts(user_id,empresa_id)
values('25214032-b9b5-4e06-bb38-861ff0965660','d9100000-0000-4000-8000-000000000099');
select throws_ok($q$select public.eva_patient_test_reset_prepare('25214032-b9b5-4e06-bb38-861ff0965660','Synthetic mixed tenant')$q$,'23505','auth_tombstone_scope_conflict','mixed-company tombstone conflict is rejected');
select extensions.ok((select active from public.profiles where id='25214032-b9b5-4e06-bb38-861ff0965660') and (select status='active' from public.eva_identity_profiles where user_id='25214032-b9b5-4e06-bb38-861ff0965660'),'failed drift checks leave the second target untouched');

-- Supabase Auth soft-delete fixture affects only this synthetic user. Model the
-- reviewed GoTrue behavior: deleted_at, obfuscated phone/identity values, and
-- removed sessions; GoTrue preserves scrubbed identity rows as tombstones.
update auth.users set deleted_at=now() where id='642b0f3a-48e5-489c-997f-b3cc9ef6d3a0';
select throws_ok($q$select public.eva_patient_test_reset_complete((current_setting('test.reset.prepare')::jsonb->>'operationId')::uuid)$q$,'55000','native_auth_delete_not_proven','deleted_at alone cannot clear canonical phone while Auth still binds it');
update auth.users set phone='deleted-642b0f3a-48e5-489c-997f-b3cc9ef6d3a0',phone_confirmed_at=null where id='642b0f3a-48e5-489c-997f-b3cc9ef6d3a0';
update auth.identities set identity_data='{}'::jsonb,provider_id='deleted-642b0f3a-48e5-489c-997f-b3cc9ef6d3a0',updated_at=now()
where user_id='642b0f3a-48e5-489c-997f-b3cc9ef6d3a0';
delete from auth.sessions where user_id='642b0f3a-48e5-489c-997f-b3cc9ef6d3a0';
select extensions.is(public.eva_patient_test_reset_prepare('642b0f3a-48e5-489c-997f-b3cc9ef6d3a0','Synthetic lifecycle fixture')->>'status','prepared','prepared retry safely recognizes completed Auth soft-delete and allows recovery');
insert into public.crm_empresa_members(empresa_id,user_id,role,active)
values('8669ed16-61bf-41e1-a95a-35d27ea2972e','642b0f3a-48e5-489c-997f-b3cc9ef6d3a0','admin',true);
select throws_ok($q$select public.eva_patient_test_reset_complete((current_setting('test.reset.prepare')::jsonb->>'operationId')::uuid)$q$,'55000','native_auth_delete_not_proven','completion rejects a membership added after prepare');
delete from public.crm_empresa_members where empresa_id='8669ed16-61bf-41e1-a95a-35d27ea2972e' and user_id='642b0f3a-48e5-489c-997f-b3cc9ef6d3a0';
insert into public.eva_finance_customers(empresa_id,person_kind,legal_name,phone,email)
values('8669ed16-61bf-41e1-a95a-35d27ea2972e','person','Synthetic late finance drift','5511999000001','reset-target-one@example.test');
select throws_ok($q$select public.eva_patient_test_reset_complete((current_setting('test.reset.prepare')::jsonb->>'operationId')::uuid)$q$,'55000','native_auth_delete_not_proven','completion rejects a financial record added after prepare');
delete from public.eva_finance_customers where phone='5511999000001';
update private.eva_patient_auth_accounts set empresa_id='d9100000-0000-4000-8000-000000000099'
 where user_id='642b0f3a-48e5-489c-997f-b3cc9ef6d3a0';
select throws_ok($q$select public.eva_patient_test_reset_complete((current_setting('test.reset.prepare')::jsonb->>'operationId')::uuid)$q$,
 '55000','native_auth_delete_not_proven','completion cannot clear the phone without its fixed-company tombstone');
update private.eva_patient_auth_accounts set empresa_id='8669ed16-61bf-41e1-a95a-35d27ea2972e'
 where user_id='642b0f3a-48e5-489c-997f-b3cc9ef6d3a0';
update public.eva_identity_profiles set identity_source='supabase' where user_id='642b0f3a-48e5-489c-997f-b3cc9ef6d3a0';
select throws_ok($q$select public.eva_patient_test_reset_complete((current_setting('test.reset.prepare')::jsonb->>'operationId')::uuid)$q$,
 '55000','native_auth_delete_not_proven','completion cannot reset a rebound identity');
update public.eva_identity_profiles set identity_source='portal_self_registration' where user_id='642b0f3a-48e5-489c-997f-b3cc9ef6d3a0';
select extensions.is(public.eva_patient_test_reset_prepare('642b0f3a-48e5-489c-997f-b3cc9ef6d3a0','Synthetic lifecycle fixture')->>'status','prepared','prepare replay remains recoverable after Auth deletion and a failed completion check');
select set_config('test.reset.complete',public.eva_patient_test_reset_complete((current_setting('test.reset.prepare')::jsonb->>'operationId')::uuid)::text,true);
select extensions.is(current_setting('test.reset.complete')::jsonb->>'status','completed','completion accepts only deleted Auth user with cleared phone, identities and sessions');
select extensions.ok(exists(select 1 from private.eva_patient_test_reset_operations o join public.eva_commands c on c.id=o.complete_command_id
 where o.target_user_id='642b0f3a-48e5-489c-997f-b3cc9ef6d3a0'
 and c.payload->>'authorizationReference'='EDEN-PATIENT-TEST-RESET-20261008'
 and c.payload->>'scopeVersion'='three-test-accounts-20261008'
 and c.payload->>'approvalMode'='AUTHENTICATED_CLEVEL_MANUAL_REQUEST'
 and c.payload->>'prepareCommandId'=o.prepare_command_id::text
 and c.payload->>'empresaId'='8669ed16-61bf-41e1-a95a-35d27ea2972e'
 and c.payload->>'productId'=o.product_id::text),'completion audit binds immutable authorization, scope, owner approval mode, tenant/product and prepare command');
select extensions.ok((select status='suspended' and phone is null and cpf_digits is null from public.eva_identity_profiles where user_id='642b0f3a-48e5-489c-997f-b3cc9ef6d3a0'),'completion clears only canonical phone, preserves null CPF, and suspends identity');
select extensions.ok((select not active from public.profiles where id='642b0f3a-48e5-489c-997f-b3cc9ef6d3a0') and exists(select 1 from private.eva_patient_auth_accounts where user_id='642b0f3a-48e5-489c-997f-b3cc9ef6d3a0' and empresa_id='8669ed16-61bf-41e1-a95a-35d27ea2972e'),'completion retains inactive profile and tombstone');
select extensions.ok(not exists(select 1 from auth.sessions where user_id='642b0f3a-48e5-489c-997f-b3cc9ef6d3a0')
 and not exists(select 1 from auth.identities where user_id='642b0f3a-48e5-489c-997f-b3cc9ef6d3a0' and (identity_data<>'{}'::jsonb or provider_id in ('642b0f3a-48e5-489c-997f-b3cc9ef6d3a0','reset-target-one@example.test','5511999000001'))),
 'completion proves no native session or recoverable identity identifier while retaining GoTrue soft-delete tombstones');
select extensions.ok(exists(select 1 from private.eva_patient_self_registration_consents where user_id='642b0f3a-48e5-489c-997f-b3cc9ef6d3a0' and completed_at is not null),'completion preserves self-registration consent history');
select extensions.is(public.eva_patient_test_reset_prepare('642b0f3a-48e5-489c-997f-b3cc9ef6d3a0','Synthetic lifecycle fixture')->>'status','completed','prepare replay returns terminal receipt without repeating Auth deletion');
select extensions.is(public.eva_patient_test_reset_complete((current_setting('test.reset.prepare')::jsonb->>'operationId')::uuid)->>'status','completed','completion replay is idempotent with terminal-state proof');
select extensions.ok((select active from public.profiles where id='1d4c16ba-7a0d-483a-9f48-02e0259243fb') and (select status='active' from public.eva_identity_profiles where user_id='1d4c16ba-7a0d-483a-9f48-02e0259243fb') and exists(select 1 from auth.sessions where user_id='1d4c16ba-7a0d-483a-9f48-02e0259243fb'),'third allowlisted account remains untouched');

select extensions.has_function('public','eva_patient_test_reset_prepare',array['uuid','text'],'prepare RPC exists');
select extensions.has_function('public','eva_patient_test_reset_complete',array['uuid'],'complete RPC exists');
select has_table('private','eva_patient_test_reset_operations','reset operation journal exists');
select ok((select relrowsecurity from pg_class where oid='private.eva_patient_test_reset_operations'::regclass),'journal has RLS enabled');
select ok(not has_table_privilege('anon','private.eva_patient_test_reset_operations','SELECT') and not has_table_privilege('authenticated','private.eva_patient_test_reset_operations','SELECT'),'API roles cannot read journal directly');
select ok(has_function_privilege('authenticated','public.eva_patient_test_reset_prepare(uuid,text)','EXECUTE') and not has_function_privilege('anon','public.eva_patient_test_reset_prepare(uuid,text)','EXECUTE') and not has_function_privilege('service_role','public.eva_patient_test_reset_complete(uuid)','EXECUTE'),'only authenticated callers can invoke guarded RPCs');

select * from extensions.finish();
rollback;
