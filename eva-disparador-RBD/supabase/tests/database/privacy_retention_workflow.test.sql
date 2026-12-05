begin;

create extension if not exists pgtap with schema extensions;

select plan(27);

select has_table(
  'public',
  'privacy_requests',
  'owner-facing privacy request table exists'
);
select has_table(
  'private',
  'privacy_legal_holds',
  'internal legal hold table exists'
);
select has_table(
  'private',
  'retention_candidates',
  'internal retention candidate table exists'
);
select has_function(
  'public',
  'submit_privacy_request',
  array['text', 'jsonb', 'text'],
  'owner request submission RPC exists'
);
select has_function(
  'public',
  'claim_privacy_requests_for_service',
  array['integer', 'uuid'],
  'internal privacy request claim RPC exists'
);
select has_function(
  'public',
  'refresh_retention_candidates_for_service',
  array['integer', 'uuid'],
  'retention candidate refresh RPC exists'
);

insert into public.profiles (id, name, email)
values
  ('91000000-0000-0000-0000-000000000001', 'Owner One', 'owner-one@example.com'),
  ('91000000-0000-0000-0000-000000000002', 'Owner Two', 'owner-two@example.com');

insert into public.devices (id, user_id, name, instance_name, status)
values (
  '92000000-0000-0000-0000-000000000001',
  '91000000-0000-0000-0000-000000000001',
  'Privacy Device',
  'privacy-device',
  'connected'
);

-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresas (id, name, slug)
values ('94000000-0000-0000-0000-000000000001', 'Privacy Company', 'privacy-company');
insert into auth.users (id, email)
values ('91000000-0000-0000-0000-000000000001', 'owner-one@example.com')
on conflict (id) do nothing;
insert into public.crm_empresa_members (empresa_id, user_id, role)
values ('94000000-0000-0000-0000-000000000001', '91000000-0000-0000-0000-000000000001', 'operator');

insert into public.agents (id, user_id, name, status)
values (
  '93000000-0000-0000-0000-000000000001',
  '91000000-0000-0000-0000-000000000001',
  'Privacy Agent',
  'active'
);

insert into public.conversations (
  id,
  agent_id,
  device_id,
  contact_number,
  contact_name,
  status,
  created_at,
  last_message_at
)
values (
  '94000000-0000-0000-0000-000000000001',
  '93000000-0000-0000-0000-000000000001',
  '92000000-0000-0000-0000-000000000001',
  '5541999999999',
  'Contato Antigo',
  'closed',
  '2020-01-10T00:00:00Z',
  '2020-01-12T00:00:00Z'
);

insert into public.messages (
  id,
  conversation_id,
  role,
  content,
  created_at
)
values (
  '95000000-0000-0000-0000-000000000001',
  '94000000-0000-0000-0000-000000000001',
  'user',
  'Mensagem preservada',
  '2020-01-12T00:00:00Z'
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
  created_at,
  completed_at
)
values (
  '96000000-0000-0000-0000-000000000001',
  '93000000-0000-0000-0000-000000000001',
  '91000000-0000-0000-0000-000000000001',
  'Privacy Campaign',
  'completed',
  1,
  5,
  'approved',
  '2020-01-09T00:00:00Z',
  '2020-01-15T00:00:00Z'
);

insert into public.blast_contacts (
  id,
  campaign_id,
  phone,
  name,
  status,
  created_at,
  sent_at
)
values (
  '97000000-0000-0000-0000-000000000001',
  '96000000-0000-0000-0000-000000000001',
  '5541888888888',
  'Contato Campanha',
  'sent',
  '2020-01-14T00:00:00Z',
  '2020-01-15T00:00:00Z'
);

insert into public.appointments (
  id,
  user_id,
  agent_id,
  device_id,
  contact_number,
  contact_name,
  start_time,
  end_time,
  status
)
values (
  '98000000-0000-0000-0000-000000000001',
  '91000000-0000-0000-0000-000000000001',
  '93000000-0000-0000-0000-000000000001',
  '92000000-0000-0000-0000-000000000001',
  '5541777777777',
  'Consulta Antiga',
  '2020-01-20T12:00:00Z',
  '2020-01-20T13:00:00Z',
  'completed'
);

select set_config(
  'request.jwt.claims',
  '{"sub":"91000000-0000-0000-0000-000000000001","role":"authenticated"}',
  true
);
set local role authenticated;

create temporary table first_request as
select * from public.submit_privacy_request(
  'erasure',
  '{"mode":"account"}'::jsonb,
  'owner-account-erasure'
);

create temporary table second_request as
select * from public.submit_privacy_request(
  'erasure',
  '{"mode":"account"}'::jsonb,
  'owner-account-erasure'
);

select is(
  (select id from second_request),
  (select id from first_request),
  'owner submission is idempotent for open requests'
);
select is(
  (select count(*)::integer from public.privacy_requests where user_id = '91000000-0000-0000-0000-000000000001'),
  1,
  'only one open owner request is stored'
);
select throws_ok(
  $$select public.claim_privacy_requests_for_service(1, '99000000-0000-0000-0000-000000000001')$$,
  'permission denied for function claim_privacy_requests_for_service',
  'authenticated users cannot invoke internal privacy processing'
);
select throws_ok(
  $$select public.set_privacy_request_legal_hold(
    (select id from first_request),
    true,
    'legacy path'
  )$$,
  'permission denied for function set_privacy_request_legal_hold',
  'authenticated users cannot invoke the legacy legal-hold RPC'
);

