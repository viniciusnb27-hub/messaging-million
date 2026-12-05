begin;

create extension if not exists pgtap with schema extensions;

select plan(35);

select has_table('private', 'provider_webhook_auth', 'provider webhook credentials are private');
select has_table('private', 'runtime_request_secrets', 'runtime request secrets are private');
select has_table('public', 'message_delivery_outbox', 'delivery outbox is installed');
select has_column(
  'public',
  'message_delivery_outbox',
  'idempotency_key',
  'delivery outbox supports idempotency keys'
);
select has_column(
  'public',
  'messages',
  'delivery_outbox_id',
  'confirmed messages link back to their delivery outbox entry'
);
select has_table('private', 'operational_audit_events', 'operational audit is private');
select has_function(
  'public',
  'stage_provider_webhook_auth_for_service',
  array['uuid', 'text', 'text', 'text'],
  'webhook credential staging is installed'
);
select has_function(
  'public',
  'activate_provider_webhook_auth_for_service',
  array['uuid', 'text', 'text'],
  'webhook credential activation is installed'
);
select has_function(
  'public',
  'verify_provider_webhook_auth_for_service',
  array['uuid', 'text', 'text'],
  'webhook credential verification is installed'
);
select has_function(
  'public',
  'reconcile_campaign_state',
  array['uuid'],
  'campaign reconciliation is installed'
);
select has_function(
  'public',
  'redact_historical_clinic_credentials_for_service',
  array[]::text[],
  'clinical credential redaction is installed'
);
select has_function(
  'public',
  'set_internal_request_secret_for_service',
  array['text'],
  'internal request secret rotation is installed'
);
select has_function(
  'public',
  'verify_internal_request_secret_for_service',
  array['text'],
  'internal request secret verification is installed'
);
select lives_ok(
  $$select public.set_internal_request_secret_for_service(
    'test-internal-secret-with-more-than-thirty-two-characters'
  )$$,
  'a strong internal request secret can be stored as a hash'
);
select ok(
  public.verify_internal_request_secret_for_service(
    'test-internal-secret-with-more-than-thirty-two-characters'
  ),
  'the configured internal request secret is accepted'
);
select isnt(
  public.verify_internal_request_secret_for_service(
    'different-internal-secret-with-more-than-thirty-two-characters'
  ),
  true,
  'an invalid internal request secret is rejected'
);

insert into public.devices (id, user_id, name, instance_name, provider, status)
values (
  '81000000-0000-0000-0000-000000000001',
  '80000000-0000-0000-0000-000000000001',
  'Webhook device',
  'webhook-device',
  'uazapi',
  'connected'
);

select lives_ok(
  $$select public.stage_provider_webhook_auth_for_service(
    '81000000-0000-0000-0000-000000000001',
    'uazapi',
    'token-with-more-than-thirty-two-characters-001',
    'url_token'
  )$$,
  'a valid device token can be staged'
);
select ok(
  public.verify_provider_webhook_auth_for_service(
    '81000000-0000-0000-0000-000000000001',
    'uazapi',
    'token-with-more-than-thirty-two-characters-001'
  ),
  'the pending token is accepted during rollout'
);
select lives_ok(
  $$select public.activate_provider_webhook_auth_for_service(
    '81000000-0000-0000-0000-000000000001',
    'uazapi',
    'token-with-more-than-thirty-two-characters-001'
  )$$,
  'the configured token can be activated'
);
select ok(
  public.verify_provider_webhook_auth_for_service(
    '81000000-0000-0000-0000-000000000001',
    'uazapi',
    'token-with-more-than-thirty-two-characters-001'
  ),
  'the active token is accepted'
);
select isnt(
  public.verify_provider_webhook_auth_for_service(
    '81000000-0000-0000-0000-000000000001',
    'uazapi',
    'a-different-token-with-more-than-thirty-two-characters'
  ),
  true,
  'an invalid device token is rejected'
);

