begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: the INSERT into public.crm_empresas (Freemobi company row) and the
-- INSERT into public.crm_empresa_members binding a real production user to it.
-- Both are production tenant data tied to real users, not schema.

-- Central master selector: company cards are visible only to approved platform viewers.

create or replace function private.crm_platform_companies()
returns table (
  empresa_id uuid, empresa_name text, empresa_slug text, empresa_active boolean,
  account_user_id uuid, account_name text, account_email text,
  agents bigint, active_agents bigint, connected_devices bigint, messages bigint
)
language sql stable security definer
set search_path = pg_catalog, public, private
as $$
  select
    empresa.id, empresa.name, empresa.slug, empresa.active,
    owner.user_id, owner.name, owner.email,
    coalesce(stats.agents, 0), coalesce(stats.active_agents, 0),
    coalesce(stats.connected_devices, 0), coalesce(stats.messages, 0)
  from public.crm_empresas empresa
  left join lateral (
    select member.user_id, profile.name, profile.email
    from public.crm_empresa_members member
    join public.profiles profile on profile.id = member.user_id
    where member.empresa_id = empresa.id and member.active = true and profile.active = true
    order by case when member.role = 'admin' then 0 else 1 end, member.created_at asc
    limit 1
  ) owner on true
  left join lateral (
    select
      count(distinct agent.id)::bigint as agents,
      count(distinct agent.id) filter (where agent.status = 'active')::bigint as active_agents,
      count(distinct device.id) filter (where lower(coalesce(device.status::text, '')) in ('connected', 'online', 'open', 'active'))::bigint as connected_devices,
      count(message.id)::bigint as messages
    from public.agents agent
    left join public.agent_devices assignment on assignment.agent_id = agent.id
    left join public.devices device on device.id = assignment.device_id
    left join public.conversations conversation on conversation.agent_id = agent.id
    left join public.messages message on message.conversation_id = conversation.id
    where agent.user_id = owner.user_id
  ) stats on true
  where private.crm_can_view_all_accounts();
$$;

create or replace function public.crm_platform_companies()
returns table (
  empresa_id uuid, empresa_name text, empresa_slug text, empresa_active boolean,
  account_user_id uuid, account_name text, account_email text,
  agents bigint, active_agents bigint, connected_devices bigint, messages bigint
)
language sql security invoker
set search_path = pg_catalog, public, private
as $$ select * from private.crm_platform_companies(); $$;

revoke all on function private.crm_platform_companies() from public, anon, authenticated;
grant execute on function private.crm_platform_companies() to authenticated;
revoke all on function public.crm_platform_companies() from public, anon;
grant execute on function public.crm_platform_companies() to authenticated;

commit;
