begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: the INSERT of the private.eva_portal_enforcement singleton row
-- (enabled = false). It is a data row, and private.eva_portal_enforcement_enabled()
-- already returns false when the row is absent.

-- Portal proof-of-possession grants for EVA.Final.
--
-- Rollout is deliberately two phase. This migration installs the complete
-- contract with enforcement disabled; an audited post-promotion operation
-- activates it through eva_set_portal_enforcement(true).
create table if not exists private.eva_portal_enforcement (
  singleton boolean primary key default true check (singleton),
  enabled boolean not null default false,
  updated_at timestamptz not null default now()
);

revoke all on private.eva_portal_enforcement from public, anon, authenticated;
grant all on private.eva_portal_enforcement to service_role;

create table if not exists private.eva_portal_session_grants (
  id uuid primary key default gen_random_uuid(),
  grant_hash text not null unique
    check (grant_hash ~ '^[0-9a-f]{64}$'),
  user_id uuid not null references auth.users(id) on delete cascade,
  session_id uuid,
  expires_at timestamptz not null,
  confirmed_at timestamptz,
  revoked_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (expires_at > created_at),
  check ((session_id is null) = (confirmed_at is null))
);

create index if not exists eva_portal_session_grants_user_active_idx
  on private.eva_portal_session_grants (user_id, expires_at desc)
  where revoked_at is null;

create unique index if not exists eva_portal_session_grants_one_active_session
  on private.eva_portal_session_grants (session_id)
  where session_id is not null and revoked_at is null;

alter table private.eva_portal_session_grants enable row level security;
revoke all on private.eva_portal_session_grants from public, anon, authenticated;
grant all on private.eva_portal_session_grants to service_role;

create or replace function private.eva_portal_enforcement_enabled()
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, private
as $$
  select coalesce(
    (select enforcement.enabled
     from private.eva_portal_enforcement enforcement
     where enforcement.singleton),
    false
  );
$$;

revoke all on function private.eva_portal_enforcement_enabled()
  from public, anon;
grant execute on function private.eva_portal_enforcement_enabled()
  to authenticated, service_role;

create or replace function private.eva_is_portal_session(
  p_user_id uuid,
  p_session_id text
)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, private
as $$
  select p_user_id is not null
    and coalesce(p_session_id, '') ~
      '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-8][0-9a-fA-F]{3}-[89aAbB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$'
    and exists (
      select 1
      from private.eva_portal_session_grants grant_row
      where grant_row.user_id = p_user_id
        and grant_row.session_id = p_session_id::uuid
        and grant_row.confirmed_at is not null
        and grant_row.revoked_at is null
        and grant_row.expires_at > clock_timestamp()
    );
$$;

revoke all on function private.eva_is_portal_session(uuid, text)
  from public, anon;
grant execute on function private.eva_is_portal_session(uuid, text)
  to authenticated, service_role;

create or replace function public.eva_register_portal_session_grant(
  p_user_id uuid,
  p_grant_hash text,
  p_expires_at timestamptz
)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog, private
as $$
declare
  v_id uuid;
begin
  if p_user_id is null
    or coalesce(p_grant_hash, '') !~ '^[0-9a-f]{64}$'
    or p_expires_at <= clock_timestamp()
    or p_expires_at > clock_timestamp() + interval '24 hours'
  then
    raise exception 'Invalid Portal session grant.' using errcode = '22023';
  end if;

  delete from private.eva_portal_session_grants
  where expires_at < clock_timestamp() - interval '7 days'
     or revoked_at < clock_timestamp() - interval '7 days';

  insert into private.eva_portal_session_grants (
    grant_hash,
    user_id,
    expires_at
  )
  values (p_grant_hash, p_user_id, p_expires_at)
  returning id into v_id;

  return v_id;
end;
$$;

create or replace function public.eva_confirm_portal_session_grant(
  p_user_id uuid,
  p_grant_hash text,
  p_session_id uuid
)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog, private
as $$
declare
  v_grant_id uuid;
begin
  if p_user_id is null
    or p_session_id is null
    or coalesce(p_grant_hash, '') !~ '^[0-9a-f]{64}$'
  then
    return false;
  end if;

  select grant_row.id
  into v_grant_id
  from private.eva_portal_session_grants grant_row
  where grant_row.user_id = p_user_id
    and grant_row.grant_hash = p_grant_hash
    and grant_row.revoked_at is null
    and grant_row.expires_at > clock_timestamp()
    and (grant_row.session_id is null or grant_row.session_id = p_session_id)
  for update;

  if v_grant_id is null then
    return false;
  end if;

  update private.eva_portal_session_grants
  set revoked_at = clock_timestamp(),
      updated_at = clock_timestamp()
  where user_id = p_user_id
    and session_id = p_session_id
    and id <> v_grant_id
    and revoked_at is null;

  update private.eva_portal_session_grants
  set session_id = p_session_id,
      confirmed_at = coalesce(confirmed_at, clock_timestamp()),
      updated_at = clock_timestamp()
  where id = v_grant_id;

  return true;
end;
$$;

create or replace function public.eva_revoke_portal_session_grant(
  p_user_id uuid,
  p_grant_hash text,
  p_session_id uuid
)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog, private
as $$
declare
  v_count integer;
begin
  if p_user_id is null
    or p_session_id is null
    or coalesce(p_grant_hash, '') !~ '^[0-9a-f]{64}$'
  then
    return false;
  end if;

  update private.eva_portal_session_grants
  set revoked_at = coalesce(revoked_at, clock_timestamp()),
      updated_at = clock_timestamp()
  where user_id = p_user_id
    and grant_hash = p_grant_hash
    and session_id = p_session_id
    and revoked_at is null;
  get diagnostics v_count = row_count;
  return v_count = 1;
