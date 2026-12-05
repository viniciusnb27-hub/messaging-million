begin;

create extension if not exists pgtap with schema extensions;

select plan(13);

insert into auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
values
  ('a1500000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'salvy-member@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('a1500000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'salvy-outsider@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;

insert into public.profiles (id, name, email, active)
values
  ('a1500000-0000-0000-0000-000000000001', 'Salvy Member', 'salvy-member@example.test', true),
  ('a1500000-0000-0000-0000-000000000002', 'Salvy Outsider', 'salvy-outsider@example.test', true)
on conflict (id) do update set active = true;

insert into public.crm_empresas (id, name, slug, active)
values
  ('a2500000-0000-0000-0000-000000000001', 'Salvy Foundation A', 'salvy-foundation-a', true),
  ('a2500000-0000-0000-0000-000000000002', 'Salvy Foundation B', 'salvy-foundation-b', true)
on conflict (id) do update set active = true;

insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active)
values ('a2500000-0000-0000-0000-000000000001', 'a1500000-0000-0000-0000-000000000001', 'operator', '{}'::jsonb, true)
on conflict (empresa_id, user_id) do update set active = true;

select has_table('private', 'eva_salvy_tenant_controls', 'Salvy tenant controls exist');
select has_table('private', 'eva_salvy_foundation_audit', 'Salvy foundation audit exists');
select has_function('public', 'eva_salvy_foundation_status', array['uuid'], 'member-safe Salvy status RPC exists');
select has_function('public', 'eva_salvy_record_fake_health', array['uuid', 'text', 'text'], 'service fake health recorder exists');

select ok(
  has_function_privilege('authenticated', 'public.eva_salvy_foundation_status(uuid)', 'EXECUTE'),
  'authenticated member can call the read-only status RPC'
);

select ok(
  not has_function_privilege('anon', 'public.eva_salvy_foundation_status(uuid)', 'EXECUTE'),
  'anon cannot call Salvy status RPC'
);

select ok(
  not has_function_privilege('authenticated', 'public.eva_salvy_record_fake_health(uuid,text,text)', 'EXECUTE'),
  'browser cannot write fake health audit events'
);

select ok(
  has_function_privilege('service_role', 'public.eva_salvy_record_fake_health(uuid,text,text)', 'EXECUTE'),
  'service role can record redacted fake health events'
);

select set_config('request.jwt.claims', '{"sub":"a1500000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select is(
  public.eva_salvy_foundation_status('a2500000-0000-0000-0000-000000000001') ->> 'state',
  'disabled',
  'member sees disabled by default'
);
select is(
  public.eva_salvy_foundation_status('a2500000-0000-0000-0000-000000000001') ->> 'providerNetworkAllowed',
  'false',
  'status permanently denies provider network in this foundation'
);
select is(
  public.eva_salvy_foundation_status('a2500000-0000-0000-0000-000000000001') ->> 'featureFlagEnabled',
  'false',
  'Salvy foundation feature flag defaults to disabled'
);
reset role;

select set_config('request.jwt.claims', '{"sub":"a1500000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.eva_salvy_foundation_status('a2500000-0000-0000-0000-000000000001')$$,
  '42501',
  'Salvy foundation access denied',
  'cross-tenant status access fails closed'
);
reset role;

select ok(
  not exists (
    select 1
      from pg_proc procedure
      join pg_namespace namespace on namespace.oid = procedure.pronamespace
     where namespace.nspname = 'public'
       and procedure.proname = 'eva_salvy_foundation_status'
       and position('fetch(' in lower(pg_get_functiondef(procedure.oid))) > 0
  ),
  'status RPC has no provider network call'
);

select * from finish();
rollback;
