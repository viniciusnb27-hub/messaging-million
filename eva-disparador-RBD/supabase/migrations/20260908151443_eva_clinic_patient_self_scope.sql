-- Narrow authenticated patient scope. This is additive to staff access and
-- never treats a relationship record as authority for a different patient.
begin;

create or replace function private.eva_clinic_exact_self_actor(
  p_empresa_id uuid,p_beneficiary_client_id uuid,p_actor_user_id uuid
) returns boolean language sql stable security definer
set search_path=pg_catalog,public,private as $$
  select p_actor_user_id is not null
    and private.eva_profile_is_active(p_actor_user_id)
    and exists(select 1 from public.crm_empresas where id=p_empresa_id and active)
    and exists(
      select 1 from public.eva_client_auth_links l
      where l.empresa_id=p_empresa_id and l.client_id=p_beneficiary_client_id
        and l.user_id=p_actor_user_id and l.status='ACTIVE'
    );
$$;
revoke all on function private.eva_clinic_exact_self_actor(uuid,uuid,uuid)
  from public,anon,authenticated,service_role;

create or replace function public.eva_clinic_patient_self_context()
returns jsonb language plpgsql stable security definer
set search_path=pg_catalog,public,private,auth as $$
declare v_actor uuid:=private.eva_resolve_profile_user_id(auth.uid());
begin
  if v_actor is null or not private.eva_profile_is_active(v_actor) then
    raise exception 'Clinical access denied' using errcode='42501';
  end if;
  return jsonb_build_object('contexts',coalesce((
    select jsonb_agg(jsonb_build_object(
      'empresaId',l.empresa_id,'productId',c.product_id,'beneficiaryClientId',l.client_id
    ) order by l.empresa_id,c.product_id,l.client_id)
    from public.eva_client_auth_links l
    join public.crm_empresas org on org.id=l.empresa_id and org.active
    join public.eva_clinic_product_config c on c.empresa_id=l.empresa_id
      and c.provider_key='MOBIMEDICAL'
    join public.eva_products p on p.id=c.product_id and p.code='MOBIMEDICAL' and p.status='active'
    where l.user_id=v_actor and l.status='ACTIVE'
  ),'[]'::jsonb),'externalEffects',false);
end;
$$;
revoke all on function public.eva_clinic_patient_self_context() from public,anon;
grant execute on function public.eva_clinic_patient_self_context() to authenticated;

create or replace function private.eva_clinic_emergency_actor_allowed(
  p_empresa_id uuid,p_product_id uuid,p_beneficiary_client_id uuid,p_actor_user_id uuid
) returns boolean language sql stable security definer
set search_path=pg_catalog,public,private as $$
  select p_actor_user_id is not null
    and private.eva_profile_is_active(p_actor_user_id)
    and exists(select 1 from public.crm_leads l where l.empresa_id=p_empresa_id and l.id=p_beneficiary_client_id)
    and exists(select 1 from public.crm_empresas where id=p_empresa_id and active)
    and exists(select 1 from public.eva_products p where p.id=p_product_id and p.code='MOBIMEDICAL' and p.status='active')
    and (
      private.eva_has_capability(p_empresa_id,'org.manage',p_actor_user_id)
      or private.eva_clinic_exact_self_actor(p_empresa_id,p_beneficiary_client_id,p_actor_user_id)
      or (
        private.eva_can_access_single_eva_context(p_empresa_id,p_actor_user_id)
        and private.eva_client_relationship_active(p_empresa_id,p_product_id,
          private.eva_current_client_id(p_empresa_id,p_actor_user_id),p_beneficiary_client_id)
      )
    );
$$;

create or replace function public.eva_client_health_snapshot(
  p_empresa_id uuid,p_product_id uuid,p_beneficiary_client_id uuid default null
) returns jsonb language plpgsql stable security definer
set search_path=pg_catalog,public,private as $$
declare v_user uuid:=private.eva_resolve_profile_user_id(auth.uid()); v_responsible uuid;
  v_beneficiary uuid; v_relationships jsonb; v_entitlements jsonb; v_requests jsonb; v_appointments jsonb;
