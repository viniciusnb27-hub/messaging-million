begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- No DML was removed: the original statement only creates tables, indexes,
-- functions and grants.

-- Audited, temporary and read-only cross-account access for approved Yatta platform viewers.
-- This never creates a session as the target user and never exposes credentials or channel secrets.

create schema if not exists private;

create table if not exists private.crm_account_access_sessions (
  id uuid primary key default gen_random_uuid(),
  actor_user_id uuid not null references auth.users(id) on delete cascade,
  target_user_id uuid not null references auth.users(id) on delete cascade,
  started_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now(),
  expires_at timestamptz not null,
  ended_at timestamptz,
  ended_by uuid references auth.users(id),
  constraint crm_account_access_sessions_distinct_users check (actor_user_id <> target_user_id),
  constraint crm_account_access_sessions_expiry check (expires_at > started_at)
);

create index if not exists crm_account_access_sessions_actor_active_idx
  on private.crm_account_access_sessions (actor_user_id, expires_at)
  where ended_at is null;

create table if not exists private.crm_account_access_audit (
  id uuid primary key default gen_random_uuid(),
  session_id uuid references private.crm_account_access_sessions(id) on delete set null,
  actor_user_id uuid not null references auth.users(id) on delete cascade,
  target_user_id uuid not null references auth.users(id) on delete cascade,
  action text not null check (action in ('started', 'ended', 'replaced', 'denied')),
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create index if not exists crm_account_access_audit_actor_created_idx
  on private.crm_account_access_audit (actor_user_id, created_at desc);

alter table private.crm_account_access_sessions enable row level security;
alter table private.crm_account_access_audit enable row level security;
revoke all on private.crm_account_access_sessions from public, anon, authenticated;
revoke all on private.crm_account_access_audit from public, anon, authenticated;

create or replace function private.crm_start_account_access(p_target_user_id uuid)
returns table (session_id uuid, target_user_id uuid, target_name text, target_email text, expires_at timestamptz)
language plpgsql security definer set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
  v_session private.crm_account_access_sessions%rowtype;
  v_target public.profiles%rowtype;
begin
  if v_actor is null or not private.crm_can_view_all_accounts() then
    raise exception 'Cross-account access is not authorized' using errcode = '42501';
  end if;

  select * into v_target
  from public.profiles
  where id = p_target_user_id and active = true;

  if not found then
    insert into private.crm_account_access_audit (actor_user_id, target_user_id, action, details)
    values (v_actor, coalesce(p_target_user_id, v_actor), 'denied', jsonb_build_object('reason', 'target_not_found_or_inactive'));
    raise exception 'Account not found or inactive' using errcode = 'P0002';
  end if;

  if v_actor = p_target_user_id then
    raise exception 'Select another account for read-only viewing' using errcode = '22023';
  end if;

  update private.crm_account_access_sessions
  set ended_at = now(), ended_by = v_actor
  where actor_user_id = v_actor and ended_at is null and expires_at > now();

  insert into private.crm_account_access_audit (session_id, actor_user_id, target_user_id, action, details)
  select id, actor_user_id, target_user_id, 'replaced', jsonb_build_object('reason', 'new_session_started')
  from private.crm_account_access_sessions
  where actor_user_id = v_actor and ended_by = v_actor and ended_at > now() - interval '1 second';

  insert into private.crm_account_access_sessions (actor_user_id, target_user_id, expires_at)
  values (v_actor, p_target_user_id, now() + interval '30 minutes')
  returning * into v_session;

  insert into private.crm_account_access_audit (session_id, actor_user_id, target_user_id, action, details)
  values (v_session.id, v_actor, p_target_user_id, 'started', jsonb_build_object('mode', 'read_only', 'duration_minutes', 30));

  return query
  select v_session.id, v_target.id, v_target.name, v_target.email, v_session.expires_at;
end;
$$;

create or replace function private.crm_account_access_status(p_session_id uuid)
returns table (session_id uuid, target_user_id uuid, target_name text, target_email text, expires_at timestamptz)
language plpgsql security definer set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
begin
  if v_actor is null then
    return;
  end if;

  update private.crm_account_access_sessions
  set last_seen_at = now()
  where id = p_session_id and actor_user_id = v_actor and ended_at is null and expires_at > now();

  return query
  select access.id, profile.id, profile.name, profile.email, access.expires_at
  from private.crm_account_access_sessions access
  join public.profiles profile on profile.id = access.target_user_id
  where access.id = p_session_id
    and access.actor_user_id = v_actor
    and access.ended_at is null
    and access.expires_at > now();
end;
$$;

create or replace function private.crm_account_access_agents(p_session_id uuid)
returns table (
  agent_id uuid, agent_name text, agent_type text, agent_status text, crm_enabled boolean,
  assigned_devices bigint, connected_devices bigint, conversations bigint, messages bigint,
  last_activity_at timestamptz
)
language sql security definer set search_path = pg_catalog, public, private
as $$
  select
    agent.id, agent.name, agent.type::text, agent.status::text, agent.crm_enabled,
    coalesce(device_stats.assigned_devices, 0), coalesce(device_stats.connected_devices, 0),
    coalesce(conversation_stats.conversations, 0), coalesce(message_stats.messages, 0),
    greatest(conversation_stats.last_conversation, message_stats.last_message)
  from private.crm_account_access_sessions access
  join public.agents agent on agent.user_id = access.target_user_id
  left join lateral (
    select
      count(*)::bigint as assigned_devices,
      count(*) filter (where lower(coalesce(device.status::text, '')) in ('connected', 'online', 'open', 'active'))::bigint as connected_devices
    from public.agent_devices assignment
    left join public.devices device on device.id = assignment.device_id
    where assignment.agent_id = agent.id
  ) device_stats on true
  left join lateral (
    select count(*)::bigint as conversations, max(conversation.last_message_at) as last_conversation
    from public.conversations conversation
    where conversation.agent_id = agent.id
  ) conversation_stats on true
  left join lateral (
    select count(message.id)::bigint as messages, max(message.created_at) as last_message
    from public.conversations conversation
    join public.messages message on message.conversation_id = conversation.id
    where conversation.agent_id = agent.id
  ) message_stats on true
  where access.id = p_session_id
    and access.actor_user_id = auth.uid()
    and access.ended_at is null
    and access.expires_at > now();
$$;

create or replace function private.crm_end_account_access(p_session_id uuid)
returns boolean
language plpgsql security definer set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
  v_target uuid;
begin
  if v_actor is null then
    return false;
  end if;

  update private.crm_account_access_sessions
  set ended_at = now(), ended_by = v_actor
  where id = p_session_id and actor_user_id = v_actor and ended_at is null
  returning target_user_id into v_target;

  if not found then
    return false;
  end if;

  insert into private.crm_account_access_audit (session_id, actor_user_id, target_user_id, action)
  values (p_session_id, v_actor, v_target, 'ended');
  return true;
end;
$$;

create or replace function public.crm_start_account_access(p_target_user_id uuid)
returns table (session_id uuid, target_user_id uuid, target_name text, target_email text, expires_at timestamptz)
language sql security invoker set search_path = pg_catalog, public, private
as $$ select * from private.crm_start_account_access(p_target_user_id); $$;

create or replace function public.crm_account_access_status(p_session_id uuid)
returns table (session_id uuid, target_user_id uuid, target_name text, target_email text, expires_at timestamptz)
language sql security invoker set search_path = pg_catalog, public, private
as $$ select * from private.crm_account_access_status(p_session_id); $$;

create or replace function public.crm_account_access_agents(p_session_id uuid)
returns table (
  agent_id uuid, agent_name text, agent_type text, agent_status text, crm_enabled boolean,
  assigned_devices bigint, connected_devices bigint, conversations bigint, messages bigint,
  last_activity_at timestamptz
)
language sql security invoker set search_path = pg_catalog, public, private
as $$ select * from private.crm_account_access_agents(p_session_id); $$;

create or replace function public.crm_end_account_access(p_session_id uuid)
returns boolean
language sql security invoker set search_path = pg_catalog, public, private
as $$ select private.crm_end_account_access(p_session_id); $$;

revoke all on function private.crm_start_account_access(uuid) from public, anon, authenticated;
revoke all on function private.crm_account_access_status(uuid) from public, anon, authenticated;
revoke all on function private.crm_account_access_agents(uuid) from public, anon, authenticated;
revoke all on function private.crm_end_account_access(uuid) from public, anon, authenticated;
grant execute on function private.crm_start_account_access(uuid) to authenticated;
grant execute on function private.crm_account_access_status(uuid) to authenticated;
grant execute on function private.crm_account_access_agents(uuid) to authenticated;
grant execute on function private.crm_end_account_access(uuid) to authenticated;
revoke all on function public.crm_start_account_access(uuid) from public, anon;
revoke all on function public.crm_account_access_status(uuid) from public, anon;
revoke all on function public.crm_account_access_agents(uuid) from public, anon;
revoke all on function public.crm_end_account_access(uuid) from public, anon;
grant execute on function public.crm_start_account_access(uuid) to authenticated;
grant execute on function public.crm_account_access_status(uuid) to authenticated;
grant execute on function public.crm_account_access_agents(uuid) to authenticated;
grant execute on function public.crm_end_account_access(uuid) to authenticated;

comment on table private.crm_account_access_sessions is
  'Temporary, audited, read-only CRM account observation sessions for approved platform viewers.';

commit;
