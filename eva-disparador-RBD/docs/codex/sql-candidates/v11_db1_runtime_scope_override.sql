-- CANDIDATE COMPANION FOR DB1.
-- DB Sol must fold this final function definition into the real DB1 migration.
create or replace function public.eva_my_runtime_context(p_empresa_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
  v_roles text[];
  v_positions text[];
  v_caps text[];
  v_units uuid[];
  v_flags jsonb;
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if not exists(
    select 1
    from public.crm_empresa_members m
    join public.crm_empresas e on e.id=m.empresa_id
    where m.empresa_id=p_empresa_id and m.user_id=v_user and m.active and e.active
  ) then
    raise exception 'Operacao nao autorizada' using errcode='42501';
  end if;

  select coalesce(array_agg(role::text order by role::text),'{}')
    into v_roles
  from public.user_roles
  where user_id=v_user;

  select coalesce(array_agg(distinct position_key order by position_key),'{}')
    into v_positions
  from private.eva_org_positions
  where empresa_id=p_empresa_id and user_id=v_user and active
    and active_from <= current_date and (active_until is null or active_until >= current_date);

  v_caps := private.eva_effective_capabilities(p_empresa_id,v_user);

  select coalesce(array_agg(distinct u.id order by u.id),'{}'::uuid[])
    into v_units
  from private.eva_business_units u
  where u.empresa_id=p_empresa_id and u.active
    and (
      '*' = any(v_caps)
      or 'franchise.read.all' = any(v_caps)
      or 'finance.units.read' = any(v_caps)
      or u.franchise_owner_user_id=v_user
      or u.supervisor_user_id=v_user
      or exists(
        select 1
        from public.commercial_team_members tm
        where tm.team_id=u.source_commercial_team_id
          and tm.seller_user_id=v_user
          and tm.active
      )
    );

  select coalesce(jsonb_object_agg(d.flag_key,coalesce(o.enabled,d.enabled)),'{}'::jsonb)
    into v_flags
  from private.eva_feature_flag_defaults d
  left join private.eva_feature_flag_overrides o
    on o.flag_key=d.flag_key and o.empresa_id=p_empresa_id;

  return jsonb_build_object(
    'userId',v_user,
    'empresaId',p_empresa_id,
    'roles',v_roles,
    'positionKeys',v_positions,
    'capabilities',v_caps,
    'businessUnitIds',v_units,
    'primaryBusinessUnitId',case when cardinality(v_units)>0 then v_units[1] else null end,
    'featureFlags',v_flags
  );
end;
$$;

revoke all on function public.eva_my_runtime_context(uuid) from public, anon, authenticated;
grant execute on function public.eva_my_runtime_context(uuid) to authenticated;
