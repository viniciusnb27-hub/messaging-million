begin;

create extension if not exists pgtap with schema extensions;

select plan(13);

select has_table('public', 'report_presets', 'saved report presets are installed');
select has_table('public', 'report_shares', 'expiring report shares are installed');
select has_table('public', 'report_delivery_schedules', 'report schedules are installed');
select has_function('public', 'claim_report_delivery_schedules', array['integer', 'uuid'], 'schedule claim RPC is installed');
select has_function('public', 'complete_report_delivery_schedule', array['uuid', 'uuid', 'boolean', 'text'], 'schedule completion RPC is installed');
select has_function('public', 'get_scheduled_report_snapshot', array['uuid', 'text', 'jsonb'], 'service snapshot RPC is installed');
select ok(
  exists (
    select 1 from pg_policies
    where schemaname = 'public' and tablename = 'report_presets' and policyname = 'Users read own report presets'
  ),
  'preset ownership policy exists'
);
select ok(
  exists (
    select 1 from pg_policies
    where schemaname = 'public' and tablename = 'report_shares' and policyname = 'Users read own report shares'
  ),
  'share ownership policy exists'
);

insert into public.profiles (id, name, email)
values ('95000000-0000-0000-0000-000000000001', 'Report owner', 'reports@example.test');
-- Production scopes presets, schedules and the e-mail outbox to one active
-- operation (trigger assert_active_report_empresa, empresa_id not null).
insert into auth.users (id, aud, role, email)
values ('95000000-0000-0000-0000-000000000001', 'authenticated', 'authenticated', 'reports@example.test')
on conflict (id) do nothing;
insert into public.crm_empresas (id, name, slug, active)
values ('95000000-0000-0000-0000-000000000010', 'Report schedule tenant', 'report-schedule-tenant', true);
insert into public.crm_empresa_members (empresa_id, user_id, role)
values ('95000000-0000-0000-0000-000000000010', '95000000-0000-0000-0000-000000000001', 'admin');
insert into public.report_presets (id, user_id, empresa_id, name, channel, filters)
values (
  '96000000-0000-0000-0000-000000000001',
  '95000000-0000-0000-0000-000000000001',
  '95000000-0000-0000-0000-000000000010',
  'Resumo semanal',
  'whatsapp',
  '{"period":"7d"}'::jsonb
);
insert into public.report_delivery_schedules (
  id, preset_id, empresa_id, recipient_email, cadence, local_hour, weekday, next_run_at
) values (
  '97000000-0000-0000-0000-000000000001',
  '96000000-0000-0000-0000-000000000001',
  '95000000-0000-0000-0000-000000000010',
  'reports@example.test',
  'weekly',
  8,
  1,
  now() - interval '1 minute'
);

select lives_ok(
  $$insert into public.email_delivery_outbox (user_id, empresa_id, category, recipient_email, idempotency_key)
    values ('95000000-0000-0000-0000-000000000001', '95000000-0000-0000-0000-000000000010', 'report', 'reports@example.test', 'report-test-idempotency')$$,
  'report notifications use the durable e-mail outbox'
);
select lives_ok(
  $$select public.claim_report_delivery_schedules(1, '98000000-0000-0000-0000-000000000001')$$,
  'worker claims an overdue report schedule atomically'
);
select is(
  (select claim_token::text from public.report_delivery_schedules where id = '97000000-0000-0000-0000-000000000001'),
  '98000000-0000-0000-0000-000000000001',
  'schedule claim is recorded'
);
select lives_ok(
  $$select public.complete_report_delivery_schedule(
    '97000000-0000-0000-0000-000000000001',
    '98000000-0000-0000-0000-000000000001',
    true,
    null
  )$$,
  'successful schedule advances without sending directly'
);
select ok(
  (select next_run_at > now() and claim_token is null from public.report_delivery_schedules where id = '97000000-0000-0000-0000-000000000001'),
  'next occurrence is retained and the claim is released'
);

select * from finish();
rollback;
