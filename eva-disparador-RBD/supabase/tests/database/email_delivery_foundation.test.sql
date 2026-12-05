begin;

create extension if not exists pgtap with schema extensions;

select plan(24);

select has_table('public', 'email_templates', 'email templates are isolated');
select has_table('public', 'email_campaigns', 'email campaigns are isolated');
select has_table('public', 'email_campaign_recipients', 'email recipients are isolated');
select has_table('public', 'email_delivery_outbox', 'email outbox is installed');
select has_table('public', 'email_delivery_events', 'email events are installed');
select has_table('public', 'email_subscriptions', 'email subscriptions are installed');
select has_table('public', 'email_suppressions', 'email suppressions are installed');
select has_function('public', 'start_email_campaign', array['uuid'], 'campaign start RPC is installed');
select has_function('public', 'claim_email_delivery_outbox', array['integer', 'uuid'], 'claim RPC is installed');
select has_function('public', 'resolve_email_delivery', array['uuid', 'text'], 'manual resolution RPC is installed');
select has_function('public', 'get_email_operational_report', array['jsonb'], 'e-mail report RPC is installed');
select ok(
  exists (
    select 1 from pg_policies
    where schemaname = 'public' and tablename = 'email_campaigns' and policyname = 'Users read own email campaigns'
  ),
  'campaign ownership RLS exists'
);
select ok(
  exists (
    select 1 from pg_policies
    where schemaname = 'public' and tablename = 'email_delivery_outbox' and policyname = 'Users read own email deliveries'
  ),
  'outbox ownership RLS exists'
);

insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password,
  email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values (
  '91000000-0000-0000-0000-000000000001',
  '00000000-0000-0000-0000-000000000000',
  'authenticated',
  'authenticated',
  'owner@example.test',
  'not-used-in-tests',
  now(),
  '{"provider":"email","providers":["email"]}'::jsonb,
  '{}'::jsonb,
  now(),
  now()
) on conflict (id) do nothing;

insert into public.profiles (id, name, email)
values
  ('91000000-0000-0000-0000-000000000001', 'Email owner', 'owner@example.test'),
  ('91000000-0000-0000-0000-000000000002', 'Other email owner', 'other@example.test')
on conflict (id) do update
  set name = excluded.name,
      email = excluded.email;

insert into public.crm_empresa_members (empresa_id, user_id, role)
select id, '91000000-0000-0000-0000-000000000001', 'admin'
from public.crm_empresas
where slug = 'yatta-comercial'
on conflict (empresa_id, user_id) do nothing;

-- Production report RPCs without an explicit operation resolve exactly one
-- active operation for the caller (private.eva_legacy_single_empresa), so the
-- other owner belongs to its own separate tenant.
insert into auth.users (id, aud, role, email)
values ('91000000-0000-0000-0000-000000000002', 'authenticated', 'authenticated', 'other@example.test')
on conflict (id) do nothing;
insert into public.crm_empresas (id, name, slug, active)
values ('91000000-0000-0000-0000-000000000010', 'Other email tenant', 'other-email-tenant', true);
insert into public.crm_empresa_members (empresa_id, user_id, role)
values ('91000000-0000-0000-0000-000000000010', '91000000-0000-0000-0000-000000000002', 'admin');

insert into public.email_campaigns (
  id, user_id, name, category, topic, status, subject_template, html_template, approval_status
) values (
  '92000000-0000-0000-0000-000000000001',
  '91000000-0000-0000-0000-000000000001',
  'Campanha de consentimento',
  'marketing',
  'novidades',
  'draft',
  'OlÃ¡ {{nome}}',
  '<p>OlÃ¡ {{nome}}</p><a href="{{unsubscribe_url}}">Sair</a>',
  'approved'
);
insert into public.email_campaign_recipients (
  id, campaign_id, email, name, phone, ddd, state, macro_region, consent_source, consented_at
) values (
  '93000000-0000-0000-0000-000000000001',
  '92000000-0000-0000-0000-000000000001',
  'contato@example.test',
  'Contato',
  '5541999999999',
  '41',
  'PR',
  'sul',
  'formulario de demonstracao',
  '2026-07-14T12:00:00Z'
);
-- Production scopes subscriptions to one operation (empresa_id not null);
-- use the campaign's operation so the consent matches at start time.
insert into public.email_subscriptions (user_id, empresa_id, email, topic, status, consent_source, consented_at)
select
  '91000000-0000-0000-0000-000000000001',
  campaign.empresa_id,
  'contato@example.test',
  'novidades',
  'subscribed',
  'formulario de demonstracao',
  '2026-07-14T12:00:00Z'
