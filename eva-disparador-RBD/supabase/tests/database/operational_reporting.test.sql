begin;

create extension if not exists pgtap with schema extensions;

select plan(11);

select has_function(
  'public',
  'get_operational_report',
  array['uuid', 'jsonb'],
  'operational reporting RPC is installed'
);

insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password,
  email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values (
  '10000000-0000-0000-0000-000000000001',
  '00000000-0000-0000-0000-000000000000',
  'authenticated',
  'authenticated',
  'report-owner@example.test',
  'not-used-in-tests',
  now(),
  '{"provider":"email","providers":["email"]}'::jsonb,
  '{}'::jsonb,
  now(),
  now()
) on conflict (id) do nothing;

insert into public.profiles (id, name, email, active)
values (
  '10000000-0000-0000-0000-000000000001',
  'Dono do relatório',
  'report-owner@example.test',
  true
)
on conflict (id) do update
set name = excluded.name,
    email = excluded.email,
    active = true;

insert into public.crm_empresas (id, name, slug, active)
values (
  '80000000-0000-0000-0000-000000000001',
  'Empresa de relatórios',
  'reporting-test',
  true
)
on conflict (id) do update
set name = excluded.name,
    slug = excluded.slug,
    active = true;

insert into public.crm_empresas (id, name, slug, active)
values (
  '80000000-0000-0000-0000-000000000002',
  'Outra empresa de relatórios',
  'reporting-test-other',
  true
)
on conflict (id) do update
set name = excluded.name,
    slug = excluded.slug,
    active = true;

insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active)
values (
  '80000000-0000-0000-0000-000000000001',
  '10000000-0000-0000-0000-000000000001',
  'admin',
  '{}'::jsonb,
  true
)
on conflict (empresa_id, user_id) do update
set role = 'admin',
    permissions = '{}'::jsonb,
    active = true;

insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active)
values (
  '80000000-0000-0000-0000-000000000002',
  '10000000-0000-0000-0000-000000000001',
  'admin',
  '{}'::jsonb,
  true
)
on conflict (empresa_id, user_id) do update
set role = 'admin',
    permissions = '{}'::jsonb,
    active = true;

insert into public.devices (id, user_id, name, instance_name, status)
values (
  '81000000-0000-0000-0000-000000000001',
  '10000000-0000-0000-0000-000000000001',
  'Dispositivo de relatórios',
  'reporting-device',
  'connected'
);

-- Production requires every campaign agent to belong to the campaign company
-- (trigger assert_blast_campaign_tenant_integrity), so each empresa gets its
-- own agent.
insert into public.agents (id, user_id, empresa_id, name, status)
values
  (
    '82000000-0000-0000-0000-000000000001',
    '10000000-0000-0000-0000-000000000001',
    '80000000-0000-0000-0000-000000000001',
    'Agente de relatórios',
    'active'
  ),
  (
    '82000000-0000-0000-0000-000000000002',
    '10000000-0000-0000-0000-000000000001',
    '80000000-0000-0000-0000-000000000002',
    'Agente da outra empresa',
    'active'
  );

insert into public.blast_campaigns (
  id,
  agent_id,
  user_id,
  name,
  status,
  total_contacts,
  interval_seconds,
  approval_status,
  empresa_id
)
values (
  '83000000-0000-0000-0000-000000000001',
  '82000000-0000-0000-0000-000000000001',
  '10000000-0000-0000-0000-000000000001',
  'Campanha de relatórios',
  'completed',
  1,
  5,
  'approved',
  '80000000-0000-0000-0000-000000000001'
);

insert into public.blast_contacts (
  id,
  campaign_id,
  phone,
  status,
  sent_at,
  sent_device_id,
  created_at
)
values (
  '84000000-0000-0000-0000-000000000001',
  '83000000-0000-0000-0000-000000000001',
  '5541999999999',
  'sent',
  '2026-07-01T12:00:00Z',
  '81000000-0000-0000-0000-000000000001',
  '2026-07-01T11:55:00Z'
);

