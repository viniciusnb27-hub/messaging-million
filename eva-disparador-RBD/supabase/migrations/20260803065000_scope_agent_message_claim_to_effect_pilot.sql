begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- EVA.Final: claim inbound AI jobs only for the explicitly authorized WhatsApp tenant.
create or replace function public.claim_agent_message_jobs(
  p_limit integer,
  p_worker_id uuid
)
returns setof public.agent_message_jobs
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if auth.role() <> 'service_role' then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  if p_limit is null or p_limit < 1 or p_limit > 25 or p_worker_id is null then
    raise exception 'invalid claim request' using errcode = '22023';
  end if;

  return query
  with candidates as (
    select job.id
    from public.agent_message_jobs as job
    join public.conversations as conversation
      on conversation.id = job.conversation_id
     and conversation.agent_id = job.agent_id
     and conversation.device_id = job.device_id
    join public.agents as agent
      on agent.id = job.agent_id
    join public.device_empresa_assignments as assignment
      on assignment.device_id = job.device_id
     and assignment.empresa_id = conversation.empresa_id
     and assignment.empresa_id = agent.empresa_id
     and assignment.released_at is null
    where private.eva_external_effect_allowed_internal('whatsapp', assignment.empresa_id)
      and job.device_id is not null
      and (
        (
          job.status in ('pending', 'failed')
          and job.attempt_count < 5
          and job.next_attempt_at <= now()
        )
        or (
          job.status = 'processing'
          and job.claimed_at < now() - interval '10 minutes'
          and job.attempt_count < 5
        )
      )
    order by job.next_attempt_at, job.id
    for update of job skip locked
    limit p_limit
  )
  update public.agent_message_jobs as job
  set status = 'processing',
      claimed_at = now(),
      claim_token = p_worker_id,
      attempt_count = job.attempt_count + 1,
      safe_error = null,
      error_category = null,
      updated_at = now()
  from candidates
  where job.id = candidates.id
  returning job.*;
end;
$$;

revoke all on function public.claim_agent_message_jobs(integer, uuid)
  from public, anon, authenticated;
grant execute on function public.claim_agent_message_jobs(integer, uuid)
  to service_role;

-- External-effect observations use a database lease so the final proof and all
-- effect-control writes share one authoritative serialization boundary.
create table if not exists private.eva_external_effect_observations (
  lease_id uuid primary key default gen_random_uuid(),
  release_sha text not null check (release_sha ~ '^[0-9a-f]{40}$'),
  mode text not null check (mode in ('release', 'smoke')),
  duration_seconds integer not null,
  audit_token text not null,
  started_at timestamptz not null,
  due_at timestamptz not null,
  heartbeat_at timestamptz not null,
  heartbeat_expires_at timestamptz not null,
  status text not null default 'active'
    check (status in ('active', 'completed', 'cancelled', 'expired')),
  completed_at timestamptz,
  cancelled_at timestamptz,
  cancellation_reason text,
  check (
    (mode = 'release' and duration_seconds = 86400)
    or (mode = 'smoke' and duration_seconds between 60 and 86399)
  ),
  check (due_at = started_at + make_interval(secs => duration_seconds)),
  check (heartbeat_expires_at > heartbeat_at)
);

create unique index if not exists eva_external_effect_observations_one_active_idx
  on private.eva_external_effect_observations ((status))
  where status = 'active';

alter table private.eva_external_effect_observations enable row level security;
revoke all on private.eva_external_effect_observations
  from public, anon, authenticated, service_role;

