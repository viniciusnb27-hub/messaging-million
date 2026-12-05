begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- No DML was removed: the original statement is a function definition only.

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

  update private.crm_account_access_sessions as access
  set last_seen_at = now()
  where access.id = p_session_id
    and access.actor_user_id = v_actor
    and access.ended_at is null
    and access.expires_at > now();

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

commit;
