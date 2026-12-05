begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- No DML was removed: the original statement is function definitions and grants.

-- Public RPC wrappers need a controlled bridge into the private schema.
-- Each private function validates auth.uid() and the platform allowlist; the
-- wrappers expose no tables and remain executable only by authenticated users.

create or replace function public.crm_can_view_all_accounts()
returns boolean
language sql stable security definer
set search_path = pg_catalog, public, private
as $$ select private.crm_can_view_all_accounts(); $$;

create or replace function public.crm_platform_companies()
returns table (
  empresa_id uuid, empresa_name text, empresa_slug text, empresa_active boolean,
  account_user_id uuid, account_name text, account_email text,
  agents bigint, active_agents bigint, connected_devices bigint, messages bigint
)
language sql stable security definer
set search_path = pg_catalog, public, private
as $$ select * from private.crm_platform_companies(); $$;

create or replace function public.crm_start_account_access(p_target_user_id uuid)
returns table (session_id uuid, target_user_id uuid, target_name text, target_email text, expires_at timestamptz)
language sql security definer
set search_path = pg_catalog, public, private
as $$ select * from private.crm_start_account_access(p_target_user_id); $$;

create or replace function public.crm_account_access_status(p_session_id uuid)
returns table (session_id uuid, target_user_id uuid, target_name text, target_email text, expires_at timestamptz)
language sql security definer
set search_path = pg_catalog, public, private
as $$ select * from private.crm_account_access_status(p_session_id); $$;

create or replace function public.crm_account_access_agents(p_session_id uuid)
returns table (
  agent_id uuid, agent_name text, agent_type text, agent_status text, crm_enabled boolean,
  assigned_devices bigint, connected_devices bigint, conversations bigint, messages bigint,
  last_activity_at timestamptz
)
language sql security definer
set search_path = pg_catalog, public, private
as $$ select * from private.crm_account_access_agents(p_session_id); $$;

create or replace function public.crm_end_account_access(p_session_id uuid)
returns boolean
language sql security definer
set search_path = pg_catalog, public, private
as $$ select private.crm_end_account_access(p_session_id); $$;

revoke all on function public.crm_can_view_all_accounts() from public, anon;
revoke all on function public.crm_platform_companies() from public, anon;
revoke all on function public.crm_start_account_access(uuid) from public, anon;
revoke all on function public.crm_account_access_status(uuid) from public, anon;
revoke all on function public.crm_account_access_agents(uuid) from public, anon;
revoke all on function public.crm_end_account_access(uuid) from public, anon;

grant execute on function public.crm_can_view_all_accounts() to authenticated;
grant execute on function public.crm_platform_companies() to authenticated;
grant execute on function public.crm_start_account_access(uuid) to authenticated;
grant execute on function public.crm_account_access_status(uuid) to authenticated;
grant execute on function public.crm_account_access_agents(uuid) to authenticated;
grant execute on function public.crm_end_account_access(uuid) to authenticated;

commit;