create or replace function private.eva_external_effect_audit_token_internal()
returns text
language sql
stable
security definer
set search_path = pg_catalog, private
as $$
  select count(*)::text || ':' || coalesce(
    to_char(max(audit.occurred_at) at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
    'none'
  )
  from private.eva_external_effect_audit as audit;
$$;

create or replace function private.eva_external_effects_fully_disabled()
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, private
as $$
  select
    count(*) = 4
    and count(*) filter (
      where control.mode = 'disabled' and not control.global_allowed
    ) = 4
    and not exists (
      select 1 from private.eva_external_effect_empresa_allowlist
    )
  from private.eva_external_effect_controls as control;
$$;

revoke all on function private.eva_external_effect_audit_token_internal()
  from public, anon, authenticated, service_role;
revoke all on function private.eva_external_effects_fully_disabled()
  from public, anon, authenticated, service_role;

create or replace function public.eva_external_effect_audit_token()
returns text
language plpgsql
stable
security definer
set search_path = pg_catalog, private
as $$
begin
  if auth.role() <> 'service_role' then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  return private.eva_external_effect_audit_token_internal();
end;
$$;

revoke all on function public.eva_external_effect_audit_token()
  from public, anon, authenticated;
grant execute on function public.eva_external_effect_audit_token()
  to service_role;

create or replace function private.eva_guard_external_effect_observation()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, private
as $$
begin
  perform pg_advisory_xact_lock(7611229011711229);
  if exists (
    select 1
    from private.eva_external_effect_observations as observation
    where observation.status = 'active'
      and observation.heartbeat_expires_at > clock_timestamp()
  ) then
    raise exception 'external effect observation lease is active'
      using errcode = '55006';
  end if;
  return null;
end;
$$;

revoke all on function private.eva_guard_external_effect_observation()
  from public, anon, authenticated, service_role;

drop trigger if exists eva_guard_external_effect_observation_mutation
  on private.eva_external_effect_controls;
create trigger eva_guard_external_effect_observation_mutation
before insert or update or delete or truncate
on private.eva_external_effect_controls
for each statement execute function private.eva_guard_external_effect_observation();

drop trigger if exists eva_guard_external_effect_allowlist_mutation
  on private.eva_external_effect_empresa_allowlist;
create trigger eva_guard_external_effect_allowlist_mutation
before insert or update or delete or truncate
on private.eva_external_effect_empresa_allowlist
for each statement execute function private.eva_guard_external_effect_observation();

create or replace function public.eva_external_effect_observation_active()
returns boolean
language plpgsql
security definer
set search_path = pg_catalog, private
as $$
begin
  if auth.role() <> 'service_role' then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  perform pg_advisory_xact_lock(7611229011711229);
  return exists (
    select 1
    from private.eva_external_effect_observations as observation
    where observation.status = 'active'
      and observation.heartbeat_expires_at > clock_timestamp()
  );
end;
$$;

create or replace function public.eva_start_external_effect_observation(
  p_release_sha text,
  p_mode text,
  p_duration_seconds integer
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, private
as $$
declare
  v_now timestamptz;
  v_observation private.eva_external_effect_observations%rowtype;
begin
  if auth.role() <> 'service_role' then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  if p_release_sha is null or p_release_sha !~ '^[0-9a-f]{40}$'
     or p_mode is null or p_mode not in ('release', 'smoke')
     or p_duration_seconds is null
     or (p_mode = 'release' and p_duration_seconds <> 86400)
     or (p_mode = 'smoke' and p_duration_seconds not between 60 and 86399) then
    raise exception 'invalid external effect observation request' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(7611229011711229);
  v_now := clock_timestamp();
  update private.eva_external_effect_observations
     set status = 'expired',
         cancelled_at = v_now,
         cancellation_reason = 'heartbeat expired before replacement'
   where status = 'active'
     and heartbeat_expires_at <= v_now;

  if exists (
    select 1 from private.eva_external_effect_observations where status = 'active'
  ) then
    raise exception 'external effect observation lease is already active'
      using errcode = '55006';
  end if;
  if not private.eva_external_effects_fully_disabled() then
    raise exception 'external effects must be fully disabled before observation'
      using errcode = '55006';
  end if;

  insert into private.eva_external_effect_observations (
    release_sha, mode, duration_seconds, audit_token, started_at, due_at,
    heartbeat_at, heartbeat_expires_at
  ) values (
    p_release_sha, p_mode, p_duration_seconds,
    private.eva_external_effect_audit_token_internal(),
    v_now, v_now + make_interval(secs => p_duration_seconds),
    v_now, v_now + interval '5 minutes'
  ) returning * into v_observation;

  return jsonb_build_object(
    'lease_id', v_observation.lease_id,
    'release_sha', v_observation.release_sha,
    'mode', v_observation.mode,
    'duration_seconds', v_observation.duration_seconds,
    'audit_token', v_observation.audit_token,
    'started_at', to_char(v_observation.started_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
    'due_at', to_char(v_observation.due_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
    'heartbeat_at', to_char(v_observation.heartbeat_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
    'heartbeat_expires_at', to_char(v_observation.heartbeat_expires_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
    'status', v_observation.status
  );
end;
$$;

create or replace function public.eva_heartbeat_external_effect_observation(
  p_lease_token uuid
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, private
as $$
declare
  v_now timestamptz;
  v_observation private.eva_external_effect_observations%rowtype;
begin
  if auth.role() <> 'service_role' then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  if p_lease_token is null then
    raise exception 'invalid external effect observation token' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(7611229011711229);
  v_now := clock_timestamp();
  select * into v_observation
    from private.eva_external_effect_observations
   where lease_id = p_lease_token
   for update;
  if not found or v_observation.status <> 'active'
     or v_observation.heartbeat_expires_at <= v_now then
    raise exception 'external effect observation lease is not active'
      using errcode = '55006';
  end if;
  if v_observation.audit_token <> private.eva_external_effect_audit_token_internal()
     or not private.eva_external_effects_fully_disabled() then
    raise exception 'external effect observation continuity failed'
      using errcode = '55006';
  end if;

  update private.eva_external_effect_observations
     set heartbeat_at = v_now,
         heartbeat_expires_at = v_now + interval '5 minutes'
   where lease_id = p_lease_token
   returning * into v_observation;

  return jsonb_build_object(
    'lease_id', v_observation.lease_id,
    'release_sha', v_observation.release_sha,
    'mode', v_observation.mode,
    'duration_seconds', v_observation.duration_seconds,
    'audit_token', v_observation.audit_token,
    'started_at', to_char(v_observation.started_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
    'due_at', to_char(v_observation.due_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
    'heartbeat_at', to_char(v_observation.heartbeat_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
    'heartbeat_expires_at', to_char(v_observation.heartbeat_expires_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
    'status', v_observation.status
  );
end;
$$;

create or replace function public.eva_finalize_external_effect_observation(
  p_lease_token uuid
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, private
as $$
declare
  v_now timestamptz;
  v_observation private.eva_external_effect_observations%rowtype;
begin
  if auth.role() <> 'service_role' then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  if p_lease_token is null then
    raise exception 'invalid external effect observation token' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(7611229011711229);
  v_now := clock_timestamp();
  select * into v_observation
    from private.eva_external_effect_observations
   where lease_id = p_lease_token
   for update;
  if not found or v_observation.status <> 'active'
     or v_observation.heartbeat_expires_at <= v_now then
    raise exception 'external effect observation lease is not active'
      using errcode = '55006';
  end if;
  if v_now < v_observation.due_at then
    raise exception 'external effect observation duration is incomplete'
      using errcode = '55006';
  end if;
  if v_observation.audit_token <> private.eva_external_effect_audit_token_internal()
     or not private.eva_external_effects_fully_disabled() then
    raise exception 'external effect observation continuity failed'
      using errcode = '55006';
  end if;

  update private.eva_external_effect_observations
     set status = 'completed', completed_at = v_now
   where lease_id = p_lease_token
   returning * into v_observation;

  return jsonb_build_object(
    'lease_id', v_observation.lease_id,
    'release_sha', v_observation.release_sha,
    'mode', v_observation.mode,
    'duration_seconds', v_observation.duration_seconds,
    'audit_token', v_observation.audit_token,
    'started_at', to_char(v_observation.started_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
    'due_at', to_char(v_observation.due_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
    'heartbeat_at', to_char(v_observation.heartbeat_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
    'heartbeat_expires_at', to_char(v_observation.heartbeat_expires_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
    'completed_at', to_char(v_observation.completed_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
    'status', v_observation.status
  );
end;
$$;

create or replace function public.eva_cancel_external_effect_observation(
  p_lease_token uuid,
  p_reason text
)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog, private
as $$
declare
  v_now timestamptz;
  v_reason text;
  v_status text;
begin
  if auth.role() <> 'service_role' then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  v_reason := left(btrim(coalesce(p_reason, '')), 500);
  if p_lease_token is null or char_length(v_reason) < 3 then
    raise exception 'invalid external effect observation cancellation'
      using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(7611229011711229);
  v_now := clock_timestamp();
  select status into v_status
    from private.eva_external_effect_observations
   where lease_id = p_lease_token
   for update;
  if not found then
    return false;
  end if;
  if v_status = 'cancelled' then
    return true;
  end if;
  if v_status <> 'active' then
    return false;
  end if;

  update private.eva_external_effect_observations
     set status = 'cancelled',
         cancelled_at = v_now,
         cancellation_reason = v_reason
   where lease_id = p_lease_token;
  return true;
end;
$$;

create or replace function public.eva_external_effect_observation_receipt(
  p_lease_token uuid
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, private
as $$
declare
  v_observation private.eva_external_effect_observations%rowtype;
begin
  if auth.role() <> 'service_role' then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  if p_lease_token is null then
    raise exception 'invalid external effect observation token' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(7611229011711229);
  select * into v_observation
    from private.eva_external_effect_observations
   where lease_id = p_lease_token;
  if not found then
    raise exception 'external effect observation lease does not exist'
      using errcode = '22023';
  end if;

  return jsonb_build_object(
    'lease_id', v_observation.lease_id,
    'release_sha', v_observation.release_sha,
    'mode', v_observation.mode,
    'duration_seconds', v_observation.duration_seconds,
    'audit_token', v_observation.audit_token,
    'started_at', to_char(v_observation.started_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
    'due_at', to_char(v_observation.due_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
    'heartbeat_at', to_char(v_observation.heartbeat_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
    'heartbeat_expires_at', to_char(v_observation.heartbeat_expires_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
    'completed_at', case when v_observation.completed_at is null then null else
      to_char(v_observation.completed_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') end,
    'cancelled_at', case when v_observation.cancelled_at is null then null else
      to_char(v_observation.cancelled_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') end,
    'cancellation_reason', v_observation.cancellation_reason,
    'status', v_observation.status
  );
end;
$$;

revoke all on function public.eva_start_external_effect_observation(text, text, integer)
  from public, anon, authenticated, service_role;
revoke all on function public.eva_external_effect_observation_active()
  from public, anon, authenticated, service_role;
revoke all on function public.eva_heartbeat_external_effect_observation(uuid)
  from public, anon, authenticated, service_role;
revoke all on function public.eva_finalize_external_effect_observation(uuid)
  from public, anon, authenticated, service_role;
revoke all on function public.eva_cancel_external_effect_observation(uuid, text)
  from public, anon, authenticated, service_role;
revoke all on function public.eva_external_effect_observation_receipt(uuid)
  from public, anon, authenticated, service_role;
grant execute on function public.eva_start_external_effect_observation(text, text, integer)
  to service_role;
grant execute on function public.eva_external_effect_observation_active()
  to service_role;
grant execute on function public.eva_heartbeat_external_effect_observation(uuid)
  to service_role;
grant execute on function public.eva_finalize_external_effect_observation(uuid)
  to service_role;
grant execute on function public.eva_cancel_external_effect_observation(uuid, text)
  to service_role;
grant execute on function public.eva_external_effect_observation_receipt(uuid)
  to service_role;

commit;
