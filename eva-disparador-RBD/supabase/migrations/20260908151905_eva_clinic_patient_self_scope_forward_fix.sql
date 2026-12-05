-- Forward-only correction: preserve the pre-existing authorized delegate path
-- while retaining exact-link patient self-service.
begin;
create or replace function public.eva_client_health_snapshot(
  p_empresa_id uuid,p_product_id uuid,p_beneficiary_client_id uuid default null
) returns jsonb language plpgsql stable security definer set search_path=pg_catalog,public,private as $$
declare v_user uuid:=private.eva_resolve_profile_user_id(auth.uid()); v_responsible uuid;
  v_beneficiary uuid; v_relationships jsonb; v_entitlements jsonb; v_requests jsonb; v_appointments jsonb;
begin
  if v_user is null or not private.eva_profile_is_active(v_user)
    or not exists(select 1 from public.eva_products p where p.id=p_product_id and p.code='MOBIMEDICAL' and p.status='active') then
    raise exception 'Clinical scope unavailable' using errcode='42501';
  end if;
  v_responsible:=private.eva_current_client_id(p_empresa_id,v_user);
  if private.eva_has_capability(p_empresa_id,'org.manage',v_user) and p_beneficiary_client_id is not null then
    v_beneficiary:=p_beneficiary_client_id;
  else
    v_beneficiary:=coalesce(p_beneficiary_client_id,v_responsible);
    if v_beneficiary is null or not exists(select 1 from public.crm_leads l where l.empresa_id=p_empresa_id and l.id=v_beneficiary)
      or (not private.eva_clinic_exact_self_actor(p_empresa_id,v_beneficiary,v_user)
          and not private.eva_can_operate_beneficiary(p_empresa_id,p_product_id,v_beneficiary,v_user)) then
      raise exception 'Beneficiary access denied' using errcode='42501';
    end if;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id',r.id,'responsible_client_id',r.responsible_client_id,
    'beneficiary_client_id',r.beneficiary_client_id,'relationship_type',r.relationship_type,'status',r.status,
    'valid_from',r.valid_from,'valid_until',r.valid_until) order by r.created_at),'[]'::jsonb) into v_relationships from public.eva_client_relationships r
    where r.empresa_id=p_empresa_id and r.product_id=p_product_id and r.responsible_client_id=coalesce(v_responsible,v_beneficiary) and r.status='ACTIVE';
  select coalesce(jsonb_agg(jsonb_build_object('id',e.id,'entitlement_type',e.entitlement_type,'status',e.status,
    'remaining_uses',e.remaining_uses,'valid_from',e.valid_from,'valid_until',e.valid_until) order by e.valid_until nulls last),'[]'::jsonb)
    into v_entitlements from public.eva_clinic_entitlements e where e.empresa_id=p_empresa_id and e.product_id=p_product_id and e.client_id=v_beneficiary;
  select coalesce(jsonb_agg(jsonb_build_object('id',r.id,'requested_specialty',r.requested_specialty,
    'requested_date',r.requested_date,'requested_time',r.requested_time,'requested_doctor',r.requested_doctor,
    'status',r.status,'appointment_id',r.appointment_id) order by r.created_at desc),'[]'::jsonb)
    into v_requests from (select * from public.eva_clinic_appointment_requests where empresa_id=p_empresa_id and product_id=p_product_id and beneficiary_client_id=v_beneficiary order by created_at desc limit 50) r;
  select coalesce(jsonb_agg(jsonb_build_object('id',a.id,'start_time',a.start_time,'end_time',a.end_time,
    'status',a.status,'specialty_name',a.specialty_name,'clinic_name',a.clinic_name) order by a.start_time desc),'[]'::jsonb)
    into v_appointments from public.appointments a join public.eva_clinic_appointment_requests r on r.appointment_id=a.id where r.empresa_id=p_empresa_id and r.product_id=p_product_id and r.beneficiary_client_id=v_beneficiary;
  return jsonb_build_object('snapshotClass','EVA_CLIENT_HEALTH','empresaId',p_empresa_id,'productId',p_product_id,'responsibleClientId',coalesce(v_responsible,v_beneficiary),'beneficiaryClientId',v_beneficiary,'relationships',v_relationships,'entitlements',v_entitlements,'appointmentRequests',v_requests,'appointments',v_appointments,'clinicalDataBoundary','MINIMUM_OPERATIONAL_ONLY','externalEffects',false,'generatedAt',now());
end;
$$;
revoke all on function public.eva_client_health_snapshot(uuid,uuid,uuid) from public,anon;
grant execute on function public.eva_client_health_snapshot(uuid,uuid,uuid) to authenticated;
commit;
