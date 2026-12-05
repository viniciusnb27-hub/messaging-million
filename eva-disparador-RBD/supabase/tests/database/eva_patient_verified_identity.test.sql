-- Synthetic contract tests for verified identity resolution and request failure.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

select ok(not has_function_privilege('anon','private.eva_patient_auth_resolve_identifier(text)','execute')
  and not has_function_privilege('authenticated','private.eva_patient_auth_resolve_identifier(text)','execute')
  and not has_function_privilege('service_role','private.eva_patient_auth_resolve_identifier(text)','execute'),
  'identity resolver remains owner-only');

insert into auth.users(id,aud,role,phone,phone_confirmed_at,created_at,updated_at) values
 ('a0510000-0000-4000-8000-000000000001','authenticated','authenticated','5511999100001',now(),now(),now()),
 ('a0510000-0000-4000-8000-000000000002','authenticated','authenticated','5511999100002',null,now(),now()),
 ('a0510000-0000-4000-8000-000000000003','authenticated','authenticated','5511999100003',now(),now(),now()),
 ('a0510000-0000-4000-8000-000000000004','authenticated','authenticated','5511999100004',now(),now(),now());
insert into public.eva_identity_profiles(user_id,email,phone,cpf_digits,eva_role,status,identity_source) values
 ('a0510000-0000-4000-8000-000000000001','verified@test.invalid','5511999100001','52998224725','client','active','supabase'),
 ('a0510000-0000-4000-8000-000000000002','unconfirmed@test.invalid','5511999100002','11144477735','client','active','supabase'),
 ('a0510000-0000-4000-8000-000000000003','staff@test.invalid','5511999100003',null,'admin','active','supabase'),
 ('a0510000-0000-4000-8000-000000000004','collision@test.invalid','5511999100004',null,'client','active','supabase');
update public.eva_identity_profiles set phone='5511999100001'
 where user_id='a0510000-0000-4000-8000-000000000002';

select is(private.eva_patient_auth_resolve_identifier('52998224725'),'a0510000-0000-4000-8000-000000000001'::uuid,
  'unique CPF resolves the identity even when another profile has an unconfirmed phone');
select is(private.eva_patient_auth_resolve_identifier('11999100001'),'a0510000-0000-4000-8000-000000000001'::uuid,
  'confirmed phone resolves when supplied without country code');
select is(private.eva_patient_auth_resolve_identifier('5511999100001'),'a0510000-0000-4000-8000-000000000001'::uuid,
  'confirmed phone resolves with country code');
select is(private.eva_patient_auth_resolve_identifier('5511999100002'),null::uuid,
  'unconfirmed matching profile phone is not identity proof');

-- Confirm a second native Auth owner of the same phone; the match is now ambiguous.
update auth.users set phone='11999100001',phone_confirmed_at=now()
 where id='a0510000-0000-4000-8000-000000000004';
select is(private.eva_patient_auth_resolve_identifier('11999100001'),null::uuid,
  'multiple confirmed phone owners, including ineligible identities, fail closed');
select is(private.eva_patient_auth_resolve_identifier('5511999100001'),'a0510000-0000-4000-8000-000000000001'::uuid,
  'explicit Brazilian E.164 is never reinterpreted as a different country phone');
-- A phone colliding with another identity CPF is ambiguous across both sources.
update auth.users set phone='52998224725',phone_confirmed_at=now()
 where id='a0510000-0000-4000-8000-000000000003';
select is(private.eva_patient_auth_resolve_identifier('52998224725'),null::uuid,
  'CPF and confirmed phone cross-collision fails closed, including staff');
select is(private.eva_patient_auth_resolve_identifier(null),null::uuid,'null identifier is denied');
select is(private.eva_patient_auth_resolve_identifier('abc'),null::uuid,'malformed identifier is denied');

-- request_fail is bounded to one exact, browser-bound, live REQUESTED challenge.
insert into public.crm_empresas(id,name,slug) values
 ('a0520000-0000-4000-8000-000000000001','Synthetic patient auth','synthetic-patient-auth');