-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into auth.users (id, aud, role, email)
values ('80000000-0000-0000-0000-000000000001', 'authenticated', 'authenticated', 'reconciliation-owner@example.test')
on conflict (id) do nothing;
-- Production also requires an active EVA profile for the agent owner
-- (private.crm_agent_company_access -> private.eva_profile_is_active).
insert into public.profiles (id, name, active)
values ('80000000-0000-0000-0000-000000000001', 'Reconciliation owner', true)
on conflict (id) do update set active = true;
insert into public.crm_empresa_members (empresa_id, user_id, role)
select id, '80000000-0000-0000-0000-000000000001', 'admin'
from public.crm_empresas
where slug = 'yatta-comercial'
on conflict (empresa_id, user_id) do nothing;

insert into public.agents (id, user_id, name, status)
values (
  '82000000-0000-0000-0000-000000000001',
  '80000000-0000-0000-0000-000000000001',
  'Outbox agent',
  'active'
);
insert into public.conversations (id, agent_id, device_id, contact_number, status)
values (
  '83000000-0000-0000-0000-000000000001',
  '82000000-0000-0000-0000-000000000001',
  '81000000-0000-0000-0000-000000000001',
  '5541999999999',
  'active'
);
insert into public.messages (id, conversation_id, role, content)
values (
  '83500000-0000-0000-0000-000000000001',
  '83000000-0000-0000-0000-000000000001',
  'assistant',
  E'Login (CPF): 000.000.000-00\nSenha (CPF): 000.000.000-00'
);
select lives_ok(
  $$select public.redact_historical_clinic_credentials_for_service()$$,
  'historical predictable credentials can be redacted'
);
select is(
  (select content from public.messages where id = '83500000-0000-0000-0000-000000000001'),
  '[Mensagem removida por conter credencial clínica insegura.]',
  'the unsafe credential body is removed'
);
select cmp_ok(
  (
    select (detail ->> 'redacted_count')::integer
    from private.operational_audit_events
    where event_type = 'clinic_credentials_redacted'
    order by id desc
    limit 1
  ),
  '>=',
  1,
  'credential redaction is audited without retaining credentials'
);
insert into public.message_delivery_outbox (
  conversation_id, agent_id, device_id, source, content, status
) values (
  '83000000-0000-0000-0000-000000000001',
  '82000000-0000-0000-0000-000000000001',
  '81000000-0000-0000-0000-000000000001',
  'agent',
  'sanitized test',
  'pending'
);

set local role authenticated;
select set_config(
  'request.jwt.claims',
  '{"sub":"80000000-0000-0000-0000-000000000002","role":"authenticated"}',
  true
);
select is(
  (select count(*)::integer from public.message_delivery_outbox),
  0,
  'outbox RLS hides another tenant records'
);
select set_config(
  'request.jwt.claims',
  '{"sub":"80000000-0000-0000-0000-000000000001","role":"authenticated"}',
  true
);
select is(
  (select count(*)::integer from public.message_delivery_outbox),
  1,
  'outbox RLS exposes the owner records'
);
reset role;

insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password,
  email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values (
  '80000000-0000-0000-0000-000000000001',
  '00000000-0000-0000-0000-000000000000',
  'authenticated',
  'authenticated',
  'reconciliation-owner@example.test',
  'not-used-in-tests',
  now(),
  '{"provider":"email","providers":["email"]}'::jsonb,
  '{}'::jsonb,
  now(),
  now()
) on conflict (id) do nothing;

insert into public.crm_empresa_members (empresa_id, user_id, role)
select id, '80000000-0000-0000-0000-000000000001', 'admin'
from public.crm_empresas
where slug = 'yatta-comercial'
on conflict (empresa_id, user_id) do nothing;

