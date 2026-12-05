begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- No DML was removed: the original statement is DDL, function definitions and grants.

-- A platform viewer selects a company, not merely a legacy CRM user. Store
-- that choice in the audited access session so agents, chips and activity are
-- isolated to the selected customer account.

alter table private.crm_account_access_sessions
  add column if not exists empresa_id uuid references public.crm_empresas(id) on delete restrict;

create index if not exists crm_account_access_sessions_empresa_idx
  on private.crm_account_access_sessions (empresa_id)
  where ended_at is null;

create or replace function private.crm_start_account_access(
  p_target_user_id uuid,
  p_empresa_id uuid
)
returns table (session_id uuid, target_user_id uuid, target_name text, target_email text, expires_at timestamptz)
language plpgsql security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
  v_session private.crm_account_access_sessions%rowtype;
  v_target public.profiles%rowtype;
begin
  if v_actor is null or not private.crm_can_view_all_accounts() then
    raise exception 'Cross-account access is not authorized' using errcode = '42501';
  end if;

  select * into v_target from public.profiles profile
  where profile.id = p_target_user_id and profile.active = true;

  if not found or p_empresa_id is null or not exists (
    select 1
    from public.crm_empresa_members membership
    where membership.empresa_id = p_empresa_id
      and membership.user_id = p_target_user_id
      and membership.active = true
  ) then
    insert into private.crm_account_access_audit (actor_user_id, target_user_id, action, details)
    values (v_actor, coalesce(p_target_user_id, v_actor), 'denied', jsonb_build_object('reason', 'invalid_company_membership'));
    raise exception 'Account does not belong to the selected company' using errcode = '42501';
  end if;

  if v_actor = p_target_user_id then
    raise exception 'Select another account for read-only viewing' using errcode = '22023';
  end if;

  update private.crm_account_access_sessions access
  set ended_at = now(), ended_by = v_actor
  where access.actor_user_id = v_actor and access.ended_at is null and access.expires_at > now();

  insert into private.crm_account_access_sessions (actor_user_id, target_user_id, empresa_id, expires_at)
  values (v_actor, p_target_user_id, p_empresa_id, now() + interval '30 minutes')
  returning * into v_session;

  insert into private.crm_account_access_audit (session_id, actor_user_id, target_user_id, action, details)
  values (v_session.id, v_actor, p_target_user_id, 'started', jsonb_build_object('mode', 'read_only', 'duration_minutes', 30, 'empresa_id', p_empresa_id));

  return query select v_session.id, v_target.id, v_target.name, v_target.email, v_session.expires_at;
end;
$$;

create or replace function private.crm_account_access_agents(p_session_id uuid)
returns table (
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
language sql security definer
set search_path = pg_catalog, public, private
as $$
  select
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
  from private.crm_account_access_sessions access
  join public.agents agent
    on agent.user_id = access.target_user_id
   and agent.empresa_id = access.empresa_id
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

create or replace function public.crm_start_account_access(
  p_target_user_id uuid,
  p_empresa_id uuid
)
returns table (session_id uuid, target_user_id uuid, target_name text, target_email text, expires_at timestamptz)
language sql security definer
set search_path = pg_catalog, public, private
as $$ select * from private.crm_start_account_access(p_target_user_id, p_empresa_id); $$;

revoke all on function public.crm_start_account_access(uuid) from authenticated;
revoke all on function public.crm_start_account_access(uuid, uuid) from public, anon;
grant execute on function public.crm_start_account_access(uuid, uuid) to authenticated;

commit;
