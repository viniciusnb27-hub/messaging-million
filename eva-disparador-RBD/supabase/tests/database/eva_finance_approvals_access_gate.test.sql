begin;

create extension if not exists pgtap with schema extensions;

select plan(10);

insert into auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
values
  ('91500000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'finance-requester@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('91500000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'finance-c-level@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('91500000-0000-0000-0000-000000000003', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'finance-member@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('91500000-0000-0000-0000-000000000004', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'finance-outsider@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;

insert into public.profiles (id, name, email, active)
values
  ('91500000-0000-0000-0000-000000000001', 'Finance Requester', 'finance-requester@example.test', true),
  ('91500000-0000-0000-0000-000000000002', 'Finance C Level', 'finance-c-level@example.test', true),
  ('91500000-0000-0000-0000-000000000003', 'Finance Member', 'finance-member@example.test', true),
  ('91500000-0000-0000-0000-000000000004', 'Finance Outsider', 'finance-outsider@example.test', true)
on conflict (id) do update set active = true;

insert into public.crm_empresas (id, name, slug, active)
values
  ('92500000-0000-0000-0000-000000000001', 'Finance Gate A', 'finance-gate-a', true),
  ('92500000-0000-0000-0000-000000000002', 'Finance Gate B', 'finance-gate-b', true)
on conflict (id) do update set active = true;

insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active)
values
  ('92500000-0000-0000-0000-000000000001', '91500000-0000-0000-0000-000000000001', 'operator', '{}'::jsonb, true),
  ('92500000-0000-0000-0000-000000000001', '91500000-0000-0000-0000-000000000002', 'admin', '{}'::jsonb, true),
  ('92500000-0000-0000-0000-000000000001', '91500000-0000-0000-0000-000000000003', 'operator', '{}'::jsonb, true),
  ('92500000-0000-0000-0000-000000000002', '91500000-0000-0000-0000-000000000004', 'operator', '{}'::jsonb, true)
on conflict (empresa_id, user_id) do update set active = true;

insert into private.eva_finance_governance_members (empresa_id, user_id, governance_role, active, seeded_by)
values ('92500000-0000-0000-0000-000000000001', '91500000-0000-0000-0000-000000000002', 'c_level', true, 'test')
on conflict (empresa_id, user_id) do update set active = true;

insert into public.eva_finance_approval_requests (id, empresa_id, kind, subject_id, status, idempotency_key, requested_by, reason)
values
  ('93500000-0000-0000-0000-000000000001', '92500000-0000-0000-0000-000000000001', 'expense', '94500000-0000-0000-0000-000000000001', 'pending', 'finance-gate-a-request', '91500000-0000-0000-0000-000000000001', 'test approval A'),
  ('93500000-0000-0000-0000-000000000002', '92500000-0000-0000-0000-000000000002', 'expense', '94500000-0000-0000-0000-000000000002', 'pending', 'finance-gate-b-request', '91500000-0000-0000-0000-000000000004', 'test approval B')
on conflict (id) do nothing;

select has_function(
  'public',
  'eva_finance_can_read_approval',
  array['uuid', 'uuid'],
  'approval access gate is installed'
);

select ok(
  has_function_privilege('authenticated', 'public.eva_finance_can_read_approval(uuid,uuid)', 'EXECUTE'),
  'authenticated can execute the guarded approval read gate'
);

select ok(
  not has_function_privilege('anon', 'public.eva_finance_can_read_approval(uuid,uuid)', 'EXECUTE'),
  'anon cannot execute the guarded approval read gate'
);

select ok(
  not has_function_privilege('authenticated', 'private.eva_has_capability(uuid,uuid,text)', 'EXECUTE'),
  'browser role still cannot execute the private capability helper'
);

select set_config('request.jwt.claims', '{"sub":"91500000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select is(
  (select count(*) from public.eva_finance_approval_requests where empresa_id = '92500000-0000-0000-0000-000000000001')::integer,
  1,
  'requester can read only their own approval without opening the private helper'
);
reset role;

select set_config('request.jwt.claims', '{"sub":"91500000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select is(
  (select count(*) from public.eva_finance_approval_requests where empresa_id = '92500000-0000-0000-0000-000000000001')::integer,
  1,
  'C-Level member can read the company approval queue'
);
reset role;

select set_config('request.jwt.claims', '{"sub":"91500000-0000-0000-0000-000000000003","role":"authenticated"}', true);
set local role authenticated;
select is(
  (select count(*) from public.eva_finance_approval_requests where empresa_id = '92500000-0000-0000-0000-000000000001')::integer,
  0,
  'member without requester ownership or finance capability cannot read the queue'
);
reset role;

select set_config('request.jwt.claims', '{"sub":"91500000-0000-0000-0000-000000000004","role":"authenticated"}', true);
set local role authenticated;
select is(
  (select count(*) from public.eva_finance_approval_requests where empresa_id = '92500000-0000-0000-0000-000000000001')::integer,
  0,
  'member of another company cannot read cross-tenant approvals'
);
reset role;

select ok(
  exists (
    select 1
      from pg_policies
     where schemaname = 'public'
       and tablename = 'eva_finance_approval_requests'
       and policyname = 'eva_finance_approval_requests_read'
       and qual like '%eva_finance_can_read_approval%'
  ),
  'approval RLS policy delegates to the guarded public gate'
);

select set_config('request.jwt.claims', '{}', true);
select ok(
  not public.eva_finance_can_read_approval('92500000-0000-0000-0000-000000000001', '91500000-0000-0000-0000-000000000001'),
  'unauthenticated call fails closed'
);

select * from finish();
rollback;