from public.email_campaigns campaign
where campaign.id = '92000000-0000-0000-0000-000000000001';

select set_config(
  'request.jwt.claims',
  '{"sub":"91000000-0000-0000-0000-000000000001","role":"authenticated"}',
  true
);
set local role authenticated;

select throws_ok(
  $$select public.start_email_campaign('92000000-0000-0000-0000-000000000001')$$,
  '55000',
  'email dispatch is disabled; activate it manually before starting campaigns',
  'email campaign start is blocked while the external effect is disabled'
);
select is(
  (select status::text from public.email_campaigns where id = '92000000-0000-0000-0000-000000000001'),
  'draft',
  'blocked campaign remains in draft'
);

reset role;
update private.eva_external_effect_controls
set mode = 'allowlist',
    global_allowed = false,
    updated_reason = 'pgTAP scoped email delivery exercise'
where effect = 'email';
insert into private.eva_external_effect_empresa_allowlist (effect, empresa_id, reason)
select 'email', id, 'pgTAP scoped email delivery exercise'
from public.crm_empresas
where slug = 'yatta-comercial'
on conflict (effect, empresa_id) do update
set reason = excluded.reason;
set local role authenticated;

select lives_ok(
  $$select public.start_email_campaign('92000000-0000-0000-0000-000000000001')$$,
  'owner starts a consented marketing campaign after scoped test enablement'
);
select is(
  (select status::text from public.email_campaigns where id = '92000000-0000-0000-0000-000000000001'),
  'running',
  'campaign is running after its queue is created'
);
select is(
  (select count(*)::integer from public.email_delivery_outbox where campaign_id = '92000000-0000-0000-0000-000000000001'),
  1,
  'only consented recipients enter the delivery outbox'
);
select is(
  (select count(*)::integer from public.email_delivery_outbox outbox
    join public.email_campaigns campaign on campaign.id = outbox.campaign_id
   where outbox.campaign_id = '92000000-0000-0000-0000-000000000001'
     and outbox.empresa_id = campaign.empresa_id),
  1,
  'queued delivery carries the campaign company (20261023155000)'
);
select is(
  (select payload #>> '{summary,prospected}' from (
    select public.get_email_operational_report('{"from":"2026-07-14T00:00:00Z","to":"2026-07-15T00:00:00Z"}'::jsonb) as payload
  ) report),
  '0',
  'pending e-mail is not reported as accepted'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"91000000-0000-0000-0000-000000000002","role":"authenticated"}',
  true
);
select is(
  (select count(*)::integer from public.email_campaigns),
  0,
  'RLS hides another tenant email campaigns'
);
select is(
  (public.get_email_operational_report('{"from":"2026-07-14T00:00:00Z","to":"2026-07-15T00:00:00Z"}'::jsonb) #>> '{summary,total_contacts}')::integer,
  0,
  'report RPC respects tenant isolation'
);

reset role;
select set_config('request.jwt.claims', '', true);
select lives_ok(
  $$select public.claim_email_delivery_outbox(1, '94000000-0000-0000-0000-000000000001')$$,
  'service worker claims a queued e-mail atomically'
);
select is(
  (select status::text from public.email_delivery_outbox where campaign_id = '92000000-0000-0000-0000-000000000001'),
  'sending',
  'claim changes only the claimed e-mail to sending'
);

select * from finish();
rollback;
