-- CANDIDATE COMPANION FOR DB1.
-- Adds audit + scoped canary activation. Fold into DB1 before materialization.

create table if not exists private.eva_feature_flag_audit (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  flag_key text not null,
  previous_value jsonb,
  new_value jsonb not null,
  reason text not null,
  actor_user_id uuid references auth.users(id),
  actor_role text not null,
  created_at timestamptz not null default now()
);

create or replace function public.eva_admin_set_feature_flag(
  p_empresa_id uuid,
  p_flag_key text,
  p_enabled boolean,
  p_allowed_user_ids uuid[] default null,
  p_allowed_position_keys text[] default null,
  p_allowed_business_unit_ids uuid[] default null,
  p_reason text default null
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_user uuid:=auth.uid();
  v_role text:=coalesce(auth.role(),'');
  v_previous jsonb;
  v_new jsonb;
begin
  if nullif(trim(coalesce(p_reason,'')),'') is null then raise exception 'Motivo obrigatorio' using errcode='22023'; end if;
  if not exists(select 1 from private.eva_feature_flag_defaults where flag_key=p_flag_key) then raise exception 'Feature flag desconhecida' using errcode='22023'; end if;
  if v_role <> 'service_role' and (v_user is null or not private.eva_has_capability(p_empresa_id,v_user,'*')) then
    raise exception 'Sem permissao para feature flags' using errcode='42501';
  end if;

  select to_jsonb(o) into v_previous from private.eva_feature_flag_overrides o where o.empresa_id=p_empresa_id and o.flag_key=p_flag_key;
  v_new:=jsonb_build_object(
    'enabled',p_enabled,
    'config',jsonb_strip_nulls(jsonb_build_object(
      'allowed_user_ids',case when p_allowed_user_ids is null then null else to_jsonb(p_allowed_user_ids) end,
      'allowed_position_keys',case when p_allowed_position_keys is null then null else to_jsonb(p_allowed_position_keys) end,
      'allowed_business_unit_ids',case when p_allowed_business_unit_ids is null then null else to_jsonb(p_allowed_business_unit_ids) end
    ))
  );

  insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled,config,updated_by,updated_at)
  values(p_empresa_id,p_flag_key,p_enabled,coalesce(v_new->'config','{}'::jsonb),v_user,now())
  on conflict(empresa_id,flag_key) do update set enabled=excluded.enabled,config=excluded.config,updated_by=excluded.updated_by,updated_at=now();

  insert into private.eva_feature_flag_audit(empresa_id,flag_key,previous_value,new_value,reason,actor_user_id,actor_role)
  values(p_empresa_id,p_flag_key,v_previous,v_new,trim(p_reason),v_user,v_role);
  return v_new;
end;
$$;

create or replace function public.eva_admin_feature_flag_status(p_empresa_id uuid)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_user uuid:=auth.uid(); v_role text:=coalesce(auth.role(),''); v_rows jsonb;
begin
  if v_role <> 'service_role' and (v_user is null or not private.eva_has_capability(p_empresa_id,v_user,'*')) then raise exception 'Sem permissao para feature flags' using errcode='42501'; end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'flagKey',d.flag_key,'defaultEnabled',d.enabled,'enabled',coalesce(o.enabled,d.enabled),'config',coalesce(o.config,d.config),
    'updatedAt',o.updated_at,'updatedBy',o.updated_by
  ) order by d.flag_key),'[]'::jsonb) into v_rows
  from private.eva_feature_flag_defaults d left join private.eva_feature_flag_overrides o on o.flag_key=d.flag_key and o.empresa_id=p_empresa_id;
  return jsonb_build_object('empresaId',p_empresa_id,'flags',v_rows);
end;
$$;

create or replace function public.eva_my_runtime_context(p_empresa_id uuid)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_user uuid:=auth.uid();
  v_roles text[]; v_positions text[]; v_caps text[]; v_units uuid[]; v_flags jsonb;
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if not exists(select 1 from public.crm_empresa_members m join public.crm_empresas e on e.id=m.empresa_id where m.empresa_id=p_empresa_id and m.user_id=v_user and m.active and e.active) then raise exception 'Operacao nao autorizada' using errcode='42501'; end if;
  select coalesce(array_agg(role::text order by role::text),'{}') into v_roles from public.user_roles where user_id=v_user;
  select coalesce(array_agg(distinct position_key order by position_key),'{}') into v_positions from private.eva_org_positions where empresa_id=p_empresa_id and user_id=v_user and active and active_from<=current_date and (active_until is null or active_until>=current_date);
  v_caps:=private.eva_effective_capabilities(p_empresa_id,v_user);
  select coalesce(array_agg(distinct u.id order by u.id),'{}'::uuid[]) into v_units
  from private.eva_business_units u
  where u.empresa_id=p_empresa_id and u.active and (
    '*'=any(v_caps) or 'franchise.read.all'=any(v_caps) or 'finance.units.read'=any(v_caps)
    or u.franchise_owner_user_id=v_user or u.supervisor_user_id=v_user
    or exists(select 1 from public.commercial_team_members tm where tm.team_id=u.source_commercial_team_id and tm.seller_user_id=v_user and tm.active)
  );

  select coalesce(jsonb_object_agg(d.flag_key,
    case
      when not coalesce(o.enabled,d.enabled) then false
      when o.empresa_id is null then d.enabled
      when jsonb_array_length(coalesce(o.config->'allowed_user_ids','[]'::jsonb))=0
       and jsonb_array_length(coalesce(o.config->'allowed_position_keys','[]'::jsonb))=0
       and jsonb_array_length(coalesce(o.config->'allowed_business_unit_ids','[]'::jsonb))=0 then true
      when (o.config->'allowed_user_ids') ? v_user::text then true
      when exists(select 1 from unnest(v_positions) p where (o.config->'allowed_position_keys') ? p) then true
      when exists(select 1 from unnest(v_units) u where (o.config->'allowed_business_unit_ids') ? u::text) then true
      else false
    end
  ),'{}'::jsonb) into v_flags
  from private.eva_feature_flag_defaults d left join private.eva_feature_flag_overrides o on o.flag_key=d.flag_key and o.empresa_id=p_empresa_id;

  return jsonb_build_object('userId',v_user,'empresaId',p_empresa_id,'roles',v_roles,'positionKeys',v_positions,'capabilities',v_caps,'businessUnitIds',v_units,'primaryBusinessUnitId',case when cardinality(v_units)>0 then v_units[1] else null end,'featureFlags',v_flags);
end;
$$;

revoke all on function public.eva_admin_set_feature_flag(uuid,text,boolean,uuid[],text[],uuid[],text) from public,anon,authenticated;
revoke all on function public.eva_admin_feature_flag_status(uuid) from public,anon,authenticated;
grant execute on function public.eva_admin_set_feature_flag(uuid,text,boolean,uuid[],text[],uuid[],text) to authenticated,service_role;
grant execute on function public.eva_admin_feature_flag_status(uuid) to authenticated,service_role;
