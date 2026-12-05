begin;

create extension if not exists pgtap with schema extensions;

select plan(11);

select ok(
  has_function_privilege('service_role', 'public.eva_auth_revoke_user_sessions(uuid)', 'EXECUTE'),
  'service_role revokes sessions after a password change'
);
select ok(
  not has_function_privilege('authenticated', 'public.eva_auth_revoke_user_sessions(uuid)', 'EXECUTE'),
  'authenticated clients cannot revoke sessions'
);
select ok(
  not has_function_privilege('anon', 'public.eva_auth_revoke_user_sessions(uuid)', 'EXECUTE'),
  'anon cannot revoke sessions'
);

insert into auth.users(id, email, phone, phone_confirmed_at, raw_app_meta_data) values
  ('d7300000-0000-4000-8000-000000000001', 'pente-fino-auth-a@example.invalid', '5541977310001', now(), '{}'),
  ('d7300000-0000-4000-8000-000000000002', 'pente-fino-auth-b@example.invalid', '5541977310002', now(), '{}');
insert into auth.sessions(id, user_id, created_at, updated_at) values
  ('d7310000-0000-4000-8000-000000000001', 'd7300000-0000-4000-8000-000000000001', now(), now()),
  ('d7310000-0000-4000-8000-000000000002', 'd7300000-0000-4000-8000-000000000001', now(), now()),
  ('d7310000-0000-4000-8000-000000000003', 'd7300000-0000-4000-8000-000000000002', now(), now());
insert into auth.refresh_tokens(token, user_id, session_id, revoked, created_at, updated_at) values
  ('pf-auth-token-a1', 'd7300000-0000-4000-8000-000000000001', 'd7310000-0000-4000-8000-000000000001', false, now(), now()),
  ('pf-auth-token-a2', 'd7300000-0000-4000-8000-000000000001', null, false, now(), now()),
  ('pf-auth-token-b1', 'd7300000-0000-4000-8000-000000000002', 'd7310000-0000-4000-8000-000000000003', false, now(), now());

insert into public.crm_empresas(id, name, slug) values
  ('d7320000-0000-4000-8000-000000000001', 'Pente fino auth', 'pente-fino-auth-d73');
insert into private.eva_patient_auth_accounts(user_id, empresa_id) values
  ('d7300000-0000-4000-8000-000000000001', 'd7320000-0000-4000-8000-000000000001'),
  ('d7300000-0000-4000-8000-000000000002', 'd7320000-0000-4000-8000-000000000001');
insert into private.eva_patient_auth_devices(token_hash, user_id, native_session_id, proof_hash, ciphertext, pin_hash) values
  (repeat('a', 64), 'd7300000-0000-4000-8000-000000000001', 'd7330000-0000-4000-8000-000000000001', repeat('b', 64), 'cifra-a', repeat('c', 64)),
  (repeat('d', 64), 'd7300000-0000-4000-8000-000000000002', 'd7330000-0000-4000-8000-000000000002', repeat('e', 64), 'cifra-b', repeat('f', 64));

select throws_ok(
  $$ select public.eva_auth_revoke_user_sessions('d7300000-0000-4000-8000-000000000001') $$,
  '42501',
  'service_role required',
  'without the service role the RPC refuses'
);

select set_config('request.jwt.claims', '{"role":"service_role"}', true);

select is(
  public.eva_auth_revoke_user_sessions('d7300000-0000-4000-8000-000000000001') ->> 'outcome',
  'REVOKED',
  'the service role revokes the user sessions'
);
select is(
  (select count(*)::int from auth.sessions where user_id = 'd7300000-0000-4000-8000-000000000001'),
  0,
  'every session of the user is gone'
);
select is(
  (select count(*)::int from auth.refresh_tokens where user_id = 'd7300000-0000-4000-8000-000000000001'),
  0,
  'every refresh token of the user is gone, with or without session_id'
);
select is(
  (select count(*)::int from auth.sessions where user_id = 'd7300000-0000-4000-8000-000000000002')
    + (select count(*)::int from auth.refresh_tokens where user_id = 'd7300000-0000-4000-8000-000000000002'),
  2,
  'another user keeps the session and the refresh token'
);
select ok(
  (select revoked_at is not null and ciphertext is null and pin_hash is null
     from private.eva_patient_auth_devices where token_hash = repeat('a', 64)),
  'the native patient device of the user is revoked (no ciphertext, no PIN)'
);
select ok(
  (select revoked_at is null and ciphertext = 'cifra-b' and pin_hash is not null
     from private.eva_patient_auth_devices where token_hash = repeat('d', 64)),
  'another user keeps the native patient device'
);
select is(
  public.eva_auth_revoke_user_sessions(null) ->> 'outcome',
  'INVALID',
  'a null user is refused without touching anything'
);

select * from finish();
rollback;