begin
  if v_user is null or not private.eva_profile_is_active(v_user) then raise exception 'Authentication required' using errcode='42501'; end if;
  v_responsible:=private.eva_current_client_id(p_empresa_id,v_user);
  if private.eva_has_capability(p_empresa_id,'org.manage',v_user) and p_beneficiary_client_id is not null then
    v_beneficiary:=p_beneficiary_client_id;
  else
    v_beneficiary:=coalesce(p_beneficiary_client_id,v_responsible);
    if v_beneficiary is null or not private.eva_clinic_exact_self_actor(p_empresa_id,v_beneficiary,v_user) then
      raise exception 'Beneficiary access denied' using errcode='42501';
    end if;
  end if;
  select coalesce(jsonb_agg(to_jsonb(r) order by r.created_at),'[]'::jsonb) into v_relationships from public.eva_client_relationships r
    where r.empresa_id=p_empresa_id and r.product_id=p_product_id and r.responsible_client_id=v_beneficiary and r.beneficiary_client_id=v_beneficiary and r.status='ACTIVE';
  select coalesce(jsonb_agg(to_jsonb(e) order by e.valid_until nulls last),'[]'::jsonb) into v_entitlements from public.eva_clinic_entitlements e
    where e.empresa_id=p_empresa_id and e.product_id=p_product_id and e.client_id=v_beneficiary;
  select coalesce(jsonb_agg(to_jsonb(r) order by r.created_at desc),'[]'::jsonb) into v_requests from
    (select * from public.eva_clinic_appointment_requests where empresa_id=p_empresa_id and product_id=p_product_id and beneficiary_client_id=v_beneficiary order by created_at desc limit 50) r;
  select coalesce(jsonb_agg(to_jsonb(a) order by a.start_time desc),'[]'::jsonb) into v_appointments from public.appointments a
    join public.eva_clinic_appointment_requests r on r.appointment_id=a.id
    where r.empresa_id=p_empresa_id and r.product_id=p_product_id and r.beneficiary_client_id=v_beneficiary;
  return jsonb_build_object('snapshotClass','EVA_CLIENT_HEALTH','empresaId',p_empresa_id,'productId',p_product_id,
    'responsibleClientId',case when private.eva_clinic_exact_self_actor(p_empresa_id,v_beneficiary,v_user) then v_beneficiary else v_responsible end,
    'beneficiaryClientId',v_beneficiary,'relationships',v_relationships,'entitlements',v_entitlements,
    'appointmentRequests',v_requests,'appointments',v_appointments,'clinicalDataBoundary','MINIMUM_OPERATIONAL_ONLY','externalEffects',false,'generatedAt',now());
end;
$$;

create or replace function public.eva_clinic_appointment_request(
  p_empresa_id uuid,p_product_id uuid,p_beneficiary_client_id uuid,p_specialty text,p_date date,p_time text,
  p_doctor text default null,p_idempotency_key text default null
) returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare v_user uuid:=private.eva_resolve_profile_user_id(auth.uid()); v_id uuid:=gen_random_uuid(); v_key text; v_logical text;
  v_cmd uuid:=gen_random_uuid(); v_row public.eva_clinic_appointment_requests; v_matches integer;
  v_self boolean; v_responsible uuid;
