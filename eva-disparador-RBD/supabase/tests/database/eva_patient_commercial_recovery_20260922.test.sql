-- Synthetic recovery/phone-access contract.  All rows are rolled back and this
-- test must never invoke a provider or an Edge Function.
\set ON_ERROR_STOP on
begin;

create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- The two candidate migrations expose server-only RPCs and preserve the
-- first-access proof that the Auth phone has actually been confirmed.
select extensions.has_table(
  'private', 'eva_patient_password_recovery_challenges',
  'recovery challenges are durable and private'
);
select extensions.ok(
  (select relrowsecurity
     from pg_catalog.pg_class
    where oid = 'private.eva_patient_password_recovery_challenges'::regclass),
  'recovery challenges have RLS enabled'
);
select extensions.has_function(
  'public', 'eva_patient_password_recovery_start', array['text', 'text'],
  'recovery start RPC exists'
);
select extensions.has_function(
  'public', 'eva_patient_password_recovery_verify', array['uuid', 'text'],
  'recovery verification RPC exists'
);
select extensions.has_function(
  'public', 'eva_patient_password_recovery_consume', array['uuid', 'uuid'],
  'recovery consume RPC exists'
);
select extensions.ok(
  not has_function_privilege(
    'authenticated',
    'public.eva_patient_password_recovery_start(text,text)',
    'EXECUTE'
  ),
  'browser callers cannot start a password-recovery challenge directly'
);
select extensions.ok(
  has_function_privilege(
    'service_role',
    'public.eva_patient_password_recovery_start(text,text)',
    'EXECUTE'
  ),
  'only the server transport can start a password-recovery challenge'
);
select extensions.has_function(
  'public', 'eva_patient_first_access_otp_bind_phone_account',
  array['uuid', 'uuid', 'text', 'text'],
  'phone-native first-access bind RPC exists'
);
select extensions.ok(
  position(
    'phone_confirmed_at is not null' in
    pg_get_functiondef(
      'public.eva_patient_first_access_otp_bind_phone_account(uuid,uuid,text,text)'::regprocedure
    )
  ) > 0,
  'first access requires a provider-confirmed Auth phone'
);

-- Isolated tenant/device and patient identities.  The phone values are
-- fictional test values; no message can be created by these RPCs.
insert into auth.users(id, email, phone, phone_confirmed_at) values
  ('fa000000-0000-4000-8000-000000000001', 'recovery-good@example.invalid', '5511999901001', now()),
  ('fa000000-0000-4000-8000-000000000002', 'recovery-device-owner@example.invalid', '5511999901099', now()),
  ('fa000000-0000-4000-8000-000000000003', 'recovery-legacy@example.invalid', '5511999901003', null),
  ('fa000000-0000-4000-8000-000000000004', 'recovery-replay@example.invalid', '5511999901002', now()),
  ('fa000000-0000-4000-8000-000000000005', 'recovery-cross-device@example.invalid', '5511999901004', now())
on conflict (id) do nothing;

insert into public.crm_empresas(id, name, slug) values
  ('fb000000-0000-4000-8000-000000000001', 'Recovery Fixture A', 'recovery-fixture-a'),
  ('fb000000-0000-4000-8000-000000000002', 'Recovery Fixture B', 'recovery-fixture-b')
on conflict (id) do nothing;

insert into public.pipelines(id, name, owner_id, empresa_id) values
  ('fc000000-0000-4000-8000-000000000001', 'Recovery A', 'fa000000-0000-4000-8000-000000000002', 'fb000000-0000-4000-8000-000000000001'),
  ('fc000000-0000-4000-8000-000000000002', 'Recovery B', 'fa000000-0000-4000-8000-000000000002', 'fb000000-0000-4000-8000-000000000002')
on conflict (id) do nothing;
insert into public.pipeline_stages(id, pipeline_id, name, empresa_id) values
  ('fd000000-0000-4000-8000-000000000001', 'fc000000-0000-4000-8000-000000000001', 'Recovery A', 'fb000000-0000-4000-8000-000000000001'),
  ('fd000000-0000-4000-8000-000000000002', 'fc000000-0000-4000-8000-000000000002', 'Recovery B', 'fb000000-0000-4000-8000-000000000002')
