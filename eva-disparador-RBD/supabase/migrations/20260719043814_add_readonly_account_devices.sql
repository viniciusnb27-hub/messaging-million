begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- No DML was removed: the original statement is function definitions and grants.

-- Read-only devices for an already selected, audited CRM customer account.
-- The browser receives no provider secrets and every request revalidates the
-- platform viewer, the selected company and the short-lived session.

create or replace function private.crm_account_access_devices(p_session_id uuid)
returns table (
  id uuid,
  name text,
  provider text,
  instance_name text,
  phone_number text,
  status text,
  qr_code text,
  pair_code text,
  last_connected_at timestamptz,
  provider_state text,
  failure_streak integer,
  last_health_check_at timestamptz,
  last_error_code text,
  circuit_open_until timestamptz,
  created_at timestamptz
)
language sql stable security definer
set search_path = pg_catalog, public, private
as $$
  select distinct
    device.id,
    device.name,
    device.provider,
    device.instance_name,
    device.phone_number,
    device.status::text,
    device.qr_code,
    device.pair_code,
    device.last_connected_at,
    device.provider_state,
    device.failure_streak,
    device.last_health_check_at,
    device.last_error_code,
    device.circuit_open_until,
    device.created_at
  from private.crm_account_access_sessions access
  join public.agents agent
    on agent.user_id = access.target_user_id
   and agent.empresa_id = access.empresa_id
  join public.agent_devices assignment on assignment.agent_id = agent.id
  join public.devices device on device.id = assignment.device_id
  where access.id = p_session_id
    and access.actor_user_id = auth.uid()
    and access.ended_at is null
    and access.expires_at > now()
  order by device.created_at desc;
$$;

create or replace function public.crm_account_access_devices(p_session_id uuid)
returns table (
  id uuid,
  name text,
  provider text,
  instance_name text,
  phone_number text,
  status text,
  qr_code text,
  pair_code text,
  last_connected_at timestamptz,
  provider_state text,
  failure_streak integer,
  last_health_check_at timestamptz,
  last_error_code text,
  circuit_open_until timestamptz,
  created_at timestamptz
)
language sql stable security definer
set search_path = pg_catalog, public, private
as $$
  select * from private.crm_account_access_devices(p_session_id);
$$;

revoke all on function private.crm_account_access_devices(uuid) from public, anon, authenticated;
revoke all on function public.crm_account_access_devices(uuid) from public, anon;
grant execute on function public.crm_account_access_devices(uuid) to authenticated;

commit;
