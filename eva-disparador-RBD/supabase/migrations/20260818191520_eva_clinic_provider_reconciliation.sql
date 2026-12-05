-- Service-only ClinicProvider reconciliation boundary.
-- UNKNOWN is terminal for automatic retry until explicit reconciliation.
begin;

create or replace function public.eva_clinic_provider_reconcile(
  p_request_id uuid,
  p_status text,
  p_provider_reference text default null,
  p_appointment_id uuid default null,
  p_safe_error text default null
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  r public.eva_clinic_appointment_requests;
  v_event uuid;
begin
  if auth.role()<>'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  if p_status not in ('AWAITING_PROVIDER_RECHECK','AVAILABILITY_CONFIRMED','COMMIT_PENDING','CONFIRMED','REJECTED','UNKNOWN') then
    raise exception 'Invalid clinic reconciliation status' using errcode='22023';
  end if;

  update public.eva_clinic_appointment_requests set
    status=p_status,
    availability_checked_at=case
      when p_status in ('AVAILABILITY_CONFIRMED','COMMIT_PENDING','CONFIRMED','REJECTED') then now()
      else availability_checked_at
    end,
    provider_reference=coalesce(nullif(p_provider_reference,''),provider_reference),
    appointment_id=coalesce(p_appointment_id,appointment_id),
    safe_error=left(p_safe_error,400),
    updated_at=now()
  where id=p_request_id
  returning * into r;

  if not found then raise exception 'Appointment request not found' using errcode='22023'; end if;

  insert into public.eva_event_ledger(
    empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id
  ) values (
    r.empresa_id,r.product_id,'clinic.appointment_request',r.id,
    'clinic.appointment.reconciled','SYSTEM_RECONCILIATION',
    jsonb_build_object(
      'status',r.status,
      'providerReferencePresent',r.provider_reference is not null,
      'appointmentId',r.appointment_id,
      'safeErrorPresent',r.safe_error is not null,
      'blindRetryAllowed',false
    ),null
  ) returning id into v_event;

  return jsonb_build_object('request',to_jsonb(r),'eventId',v_event);
end;
$$;

create or replace function public.eva_clinic_provider_pending_requests(p_limit integer default 25)
returns table(
  request_id uuid,
  empresa_id uuid,
  product_id uuid,
  beneficiary_client_id uuid,
  responsible_client_id uuid,
  specialty text,
  requested_date date,
  requested_time text,
  requested_doctor text,
  provider_key text,
  provider_reference text,
  status text,
  default_agent_id uuid,
  base_url text,
  provider_enabled boolean,
  effect_mode text
)
language sql
security definer
set search_path = pg_catalog, public, private
as $$
  select
    r.id,r.empresa_id,r.product_id,r.beneficiary_client_id,r.responsible_client_id,
    r.requested_specialty,r.requested_date,r.requested_time,r.requested_doctor,
    r.provider_key,r.provider_reference,r.status,
    c.default_agent_id,c.base_url,coalesce(c.enabled,false),coalesce(c.effect_mode,'OFF')
  from public.eva_clinic_appointment_requests r
  left join public.eva_clinic_product_config c
    on c.empresa_id=r.empresa_id and c.product_id=r.product_id and c.provider_key=r.provider_key
  where r.status in ('AWAITING_PROVIDER_RECHECK','AVAILABILITY_CONFIRMED','COMMIT_PENDING')
  order by r.created_at
  limit least(greatest(p_limit,1),100);
$$;

revoke all on function public.eva_clinic_provider_reconcile(uuid,text,text,uuid,text) from public,anon,authenticated;
grant execute on function public.eva_clinic_provider_reconcile(uuid,text,text,uuid,text) to service_role;
revoke all on function public.eva_clinic_provider_pending_requests(integer) from public,anon,authenticated;
grant execute on function public.eva_clinic_provider_pending_requests(integer) to service_role;

commit;
