-- Forward-only commercial closure. Checkout authorization is intentionally
-- narrow: it is a server-side tenant/product gate, not a reason to enable the
-- global external-effects switches that protect the private LLM runtime.
begin;

create or replace function public.eva_finance_accepted_sale_checkout_authorization_context(
  p_empresa_id uuid,
  p_actor_user_id uuid,
  p_contract_id uuid,
  p_installment_id uuid
) returns jsonb
language plpgsql security definer
set search_path = pg_catalog, public, private, auth
as $$
declare
  v_actor uuid;
  v_contract public.eva_finance_contracts;
  v_installment public.eva_finance_installments;
  v_offer public.eva_finance_offers;
  v_product public.eva_products;
begin
  v_actor := private.eva_resolve_profile_user_id(p_actor_user_id);
  if auth.role() is distinct from 'service_role'
    or not private.eva_finance_sale_actor_allowed(p_empresa_id, v_actor, true) then
    raise exception 'sale_checkout_authorization_context_denied' using errcode = '42501';
  end if;

  select * into v_contract
    from public.eva_finance_contracts
   where id = p_contract_id and empresa_id = p_empresa_id
   for share;
  select * into v_installment
    from public.eva_finance_installments
   where id = p_installment_id and empresa_id = p_empresa_id
   for share;
  if not found or v_contract.id is null or v_installment.contract_id is distinct from v_contract.id
    or v_contract.cancelled_at is not null then
    raise exception 'sale_checkout_authorization_context_missing' using errcode = '22023';
  end if;

  select * into v_offer
    from public.eva_finance_offers
   where id = v_contract.offer_id and empresa_id = p_empresa_id
   for share;
  select * into v_product
    from public.eva_products
   where id = v_offer.sale_product_id
   for share;
  if v_offer.id is null or v_product.id is null
    or nullif(btrim(v_product.code), '') is null then
    raise exception 'sale_checkout_authorization_context_missing' using errcode = '22023';
  end if;

  return jsonb_build_object('productCode', v_product.code);
end;
$$;

revoke all on function public.eva_finance_accepted_sale_checkout_authorization_context(uuid, uuid, uuid, uuid)
  from public, anon, authenticated;
grant execute on function public.eva_finance_accepted_sale_checkout_authorization_context(uuid, uuid, uuid, uuid)
  to service_role;

-- The signed completion callback is the provider's durable proof. The old
-- function required appointments.status='completed' before it could persist
-- that proof, creating a circular first-access gate. A valid callback now
-- atomically marks a confirmed appointment completed and writes the receipt;
-- a replay must match the same persisted proof and cannot create a second
-- completion transition, command, receipt, or event.
create or replace function public.eva_clinic_provider_completion_record(
  p_handoff_id uuid,
  p_appointment_request_id uuid,
  p_provider_completion_ref text,
  p_receipt_sha256 text,
  p_completed_at timestamptz
) returns jsonb
language plpgsql security definer
set search_path = pg_catalog, public, private, auth
as $$
declare
  v_request public.eva_clinic_appointment_requests;
  v_handoff private.eva_patient_whatsapp_clinic_guest_handoffs;
  v_receipt private.eva_clinic_provider_completion_receipts;
  v_command_id uuid := gen_random_uuid();
begin
  if auth.role() is distinct from 'service_role'
    or p_handoff_id is null or p_appointment_request_id is null
    or nullif(btrim(p_provider_completion_ref), '') is null
    or length(btrim(p_provider_completion_ref)) > 255
    or p_receipt_sha256 !~ '^[0-9a-f]{64}$'
    or p_completed_at is null or p_completed_at > now() + interval '5 minutes' then
    raise exception 'clinic_provider_completion_record_denied' using errcode = '42501';
  end if;

  select * into v_handoff
    from private.eva_patient_whatsapp_clinic_guest_handoffs
   where id = p_handoff_id
   for share;
  if not found then return jsonb_build_object('outcome', 'NOT_COMPLETED'); end if;

  select r.* into v_request
    from public.eva_clinic_appointment_requests r
    join public.appointments a on a.id = r.appointment_id
   where r.id = p_appointment_request_id
     and r.status = 'CONFIRMED'
     and r.provider_reference is not null
     and r.empresa_id = v_handoff.empresa_id
     and r.product_id = v_handoff.product_id
     and r.beneficiary_client_id = v_handoff.lead_id
     and a.status in ('confirmed', 'completed')
   for update of r, a;
  if not found then return jsonb_build_object('outcome', 'NOT_COMPLETED'); end if;

  select * into v_receipt
    from private.eva_clinic_provider_completion_receipts
   where appointment_request_id = v_request.id and handoff_id = v_handoff.id
   for update;
  if found then
    if v_receipt.provider_completion_ref = btrim(p_provider_completion_ref)
       and v_receipt.receipt_sha256 = p_receipt_sha256
       and v_receipt.completed_at = p_completed_at then
      return jsonb_build_object('outcome', 'COMPLETED', 'receiptId', v_receipt.id, 'replayed', true);
    end if;
    raise exception 'clinic_provider_completion_conflict' using errcode = '23505';
  end if;

  update public.appointments
     set status = 'completed', updated_at = now()
   where id = v_request.appointment_id and status = 'confirmed';
  if not found then
    -- The locked row may already be completed by a compatible local process;
    -- anything else was excluded by the locked read above.
    if not exists (
      select 1 from public.appointments
       where id = v_request.appointment_id and status = 'completed'
    ) then
      raise exception 'clinic_provider_completion_state_conflict' using errcode = '40001';
    end if;
  end if;

  insert into private.eva_clinic_provider_completion_receipts (
    handoff_id, empresa_id, product_id, appointment_request_id, appointment_id,
    provider_completion_ref, receipt_sha256, completed_at
  ) values (
    v_handoff.id, v_request.empresa_id, v_request.product_id, v_request.id, v_request.appointment_id,
    btrim(p_provider_completion_ref), p_receipt_sha256, p_completed_at
  ) returning * into v_receipt;

  insert into public.eva_commands (
    id, empresa_id, product_id, command_type, aggregate_type, aggregate_id,
    idempotency_key, payload, status, required_capability, risk_class,
    external_effect, dry_run, reason_code, result
  ) values (
    v_command_id, v_request.empresa_id, v_request.product_id,
    'clinic.provider.completion.record', 'clinic.appointment_request', v_request.id,
    'clinic-provider-completion:' || v_request.id::text,
    jsonb_build_object('appointmentId', v_request.appointment_id), 'EXECUTED',
    'system.internal', 'HIGH', false, false, 'CLINIC_OPERATION',
    jsonb_build_object('completionReceiptId', v_receipt.id, 'externalEffects', false)
  );
  insert into public.eva_event_ledger (
    empresa_id, product_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, causation_id
  ) values (
    v_request.empresa_id, v_request.product_id, 'clinic.appointment_request', v_request.id,
    'clinic.provider.completion.recorded', 'CLINIC_OPERATION',
    jsonb_build_object('completionReceiptId', v_receipt.id, 'externalEffects', false), v_command_id
  );
  return jsonb_build_object('outcome', 'COMPLETED', 'receiptId', v_receipt.id, 'replayed', false);
end;
$$;

revoke all on function public.eva_clinic_provider_completion_record(uuid, uuid, text, text, timestamptz)
  from public, anon, authenticated;
grant execute on function public.eva_clinic_provider_completion_record(uuid, uuid, text, text, timestamptz)
  to service_role;

commit;