update private.eva_patient_auth_rollout set enabled_at=now(),release_sha=repeat('a',40),actor_user_id='a0510000-0000-4000-8000-000000000001' where singleton;
insert into private.eva_patient_auth_challenges(token_hash,user_id,empresa_id,identifier_hash,browser_hash,ip_hash,status)
 values (repeat('1',64),'a0510000-0000-4000-8000-000000000001','a0520000-0000-4000-8000-000000000001',repeat('a',64),repeat('b',64),repeat('c',64),'REQUESTED'),
 (repeat('2',64),'a0510000-0000-4000-8000-000000000001','a0520000-0000-4000-8000-000000000001',repeat('a',64),repeat('d',64),repeat('c',64),'REQUESTED'),
 (repeat('3',64),'a0510000-0000-4000-8000-000000000001','a0520000-0000-4000-8000-000000000001',repeat('a',64),repeat('e',64),repeat('c',64),'SENT'),
 (repeat('4',64),'a0510000-0000-4000-8000-000000000001','a0520000-0000-4000-8000-000000000001',repeat('a',64),repeat('f',64),repeat('c',64),'SENDING'),
 (repeat('5',64),'a0510000-0000-4000-8000-000000000001','a0520000-0000-4000-8000-000000000001',repeat('a',64),repeat('0',64),repeat('c',64),'CONSUMED'),
 (repeat('6',64),'a0510000-0000-4000-8000-000000000001','a0520000-0000-4000-8000-000000000001',repeat('a',64),repeat('9',64),repeat('c',64),'REQUESTED');
update private.eva_patient_auth_challenges set expires_at=now()-interval '1 second' where token_hash=repeat('6',64);
select set_config('request.jwt.claims','{"role":"anon"}',true);
select throws_ok($$select public.eva_patient_auth_command('request_fail',jsonb_build_object('token_hash',repeat('1',64),'browser_hash',repeat('b',64)))$$,'42501',null,'request failure command rejects anon');
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select public.eva_patient_auth_command('request_fail',jsonb_build_object('token_hash',repeat('1',64),'browser_hash',repeat('b',64)));
select is((select status from private.eva_patient_auth_challenges where token_hash=repeat('1',64)),'FAILED','owned REQUESTED challenge becomes FAILED');
select public.eva_patient_auth_command('request_fail',jsonb_build_object('token_hash',repeat('1',64),'browser_hash',repeat('b',64)));
select is((select count(*)::integer from public.eva_commands where command_type='patient.auth.transition' and aggregate_id='11111111-1111-1111-1111-111111111111' and idempotency_key='11111111-1111-1111-1111-111111111111:otp_request_unconfirmed:1'),1,'failure audit receipt is idempotent per challenge');
select public.eva_patient_auth_command('request_fail',jsonb_build_object('token_hash',repeat('2',64),'browser_hash',repeat('f',64)));
select is((select status from private.eva_patient_auth_challenges where token_hash=repeat('2',64)),'REQUESTED','another browser cannot fail the challenge');
select public.eva_patient_auth_command('request_fail',jsonb_build_object('token_hash',repeat('3',64),'browser_hash',repeat('e',64)));
select is((select status from private.eva_patient_auth_challenges where token_hash=repeat('3',64)),'SENT','request failure never alters an already sent challenge');
select public.eva_patient_auth_command('request_fail',jsonb_build_object('token_hash',repeat('4',64),'browser_hash',repeat('f',64)));
select is((select status from private.eva_patient_auth_challenges where token_hash=repeat('4',64)),'SENDING','request failure never alters SENDING challenge');
select public.eva_patient_auth_command('request_fail',jsonb_build_object('token_hash',repeat('5',64),'browser_hash',repeat('0',64)));
select is((select status from private.eva_patient_auth_challenges where token_hash=repeat('5',64)),'CONSUMED','request failure never alters consumed challenge');
select public.eva_patient_auth_command('request_fail',jsonb_build_object('token_hash',repeat('6',64),'browser_hash',repeat('9',64)));
select is((select status from private.eva_patient_auth_challenges where token_hash=repeat('6',64)),'REQUESTED','expired challenge cannot be failed retroactively');

select * from finish();
rollback;