insert into public.blast_campaigns (
  id, agent_id, user_id, name, status, total_contacts, interval_seconds, approval_status
) values (
  '84000000-0000-0000-0000-000000000001',
  '82000000-0000-0000-0000-000000000001',
  '80000000-0000-0000-0000-000000000001',
  'Reconciliation campaign',
  'completed',
  1,
  5,
  'approved'
);
insert into public.blast_contacts (
  id, campaign_id, phone, status, claimed_at, claim_token
) values (
  '85000000-0000-0000-0000-000000000001',
  '84000000-0000-0000-0000-000000000001',
  '5541888888888',
  'processing',
  now() - interval '11 minutes',
  '86000000-0000-0000-0000-000000000001'
);

set local role authenticated;
select set_config(
  'request.jwt.claims',
  '{"sub":"80000000-0000-0000-0000-000000000001","role":"authenticated"}',
  true
);
select throws_ok(
  $$select public.reconcile_campaign_state('84000000-0000-0000-0000-000000000001')$$,
  '55000',
  'whatsapp dispatch is disabled; activate it manually before starting campaigns',
  'campaign reconciliation cannot reopen work while WhatsApp is disabled'
);
reset role;
select is(
  (select status::text from public.blast_campaigns where id = '84000000-0000-0000-0000-000000000001'),
  'completed',
  'blocked reconciliation leaves the campaign completed'
);

update private.eva_external_effect_controls
set mode = 'allowlist',
    global_allowed = false,
    updated_reason = 'pgTAP scoped campaign reconciliation exercise'
where effect = 'whatsapp';
insert into private.eva_external_effect_empresa_allowlist (effect, empresa_id, reason)
select 'whatsapp', id, 'pgTAP scoped campaign reconciliation exercise'
from public.crm_empresas
where slug = 'yatta-comercial'
on conflict (effect, empresa_id) do update
set reason = excluded.reason;

insert into private.eva_whatsapp_destination_allowlist (
  empresa_id,
  campaign_id,
  destination_hash,
  expires_at,
  reason
)
select
  campaign.empresa_id,
  campaign.id,
  private.eva_whatsapp_destination_hash(contact.phone),
  now() + interval '1 hour',
  'pgTAP scoped campaign reconciliation exercise'
from public.blast_campaigns campaign
join public.blast_contacts contact on contact.campaign_id = campaign.id
where campaign.id = '84000000-0000-0000-0000-000000000001'
on conflict (empresa_id, campaign_id, destination_hash) do update
set active = true,
    max_attempts = 1,
    used_attempts = 0,
    expires_at = excluded.expires_at,
    reason = excluded.reason;
set local role authenticated;

select lives_ok(
  $$select public.reconcile_campaign_state('84000000-0000-0000-0000-000000000001')$$,
  'the owner can reconcile a campaign after scoped test enablement'
);
reset role;
select is(
  (select status::text from public.blast_contacts where id = '85000000-0000-0000-0000-000000000001'),
  'pending',
  'an expired processing lease returns to pending'
);
select is(
  (select status::text from public.blast_campaigns where id = '84000000-0000-0000-0000-000000000001'),
  'running',
  'a completed campaign with pending work is reopened'
);

update public.blast_contacts
set status = 'sent', sent_at = now(), claim_token = null, claimed_at = null
where id = '85000000-0000-0000-0000-000000000001';
select lives_ok(
  $$select public.reconcile_campaign_state('84000000-0000-0000-0000-000000000001')$$,
  'service reconciliation completes a drained campaign'
);
select is(
  (select status::text from public.blast_campaigns where id = '84000000-0000-0000-0000-000000000001'),
  'completed',
  'a drained campaign is completed'
);
select is(
  (select sent_count from public.blast_campaigns where id = '84000000-0000-0000-0000-000000000001'),
  1,
  'reconciliation repairs campaign counters'
);
select is(
  (
    select count(*)::integer
    from private.operational_audit_events
    where subject_id = '84000000-0000-0000-0000-000000000001'
  ),
  2,
  'each reconciliation is audited'
);

select * from finish();

rollback;
