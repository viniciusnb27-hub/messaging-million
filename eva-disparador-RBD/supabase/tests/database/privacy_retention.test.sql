begin;

create extension if not exists pgtap with schema extensions;

select plan(10);

select has_table(
  'public',
  'privacy_requests',
  'owner privacy requests are installed'
);
select has_table(
  'private',
  'retention_candidates',
  'retention candidate queue is installed'
);
select has_function(
  'public',
  'submit_privacy_request',
  array['text', 'jsonb', 'text'],
  'owners can submit privacy requests through the audited RPC'
);
select has_function(
  'public',
  'claim_retention_candidates_for_service',
  array['integer', 'uuid'],
  'internal retention candidate claim RPC is installed'
);
select has_function(
  'public',
  'resolve_retention_candidate_for_service',
  array['uuid', 'text', 'jsonb'],
  'internal retention candidate resolver is installed'
);

select ok(
  not has_function_privilege('authenticated', 'public.run_data_retention(integer)', 'EXECUTE'),
  'authenticated users cannot run the legacy retention runner'
);
select ok(
  not has_function_privilege('service_role', 'public.run_data_retention(integer)', 'EXECUTE'),
  'legacy retention runner is locked down in favor of candidate-only processing'
);
select ok(
  exists (
    select 1 from pg_indexes
    where schemaname = 'public' and indexname = 'idx_messages_conversation_created_at'
  ),
  'Inbox message lookup index is installed'
);
select ok(
  exists (
    select 1 from pg_indexes
    where schemaname = 'public' and indexname = 'idx_agent_message_jobs_conversation_updated'
  ),
  'Inbox queue lookup index is installed'
);
select ok(
  not exists (
    select 1
    from pg_indexes
    where schemaname = 'public' and indexname = 'pipeline_sellers_pipeline_seller_key'
  ),
  'duplicate pipeline seller index is removed'
);

select * from finish();
rollback;
