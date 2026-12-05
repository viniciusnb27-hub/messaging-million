-- Forward-only SINGLE EVA context access. Company IDs remain mandatory tenant
-- and product boundaries; only the audited singleton owner receives cross-unit
-- context discovery. This does not enable any external effect.
begin;

create or replace function private.eva_is_active_single_owner(
  p_user_id uuid default auth.uid()
)
returns boolean
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user_id uuid := private.eva_resolve_profile_user_id(p_user_id);
begin
  return v_user_id is not null
    and private.eva_profile_is_active(v_user_id)
    and private.eva_is_c_level_owner(v_user_id);
end;
$$;

create or replace function private.eva_can_access_single_eva_context(
  p_empresa_id uuid,
  p_user_id uuid default auth.uid()
)
returns boolean
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user_id uuid := private.eva_resolve_profile_user_id(p_user_id);
begin
  if v_user_id is null
    or not private.eva_profile_is_active(v_user_id)
    or not exists (
    select 1 from public.crm_empresas empresa
    where empresa.id = p_empresa_id and empresa.active
  ) then
    return false;
  end if;

  return private.eva_is_active_single_owner(v_user_id)
    or private.eva_is_member(p_empresa_id, v_user_id);
end;
$$;

-- Preserve the established administrator and member behavior for every
-- existing caller. The singleton owner is additive and can read active units
-- only; inactive units remain unavailable to that owner.
create or replace function private.crm_has_empresa_access(p_empresa_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user_id uuid := private.eva_resolve_profile_user_id(auth.uid());
begin
  return v_user_id is not null
    and private.eva_profile_is_active(v_user_id)
    and (
      private.has_role(v_user_id, 'admin'::public.app_role)
      or exists (
        select 1 from public.crm_empresa_members membership
        where membership.empresa_id = p_empresa_id
          and membership.user_id = v_user_id
          and membership.active
      )
      or (
        private.eva_is_active_single_owner(v_user_id)
        and exists (
          select 1 from public.crm_empresas empresa
          where empresa.id = p_empresa_id and empresa.active
        )
      )
    );
end;
$$;

-- Keep membership semantics unchanged. The owner exception lives only at the
-- capability boundary and is still constrained to an active company ID.
create or replace function private.eva_has_capability(
  p_empresa_id uuid,
  p_capability text,
  p_user_id uuid default auth.uid()
)
returns boolean
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_owner_user_id uuid := private.eva_resolve_profile_user_id(p_user_id);
begin
  return auth.role() = 'service_role'
    or (
      -- Preserve the canonical member capability contract exactly: its callers
      -- may carry an Auth subject without a profile fixture/mapping.  Profile
      -- normalization is exclusively the audited owner exception below.
      (
        private.eva_is_member(p_empresa_id, p_user_id)
        and (
          '*' = any(private.eva_effective_capabilities(p_empresa_id, p_user_id))
          or p_capability = any(private.eva_effective_capabilities(p_empresa_id, p_user_id))
          or exists (
            select 1
            from public.eva_academy_certifications certification
            where certification.empresa_id = p_empresa_id
              and certification.user_id = p_user_id
              and certification.status = 'ACTIVE'
              and certification.grants_capability = p_capability
              and (certification.expires_at is null or certification.expires_at >= now())
          )
        )
      )
      or (
        v_owner_user_id is not null
        and (
          private.eva_is_active_single_owner(v_owner_user_id)
          and exists (
            select 1 from public.crm_empresas empresa
            where empresa.id = p_empresa_id and empresa.active
          )
        )
      )
    );
end;
$$;

create or replace function public.eva_list_available_empresas()
returns table (id uuid, name text, slug text, role text)
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user_id uuid := private.eva_resolve_profile_user_id(auth.uid());
begin
  if v_user_id is null or not private.eva_profile_is_active(v_user_id) then
    raise exception 'authenticated_active_profile_required' using errcode = '42501';
  end if;

  if private.eva_is_active_single_owner(v_user_id) then
    return query
      select empresa.id, empresa.name, empresa.slug, 'c_level_owner'::text
      from public.crm_empresas empresa
      where empresa.active
        and empresa.slug not in ('yatta-comercial', 'yatta-tecnologia-holding-44398548000107')
      order by lower(empresa.name), empresa.id;
    return;
  end if;

  return query
    select empresa.id, empresa.name, empresa.slug, membership.role::text
    from public.crm_empresa_members membership
    join public.crm_empresas empresa on empresa.id = membership.empresa_id
    where membership.user_id = v_user_id
      and membership.active
      and empresa.active
      and empresa.slug not in ('yatta-comercial', 'yatta-tecnologia-holding-44398548000107')
    order by lower(empresa.name), empresa.id;
end;
$$;

revoke all on function private.eva_is_active_single_owner(uuid) from public, anon, authenticated;
revoke all on function private.eva_can_access_single_eva_context(uuid, uuid) from public, anon, authenticated;
revoke all on function private.crm_has_empresa_access(uuid) from public, anon;
grant execute on function private.crm_has_empresa_access(uuid) to authenticated, service_role;
revoke all on function private.eva_has_capability(uuid, text, uuid) from public, anon;
grant execute on function private.eva_has_capability(uuid, text, uuid) to authenticated;
revoke all on function public.eva_list_available_empresas() from public, anon;
grant execute on function public.eva_list_available_empresas() to authenticated;

-- This is the central UI runtime entrypoint.  It still requires a concrete,
-- active company and leaves capability/unit evaluation untouched; the context
-- predicate merely makes the audited owner usable across active companies.
create or replace function public.eva_my_runtime_context(p_empresa_id uuid)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_user uuid:=auth.uid();
  v_roles text[]; v_positions text[]; v_caps text[]; v_units uuid[]; v_flags jsonb;
  v_owner_c_level boolean;
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if not private.eva_can_access_single_eva_context(p_empresa_id, v_user) then raise exception 'Operacao nao autorizada' using errcode='42501'; end if;
  select coalesce(array_agg(role::text order by role::text),'{}') into v_roles from public.user_roles where user_id=v_user;
  select coalesce(array_agg(distinct position_key order by position_key),'{}') into v_positions from private.eva_org_positions where empresa_id=p_empresa_id and user_id=v_user and active and active_from<=current_date and (active_until is null or active_until>=current_date);
  v_owner_c_level:=private.eva_is_c_level_owner(v_user);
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

  return jsonb_build_object('userId',v_user,'empresaId',p_empresa_id,'roles',v_roles,'positionKeys',v_positions,'capabilities',v_caps,'businessUnitIds',v_units,'primaryBusinessUnitId',case when cardinality(v_units)>0 then v_units[1] else null end,'featureFlags',v_flags,'ownerCLevel',v_owner_c_level);
end;
$$;

revoke all on function public.eva_my_runtime_context(uuid) from public, anon, authenticated;
grant execute on function public.eva_my_runtime_context(uuid) to authenticated;

-- The outbound reservation path keeps every destination, suppression, claim,
-- authorization and external-effects gate.  Only the campaign owner's active
-- context test is routed through the audited singleton-owner predicate.
create or replace function private.eva_campaign_dispatch_ready(p_campaign_kind text, p_campaign_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare v_empresa_id uuid; v_owner_id uuid; v_status text; v_effect text;
begin
  if p_campaign_kind = 'whatsapp' then
    select empresa_id, user_id, status::text into v_empresa_id, v_owner_id, v_status from public.blast_campaigns where id = p_campaign_id;
    v_effect := 'whatsapp';
  elsif p_campaign_kind = 'email' then
    select empresa_id, user_id, status::text into v_empresa_id, v_owner_id, v_status from public.email_campaigns where id = p_campaign_id;
    v_effect := 'email';
  else return jsonb_build_object('allowed', false, 'reason', 'invalid_campaign_kind'); end if;
  if v_empresa_id is null then return jsonb_build_object('allowed', false, 'reason', 'campaign_missing'); end if;
  if v_status is distinct from 'running' then return jsonb_build_object('allowed', false, 'reason', 'campaign_not_running'); end if;
  if private.eva_external_effect_allowed_internal(v_effect, v_empresa_id) is not true then
    return jsonb_build_object('allowed', false, 'reason', 'external_effect_disabled');
  end if;
  if not private.eva_can_access_single_eva_context(v_empresa_id, v_owner_id) then
    return jsonb_build_object('allowed', false, 'reason', 'owner_membership_inactive');
  end if;
  return jsonb_build_object('allowed', true);
end;
$$;

revoke all on function private.eva_campaign_dispatch_ready(text, uuid) from public, anon, authenticated, service_role;

commit;
