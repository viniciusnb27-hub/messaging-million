begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- No DML was removed: the original statement is a function definition only.

-- Qualify columns because RETURNS TABLE output fields are PL/pgSQL variables too.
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
  select * into v_target from public.profiles profile
  where profile.id = p_target_user_id and profile.active = true;
  if not found then
    insert into private.crm_account_access_audit (actor_user_id, target_user_id, action, details)
    values (v_actor, coalesce(p_target_user_id, v_actor), 'denied', jsonb_build_object('reason', 'target_not_found_or_inactive'));
    raise exception 'Account not found or inactive' using errcode = 'P0002';
  end if;
  if v_actor = p_target_user_id then
    raise exception 'Select another account for read-only viewing' using errcode = '22023';
  end if;
  update private.crm_account_access_sessions as access
  set ended_at = now(), ended_by = v_actor
  where access.actor_user_id = v_actor and access.ended_at is null and access.expires_at > now();
  insert into private.crm_account_access_audit (session_id, actor_user_id, target_user_id, action, details)
  select access.id, access.actor_user_id, access.target_user_id, 'replaced', jsonb_build_object('reason', 'new_session_started')
  from private.crm_account_access_sessions access
  where access.actor_user_id = v_actor and access.ended_by = v_actor and access.ended_at > now() - interval '1 second';
  insert into private.crm_account_access_sessions (actor_user_id, target_user_id, expires_at)
  values (v_actor, p_target_user_id, now() + interval '30 minutes')
  returning * into v_session;
  insert into private.crm_account_access_audit (session_id, actor_user_id, target_user_id, action, details)
  values (v_session.id, v_actor, p_target_user_id, 'started', jsonb_build_object('mode', 'read_only', 'duration_minutes', 30));
  return query select v_session.id, v_target.id, v_target.name, v_target.email, v_session.expires_at;
end;
$$;

commit;
