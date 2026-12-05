-- Signed provider callbacks are an inbound evidence lane only.  They never
-- call a provider, deliver an OTP, or disclose appointment/patient data.
begin;

create table private.eva_clinic_provider_completion_webhook_events (
  id uuid primary key default gen_random_uuid(),
  provider_event_id text not null unique
    check (provider_event_id ~ '^[A-Za-z0-9._:-]{1,128}$'),
  handoff_id uuid not null
    references private.eva_patient_whatsapp_clinic_guest_handoffs(id) on delete restrict,
  appointment_request_id uuid not null
    references public.eva_clinic_appointment_requests(id) on delete restrict,
  provider_reference text not null check (length(provider_reference) between 1 and 255),
  request_sha256 text not null check (request_sha256 ~ '^[0-9a-f]{64}$'),
  completed_at timestamptz not null,
  outcome text not null check (outcome in ('COMPLETED', 'NOT_COMPLETED')),
  completion_receipt_id uuid
    references private.eva_clinic_provider_completion_receipts(id) on delete restrict,
  received_at timestamptz not null default now(),
  check ((outcome = 'COMPLETED') = (completion_receipt_id is not null))
);

alter table private.eva_clinic_provider_completion_webhook_events enable row level security;
revoke all on private.eva_clinic_provider_completion_webhook_events
  from public, anon, authenticated, service_role;

create or replace function public.eva_clinic_provider_completion_webhook_receive(
  p_provider_event_id text,
  p_handoff_id uuid,
  p_appointment_request_id uuid,
  p_provider_reference text,
  p_request_sha256 text,
  p_completed_at timestamptz
) returns jsonb
language plpgsql security definer
set search_path = pg_catalog, public, private, auth
as $$
declare
  v_event private.eva_clinic_provider_completion_webhook_events;
  v_result jsonb;
  v_outcome text;
  v_receipt_id uuid;
begin
  if auth.role() is distinct from 'service_role'
    or nullif(btrim(p_provider_event_id), '') is null
    or btrim(p_provider_event_id) !~ '^[A-Za-z0-9._:-]{1,128}$'
    or p_handoff_id is null or p_appointment_request_id is null
    or nullif(btrim(p_provider_reference), '') is null
    or length(btrim(p_provider_reference)) > 255
    or p_request_sha256 !~ '^[0-9a-f]{64}$'
    or p_completed_at is null or p_completed_at > now() + interval '5 minutes' then
    raise exception 'clinic_provider_completion_webhook_receive_denied' using errcode = '42501';
  end if;

  perform pg_advisory_xact_lock(
    hashtextextended('clinic-provider-completion-webhook:' || btrim(p_provider_event_id), 0)
  );

  select * into v_event
    from private.eva_clinic_provider_completion_webhook_events
   where provider_event_id = btrim(p_provider_event_id)
   for update;
  if found then
    if v_event.handoff_id <> p_handoff_id
      or v_event.appointment_request_id <> p_appointment_request_id
      or v_event.provider_reference <> btrim(p_provider_reference)
      or v_event.request_sha256 <> p_request_sha256
      or v_event.completed_at <> p_completed_at then
      raise exception 'clinic_provider_completion_webhook_event_conflict' using errcode = '23505';
    end if;
    return jsonb_build_object('outcome', v_event.outcome, 'replayed', true);
  end if;

  v_result := public.eva_clinic_provider_completion_record(
    p_handoff_id,
    p_appointment_request_id,
    btrim(p_provider_reference),
    p_request_sha256,
    p_completed_at
  );
  v_outcome := v_result ->> 'outcome';
  if v_outcome not in ('COMPLETED', 'NOT_COMPLETED') then
    raise exception 'clinic_provider_completion_webhook_unavailable' using errcode = 'P0001';
  end if;
  if v_outcome = 'COMPLETED' then
    v_receipt_id := nullif(v_result ->> 'receiptId', '')::uuid;
    if v_receipt_id is null then
      raise exception 'clinic_provider_completion_webhook_unavailable' using errcode = 'P0001';
    end if;
  end if;

  insert into private.eva_clinic_provider_completion_webhook_events (
    provider_event_id, handoff_id, appointment_request_id, provider_reference,
    request_sha256, completed_at, outcome, completion_receipt_id
  ) values (
    btrim(p_provider_event_id), p_handoff_id, p_appointment_request_id, btrim(p_provider_reference),
    p_request_sha256, p_completed_at, v_outcome, v_receipt_id
  );

  return jsonb_build_object('outcome', v_outcome, 'replayed', false);
end;
$$;

revoke all on function public.eva_clinic_provider_completion_webhook_receive(
  text, uuid, uuid, text, text, timestamptz
) from public, anon, authenticated;
grant execute on function public.eva_clinic_provider_completion_webhook_receive(
  text, uuid, uuid, text, text, timestamptz
) to service_role;

commit;
