begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- EVA.Final: an inactive Portal identity is never authorized by EVA.
-- A valid JWT and Portal proof establish session provenance, never permission.
create or replace function private.eva_profile_is_active(p_user_id uuid)
returns boolean
language sql stable security definer
set search_path = pg_catalog, public
as $$
  select p_user_id is not null and exists (
    select 1 from public.profiles profile
    where profile.id = p_user_id and profile.active
  );
$$;
revoke all on function private.eva_profile_is_active(uuid) from public, anon;
grant execute on function private.eva_profile_is_active(uuid) to authenticated, service_role;

-- Edge invokes this for every interactive request, including endpoints with no
-- empresa capability requirement.
create or replace function public.eva_assert_active_profile()
returns boolean
language sql stable security invoker
set search_path = pg_catalog, private
as $$ select private.eva_profile_is_active((select auth.uid())); $$;
revoke all on function public.eva_assert_active_profile() from public, anon;
grant execute on function public.eva_assert_active_profile() to authenticated;

-- The common global role primitive underpins legacy RLS and privileged RPCs.
create or replace function private.has_role(_user_id uuid, _role public.app_role)
returns boolean
language sql stable security definer
set search_path = pg_catalog, public, private
as $$
  select private.eva_profile_is_active(_user_id) and exists (
    select 1 from public.user_roles role_row
    where role_row.user_id = _user_id and role_row.role = _role
  );
$$;
revoke all on function private.has_role(uuid, public.app_role) from public, anon;
grant execute on function private.has_role(uuid, public.app_role) to authenticated, service_role;

create or replace function private.crm_has_empresa_access(p_empresa_id uuid)
returns boolean
language sql stable security definer
set search_path = pg_catalog, public, private
as $$
  select private.eva_profile_is_active((select auth.uid())) and (
    private.has_role((select auth.uid()), 'admin'::public.app_role)
    or exists (
      select 1 from public.crm_empresa_members membership
      where membership.empresa_id = p_empresa_id
        and membership.user_id = (select auth.uid()) and membership.active
    )
  );
$$;
revoke all on function private.crm_has_empresa_access(uuid) from public, anon;
grant execute on function private.crm_has_empresa_access(uuid) to authenticated, service_role;

create or replace function private.crm_can_manage_empresa(p_empresa_id uuid)
returns boolean
language sql stable security definer
set search_path = pg_catalog, public, private
as $$
  select private.eva_profile_is_active((select auth.uid())) and exists (
    select 1
    from public.crm_empresa_members membership
    where membership.empresa_id = p_empresa_id
      and membership.user_id = (select auth.uid()) and membership.active
      and membership.role in ('admin', 'operator')
  );
$$;
revoke all on function private.crm_can_manage_empresa(uuid) from public, anon;
grant execute on function private.crm_can_manage_empresa(uuid) to authenticated, service_role;

create or replace function private.crm_is_empresa_admin(p_empresa_id uuid)
returns boolean
language sql stable security definer
set search_path = pg_catalog, public, private
as $$
  select private.eva_profile_is_active((select auth.uid())) and exists (
    select 1
    from public.crm_empresa_members membership
    where membership.empresa_id = p_empresa_id
      and membership.user_id = (select auth.uid()) and membership.active
      and membership.role = 'admin'
  );
$$;
revoke all on function private.crm_is_empresa_admin(uuid) from public, anon;
grant execute on function private.crm_is_empresa_admin(uuid) to authenticated, service_role;

-- This overrides the pending 033500 implementation without changing history.
create or replace function private.user_has_empresa_capability(
  p_user_id uuid, p_empresa_id uuid, p_capability text
)
returns boolean
language sql stable security definer
set search_path = pg_catalog, public, private
as $$
  select p_user_id is not null
    and p_user_id = (select auth.uid())
    and private.eva_profile_is_active(p_user_id)
    and exists (
      select 1
      from public.crm_empresa_members member
      join public.crm_empresas empresa
        on empresa.id = member.empresa_id and empresa.active
      where member.empresa_id = p_empresa_id and member.user_id = p_user_id
        and member.active and (
          member.role::text = 'admin'
          or coalesce(member.permissions -> 'capabilities', '[]'::jsonb) ? p_capability
          or (p_capability = 'campaigns:manage' and member.role::text = 'sales_manager')
        )
    );
