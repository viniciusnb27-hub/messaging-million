begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: the UPDATE of public.agents that assigned the legacy active agent
-- to a specific production company, and the UPDATE of public.crm_empresa_members
-- that deactivated the shared admin account's membership in a specific company.
-- Both are one-off production data fixes tied to real tenants and accounts.

-- Agents are owned by one CRM customer/company. Legacy agents stay unassigned unless explicitly migrated.
alter table public.agents add column if not exists empresa_id uuid references public.crm_empresas(id) on delete restrict;
create index if not exists agents_empresa_id_idx on public.agents(empresa_id);

create or replace function private.crm_agent_company_access(p_empresa_id uuid, p_user_id uuid)
returns boolean
language sql stable security definer
set search_path = pg_catalog, public, private
as $$
  select p_empresa_id is not null and exists (
    select 1
    from public.crm_empresa_members membership
    where membership.empresa_id = p_empresa_id
      and membership.user_id = p_user_id
      and membership.active = true
  );
$$;

create or replace function private.crm_assign_agent_company()
returns trigger
language plpgsql security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_empresa_id uuid;
begin
  if new.empresa_id is null then
    select membership.empresa_id into v_empresa_id
    from public.crm_empresa_members membership
    where membership.user_id = new.user_id and membership.active = true
    order by membership.created_at asc
    limit 1;
    new.empresa_id := v_empresa_id;
  end if;
  if not private.crm_agent_company_access(new.empresa_id, new.user_id) then
    raise exception 'Agent must belong to an active company membership' using errcode = '42501';
  end if;
  return new;
end;
$$;

drop trigger if exists crm_assign_agent_company on public.agents;
create trigger crm_assign_agent_company
before insert or update of user_id, empresa_id on public.agents
for each row execute function private.crm_assign_agent_company();

-- Tenant-specific agent access replaces the legacy owner-only policy.
drop policy if exists "Users can manage own agents" on public.agents;
create policy "Users manage agents in own company"
on public.agents for all to authenticated
using (auth.uid() = user_id and private.crm_agent_company_access(empresa_id, auth.uid()))
with check (auth.uid() = user_id and private.crm_agent_company_access(empresa_id, auth.uid()));

-- Company cards count only the agents assigned to that company.
create or replace function private.crm_platform_companies()
returns table (
  empresa_id uuid,
  empresa_name text,
  empresa_slug text,
  empresa_active boolean,
  account_user_id uuid,
  account_name text,
  account_email text,
  agents bigint,
  active_agents bigint,
  connected_devices bigint,
  messages bigint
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
      count(distinct message.id)::bigint as messages
    from public.agents agent
    left join public.agent_devices assignment on assignment.agent_id = agent.id
    left join public.devices device on device.id = assignment.device_id
    left join public.conversations conversation on conversation.agent_id = agent.id
    left join public.messages message on message.conversation_id = conversation.id
    where agent.empresa_id = empresa.id
  ) stats on true
  where private.crm_can_view_all_accounts();
$$;

revoke all on function private.crm_agent_company_access(uuid, uuid) from public, anon, authenticated;
revoke all on function private.crm_assign_agent_company() from public, anon, authenticated;

commit;