insert into public.blast_campaigns (
  id,
  agent_id,
  user_id,
  name,
  status,
  total_contacts,
  interval_seconds,
  approval_status,
  empresa_id
)
values (
  '83000000-0000-0000-0000-000000000002',
  '82000000-0000-0000-0000-000000000002',
  '10000000-0000-0000-0000-000000000001',
  'Campanha da outra empresa',
  'completed',
  1,
  5,
  'approved',
  '80000000-0000-0000-0000-000000000002'
);

insert into public.blast_contacts (
  id,
  campaign_id,
  phone,
  status,
  sent_at,
  sent_device_id,
  created_at
)
values (
  '84000000-0000-0000-0000-000000000002',
  '83000000-0000-0000-0000-000000000002',
  '5511999999999',
  'sent',
  '2026-07-01T12:00:00Z',
  '81000000-0000-0000-0000-000000000001',
  '2026-07-01T11:55:00Z'
);

insert into public.conversations (
  id,
  agent_id,
  device_id,
  contact_number,
  status,
  created_at,
  last_message_at,
  clinic_account_created,
  clinic_account_created_at,
  clinic_account_created_at_source,
  empresa_id
)
values (
  '85000000-0000-0000-0000-000000000001',
  '82000000-0000-0000-0000-000000000001',
  '81000000-0000-0000-0000-000000000001',
  '5541999999999',
  'active',
  '2026-07-01T12:05:00Z',
  '2026-07-01T12:05:00Z',
  true,
  '2026-07-01T12:05:00Z',
  'estimated',
  '80000000-0000-0000-0000-000000000001'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"10000000-0000-0000-0000-000000000001","role":"authenticated"}',
  true
);
set local role authenticated;

create temporary table owner_report as
select public.get_operational_report(
  '80000000-0000-0000-0000-000000000001'::uuid,
  '{"from":"2026-07-01T00:00:00Z","to":"2026-07-02T00:00:00Z"}'::jsonb
) as payload;

select is(
  (select (payload #>> '{summary,prospected}')::integer from owner_report),
  1,
  'report counts only contacts from the selected company'
);
select is(
  (public.get_operational_report(
    '80000000-0000-0000-0000-000000000002'::uuid,
    '{"from":"2026-07-01T00:00:00Z","to":"2026-07-02T00:00:00Z"}'::jsonb
  ) #>> '{summary,prospected}')::integer,
  1,
  'the other selected company receives its own contact only'
);
select is(
  (select (payload #>> '{summary,replies}')::integer from owner_report),
  1,
  'report matches a reply to the sent contact'
);
select is(
  (select (payload #>> '{summary,clinic_accounts}')::integer from owner_report),
  1,
  'report counts clinic accounts by their creation timestamp'
);
select is(
  (select (payload #>> '{summary,historical_estimated_count}')::integer from owner_report),
  1,
  'report distinguishes estimated historical clinic data'
);
select is(
  (select payload #>> '{by_geography,0,state}' from owner_report),
  'PR',
  'DDD 41 maps to Paraná'
);
select is(
  (select payload #>> '{by_geography,0,macro_region}' from owner_report),
  'Sul',
  'Paraná maps to the South macro-region'
);
select is(
  (select (public.get_operational_report('80000000-0000-0000-0000-000000000001'::uuid, '{"from":"2026-07-01T00:00:00Z","to":"2026-07-02T00:00:00Z","ddd":"41"}'::jsonb) #>> '{summary,prospected}')::integer),
  1,
  'DDD filter keeps matching records'
);
select is(
  (select (public.get_operational_report('80000000-0000-0000-0000-000000000001'::uuid, '{"from":"2026-07-01T00:00:00Z","to":"2026-07-02T00:00:00Z","statuses":["sent"]}'::jsonb) #>> '{summary,prospected}')::integer),
  1,
  'status filter keeps matching delivery records'
);

reset role;
set local role authenticated;
select set_config(
  'request.jwt.claims',
  '{"sub":"10000000-0000-0000-0000-000000000002","role":"authenticated"}',
  true
);

select throws_ok(
  $$select public.get_operational_report('80000000-0000-0000-0000-000000000001'::uuid, '{"from":"2026-07-01T00:00:00Z","to":"2026-07-02T00:00:00Z"}'::jsonb)$$,
  '42501',
  'empresa access denied',
  'another user is denied instead of receiving an empty cross-tenant report'
);

select * from finish();
rollback;
