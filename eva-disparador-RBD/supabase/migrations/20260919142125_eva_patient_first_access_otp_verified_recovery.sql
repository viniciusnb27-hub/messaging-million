begin;

-- A verified OTP must remain recoverable until its bounded expiry; retries
-- must not consume it a second time or strand an already-created Auth user.
create or replace function public.eva_patient_first_access_otp_context(
  p_handoff_id uuid, p_otp_sha256 text, p_cpf_digits text
) returns jsonb language plpgsql security definer
set search_path = pg_catalog, public, private, auth as $$
declare
  v_otp private.eva_patient_first_access_otp_challenges;
  v_handoff private.eva_patient_whatsapp_clinic_guest_handoffs;
  v_cpf text := regexp_replace(coalesce(p_cpf_digits, ''), '[^0-9]', '', 'g');
  v_email text;
  v_phone text;
begin
  if auth.role() is distinct from 'service_role' or p_handoff_id is null
    or p_otp_sha256 !~ '^[0-9a-f]{64}$' then
    raise exception 'patient_first_access_otp_context_denied' using errcode = '42501';
  end if;
  select * into v_otp from private.eva_patient_first_access_otp_challenges
   where handoff_id = p_handoff_id order by created_at desc limit 1 for update;
  if not found then return jsonb_build_object('outcome', 'UNAVAILABLE'); end if;
  select * into v_handoff from private.eva_patient_whatsapp_clinic_guest_handoffs
   where id = v_otp.handoff_id for share;
  if not found or v_handoff.guest_state <> 'FIRST_CONSULTATION_PENDING'
    or v_handoff.expires_at <= now() or v_otp.expires_at <= now()
    or v_handoff.cpf_sha256 <> encode(sha256(convert_to(v_cpf, 'UTF8')), 'hex')
    or v_otp.otp_sha256 <> p_otp_sha256 then
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;
  if v_otp.status = 'ISSUED' then
    if public.eva_patient_first_access_otp_verify(v_otp.id, p_otp_sha256, v_cpf)->>'outcome' <> 'VERIFIED' then
      return jsonb_build_object('outcome', 'UNAVAILABLE');
    end if;
    select * into v_otp from private.eva_patient_first_access_otp_challenges where id = v_otp.id for update;
  elsif v_otp.status not in ('VERIFIED', 'COMPLETED') then
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;
  select lower(nullif(btrim(l.primary_email), '')),
         regexp_replace(coalesce(l.contact_number, ''), '[^0-9]', '', 'g')
    into v_email, v_phone from public.crm_leads l
   where l.id = v_handoff.lead_id and l.empresa_id = v_handoff.empresa_id;
  if v_email is null then return jsonb_build_object('outcome', 'UNAVAILABLE'); end if;
  return jsonb_build_object(
    'outcome', case when v_otp.status = 'COMPLETED' then 'COMPLETED' else 'VERIFIED' end,
    'otpId', v_otp.id, 'reservedUserId', v_otp.bound_user_id,
    'email', v_email, 'phone', v_phone
  );
end;
$$;

revoke all on function public.eva_patient_first_access_otp_context(uuid, text, text)
  from public, anon, authenticated;
grant execute on function public.eva_patient_first_access_otp_context(uuid, text, text) to service_role;

commit;
