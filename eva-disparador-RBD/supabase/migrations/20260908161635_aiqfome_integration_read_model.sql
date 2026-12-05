begin;

-- Global public-source observations are visible only to the existing active
-- C-Level owner, not every company administrator. No lead/contact/clinical PII.
create function public.eva_aiqfome_integration_snapshot() returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,private
as $$
declare v_actor uuid:=private.eva_resolve_profile_user_id(auth.uid()); v_latest jsonb;
begin
  if v_actor is null or not coalesce(private.eva_profile_is_active(v_actor),false)
    or not coalesce(private.eva_is_c_level_owner(v_actor),false) then
    raise exception 'aiqfome_integration_owner_required' using errcode='42501';
  end if;
  select jsonb_build_object('status',status,'startedAt',started_at,'finishedAt',finished_at,
    'citiesDiscovered',cities_discovered,'storesObserved',stores_observed) into v_latest
    from private.aiqfome_catalog_runs order by started_at desc,id desc limit 1;
  return jsonb_build_object('integrationId','aiqfome','source','AIQFOME_PUBLIC_CATALOG',
    'cities',(select count(*) from private.aiqfome_catalog_cities),
    'stores',(select count(*) from private.aiqfome_catalog_stores),
    'observations',(select count(*) from private.aiqfome_catalog_status_observations),
    'enrichmentVersions',(select count(*) from private.aiqfome_enrichment_versions),
    'openReviews',(select count(*) from private.aiqfome_enrichment_review_queue where state='OPEN'),
    'lastRun',v_latest,'crmWrites',false,'outreach',false,'externalEffects',false,
    'generatedAt',now());
end; $$;
revoke all on function public.eva_aiqfome_integration_snapshot() from public,anon,service_role;
grant execute on function public.eva_aiqfome_integration_snapshot() to authenticated;

create function public.eva_aiqfome_enrichment_history(p_base_key text,p_record_ref text) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,private
as $$
declare v_actor uuid:=private.eva_resolve_profile_user_id(auth.uid()); v_history jsonb;
begin
  if v_actor is null or not coalesce(private.eva_profile_is_active(v_actor),false)
    or not coalesce(private.eva_is_c_level_owner(v_actor),false) then
    raise exception 'aiqfome_integration_owner_required' using errcode='42501';
  end if;
  if char_length(btrim(coalesce(p_base_key,''))) not between 2 and 100
    or char_length(btrim(coalesce(p_record_ref,''))) not between 1 and 320 then
    raise exception 'aiqfome_reference_required' using errcode='22023';
  end if;
  select coalesce(jsonb_agg(row_to_json(x) order by x."observedAt" desc,x.id desc),'[]'::jsonb) into v_history
  from (select v.id,v.observed_at as "observedAt",v.source_hash as "sourceHash",
    v.attributes->>'sourceUrl' as "sourceUrl",v.attributes->>'sourceStatus' as "sourceStatus",
    v.attributes->>'citySourceKey' as "citySourceKey",v.attributes->>'sourceStoreId' as "sourceStoreId"
    from private.aiqfome_base_references r join private.aiqfome_enrichment_versions v on v.base_reference_id=r.id
    where r.base_key=btrim(p_base_key) and r.record_ref=btrim(p_record_ref) and r.status='CONFIRMED'
    order by v.observed_at desc,v.id desc limit 100) x;
  return jsonb_build_object('integrationId','aiqfome','versions',v_history,'limit',100,
    'crmWrites',false,'externalEffects',false);
end; $$;
revoke all on function public.eva_aiqfome_enrichment_history(text,text) from public,anon,service_role;
grant execute on function public.eva_aiqfome_enrichment_history(text,text) to authenticated;
commit;
