-- CANDIDATE ONLY. Catalog read models for V11 management screens.

create or replace function public.eva_business_units_summary(p_empresa_id uuid)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_user uuid:=auth.uid(); v_rows jsonb;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id,v_user,'finance.units.read') then raise exception 'Sem acesso unidades' using errcode='42501'; end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id',u.id,'code',u.code,'name',u.name,'unitType',u.unit_type,'consolidationMode',u.consolidation_mode,
    'ownershipPercent',u.ownership_percent,'externalShareBps',u.external_share_bps,'supervisorUserId',u.supervisor_user_id,
    'franchiseOwnerUserId',u.franchise_owner_user_id,'sourceCommercialTeamId',u.source_commercial_team_id,'active',u.active
  ) order by u.name),'[]'::jsonb) into v_rows from private.eva_business_units u where u.empresa_id=p_empresa_id and u.active;
  return jsonb_build_object('units',v_rows);
end;
$$;

create or replace function public.eva_finance_centers_summary(p_empresa_id uuid)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_user uuid:=auth.uid(); v_rows jsonb;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id,v_user,'finance.centers.read') then raise exception 'Sem acesso centros' using errcode='42501'; end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id',c.id,'kind',c.center_kind,'code',c.code,'name',c.name,'parentCenterId',c.parent_center_id,
    'businessUnitId',c.business_unit_id,'active',c.active
  ) order by c.center_kind,c.code),'[]'::jsonb) into v_rows from private.eva_finance_centers c where c.empresa_id=p_empresa_id and c.active;
  return jsonb_build_object('centers',v_rows);
end;
$$;

create or replace function public.eva_franchise_management_summary(p_empresa_id uuid)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_user uuid:=auth.uid(); v_rows jsonb;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id,v_user,'franchise.read.all') then raise exception 'Sem acesso franquias' using errcode='42501'; end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id',u.id,'code',u.code,'name',u.name,'unitType',u.unit_type,'consolidationMode',u.consolidation_mode,
    'externalShareBps',u.external_share_bps,'supervisorUserId',u.supervisor_user_id,'franchiseOwnerUserId',u.franchise_owner_user_id,
    'customerCount',(select count(*) from private.eva_franchise_customer_assignments a where a.business_unit_id=u.id and a.active),
    'shareAccruedCents',(select coalesce(sum(s.share_cents),0) from private.eva_franchise_share_entries s where s.business_unit_id=u.id),
    'sharePaidCents',(select coalesce(sum(s.share_cents),0) from private.eva_franchise_share_entries s where s.business_unit_id=u.id and s.status='paid')
  ) order by u.name),'[]'::jsonb) into v_rows
  from private.eva_business_units u
  where u.empresa_id=p_empresa_id and u.active and u.unit_type in ('franchise_external','franchise_like');
  return jsonb_build_object('franchises',v_rows);
end;
$$;

revoke all on function public.eva_business_units_summary(uuid) from public,anon,authenticated;
revoke all on function public.eva_finance_centers_summary(uuid) from public,anon,authenticated;
revoke all on function public.eva_franchise_management_summary(uuid) from public,anon,authenticated;
grant execute on function public.eva_business_units_summary(uuid) to authenticated;
grant execute on function public.eva_finance_centers_summary(uuid) to authenticated;
grant execute on function public.eva_franchise_management_summary(uuid) to authenticated;
