-- Browser profile policies intentionally permit a user to insert and update
-- their own row.  `central_user_id` is an authority mapping, not profile
-- presentation data, so it must only be introduced or changed by the trusted
-- server-side service JWT used by the progressive SSO bridge.
create or replace function private.eva_guard_profile_central_user_id()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, auth
as $$
begin
  -- Keep ordinary profile creation without a central mapping and ordinary
  -- updates that retain their mapping compatible with the existing policies.
  if (tg_op = 'INSERT' and new.central_user_id is null)
     or (tg_op = 'UPDATE' and new.central_user_id is not distinct from old.central_user_id) then
    return new;
  end if;

  -- auth.role() is populated from the trusted request JWT by Supabase.  The
  -- null-safe comparison denies direct SQL service_role sessions with no JWT;
  -- user metadata and caller-defined GUCs are not authorization inputs.
  if auth.role() is distinct from 'service_role' then
    raise exception 'central_user_id_service_role_required' using errcode = '42501';
  end if;

  return new;
end;
$$;

revoke all on function private.eva_guard_profile_central_user_id() from public, anon, authenticated;
grant execute on function private.eva_guard_profile_central_user_id() to service_role;

drop trigger if exists eva_guard_profile_central_user_id on public.profiles;
create trigger eva_guard_profile_central_user_id
before insert or update of central_user_id on public.profiles
for each row execute function private.eva_guard_profile_central_user_id();