on conflict (id) do nothing;

insert into public.devices(id, user_id, name, instance_name, provider, status) values
  ('fe000000-0000-4000-8000-000000000001', 'fa000000-0000-4000-8000-000000000002', 'Recovery device A', 'recovery-a', 'uazapi', 'connected'),
  ('fe000000-0000-4000-8000-000000000002', 'fa000000-0000-4000-8000-000000000002', 'Recovery device B', 'recovery-b', 'uazapi', 'connected'),
  ('fe000000-0000-4000-8000-000000000003', 'fa000000-0000-4000-8000-000000000002', 'Recovery draining device C', 'recovery-c', 'uazapi', 'connected'),
  ('fe000000-0000-4000-8000-000000000004', 'fa000000-0000-4000-8000-000000000002', 'Recovery draining device D', 'recovery-d', 'uazapi', 'connected')
on conflict (id) do nothing;
insert into public.device_empresa_assignments(device_id, empresa_id) values
  ('fe000000-0000-4000-8000-000000000001', 'fb000000-0000-4000-8000-000000000001'),
  ('fe000000-0000-4000-8000-000000000002', 'fb000000-0000-4000-8000-000000000002'),
  ('fe000000-0000-4000-8000-000000000003', 'fb000000-0000-4000-8000-000000000001'),
  ('fe000000-0000-4000-8000-000000000004', 'fb000000-0000-4000-8000-000000000001')
on conflict do nothing;

-- Production only accepts agent owners with an active EVA profile
-- (private.crm_agent_company_access -> private.eva_profile_is_active).
insert into public.profiles(id, name, active) values
  ('fa000000-0000-4000-8000-000000000002', 'Recovery device owner', true)
on conflict (id) do update set active = true;
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('fb000000-0000-4000-8000-000000000001', 'fa000000-0000-4000-8000-000000000002', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id, user_id, name, type, status, empresa_id) values
  ('fe100000-0000-4000-8000-000000000001', 'fa000000-0000-4000-8000-000000000002', 'Recovery active receptive', 'receptive', 'active', 'fb000000-0000-4000-8000-000000000001'),
  ('fe100000-0000-4000-8000-000000000003', 'fa000000-0000-4000-8000-000000000002', 'Recovery draining receptive C', 'receptive', 'active', 'fb000000-0000-4000-8000-000000000001'),
  ('fe100000-0000-4000-8000-000000000004', 'fa000000-0000-4000-8000-000000000002', 'Recovery draining receptive D', 'receptive', 'active', 'fb000000-0000-4000-8000-000000000001')
on conflict (id) do nothing;
insert into public.agent_devices(agent_id, device_id, lifecycle) values
  ('fe100000-0000-4000-8000-000000000001', 'fe000000-0000-4000-8000-000000000001', 'active'),
  ('fe100000-0000-4000-8000-000000000003', 'fe000000-0000-4000-8000-000000000003', 'draining'),
  ('fe100000-0000-4000-8000-000000000004', 'fe000000-0000-4000-8000-000000000004', 'draining')
on conflict do nothing;

insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number) values
  ('ff000000-0000-4000-8000-000000000001', 'fb000000-0000-4000-8000-000000000001', 'fc000000-0000-4000-8000-000000000001', 'fd000000-0000-4000-8000-000000000001', 'Recovery good', '5511999901001'),
  ('ff000000-0000-4000-8000-000000000002', 'fb000000-0000-4000-8000-000000000001', 'fc000000-0000-4000-8000-000000000001', 'fd000000-0000-4000-8000-000000000001', 'Recovery legacy', '5511999901003'),
  ('ff000000-0000-4000-8000-000000000003', 'fb000000-0000-4000-8000-000000000001', 'fc000000-0000-4000-8000-000000000001', 'fd000000-0000-4000-8000-000000000001', 'Recovery replay', '5511999901002'),
  ('ff000000-0000-4000-8000-000000000004', 'fb000000-0000-4000-8000-000000000001', 'fc000000-0000-4000-8000-000000000001', 'fd000000-0000-4000-8000-000000000001', 'Recovery cross device', '5511999901004')