$$;
revoke all on function private.user_has_empresa_capability(uuid, uuid, text) from public, anon;
grant execute on function private.user_has_empresa_capability(uuid, uuid, text)
  to authenticated, service_role;

create or replace function private.user_can_manage_device(p_user_id uuid, p_device_id uuid)
returns boolean
language sql stable security definer
set search_path = pg_catalog, public, private
as $$
  select p_user_id is not null and p_user_id = (select auth.uid())
    and private.eva_profile_is_active(p_user_id)
    and exists (
      select 1 from public.device_empresa_assignments assignment
      where assignment.device_id = p_device_id and assignment.released_at is null
        and private.user_has_empresa_capability(p_user_id, assignment.empresa_id, 'devices:manage')
    );
$$;
revoke all on function private.user_can_manage_device(uuid, uuid) from public, anon;
grant execute on function private.user_can_manage_device(uuid, uuid) to authenticated, service_role;

create or replace function private.eva_finance_can_access(
  p_empresa_id uuid, p_write boolean default false
)
returns boolean
language sql stable security definer
set search_path = pg_catalog, public, private
as $$
  select private.eva_profile_is_active((select auth.uid())) and exists (
    select 1 from public.crm_empresa_members membership
    where membership.empresa_id = p_empresa_id
      and membership.user_id = (select auth.uid()) and membership.active
      and (
        membership.role = 'admin'
        or coalesce((membership.permissions ->> 'eva_finance')::boolean, false)
        or (not p_write and coalesce((membership.permissions ->> 'eva_finance_read')::boolean, false))
      )
  );
$$;
revoke all on function private.eva_finance_can_access(uuid, boolean) from public, anon, service_role;
grant execute on function private.eva_finance_can_access(uuid, boolean) to authenticated;

create or replace function private.eva_finance_is_c_level(p_empresa_id uuid)
returns boolean
language sql stable security definer
set search_path = pg_catalog, public, private
as $$
  select private.eva_profile_is_active((select auth.uid())) and exists (
    select 1
    from private.eva_finance_governance_members governance
    join public.crm_empresa_members membership
      on membership.empresa_id = governance.empresa_id
     and membership.user_id = governance.user_id
     and membership.active
    where governance.empresa_id = p_empresa_id
      and governance.user_id = (select auth.uid())
      and governance.governance_role = 'c_level'
      and governance.active
  );
$$;
revoke all on function private.eva_finance_is_c_level(uuid) from public, anon;
grant execute on function private.eva_finance_is_c_level(uuid) to authenticated;

create or replace function private.crm_cofre_can_access(
  p_empresa_id uuid, p_user_id uuid default auth.uid()
)
returns boolean
language sql stable security definer
set search_path = pg_catalog, public, private
as $$
  select p_user_id is not null and private.eva_profile_is_active(p_user_id)
    and exists (
      select 1 from public.crm_empresa_members membership
      where membership.empresa_id = p_empresa_id and membership.user_id = p_user_id and membership.active
    )
    and exists (
      select 1 from public.crm_cofre_access_grants access
      where access.user_id = p_user_id and access.active and access.can_lookup
        and (access.scope = 'global' or (access.scope = 'tenant' and access.empresa_id = p_empresa_id))
    );
$$;
revoke all on function private.crm_cofre_can_access(uuid, uuid) from public, anon;
grant execute on function private.crm_cofre_can_access(uuid, uuid) to authenticated, service_role;

