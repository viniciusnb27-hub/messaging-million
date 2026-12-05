begin;

create or replace function app.handle_new_auth_user()
returns trigger
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  tenant_slug text;
  requested_role text;
  target_tenant public.platform_tenants%rowtype;
  target_role_id uuid;
  target_membership_id uuid;
  target_unit_id uuid;
begin
  insert into public.profiles (
    id,
    full_name,
    display_name,
    status,
    mfa_required
  )
  values (
    new.id,
    coalesce(new.raw_user_meta_data->>'full_name', split_part(new.email, '@', 1)),
    coalesce(new.raw_user_meta_data->>'display_name', new.raw_user_meta_data->>'full_name'),
    'ACTIVE',
    false
  )
  on conflict (id) do update set
    full_name = excluded.full_name,
    display_name = coalesce(excluded.display_name, public.profiles.display_name),
    updated_at = timezone('utc', now());

  tenant_slug := new.raw_user_meta_data->>'tenant_slug';
  requested_role := coalesce(new.raw_user_meta_data->>'requested_role', 'ADMIN');

  if tenant_slug is null then
    return new;
  end if;

  select * into target_tenant
  from public.platform_tenants
  where slug = tenant_slug;

  if target_tenant.id is null then
    raise warning 'Tenant % not found for new user %', tenant_slug, new.id;
    return new;
  end if;

  select id into target_unit_id
  from public.units
  where organization_id = target_tenant.organization_id
    and status = 'ACTIVE'
  order by created_at
  limit 1;

  insert into public.organization_memberships (
    organization_id,
    profile_id,
    default_unit_id,
    status
  )
  values (
    target_tenant.organization_id,
    new.id,
    target_unit_id,
    'ACTIVE'
  )
  on conflict (organization_id, profile_id) do update set
    status = 'ACTIVE',
    default_unit_id = coalesce(public.organization_memberships.default_unit_id, excluded.default_unit_id),
    updated_at = timezone('utc', now())
  returning id into target_membership_id;

  select id into target_role_id
  from public.roles
  where organization_id = target_tenant.organization_id
    and code = requested_role;

  if target_role_id is null then
    select id into target_role_id
    from public.roles
    where organization_id = target_tenant.organization_id
      and code = 'ADMIN';
  end if;

  if target_role_id is not null then
    insert into public.membership_roles (membership_id, role_id)
    values (target_membership_id, target_role_id)
    on conflict do nothing;
  end if;

  return new;
end;
$$;

drop trigger if exists on_auth_user_created_yatta_tenant on auth.users;
create trigger on_auth_user_created_yatta_tenant
after insert or update of raw_user_meta_data on auth.users
for each row execute function app.handle_new_auth_user();

commit;