on conflict (id) do nothing;

insert into public.eva_identity_profiles(user_id, email, phone, cpf_digits, status) values
  ('fa000000-0000-4000-8000-000000000001', 'recovery-good@example.invalid', '5511999901001', '52998224725', 'active'),
  ('fa000000-0000-4000-8000-000000000003', 'recovery-legacy@example.invalid', '5511999901003', '15350946056', 'active'),
  ('fa000000-0000-4000-8000-000000000004', 'recovery-replay@example.invalid', '5511999901002', '11144477735', 'active'),
  ('fa000000-0000-4000-8000-000000000005', 'recovery-cross-device@example.invalid', '5511999901004', '93541134780', 'active')
on conflict (user_id) do nothing;

select set_config('request.jwt.claims', '{"role":"service_role"}', true);

select extensions.is(
  private.eva_patient_password_recovery_select_active_receptive_device(
    'fb000000-0000-4000-8000-000000000001'
  ),
  'fe000000-0000-4000-8000-000000000001'::uuid,
  'three connected tenant devices with one active receptive binding select only that device'
);

create temp table recovery_good as
select public.eva_patient_password_recovery_start(
  'recovery-good@example.invalid', repeat('a', 64)
) result;
select extensions.is(
  (select result->>'outcome' from recovery_good), 'ACCEPTED',
  'valid confirmed patient receives a neutral accepted start response'
);
select extensions.ok(
  (select result ? 'challengeId' from recovery_good),
  'only the valid unique confirmed patient receives a challenge identifier'
);
select extensions.ok(
  (select expires_at > now() + interval '9 minutes 50 seconds'
      and expires_at <= now() + interval '10 minutes 1 second'
     from private.eva_patient_password_recovery_challenges
    where id = (select (result->>'challengeId')::uuid from recovery_good)),
  'recovery challenge validity is bounded to ten minutes'
);
select extensions.is(
  (select candidate->>'purpose'
     from public.eva_patient_password_recovery_candidates(10) candidate
    where candidate->>'recoveryId' = (select result->>'challengeId' from recovery_good)),
  'PASSWORD_RECOVERY',
  'worker candidate is purpose-bound to password recovery'
);

update public.agent_devices
   set lifecycle = 'draining'
 where agent_id = 'fe100000-0000-4000-8000-000000000001'
   and device_id = 'fe000000-0000-4000-8000-000000000001';
select extensions.is(
  (select count(*)::integer from public.eva_patient_password_recovery_candidates(10) candidate
    where candidate->>'recoveryId' = (select result->>'challengeId' from recovery_good)),
  0,
  'candidate is withheld when its selected receptive route is no longer active'
);
select extensions.is(
  (select public.eva_patient_password_recovery_issue(
    (select (result->>'challengeId')::uuid from recovery_good), repeat('b', 64)
  )->>'outcome'),
  'UNAVAILABLE',
  'OTP issue fails closed when the selected receptive route changes'
);
update public.agent_devices
   set lifecycle = 'active'
 where agent_id = 'fe100000-0000-4000-8000-000000000001'
   and device_id = 'fe000000-0000-4000-8000-000000000001';

