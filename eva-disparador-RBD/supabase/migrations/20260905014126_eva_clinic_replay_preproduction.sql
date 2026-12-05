-- Forward fix: replay must authorize the stored beneficiary and exact intent.
-- No provider effects, quota policy changes or historical migration edits.
begin;

create or replace function public.eva_clinic_appointment_request(
  p_empresa_id uuid,
  p_product_id uuid,
  p_beneficiary_client_id uuid,
  p_specialty text,
  p_date date,
  p_time text,
  p_doctor text default null,
  p_idempotency_key text default null
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid:=auth.uid(); v_responsible uuid; v_id uuid:=gen_random_uuid(); v_logical text; v_key text; v_cmd jsonb; v_row public.eva_clinic_appointment_requests; v_matches integer;
begin
  if v_user is null or not private.eva_can_operate_beneficiary(p_empresa_id,p_product_id,p_beneficiary_client_id,v_user) then
    raise exception 'Beneficiary operation denied' using errcode='42501';
  end if;
  v_responsible:=coalesce(private.eva_current_client_id(p_empresa_id,v_user),p_beneficiary_client_id);
  v_logical:=md5(concat_ws('|',p_empresa_id,p_product_id,p_beneficiary_client_id,p_specialty,p_date,p_time,coalesce(p_doctor,'')));
  v_key:=coalesce(nullif(trim(p_idempotency_key),''),v_logical);

  -- Serialize this tenant's request admission, including both unique keys.
  -- Existing requests are returned only after validating the stored intent.
  perform pg_advisory_xact_lock(hashtextextended('eva_clinic_request:'||p_empresa_id::text,0));
  select count(*) into v_matches from public.eva_clinic_appointment_requests
    where empresa_id=p_empresa_id and (logical_key=v_logical or idempotency_key=v_key);
  if v_matches>1 then
    raise exception 'Appointment request conflict' using errcode='23505';
  end if;
  select * into v_row from public.eva_clinic_appointment_requests
  where empresa_id=p_empresa_id and (logical_key=v_logical or idempotency_key=v_key);
  if found then
    if v_row.product_id is distinct from p_product_id
       or v_row.beneficiary_client_id is distinct from p_beneficiary_client_id
       or v_row.logical_key is distinct from v_logical
       or v_row.requested_specialty is distinct from p_specialty
       or v_row.requested_date is distinct from p_date
       or v_row.requested_time is distinct from p_time
       or coalesce(v_row.requested_doctor,'') is distinct from coalesce(p_doctor,'')
       or not private.eva_can_operate_beneficiary(v_row.empresa_id,v_row.product_id,v_row.beneficiary_client_id,v_user) then
      raise exception 'Appointment request conflict' using errcode='23505';
    end if;
    return jsonb_build_object('request',to_jsonb(v_row),'replayed',true,'externalEffects',false);
  end if;

  v_cmd:=public.eva_command_submit(
    p_empresa_id,'clinic.appointment.request','clinic.appointment_request',v_id,p_product_id,
    jsonb_build_object(
      'id',v_id,'title','Solicitação de consulta','status','AWAITING_PROVIDER_RECHECK','customerId',p_beneficiary_client_id,
      'metadata',jsonb_build_object('specialty',p_specialty,'date',p_date,'time',p_time,'doctor',p_doctor,'providerRecheckRequired',true)
    ),
    'CLINIC_OPERATION',v_key,false
  );

  insert into public.eva_clinic_appointment_requests(
    id,empresa_id,product_id,beneficiary_client_id,responsible_client_id,requested_specialty,requested_date,
    requested_time,requested_doctor,logical_key,status,idempotency_key,created_by
  ) values (
    v_id,p_empresa_id,p_product_id,p_beneficiary_client_id,v_responsible,p_specialty,p_date,p_time,p_doctor,
    v_logical,'AWAITING_PROVIDER_RECHECK',v_key,v_user
  ) returning * into v_row;

  return jsonb_build_object(
    'command',v_cmd->'command','request',to_jsonb(v_row),
    'next','SERVER_PROVIDER_AVAILABILITY_RECHECK','externalEffects',false
  );
end;
$$;

revoke all on function public.eva_clinic_appointment_request(uuid,uuid,uuid,text,date,text,text,text) from public,anon;
grant execute on function public.eva_clinic_appointment_request(uuid,uuid,uuid,text,date,text,text,text) to authenticated;
commit;
