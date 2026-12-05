begin;

create extension if not exists pgtap with schema extensions;

select plan(7);

select has_function(
  'public',
  'get_scheduled_report_snapshot',
  array['uuid', 'uuid', 'text', 'jsonb'],
  'scheduled WhatsApp reports have an explicit empresa-scoped overload'
);

insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password,
  email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values (
  '91000000-0000-0000-0000-000000000001',
  '00000000-0000-0000-0000-000000000000',
  'authenticated', 'authenticated', 'scheduled-report-owner@example.test', 'not-used-in-tests',
  now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, now(), now()
) on conflict (id) do nothing;

insert into public.profiles (id, name, email, active)
values ('91000000-0000-0000-0000-000000000001', 'Scheduled report owner', 'scheduled-report-owner@example.test', true)
on conflict (id) do update set active = true;

insert into public.crm_empresas (id, name, slug, active)
values
  ('92000000-0000-0000-0000-000000000001', 'Scheduled report empresa A', 'scheduled-report-a', true),
  ('92000000-0000-0000-0000-000000000002', 'Scheduled report empresa B', 'scheduled-report-b', true)
on conflict (id) do update set active = true;

insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active)
values
  ('92000000-0000-0000-0000-000000000001', '91000000-0000-0000-0000-000000000001', 'admin', '{}'::jsonb, true),
  ('92000000-0000-0000-0000-000000000002', '91000000-0000-0000-0000-000000000001', 'admin', '{}'::jsonb, true)
on conflict (empresa_id, user_id) do update set active = true;

-- Production requires every campaign agent to belong to the campaign company
-- (trigger assert_blast_campaign_tenant_integrity), so each empresa gets its
-- own agent.
insert into public.agents (id, user_id, empresa_id, name, status)
values
  ('93000000-0000-0000-0000-000000000001', '91000000-0000-0000-0000-000000000001', '92000000-0000-0000-0000-000000000001', 'Scheduled report agent', 'active'),
  ('93000000-0000-0000-0000-000000000002', '91000000-0000-0000-0000-000000000001', '92000000-0000-0000-0000-000000000002', 'Scheduled report agent B', 'active')
on conflict (id) do nothing;

insert into public.blast_campaigns (
  id, agent_id, user_id, name, status, total_contacts, interval_seconds, approval_status, empresa_id
) values
  ('94000000-0000-0000-0000-000000000001', '93000000-0000-0000-0000-000000000001', '91000000-0000-0000-0000-000000000001', 'Scheduled A', 'completed', 1, 5, 'approved', '92000000-0000-0000-0000-000000000001'),
  ('94000000-0000-0000-0000-000000000002', '93000000-0000-0000-0000-000000000002', '91000000-0000-0000-0000-000000000001', 'Scheduled B', 'completed', 1, 5, 'approved', '92000000-0000-0000-0000-000000000002')
on conflict (id) do nothing;

insert into public.blast_contacts (id, campaign_id, phone, status, sent_at, created_at)
values
  ('95000000-0000-0000-0000-000000000001', '94000000-0000-0000-0000-000000000001', '5511999990001', 'sent', '2026-08-10T12:00:00Z', '2026-08-10T12:00:00Z'),
  ('95000000-0000-0000-0000-000000000002', '94000000-0000-0000-0000-000000000002', '5511999990002', 'sent', '2026-08-10T12:00:00Z', '2026-08-10T12:00:00Z')
on conflict (id) do nothing;

select set_config('request.jwt.claim.role', 'service_role', true);

select is(
  public.get_scheduled_report_snapshot(
    '91000000-0000-0000-0000-000000000001', 'email', '{}'::jsonb
  ) ->> 'channel',
  'email',
  'legacy e-mail snapshot contract remains available'
);

select is(
  (
    public.get_scheduled_report_snapshot(
      '91000000-0000-0000-0000-000000000001',
      '92000000-0000-0000-0000-000000000001',
      'whatsapp',
      '{"from":"2026-08-01T00:00:00Z","to":"2026-08-16T00:00:00Z"}'::jsonb
    ) #>> '{summary,prospected}'
  )::integer,
  1,
  'empresa A snapshot excludes campaign data from empresa B'
);

select is(
  (
    jsonb_array_length(
      public.get_scheduled_report_snapshot(
        '91000000-0000-0000-0000-000000000001',
        '92000000-0000-0000-0000-000000000001',
        'whatsapp',
        '{"from":"2026-08-01T00:00:00Z","to":"2026-08-16T00:00:00Z"}'::jsonb
      ) -> 'by_campaign'
    )
  ),
  1,
  'empresa A snapshot contains only its campaign row'
);

select throws_ok(
  $$select public.get_scheduled_report_snapshot(
    '91000000-0000-0000-0000-000000000001', null, 'whatsapp', '{}'::jsonb
  )$$,
  '42501',
  'empresa scope is required for scheduled WhatsApp reports',
  'missing empresa scope fails closed'
);

update public.crm_empresa_members
set active = false
where empresa_id = '92000000-0000-0000-0000-000000000001'
  and user_id = '91000000-0000-0000-0000-000000000001';

select throws_ok(
  $$select public.get_scheduled_report_snapshot(
    '91000000-0000-0000-0000-000000000001',
    '92000000-0000-0000-0000-000000000001',
    'whatsapp',
    '{"from":"2026-08-01T00:00:00Z","to":"2026-08-16T00:00:00Z"}'::jsonb
  )$$,
  '42501',
  'scheduled report empresa access denied',
  'revoked membership prevents a later scheduled snapshot'
);

select throws_ok(
  $$select public.get_scheduled_report_snapshot(
    '91000000-0000-0000-0000-000000000001', 'whatsapp', '{}'::jsonb
  )$$,
  '42501',
  'empresa scope is required for scheduled WhatsApp reports',
  'legacy three-argument WhatsApp invocation remains fail-closed'
);

select * from finish();
rollback;