create temp table recovery_good_issue as
select public.eva_patient_password_recovery_issue(
  (select (result->>'challengeId')::uuid from recovery_good), repeat('b', 64)
) result;
select extensions.is(
  (select result->>'outcome' from recovery_good_issue), 'PENDING_DELIVERY',
  'only one issue claim can move the challenge to pending delivery'
);
select extensions.is(
  (select public.eva_patient_password_recovery_issue(
    (select (result->>'challengeId')::uuid from recovery_good), repeat('b', 64)
  )->>'outcome'),
  'UNAVAILABLE',
  'OTP issue claim cannot be replayed'
);
select extensions.is(
  (select public.eva_patient_password_recovery_verify(
    (select (result->>'challengeId')::uuid from recovery_good), repeat('c', 64)
  )->>'outcome'), 'UNAVAILABLE', 'first invalid OTP is neutral'
);
select extensions.is(
  (select public.eva_patient_password_recovery_verify(
    (select (result->>'challengeId')::uuid from recovery_good), repeat('c', 64)
  )->>'outcome'), 'UNAVAILABLE', 'second invalid OTP is neutral'
);
select extensions.is(
  (select public.eva_patient_password_recovery_verify(
    (select (result->>'challengeId')::uuid from recovery_good), repeat('c', 64)
  )->>'outcome'), 'UNAVAILABLE', 'third invalid OTP is neutral'
);
select extensions.is(
  (select public.eva_patient_password_recovery_verify(
    (select (result->>'challengeId')::uuid from recovery_good), repeat('c', 64)
  )->>'outcome'), 'UNAVAILABLE', 'fourth invalid OTP is neutral'
);
select extensions.is(
  (select public.eva_patient_password_recovery_verify(
    (select (result->>'challengeId')::uuid from recovery_good), repeat('c', 64)
  )->>'outcome'), 'UNAVAILABLE', 'fifth invalid OTP is neutral'
);
select extensions.is(
  (select verification_attempts from private.eva_patient_password_recovery_challenges
    where id = (select (result->>'challengeId')::uuid from recovery_good)),
  5, 'challenge records at most five invalid verification attempts'
);
select extensions.is(
  (select public.eva_patient_password_recovery_verify(
    (select (result->>'challengeId')::uuid from recovery_good), repeat('b', 64)
  )->>'outcome'), 'UNAVAILABLE',
  'a sixth verification attempt cannot redeem an otherwise correct OTP'
);
select extensions.is(
  (select status from private.eva_patient_password_recovery_challenges
    where id = (select (result->>'challengeId')::uuid from recovery_good)),
  'REVOKED', 'the locked challenge is durably revoked'
);

create temp table recovery_replay as
select public.eva_patient_password_recovery_start(
  '5511999901002', repeat('d', 64)
) result;
select extensions.ok(
  (select result ? 'challengeId' from recovery_replay),
  'second valid confirmed patient receives an independent challenge'
);
select extensions.is(
  (select public.eva_patient_password_recovery_issue(
    (select (result->>'challengeId')::uuid from recovery_replay), repeat('e', 64)
  )->>'outcome'), 'PENDING_DELIVERY', 'second challenge is issuable'
);
select extensions.is(
  (select public.eva_patient_password_recovery_verify(
    (select (result->>'challengeId')::uuid from recovery_replay), repeat('e', 64)
  )->>'outcome'), 'PASSWORD_UPDATE_CLAIMED',
  'correct OTP claims exactly one password-update transition'
);
select extensions.is(
  (select public.eva_patient_password_recovery_verify(
    (select (result->>'challengeId')::uuid from recovery_replay), repeat('e', 64)
  )->>'outcome'), 'UNAVAILABLE',
  'claimed recovery verification cannot be replayed'
);
select extensions.is(
  (select public.eva_patient_password_recovery_consume(
    (select (result->>'challengeId')::uuid from recovery_replay),
    'fa000000-0000-4000-8000-000000000001'
  )->>'outcome'), 'UNAVAILABLE', 'another user cannot consume the claimed recovery'
);
select extensions.is(
  (select public.eva_patient_password_recovery_consume(
    (select (result->>'challengeId')::uuid from recovery_replay),
    'fa000000-0000-4000-8000-000000000004'
  )->>'outcome'), 'CONSUMED', 'claimed recovery can be consumed only by its bound user'
);
select extensions.is(
  (select public.eva_patient_password_recovery_consume(
    (select (result->>'challengeId')::uuid from recovery_replay),
    'fa000000-0000-4000-8000-000000000004'
  )->>'outcome'), 'UNAVAILABLE', 'consumed recovery cannot be replayed'
);