-- Agent/RLS readers and legacy agent ownership must also deny an inactive profile.
create or replace function private.user_can_read_agent_device(
  p_user_id uuid, p_agent_id uuid, p_device_id uuid
)
returns boolean
language sql stable security definer
set search_path = pg_catalog, public, private
as $$
  select p_user_id is not null
    and p_user_id = (select auth.uid())
    and private.eva_profile_is_active(p_user_id)
    and exists (
      select 1
      from public.agents agent
      join public.crm_empresa_members member
        on member.empresa_id = agent.empresa_id
       and member.user_id = p_user_id and member.active
      join public.crm_empresas empresa
        on empresa.id = agent.empresa_id and empresa.active
      join public.device_empresa_assignments assignment
        on assignment.device_id = p_device_id
       and assignment.empresa_id = agent.empresa_id and assignment.released_at is null
      where agent.id = p_agent_id
    );
$$;
revoke all on function private.user_can_read_agent_device(uuid, uuid, uuid) from public, anon;
grant execute on function private.user_can_read_agent_device(uuid, uuid, uuid) to authenticated, service_role;

create or replace function private.crm_agent_company_access(p_empresa_id uuid, p_user_id uuid)
returns boolean
language sql stable security definer
set search_path = pg_catalog, public, private
as $$
  select p_empresa_id is not null and private.eva_profile_is_active(p_user_id) and exists (
    select 1 from public.crm_empresa_members membership
    where membership.empresa_id = p_empresa_id
      and membership.user_id = p_user_id and membership.active
  );
$$;
revoke all on function private.crm_agent_company_access(uuid, uuid) from public, anon, authenticated, service_role;

-- Preserve the proven capability derivation in the renamed function, but make
-- the public selector fail closed before returning any operation.
alter function public.eva_my_operations() rename to eva_my_operations_unfiltered;
revoke all on function public.eva_my_operations_unfiltered() from public, anon, authenticated, service_role;

create function public.eva_my_operations()
returns table (empresa_id uuid, name text, slug text, role text, capabilities text[])
language sql stable security definer
set search_path = pg_catalog, public, private
as $$
  select * from public.eva_my_operations_unfiltered()
  where private.eva_profile_is_active((select auth.uid()));
$$;
revoke all on function public.eva_my_operations() from public, anon;
grant execute on function public.eva_my_operations() to authenticated;

-- PostgREST runs this as its global pre-request boundary. Portal proof can be
-- rolled out gradually, but an inactive local identity must never reach Data
-- API RPCs, including SECURITY DEFINER RPCs. Anonymous and service calls are
-- deliberately outside this interactive-user boundary.
create or replace function public.eva_enforce_portal_data_api()
returns void
language plpgsql
security definer
set search_path = pg_catalog, private, public, extensions
as $$
declare
  v_claims jsonb;
  v_headers jsonb;
  v_role text;
  v_user_id uuid;
  v_session_id text;
  v_grant text;
  v_grant_hash text;
