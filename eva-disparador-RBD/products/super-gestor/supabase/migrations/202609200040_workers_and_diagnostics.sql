begin;

create or replace function app.claim_notification_messages(
  worker_name text,
  batch_size integer default 20
)
returns setof public.notification_messages
language plpgsql
security definer
set search_path = public, app
as $$
begin
  return query
  with candidates as (
    select n.id
    from public.notification_messages n
    where n.status in ('QUEUED','FAILED')
      and n.scheduled_at <= timezone('utc', now())
      and coalesce((n.metadata->>'attempts')::integer,0) < 10
    order by n.scheduled_at, n.created_at
    for update skip locked
    limit greatest(1,least(batch_size,100))
  )
  update public.notification_messages n
  set status='PROCESSING',
      provider=coalesce(n.provider,worker_name),
      metadata=n.metadata || jsonb_build_object(
        'attempts',coalesce((n.metadata->>'attempts')::integer,0)+1,
        'lockedBy',worker_name,
        'lockedAt',timezone('utc',now())
      ),
      updated_at=timezone('utc',now())
  from candidates c
  where n.id=c.id
  returning n.*;
end;
$$;

create or replace function app.claim_workflow_action_runs(
  worker_name text,
  batch_size integer default 20
)
returns table (
  action_run_id uuid,
  organization_id uuid,
  action_type text,
  action_code text,
  action_configuration jsonb,
  entity_type text,
  entity_id uuid,
  workflow_instance_id uuid,
  workflow_event_id uuid,
  context_snapshot jsonb,
  event_payload jsonb,
  idempotency_key text,
  attempts integer
)
language plpgsql
security definer
set search_path = public, app
as $$
begin
  return query
  with candidates as (
    select ar.id
    from public.workflow_action_runs ar
    where ar.status in ('PENDING','RETRY')
      and ar.next_attempt_at <= timezone('utc',now())
      and ar.attempts < 10
    order by ar.next_attempt_at, ar.created_at
    for update skip locked
    limit greatest(1,least(batch_size,100))
  ), claimed as (
    update public.workflow_action_runs ar
    set status='PROCESSING',
        attempts=ar.attempts+1,
        started_at=timezone('utc',now())
    from candidates c
    where ar.id=c.id
    returning ar.*
  )
  select
    ar.id,
    ar.organization_id,
    a.action_type,
    a.code::text,
    a.configuration,
    wi.entity_type::text,
    wi.entity_id,
    wi.id,
    we.id,
    wi.context_snapshot,
    we.payload,
    ar.idempotency_key,
    ar.attempts
  from claimed ar
  join public.workflow_transition_actions a on a.id=ar.workflow_transition_action_id
  join public.workflow_events we on we.id=ar.workflow_event_id
  join public.workflow_instances wi on wi.id=we.workflow_instance_id;
end;
$$;

create or replace function app.complete_workflow_action(
  target_action_run_id uuid,
  target_result jsonb default '{}'::jsonb
)
returns void
language sql
security definer
set search_path = public, app
as $$
  update public.workflow_action_runs
  set status='SUCCEEDED',result=target_result,last_error=null,
      completed_at=timezone('utc',now())
  where id=target_action_run_id and status='PROCESSING';
$$;

create or replace function app.retry_workflow_action(
  target_action_run_id uuid,
  target_error text,
  retry_at timestamptz
)
returns void
language sql
security definer
set search_path = public, app
as $$
  update public.workflow_action_runs
  set status=case when attempts >= 10 then 'FAILED' else 'RETRY' end,
      last_error=left(target_error,2000),next_attempt_at=retry_at,
      completed_at=case when attempts >= 10 then timezone('utc',now()) else null end
  where id=target_action_run_id and status='PROCESSING';
$$;

create or replace function app.operational_diagnostic(target_organization_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = public, app
as $$
  select jsonb_build_object(
    'organizationId',target_organization_id,
    'generatedAt',timezone('utc',now()),
    'inboxPending',(select count(*) from public.integration_inbox where organization_id=target_organization_id and status in ('RECEIVED','RETRY','PROCESSING')),
    'outboxPending',(select count(*) from public.integration_outbox where organization_id=target_organization_id and status in ('PENDING','RETRY','PROCESSING')),
    'deadLetters',(select count(*) from public.dead_letter_events where organization_id=target_organization_id and resolved_at is null),
    'workflowActionsPending',(select count(*) from public.workflow_action_runs where organization_id=target_organization_id and status in ('PENDING','RETRY','PROCESSING')),
    'notificationsPending',(select count(*) from public.notification_messages where organization_id=target_organization_id and status in ('QUEUED','PROCESSING','FAILED')),
    'receivablesOverdue',(select count(*) from public.receivable_obligations where organization_id=target_organization_id and status='OVERDUE'),
    'reconciliationOpen',(select count(*) from public.reconciliation_items where organization_id=target_organization_id and status not in ('MATCHED','RESOLVED')),
    'integrationHealth',(select coalesce(jsonb_agg(jsonb_build_object('provider',provider,'status',status,'mode',mode)),'[]'::jsonb) from public.integration_connections where organization_id=target_organization_id)
  );
$$;

revoke all on function app.claim_notification_messages(text,integer) from public,anon,authenticated;
revoke all on function app.claim_workflow_action_runs(text,integer) from public,anon,authenticated;
revoke all on function app.complete_workflow_action(uuid,jsonb) from public,anon,authenticated;
revoke all on function app.retry_workflow_action(uuid,text,timestamptz) from public,anon,authenticated;
revoke all on function app.operational_diagnostic(uuid) from public,anon,authenticated;
grant execute on function app.claim_notification_messages(text,integer) to service_role;
grant execute on function app.claim_workflow_action_runs(text,integer) to service_role;
grant execute on function app.complete_workflow_action(uuid,jsonb) to service_role;
grant execute on function app.retry_workflow_action(uuid,text,timestamptz) to service_role;
grant execute on function app.operational_diagnostic(uuid) to service_role;

commit;