-- A legacy profile merely declaring a phone, a duplicate phone across
-- companies, or a device in another company all fail closed with the same
-- neutral public result and create no recovery challenge.
create temp table recovery_expired as
select public.eva_patient_password_recovery_start('5511999901002', repeat('8', 64)) result;
select extensions.is(
  (select public.eva_patient_password_recovery_issue(
    (select (result->>'challengeId')::uuid from recovery_expired), repeat('7', 64)
  )->>'outcome'), 'PENDING_DELIVERY', 'fresh challenge is issued before expiry test'
);
update private.eva_patient_password_recovery_challenges
   set expires_at = now() - interval '1 second'
 where id = (select (result->>'challengeId')::uuid from recovery_expired);
select extensions.is(
  (select public.eva_patient_password_recovery_verify(
    (select (result->>'challengeId')::uuid from recovery_expired), repeat('7', 64)
  )->>'outcome'), 'UNAVAILABLE', 'expired OTP cannot claim a password update even with correct hash'
);
select extensions.is(
  (select public.eva_patient_password_recovery_consume(
    (select (result->>'challengeId')::uuid from recovery_expired),
    'fa000000-0000-4000-8000-000000000004'
  )->>'outcome'), 'UNAVAILABLE', 'unverified expired OTP cannot be consumed'
);

select public.eva_patient_password_recovery_start(
  'recovery-legacy@example.invalid', repeat('f', 64)
);
select extensions.is(
  (select count(*)::integer from private.eva_patient_password_recovery_challenges
    where user_id = 'fa000000-0000-4000-8000-000000000003'),
  0, 'legacy profile without confirmed Auth phone cannot receive recovery'
);

insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number) values
  ('ff000000-0000-4000-8000-000000000005', 'fb000000-0000-4000-8000-000000000002', 'fc000000-0000-4000-8000-000000000002', 'fd000000-0000-4000-8000-000000000002', 'Duplicate company B', '5511999901001');
select public.eva_patient_password_recovery_start(
  'recovery-good@example.invalid', repeat('a', 64)
);
select extensions.is(
  (select count(*)::integer from private.eva_patient_password_recovery_challenges
    where user_id = 'fa000000-0000-4000-8000-000000000001'),
  1, 'ambiguous same-phone lead across companies does not create a new challenge'
);

update public.agent_devices
   set lifecycle = 'active'
 where agent_id = 'fe100000-0000-4000-8000-000000000003'
   and device_id = 'fe000000-0000-4000-8000-000000000003';
select public.eva_patient_password_recovery_start(
  'recovery-cross-device@example.invalid', repeat('9', 64)
);
select extensions.is(
  (select count(*)::integer from private.eva_patient_password_recovery_challenges
    where user_id = 'fa000000-0000-4000-8000-000000000005'),
  0, 'two active receptive tenant routes are ambiguous and cannot start recovery'
);
update public.agent_devices
   set lifecycle = 'draining'
 where agent_id = 'fe100000-0000-4000-8000-000000000003'
   and device_id = 'fe000000-0000-4000-8000-000000000003';

-- Leave no active device in company A.  Device B remains connected, but is
-- exclusively assigned to company B and must not be used as a fallback.
-- Production refuses to release an assignment still used by an agent binding
-- (trigger protect_device_assignment_tenant_integrity), so unbind it first.
delete from public.agent_devices
 where device_id = 'fe000000-0000-4000-8000-000000000001';
update public.device_empresa_assignments
   set released_at = now()
 where device_id = 'fe000000-0000-4000-8000-000000000001'
   and released_at is null;
select public.eva_patient_password_recovery_start(
  'recovery-cross-device@example.invalid', repeat('9', 64)
);
select extensions.is(
  (select count(*)::integer from private.eva_patient_password_recovery_challenges
    where user_id = 'fa000000-0000-4000-8000-000000000005'),
  0, 'connected device assigned only to another company cannot issue recovery'
);

select * from extensions.finish();
rollback;