reset role;

select lives_ok(
  $$select public.place_privacy_legal_hold_for_service(
    '91000000-0000-0000-0000-000000000001',
    'Regulatory review',
    '{"mode":"account"}'::jsonb,
    'case-001'
  )$$,
  'service-only legal hold placement succeeds'
);

select is(
  (select count(*)::integer from public.claim_privacy_requests_for_service(10, '99000000-0000-0000-0000-000000000002')),
  0,
  '[HIGH_RISK:legal_hold_blocks_purge] active legal hold blocks erasure requests from being claimed'
);
select is(
  (select status from public.privacy_requests where id = (select id from first_request)),
  'blocked_legal_hold',
  '[HIGH_RISK:legal_hold_blocks_purge] erasure request is marked as blocked by legal hold'
);

select lives_ok(
  $$select public.release_privacy_legal_hold_for_service(
    (select id from private.privacy_legal_holds where user_id = '91000000-0000-0000-0000-000000000001' and released_at is null limit 1),
    'review complete'
  )$$,
  'service-only legal hold release succeeds'
);

create temporary table claimed_requests as
select * from public.claim_privacy_requests_for_service(
  10,
  '99000000-0000-0000-0000-000000000003'
);

select is(
  (select count(*)::integer from claimed_requests),
  1,
  'released erasure request becomes claimable'
);

select lives_ok(
  $$select public.resolve_privacy_request_for_service(
    (select id from claimed_requests limit 1),
    'completed',
    '{"artifact":"manual-export.zip","erasure":"manual-review-required"}'::jsonb
  )$$,
  'service-only privacy request resolution succeeds without deleting source data'
);

select is(
  public.refresh_retention_candidates_for_service(
    50,
    '91000000-0000-0000-0000-000000000001'
  ),
  5,
  'retention refresh queues the expected owner records'
);

select ok(
  (select contact_number = '5541999999999' from public.conversations where id = '94000000-0000-0000-0000-000000000001'),
  'retention refresh does not mutate conversation data'
);
select ok(
  (select content = 'Mensagem preservada' from public.messages where id = '95000000-0000-0000-0000-000000000001'),
  'retention refresh does not mutate message content'
);
select ok(
  (select phone = '5541888888888' from public.blast_contacts where id = '97000000-0000-0000-0000-000000000001'),
  'retention refresh does not mutate blast contact data'
);

set local role authenticated;
select set_config(
  'request.jwt.claims',
  '{"sub":"91000000-0000-0000-0000-000000000002","role":"authenticated"}',
  true
);

select is(
  (select count(*)::integer from public.privacy_requests),
  0,
  'RLS hides another owner privacy requests'
);
select throws_ok(
  $$select public.claim_retention_candidates_for_service(1, '99000000-0000-0000-0000-000000000004')$$,
  'permission denied for function claim_retention_candidates_for_service',
  'authenticated users cannot invoke internal retention processing'
);

reset role;

create temporary table claimed_candidates as
select * from public.claim_retention_candidates_for_service(
  10,
  '99000000-0000-0000-0000-000000000005'
);

select cmp_ok(
  (select count(*)::integer from claimed_candidates),
  '>=',
  1,
  'service-only retention candidate claim returns review work'
);

select lives_ok(
  $$select public.resolve_retention_candidate_for_service(
    (select id from claimed_candidates limit 1),
    'reviewed',
    '{"decision":"manual-review"}'::jsonb
  )$$,
  'service-only retention candidate resolution records review state'
);

select cmp_ok(
  (select count(*)::integer from private.privacy_audit_events where owner_user_id = '91000000-0000-0000-0000-000000000001'),
  '>=',
  5,
  'privacy workflow writes audit trail events'
);

-- A transcript is a text message marked by the existing inbound canonical
-- prefix. It cannot enter the review queue at the generic 12-month window.
insert into public.messages (id, conversation_id, role, content, created_at)
values
  ('95000000-0000-0000-0000-000000000005', '94000000-0000-0000-0000-000000000001', 'user', '[Áudio transcrito] ainda dentro da retenção obrigatória', now() - interval '3 years'),
  ('95000000-0000-0000-0000-000000000006', '94000000-0000-0000-0000-000000000001', 'user', '[Áudio transcrito] elegível para revisão interna', now() - interval '5 years 1 day');

select lives_ok(
  $$select public.refresh_retention_candidates_for_service(50, '91000000-0000-0000-0000-000000000001')$$,
  'service retention refresh handles transcript-specific policy without an external effect'
);

select ok(
  not exists (
    select 1 from private.retention_candidates
    where source_table = 'messages'
      and source_id = '95000000-0000-0000-0000-000000000005'
  )
  and exists (
    select 1 from private.retention_candidates
    where source_table = 'messages'
      and source_id = '95000000-0000-0000-0000-000000000006'
      and policy_key = 'voice_transcript_5_year_owner_review'
      and eligible_at >= source_recorded_at + interval '5 years'
  ),
  '[HIGH_RISK:transcript_retention_5_years] transcripts remain outside retention review until five years and use the five-year policy when eligible'
);

select * from finish();
rollback;
