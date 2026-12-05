begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: the INSERT ... ON CONFLICT into private.crm_platform_viewers that
-- seeded the allowlist with real central user ids and personal names. Those rows
-- are production data tied to real people and do not belong in a replay.

-- Read-only cross-account agent observability for the Yatta platform viewers.
-- No credentials, prompts or channel secrets are exposed by these functions.

create schema if not exists private;

create table if not exists private.crm_platform_viewers (
  central_user_id uuid primary key,
  note text,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

comment on table private.crm_platform_viewers is
  'Allowlist of central identities permitted to inspect read-only CRM account health.';

alter table private.crm_platform_viewers enable row level security;
revoke all on private.crm_platform_viewers from public, anon, authenticated;

create or replace function private.crm_can_view_all_accounts()
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select exists (
    select 1
    from private.crm_platform_viewers viewer
    join public.profiles profile on profile.central_user_id = viewer.central_user_id
    where profile.id = (select auth.uid())
      and profile.active = true
      and viewer.active = true
  );
$$;

create or replace function public.crm_can_view_all_accounts()
returns boolean
language sql
stable
security invoker
set search_path = pg_catalog, public, private
as $$
  select private.crm_can_view_all_accounts();
$$;

create or replace function private.crm_platform_agents()
returns table (
  account_user_id uuid,
  account_name text,
  account_email text,
  account_active boolean,
  agent_id uuid,
  agent_name text,
  agent_type text,
  agent_status text,
  crm_enabled boolean,
  assigned_devices bigint,
  connected_devices bigint,
  conversations bigint,
  messages bigint,
  last_activity_at timestamptz
)
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select
    profile.id,
    profile.name,
    profile.email,
    profile.active,
    agent.id,
    agent.name,
    agent.type::text,
    agent.status::text,
    agent.crm_enabled,
    coalesce(device_stats.assigned_devices, 0),
    coalesce(device_stats.connected_devices, 0),
    coalesce(conversation_stats.conversations, 0),
    coalesce(message_stats.messages, 0),
    greatest(conversation_stats.last_conversation, message_stats.last_message)
  from public.agents agent
  join public.profiles profile on profile.id = agent.user_id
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
  where private.crm_can_view_all_accounts();
$$;

create or replace function public.crm_platform_agents()
returns table (
  account_user_id uuid,
  account_name text,
  account_email text,
  account_active boolean,
  agent_id uuid,
  agent_name text,
  agent_type text,
  agent_status text,
  crm_enabled boolean,
  assigned_devices bigint,
  connected_devices bigint,
  conversations bigint,
  messages bigint,
  last_activity_at timestamptz
)
language sql
stable
security invoker
set search_path = pg_catalog, public, private
as $$
  select * from private.crm_platform_agents();
$$;

revoke all on function private.crm_can_view_all_accounts() from public, anon, authenticated;
revoke all on function private.crm_platform_agents() from public, anon, authenticated;
grant execute on function private.crm_can_view_all_accounts() to authenticated;
grant execute on function private.crm_platform_agents() to authenticated;
revoke all on function public.crm_can_view_all_accounts() from public, anon;
grant execute on function public.crm_can_view_all_accounts() to authenticated;
revoke all on function public.crm_platform_agents() from public, anon;
grant execute on function public.crm_platform_agents() to authenticated;

comment on function public.crm_can_view_all_accounts() is
  'Returns true only for central identities explicitly allowlisted for read-only account observability.';

commit;
