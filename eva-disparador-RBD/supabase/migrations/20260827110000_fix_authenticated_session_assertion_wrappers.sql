-- Keep browser-session checks encapsulated. Authenticated callers invoke only
-- these public, narrowly scoped wrappers; they must never receive direct
-- USAGE on the private schema.

create or replace function public.eva_assert_active_profile()
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, private
as $$
  select private.eva_profile_is_active((select auth.uid()));
$$;

create or replace function public.eva_assert_portal_session_if_enforced()
returns boolean
language plpgsql
stable
security definer
set search_path = pg_catalog, private
as $$
declare
  v_enforced boolean;
  v_portal_session_valid boolean;
begin
  -- The historical local migration chain predates the Portal-session helpers.
  -- Keep its clean reconstruction usable, but never bypass Portal enforcement
  -- when the enforcement authority is present.
  if to_regprocedure('private.eva_portal_enforcement_enabled()') is null then
    return true;
  end if;

  execute 'select private.eva_portal_enforcement_enabled()'
    into v_enforced;

  if v_enforced is false then
    return true;
  end if;

  if v_enforced is distinct from true then
    return false;
  end if;

  -- An enabled (or indeterminate) enforcement authority without its verifier
  -- is a configuration error and must deny access rather than relax it.
  if to_regprocedure('private.eva_is_portal_session(uuid,text)') is null then
    return false;
  end if;

  execute 'select private.eva_is_portal_session($1, $2)'
    into v_portal_session_valid
    using auth.uid(), auth.jwt() ->> 'session_id';

  return coalesce(v_portal_session_valid, false);
end;
$$;

revoke all on function public.eva_assert_active_profile() from public, anon;
revoke all on function public.eva_assert_portal_session_if_enforced() from public, anon;
grant execute on function public.eva_assert_active_profile() to authenticated, service_role;
grant execute on function public.eva_assert_portal_session_if_enforced() to authenticated, service_role;
