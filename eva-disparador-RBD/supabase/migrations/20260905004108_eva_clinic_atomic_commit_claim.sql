-- Forward-only: one durable provider attempt per clinic request.
-- Deploy this boundary before the matching handler. Old commit callers fail closed.
-- UNKNOWN and abandoned COMMIT_PENDING require explicit reconciliation, never lease retry.
begin;

alter table public.eva_clinic_appointment_requests
  add column if not exists commit_attempt_id uuid;

create or replace function public.eva_clinic_provider_reconcile(
  p_request_id uuid, p_status text,
  p_provider_reference text default null,
  p_appointment_id uuid default null,
  p_safe_error text default null
) returns jsonb
language plpgsql security definer
set search_path = pg_catalog, public, private
as $$
declare
  r public.eva_clinic_appointment_requests;
  v_event uuid;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  if p_status is null or p_status not in ('AVAILABILITY_CONFIRMED','REJECTED')
     or p_provider_reference is not null or p_appointment_id is not null then
    raise exception 'Use claim and completion for provider effects' using errcode='22023';
  end if;
  select * into r from public.eva_clinic_appointment_requests
    where id=p_request_id for update;
  if not found then raise exception 'Appointment request not found' using errcode='22023'; end if;
  -- A stale availability response must never overwrite a claimed/terminal result.
  if r.status not in ('AWAITING_PROVIDER_RECHECK','AVAILABILITY_CONFIRMED') then
    return jsonb_build_object('request',to_jsonb(r)-'commit_attempt_id','eventId',null);
  end if;
  update public.eva_clinic_appointment_requests set
    status=p_status, availability_checked_at=now(),
    safe_error=left(p_safe_error,400), updated_at=now()
    where id=r.id returning * into r;
  insert into public.eva_event_ledger(
    empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id
  ) values (
    r.empresa_id,r.product_id,'clinic.appointment_request',r.id,
    'clinic.appointment.reconciled','SYSTEM_RECONCILIATION',
    jsonb_build_object('status',r.status,'blindRetryAllowed',false),null
  ) returning id into v_event;
  return jsonb_build_object('request',to_jsonb(r)-'commit_attempt_id','eventId',v_event);
end;
$$;

create or replace function public.eva_clinic_provider_claim(p_request_id uuid)
returns jsonb
language plpgsql security definer
set search_path = pg_catalog, public, private
as $$
declare
  r public.eva_clinic_appointment_requests;
  v_outcome text;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  select * into r from public.eva_clinic_appointment_requests
    where id=p_request_id for update;
  if not found then raise exception 'Appointment request not found' using errcode='22023'; end if;
  if r.status='AVAILABILITY_CONFIRMED' and r.commit_attempt_id is null then
    update public.eva_clinic_appointment_requests set
      status='COMMIT_PENDING',commit_attempt_id=gen_random_uuid(),updated_at=now()
      where id=r.id returning * into r;
    insert into public.eva_event_ledger(
      empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id
    ) values (
      r.empresa_id,r.product_id,'clinic.appointment_request',r.id,
      'clinic.appointment.reconciled','SYSTEM_RECONCILIATION',
      jsonb_build_object('status',r.status,'claimAcquired',true,'blindRetryAllowed',false),null
    );
    return jsonb_build_object('outcome','CLAIMED','attemptId',r.commit_attempt_id,
      'request',to_jsonb(r)-'commit_attempt_id');
  end if;
  v_outcome := case r.status
    when 'CONFIRMED' then 'CONFIRMED'
    when 'UNKNOWN' then 'UNKNOWN'
    when 'COMMIT_PENDING' then 'IN_PROGRESS'
    else 'NOT_READY' end;
  return jsonb_build_object('outcome',v_outcome,'attemptId',null,
    'request',to_jsonb(r)-'commit_attempt_id');
end;
$$;

create or replace function public.eva_clinic_provider_complete(
  p_request_id uuid, p_attempt_id uuid, p_status text,
  p_provider_reference text default null,
  p_appointment_id uuid default null,
  p_safe_error text default null
) returns jsonb
language plpgsql security definer
set search_path = pg_catalog, public, private
as $$
declare
  r public.eva_clinic_appointment_requests;
  v_event uuid;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  if p_status is null or p_status not in ('CONFIRMED','REJECTED','UNKNOWN') then
    raise exception 'Invalid provider completion status' using errcode='22023';
  end if;
  select * into r from public.eva_clinic_appointment_requests
    where id=p_request_id for update;
  if not found then raise exception 'Appointment request not found' using errcode='22023'; end if;
  if p_attempt_id is null or r.commit_attempt_id is distinct from p_attempt_id then
    raise exception 'Provider attempt does not own request' using errcode='42501';
  end if;
  if r.status in ('CONFIRMED','REJECTED','UNKNOWN') then
    if r.status=p_status
       and r.provider_reference is not distinct from nullif(btrim(p_provider_reference),'')
       and r.appointment_id is not distinct from p_appointment_id then
      return jsonb_build_object('request',to_jsonb(r)-'commit_attempt_id','eventId',null);
    end if;
    raise exception 'Provider completion conflicts with terminal result' using errcode='22023';
  end if;
  if r.status<>'COMMIT_PENDING' then
    raise exception 'Provider request is not claimed' using errcode='22023';
  end if;
  if p_status='CONFIRMED' and
     (nullif(btrim(p_provider_reference),'') is null or p_appointment_id is null) then
    raise exception 'Confirmed provider result requires receipt' using errcode='22023';
  end if;
  update public.eva_clinic_appointment_requests set
    status=p_status,
    provider_reference=nullif(btrim(p_provider_reference),''),
    appointment_id=p_appointment_id,safe_error=left(p_safe_error,400),updated_at=now()
    where id=r.id returning * into r;
  insert into public.eva_event_ledger(
    empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id
  ) values (
    r.empresa_id,r.product_id,'clinic.appointment_request',r.id,
    'clinic.appointment.reconciled','SYSTEM_RECONCILIATION',
    jsonb_build_object('status',r.status,'providerReferencePresent',r.provider_reference is not null,
      'appointmentId',r.appointment_id,'safeErrorPresent',r.safe_error is not null,
      'blindRetryAllowed',false),null
  ) returning id into v_event;
  return jsonb_build_object('request',to_jsonb(r)-'commit_attempt_id','eventId',v_event);
end;
$$;

revoke all on function public.eva_clinic_provider_reconcile(uuid,text,text,uuid,text) from public,anon,authenticated;
revoke all on function public.eva_clinic_provider_claim(uuid) from public,anon,authenticated;
revoke all on function public.eva_clinic_provider_complete(uuid,uuid,text,text,uuid,text) from public,anon,authenticated;
grant execute on function public.eva_clinic_provider_reconcile(uuid,text,text,uuid,text) to service_role;
grant execute on function public.eva_clinic_provider_claim(uuid) to service_role;
grant execute on function public.eva_clinic_provider_complete(uuid,uuid,text,text,uuid,text) to service_role;

commit;
