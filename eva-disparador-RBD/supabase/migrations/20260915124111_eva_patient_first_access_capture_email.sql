-- The temporary challenge already proves control of the verified WhatsApp
-- conversation. If the canonical lead has no e-mail yet, accept the e-mail
-- explicitly supplied in the protected portal and let the invite prove its
-- possession. Existing CRM e-mails remain immutable at this boundary.
begin;

create or replace function public.eva_patient_first_access_whatsapp_begin_email_dispatch(
  p_challenge_id uuid,
  p_email text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private, auth
as $$
declare
  v_challenge private.eva_patient_first_access_challenges;
  v_lead public.crm_leads;
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_email_captured boolean := false;
begin
  if auth.role() is distinct from 'service_role'
    or p_challenge_id is null
    or length(v_email) not between 3 and 320
    or position('@' in v_email) <= 1 then
    raise exception 'patient_first_access_email_dispatch_denied' using errcode = '42501';
  end if;

  select * into v_challenge
    from private.eva_patient_first_access_challenges
   where id = p_challenge_id
   for update;
  if not found
    or v_challenge.status <> 'ISSUED'
    or v_challenge.expires_at <= now() then
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;

  select * into v_lead
    from public.crm_leads
   where id = v_challenge.lead_id
     and empresa_id = v_challenge.empresa_id
     and conversation_id = v_challenge.conversation_id
   for update;
  if not found then
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;
  if nullif(lower(btrim(coalesce(v_lead.primary_email, ''))), '') is null then
    update public.crm_leads
       set primary_email = v_email
     where id = v_lead.id;
    v_email_captured := true;
  elsif lower(btrim(v_lead.primary_email)) <> v_email then
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;

  update private.eva_patient_first_access_challenges
     set status = 'EMAIL_DISPATCH_CLAIMED', updated_at = now()
   where id = v_challenge.id;

  insert into public.eva_event_ledger(
    empresa_id, product_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, causation_id
  ) values (
    v_challenge.empresa_id, v_challenge.product_id, 'clinic.patient_first_access',
    v_challenge.id, 'clinic.patient.first-access.email-dispatch-claimed',
    'CLINIC_OPERATION',
    jsonb_build_object('externalEffects', false, 'emailCaptured', v_email_captured),
    v_challenge.command_id
  );

  return jsonb_build_object('outcome', 'READY', 'challengeId', v_challenge.id,
    'empresaId', v_challenge.empresa_id, 'productId', v_challenge.product_id,
    'leadId', v_challenge.lead_id, 'externalEffects', false);
end;
$$;

revoke all on function public.eva_patient_first_access_whatsapp_begin_email_dispatch(uuid, text)
  from public, anon, authenticated;
grant execute on function public.eva_patient_first_access_whatsapp_begin_email_dispatch(uuid, text)
  to service_role;

commit;