begin
  if v_user is null or not coalesce(private.eva_profile_is_active(v_user),false)
    or not exists(select 1 from public.crm_empresas where id=p_empresa_id and active)
    or not exists(select 1 from public.eva_products where id=p_product_id and code='MOBIMEDICAL' and status='active') then
    raise exception 'Beneficiary operation denied' using errcode='42501';
  end if;
  v_self:=coalesce(private.eva_clinic_exact_self_actor(p_empresa_id,p_beneficiary_client_id,v_user),false);
  -- Native self-service is exact ownership only. Delegates retain the original
  -- relationship, entitlement and command-capability gates.
  if not v_self then
    if not coalesce(private.eva_can_operate_beneficiary(p_empresa_id,p_product_id,p_beneficiary_client_id,v_user),false) then
      raise exception 'Beneficiary operation denied' using errcode='42501';
    end if;
    if not coalesce(private.eva_has_capability(p_empresa_id,'org.read',v_user),false) then
      raise exception 'Missing EVA capability: org.read' using errcode='42501';
    end if;
  end if;
  v_responsible:=case when v_self then p_beneficiary_client_id else coalesce(private.eva_current_client_id(p_empresa_id,v_user),p_beneficiary_client_id) end;
  if nullif(btrim(p_specialty),'') is null or p_date is null or nullif(btrim(p_time),'') is null then raise exception 'Appointment input invalid' using errcode='22023'; end if;
  v_logical:=md5(concat_ws('|',p_empresa_id,p_product_id,p_beneficiary_client_id,p_specialty,p_date,p_time,coalesce(p_doctor,'')));
  v_key:=coalesce(nullif(trim(p_idempotency_key),''),v_logical);
  perform pg_advisory_xact_lock(hashtextextended('eva_clinic_request:'||p_empresa_id::text,0));
  select count(*) into v_matches from public.eva_clinic_appointment_requests where empresa_id=p_empresa_id and (logical_key=v_logical or idempotency_key=v_key);
  if v_matches>1 then raise exception 'Appointment request conflict' using errcode='23505'; end if;
  select * into v_row from public.eva_clinic_appointment_requests where empresa_id=p_empresa_id and (logical_key=v_logical or idempotency_key=v_key);
  if found then
    if v_row.product_id is distinct from p_product_id or v_row.beneficiary_client_id is distinct from p_beneficiary_client_id
      or v_row.logical_key is distinct from v_logical or v_row.created_by is distinct from v_user then raise exception 'Appointment request conflict' using errcode='23505'; end if;
    return jsonb_build_object('request',to_jsonb(v_row),'replayed',true,'externalEffects',false);
  end if;
  insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,dry_run,reason_code,result,actor_user_id,approved_by,approved_at)
  values(v_cmd,p_empresa_id,p_product_id,'clinic.appointment.request','clinic.appointment_request',v_id,v_key,
    jsonb_build_object('customerId',p_beneficiary_client_id,'specialty',p_specialty,'date',p_date,'time',p_time,'doctor',p_doctor),
    'EXECUTED',case when v_self then 'self' else 'org.read' end,'HIGH',false,false,'CLINIC_OPERATION',jsonb_build_object('requestId',v_id,'externalEffects',false),v_user,v_user,now());
  insert into public.eva_clinic_appointment_requests(id,empresa_id,product_id,beneficiary_client_id,responsible_client_id,requested_specialty,requested_date,requested_time,requested_doctor,logical_key,status,idempotency_key,created_by)
  values(v_id,p_empresa_id,p_product_id,p_beneficiary_client_id,v_responsible,p_specialty,p_date,p_time,p_doctor,v_logical,'AWAITING_PROVIDER_RECHECK',v_key,v_user) returning * into v_row;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
  values(p_empresa_id,p_product_id,'clinic.appointment_request',v_id,'clinic.appointment.requested','CLINIC_OPERATION',jsonb_build_object('providerRecheckRequired',true,'externalEffects',false),v_cmd,v_user);
  return jsonb_build_object('commandId',v_cmd,'request',to_jsonb(v_row),'next','SERVER_PROVIDER_AVAILABILITY_RECHECK','externalEffects',false);
end;
$$;

update public.eva_command_catalog set required_capability='org.read',active=true
where command_type='clinic.appointment.request';
revoke all on function public.eva_clinic_patient_self_context() from public,anon;
grant execute on function public.eva_clinic_patient_self_context() to authenticated;
revoke all on function public.eva_client_health_snapshot(uuid,uuid,uuid) from public,anon;
grant execute on function public.eva_client_health_snapshot(uuid,uuid,uuid) to authenticated;
revoke all on function public.eva_clinic_appointment_request(uuid,uuid,uuid,text,date,text,text,text) from public,anon;
grant execute on function public.eva_clinic_appointment_request(uuid,uuid,uuid,text,date,text,text,text) to authenticated;
commit;
