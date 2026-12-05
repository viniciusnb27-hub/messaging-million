-- Forward-only guard for the signed provider callback.  A mismatched provider
-- reference is not durable evidence: it must create neither a completion
-- receipt nor an event-id replay lock, so a corrected callback can retry.
begin;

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
  v_request_provider_reference text;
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

  -- Lock the current appointment-request reference before inspecting the
  -- replay table. A mismatch returns without calling the receipt writer or
  -- inserting the provider event, allowing an exact corrected retry.
  select r.provider_reference into v_request_provider_reference
    from public.eva_clinic_appointment_requests r
   where r.id = p_appointment_request_id
   for share;
  if not found or v_request_provider_reference is null
    or v_request_provider_reference <> btrim(p_provider_reference) then
    return jsonb_build_object('outcome', 'NOT_COMPLETED', 'replayed', false);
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
