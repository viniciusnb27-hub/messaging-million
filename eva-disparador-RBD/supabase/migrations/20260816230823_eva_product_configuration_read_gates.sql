begin;

do $$
begin
  if to_regclass('private.eva_feature_flag_defaults') is null
     or to_regclass('private.eva_feature_flag_overrides') is null
     or to_regclass('private.eva_user_capability_overrides') is null
     or to_regprocedure('private.eva_has_capability(uuid,uuid,text)') is null then
    raise exception 'eva_product_configuration_prerequisite_missing' using errcode = '55000';
  end if;
end;
$$;

insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values
  ('eva.integrations_center', false, '{"readOnly":true,"externalEffects":false}'::jsonb),
  ('eva.orchestration_center', false, '{"readOnly":true,"externalEffects":false}'::jsonb)
on conflict (flag_key) do nothing;

create table if not exists private.eva_product_configuration_read_audit (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  actor_user_id uuid references auth.users(id) on delete set null,
  surface text not null check (surface in ('integrations', 'orchestra')),
  event_type text not null default 'read' check (event_type = 'read'),
  created_at timestamptz not null default now()
);

create index if not exists eva_product_configuration_read_audit_empresa_created_idx
  on private.eva_product_configuration_read_audit (empresa_id, created_at desc);

alter table private.eva_product_configuration_read_audit enable row level security;
revoke all on table private.eva_product_configuration_read_audit
  from public, anon, authenticated, service_role;

create or replace function public.eva_product_configuration_authorize_read(
  p_empresa_id uuid,
  p_surface text
) returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_capability text;
  v_flag text;
  v_enabled boolean := false;
begin
  if p_surface = 'integrations' then
    v_capability := 'integrations.read';
    v_flag := 'eva.integrations_center';
  elsif p_surface = 'orchestra' then
    v_capability := 'orchestration.read';
    v_flag := 'eva.orchestration_center';
  else
    raise exception 'eva_product_configuration_surface_invalid' using errcode = '22023';
  end if;

  if v_user is null or not exists (
    select 1
      from public.crm_empresa_members membership
      join public.crm_empresas empresa on empresa.id = membership.empresa_id
     where membership.empresa_id = p_empresa_id
       and membership.user_id = v_user
       and membership.active
       and empresa.active
  ) then
    raise exception 'eva_product_configuration_access_denied' using errcode = '42501';
  end if;

  if not exists (
    select 1 from public.user_roles role_assignment
     where role_assignment.user_id = v_user
       and role_assignment.role::text in ('admin', 'c_level')
  ) or not private.eva_has_capability(p_empresa_id, v_user, v_capability) then
    raise exception 'eva_product_configuration_access_denied' using errcode = '42501';
  end if;

  select coalesce(flag_override.enabled, flag_default.enabled, false)
    into v_enabled
    from private.eva_feature_flag_defaults flag_default
    left join private.eva_feature_flag_overrides flag_override
      on flag_override.flag_key = flag_default.flag_key
     and flag_override.empresa_id = p_empresa_id
   where flag_default.flag_key = v_flag;

  if not coalesce(v_enabled, false) then
    raise exception 'eva_product_configuration_disabled' using errcode = '42501';
  end if;

  insert into private.eva_product_configuration_read_audit (
    empresa_id, actor_user_id, surface
  ) values (
    p_empresa_id, v_user, p_surface
  );

  return true;
end;
$$;

revoke all on function public.eva_product_configuration_authorize_read(uuid, text)
  from public, anon, authenticated, service_role;
grant execute on function public.eva_product_configuration_authorize_read(uuid, text)
  to authenticated;

commit;