end;
$$;

create or replace function public.eva_set_portal_enforcement(p_enabled boolean)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog, private
as $$
begin
  if p_enabled is null then
    raise exception 'Portal enforcement state is required.' using errcode = '22023';
  end if;

  insert into private.eva_portal_enforcement (singleton, enabled, updated_at)
  values (true, p_enabled, clock_timestamp())
  on conflict (singleton) do update
    set enabled = excluded.enabled,
        updated_at = excluded.updated_at;
  return p_enabled;
end;
$$;

revoke all on function public.eva_register_portal_session_grant(uuid, text, timestamptz)
  from public, anon, authenticated;
revoke all on function public.eva_confirm_portal_session_grant(uuid, text, uuid)
  from public, anon, authenticated;
revoke all on function public.eva_revoke_portal_session_grant(uuid, text, uuid)
  from public, anon, authenticated;
revoke all on function public.eva_set_portal_enforcement(boolean)
  from public, anon, authenticated;
grant execute on function public.eva_register_portal_session_grant(uuid, text, timestamptz)
  to service_role;
grant execute on function public.eva_confirm_portal_session_grant(uuid, text, uuid)
  to service_role;
grant execute on function public.eva_revoke_portal_session_grant(uuid, text, uuid)
  to service_role;
grant execute on function public.eva_set_portal_enforcement(boolean)
  to service_role;

create or replace function public.eva_assert_portal_session()
returns boolean
language sql
stable
security invoker
set search_path = pg_catalog, private
as $$
  select private.eva_is_portal_session(
    auth.uid(),
    auth.jwt() ->> 'session_id'
  );
$$;

revoke all on function public.eva_assert_portal_session()
  from public, anon;
grant execute on function public.eva_assert_portal_session()
  to authenticated, service_role;

create or replace function public.eva_assert_portal_session_if_enforced()
returns boolean
language sql
stable
security invoker
set search_path = pg_catalog, private
as $$
  select not private.eva_portal_enforcement_enabled()
    or private.eva_is_portal_session(
      auth.uid(),
      auth.jwt() ->> 'session_id'
    );
$$;

revoke all on function public.eva_assert_portal_session_if_enforced()
  from public, anon;
grant execute on function public.eva_assert_portal_session_if_enforced()
  to authenticated, service_role;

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
  if not private.eva_portal_enforcement_enabled() then
    return;
  end if;

  v_claims := coalesce(
    nullif(current_setting('request.jwt.claims', true), '')::jsonb,
    '{}'::jsonb
  );
  v_role := coalesce(v_claims ->> 'role', '');
  if v_role <> 'authenticated' then
    return;
  end if;

  v_user_id := auth.uid();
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

revoke all on function public.eva_enforce_portal_data_api()
  from public;
grant execute on function public.eva_enforce_portal_data_api()
  to anon, authenticated, service_role, authenticator;

-- Realtime evaluates table RLS with the access JWT but cannot carry the
-- proof header. Binding grants to session_id closes sessions that were not
-- confirmed through the Portal exchange without disabling live updates.
drop policy if exists eva_portal_session_realtime_select on public.crm_leads;
create policy eva_portal_session_realtime_select
  on public.crm_leads as restrictive for select to authenticated
  using (
    not private.eva_portal_enforcement_enabled()
    or private.eva_is_portal_session(auth.uid(), auth.jwt() ->> 'session_id')
  );

drop policy if exists eva_portal_session_realtime_select on public.conversations;
create policy eva_portal_session_realtime_select
  on public.conversations as restrictive for select to authenticated
  using (
    not private.eva_portal_enforcement_enabled()
    or private.eva_is_portal_session(auth.uid(), auth.jwt() ->> 'session_id')
  );

drop policy if exists eva_portal_session_realtime_select on public.messages;
create policy eva_portal_session_realtime_select
  on public.messages as restrictive for select to authenticated
  using (
    not private.eva_portal_enforcement_enabled()
    or private.eva_is_portal_session(auth.uid(), auth.jwt() ->> 'session_id')
  );

drop policy if exists eva_portal_session_realtime_select on public.blast_campaigns;
create policy eva_portal_session_realtime_select
  on public.blast_campaigns as restrictive for select to authenticated
  using (
    not private.eva_portal_enforcement_enabled()
    or private.eva_is_portal_session(auth.uid(), auth.jwt() ->> 'session_id')
  );

drop policy if exists eva_portal_session_realtime_select on public.blast_contacts;
create policy eva_portal_session_realtime_select
  on public.blast_contacts as restrictive for select to authenticated
  using (
    not private.eva_portal_enforcement_enabled()
    or private.eva_is_portal_session(auth.uid(), auth.jwt() ->> 'session_id')
  );

drop policy if exists eva_portal_session_agent_media_all on storage.objects;
create policy eva_portal_session_agent_media_all
  on storage.objects as restrictive for all to authenticated
  using (
    bucket_id <> 'agent-media'
    or not private.eva_portal_enforcement_enabled()
    or private.eva_is_portal_session(auth.uid(), auth.jwt() ->> 'session_id')
  )
  with check (
    bucket_id <> 'agent-media'
    or not private.eva_portal_enforcement_enabled()
    or private.eva_is_portal_session(auth.uid(), auth.jwt() ->> 'session_id')
  );

alter role authenticator
  set pgrst.db_pre_request = 'public.eva_enforce_portal_data_api';

notify pgrst, 'reload config';

commit;
