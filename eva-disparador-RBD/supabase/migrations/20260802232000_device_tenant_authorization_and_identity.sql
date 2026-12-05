begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: the UPDATE of public.devices that normalized provider and
-- instance_name of existing production rows (data fix, not schema). The
-- duplicate-identity guard DO block only reads and is kept.

-- Device ownership is operational, not historical: only an active assignment
-- to an empresa that the current user can access may expose or operate it.
-- Legacy user_id/client_device_access remains audit metadata and never grants
-- access to an unassigned device.
create or replace function private.user_can_access_device(_user uuid, _device uuid)
returns boolean
language sql
stable
security definer
set search_path = public, private, pg_temp
as $$
  select _user is not null
    and _user = (select auth.uid())
    and exists (
      select 1
      from public.device_empresa_assignments assignment
      where assignment.device_id = _device
        and assignment.released_at is null
        and private.crm_has_empresa_access(assignment.empresa_id)
    );
$$;

revoke all on function private.user_can_access_device(uuid, uuid) from public, anon;
grant execute on function private.user_can_access_device(uuid, uuid) to authenticated, service_role;

-- Mutations require the same per-empresa capability model exposed by
-- eva_my_operations; active membership alone is deliberately read-only.
create or replace function private.user_can_manage_device(p_user_id uuid, p_device_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public, private, pg_temp
as $$
  select p_user_id is not null
    and p_user_id = (select auth.uid())
    and exists (
      select 1
      from public.device_empresa_assignments assignment
      join public.crm_empresa_members member
        on member.empresa_id = assignment.empresa_id
       and member.user_id = p_user_id
       and member.active
      join public.crm_empresas empresa
        on empresa.id = assignment.empresa_id
       and empresa.active
      where assignment.device_id = p_device_id
        and assignment.released_at is null
        and (
          member.role = 'admin'
          or coalesce(member.permissions -> 'capabilities', '[]'::jsonb) ? 'devices:manage'
        )
    );
$$;

revoke all on function private.user_can_manage_device(uuid, uuid) from public, anon;
grant execute on function private.user_can_manage_device(uuid, uuid) to authenticated, service_role;

drop policy if exists "Users insert own devices" on public.devices;
drop policy if exists "Users select own or granted devices" on public.devices;
create policy "Tenant members select assigned devices"
  on public.devices
  for select to authenticated
  using (private.user_can_access_device((select auth.uid()), id));

drop policy if exists "Users update own devices" on public.devices;
create policy "Tenant members update assigned devices"
  on public.devices
  for update to authenticated
  using (private.user_can_manage_device((select auth.uid()), id))
  with check (private.user_can_manage_device((select auth.uid()), id));

drop policy if exists "Users delete own devices" on public.devices;
create policy "Tenant members delete assigned devices"
  on public.devices
  for delete to authenticated
  using (private.user_can_manage_device((select auth.uid()), id));

-- Canonical identity closes both whitespace/casing bypasses and concurrent
-- registration races. Every write path, including integrations, is normalized
-- before the global uniqueness guarantee is evaluated.
create or replace function private.normalize_device_identity()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  new.provider := lower(btrim(new.provider));
  new.instance_name := lower(btrim(new.instance_name));

  if new.provider not in ('evolution', 'uazapi') then
    raise exception using
      errcode = '22023',
      message = 'invalid_device_provider';
  end if;

  if new.instance_name = '' then
    raise exception using
      errcode = '22023',
      message = 'invalid_device_instance_name';
  end if;

  return new;
end;
$$;

drop trigger if exists normalize_device_identity_before_write on public.devices;
create trigger normalize_device_identity_before_write
before insert or update of provider, instance_name on public.devices
for each row execute function private.normalize_device_identity();

do $$
begin
  if exists (
    select 1
    from public.devices
    group by provider, instance_name
    having count(*) > 1
  ) then
    raise exception using
      errcode = '23505',
      message = 'device_identity_duplicates_require_manual_review';
  end if;
end;
$$;

create unique index if not exists devices_provider_instance_name_unique
  on public.devices (provider, instance_name);

-- The service-only primitive writes the device reservation and its empresa
-- assignment in one database transaction. A failed assignment rolls back the
-- reservation, and a uniqueness conflict cannot be turned into a takeover.
create or replace function public.create_device_with_empresa_assignment_for_service(
  p_user_id uuid,
  p_empresa_id uuid,
  p_assigned_by uuid,
  p_name text,
  p_provider text,
  p_instance_name text,
  p_status public.device_status default 'connecting'
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_device_id uuid;
begin
  if p_user_id is null or p_empresa_id is null or p_assigned_by is null then
    raise exception using errcode = '22023', message = 'device_assignment_arguments_required';
  end if;

  insert into public.devices (
    user_id,
    name,
    provider,
    instance_name,
    status
  ) values (
    p_user_id,
    p_name,
    p_provider,
    p_instance_name,
    p_status
  ) returning id into v_device_id;

  insert into public.device_empresa_assignments (
    device_id,
    empresa_id,
    assigned_by
  ) values (
    v_device_id,
    p_empresa_id,
    p_assigned_by
  );

  return v_device_id;
exception
  when unique_violation then
    raise exception using errcode = '23505', message = 'device_identity_conflict';
end;
$$;

revoke all on function public.create_device_with_empresa_assignment_for_service(uuid, uuid, uuid, text, text, text, public.device_status) from public, anon, authenticated;
grant execute on function public.create_device_with_empresa_assignment_for_service(uuid, uuid, uuid, text, text, text, public.device_status) to service_role;

commit;