begin
  v_claims := coalesce(
    nullif(current_setting('request.jwt.claims', true), '')::jsonb,
    '{}'::jsonb
  );
  v_role := coalesce(v_claims ->> 'role', '');

  if v_role = 'authenticated' then
    v_user_id := auth.uid();
    if not private.eva_profile_is_active(v_user_id) then
      raise sqlstate 'PGRST'
        using
          message = json_build_object(
            'code', 'EVA_PROFILE_INACTIVE',
            'message', 'EVA profile is inactive',
            'details', null,
            'hint', 'Request access reactivation in Portal Yatta'
          )::text,
          detail = json_build_object(
            'status', 403,
            'status_text', 'Forbidden'
          )::text;
    end if;
  end if;

  if not private.eva_portal_enforcement_enabled() then
    return;
  end if;
  if v_role <> 'authenticated' then
    return;
  end if;

  v_session_id := v_claims ->> 'session_id';
  v_headers := coalesce(
    nullif(current_setting('request.headers', true), '')::jsonb,
    '{}'::jsonb
  );
  v_grant := coalesce(v_headers ->> 'x-eva-portal-session', '');

  if v_user_id is not null
    and v_grant ~ '^[A-Za-z0-9_-]{43}$'
    and private.eva_is_portal_session(v_user_id, v_session_id)
  then
    v_grant_hash := encode(extensions.digest(v_grant, 'sha256'), 'hex');
    if exists (
      select 1
      from private.eva_portal_session_grants grant_row
      where grant_row.user_id = v_user_id
        and grant_row.session_id = v_session_id::uuid
        and grant_row.grant_hash = v_grant_hash
        and grant_row.confirmed_at is not null
        and grant_row.revoked_at is null
        and grant_row.expires_at > clock_timestamp()
    ) then
      return;
    end if;
  end if;

  raise sqlstate 'PGRST'
    using
      message = json_build_object(
        'code', 'EVA_PORTAL_AUTH_REQUIRED',
        'message', 'Portal session proof required',
        'details', null,
        'hint', 'Return to Portal Yatta'
      )::text,
      detail = json_build_object(
        'status', 403,
        'status_text', 'Forbidden'
      )::text;
end;
$$;
revoke all on function public.eva_enforce_portal_data_api() from public;
grant execute on function public.eva_enforce_portal_data_api()
  to anon, authenticated, service_role, authenticator;

-- Realtime uses its access JWT directly and bypasses the Data API pre-request
-- hook. Preserve its Portal proof gates and add restrictive active-profile
-- gates to every published EVA table.
drop policy if exists eva_active_profile_realtime_select on public.crm_leads;
create policy eva_active_profile_realtime_select
  on public.crm_leads as restrictive for select to authenticated
  using (private.eva_profile_is_active((select auth.uid())));
drop policy if exists eva_active_profile_realtime_select on public.conversations;
create policy eva_active_profile_realtime_select
  on public.conversations as restrictive for select to authenticated
  using (private.eva_profile_is_active((select auth.uid())));
drop policy if exists eva_active_profile_realtime_select on public.messages;
create policy eva_active_profile_realtime_select
  on public.messages as restrictive for select to authenticated
  using (private.eva_profile_is_active((select auth.uid())));
drop policy if exists eva_active_profile_realtime_select on public.blast_campaigns;
create policy eva_active_profile_realtime_select
  on public.blast_campaigns as restrictive for select to authenticated
  using (private.eva_profile_is_active((select auth.uid())));
drop policy if exists eva_active_profile_realtime_select on public.blast_contacts;
create policy eva_active_profile_realtime_select
  on public.blast_contacts as restrictive for select to authenticated
  using (private.eva_profile_is_active((select auth.uid())));
drop policy if exists eva_portal_session_realtime_select on public.agent_message_jobs;
create policy eva_portal_session_realtime_select
  on public.agent_message_jobs as restrictive for select to authenticated
  using (
    not private.eva_portal_enforcement_enabled()
    or private.eva_is_portal_session(auth.uid(), auth.jwt() ->> 'session_id')
  );
drop policy if exists eva_active_profile_realtime_select on public.agent_message_jobs;
create policy eva_active_profile_realtime_select
  on public.agent_message_jobs as restrictive for select to authenticated
  using (private.eva_profile_is_active((select auth.uid())));

-- Storage does not use PostgREST pre-request. Keep its existing Portal gate
-- and independently deny all agent-media access to an inactive profile.
drop policy if exists eva_active_profile_agent_media_all on storage.objects;
create policy eva_active_profile_agent_media_all
  on storage.objects as restrictive for all to authenticated
  using (
    bucket_id <> 'agent-media'
    or private.eva_profile_is_active((select auth.uid()))
  )
  with check (
    bucket_id <> 'agent-media'
    or private.eva_profile_is_active((select auth.uid()))
  );

comment on function public.eva_assert_active_profile() is
  'EVA.Final interactive authorization boundary: inactive profiles are denied even with a valid Portal session.';

commit;
