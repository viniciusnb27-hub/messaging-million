-- A patient can create a permanent credential only after EVA has persisted a
-- provider-backed completion receipt. A booked consultation, a browser return,
-- an inbound WhatsApp message, or an uncertain provider result is insufficient.
-- This migration intentionally queues no WhatsApp effect and performs no
-- provider call: delivery remains the separately governed UAZAPI worker.
begin;

create table private.eva_clinic_provider_completion_receipts (
  id uuid primary key default gen_random_uuid(),
  handoff_id uuid not null unique
    references private.eva_patient_whatsapp_clinic_guest_handoffs(id) on delete restrict,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  appointment_request_id uuid not null unique
    references public.eva_clinic_appointment_requests(id) on delete restrict,
  appointment_id uuid not null unique references public.appointments(id) on delete restrict,
  provider_completion_ref text not null,
  receipt_sha256 text not null check (receipt_sha256 ~ '^[0-9a-f]{64}$'),
  completed_at timestamptz not null,
  recorded_at timestamptz not null default now(),
  unique (empresa_id, provider_completion_ref)
);

alter table private.eva_clinic_provider_completion_receipts enable row level security;
revoke all on private.eva_clinic_provider_completion_receipts
  from public, anon, authenticated, service_role;

create table private.eva_patient_first_access_otp_challenges (
  id uuid primary key default gen_random_uuid(),
  handoff_id uuid not null unique
    references private.eva_patient_whatsapp_clinic_guest_handoffs(id) on delete restrict,
  completion_receipt_id uuid not null
    references private.eva_clinic_provider_completion_receipts(id) on delete restrict,
  otp_sha256 text not null check (otp_sha256 ~ '^[0-9a-f]{64}$'),
  status text not null default 'ISSUED'
    check (status in ('ISSUED', 'VERIFIED', 'COMPLETED', 'EXPIRED', 'REVOKED')),
  expires_at timestamptz not null,
  verification_attempts integer not null default 0 check (verification_attempts between 0 and 5),
  verified_at timestamptz,
  completed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((status in ('VERIFIED', 'COMPLETED')) = (verified_at is not null)),
  check ((status = 'COMPLETED') = (completed_at is not null))
);

create index eva_patient_first_access_otp_active_idx
  on private.eva_patient_first_access_otp_challenges (id, expires_at)
  where status = 'ISSUED';

alter table private.eva_patient_first_access_otp_challenges enable row level security;
revoke all on private.eva_patient_first_access_otp_challenges
  from public, anon, authenticated, service_role;

-- Historical profiles can legitimately contain unverified duplicate CNPJ or
-- phone values. Do not make this forward migration fail on that data. Login
-- resolution below is deliberately fail-closed unless exactly one profile
-- owns an alias; first-access binding also refuses an existing alias.

insert into public.eva_command_catalog (
  command_type, domain, record_type, mutation_mode, required_capability,
  risk_class, requires_human_approval, external_effect
) values
  ('clinic.provider.completion.record', 'CLINIC', 'PROVIDER_COMPLETION', 'CUSTOM',
   'system.internal', 'HIGH', false, false),
  ('clinic.patient.first-access.otp.issue', 'CLINIC', 'PATIENT_FIRST_ACCESS_OTP', 'CUSTOM',
   'system.internal', 'HIGH', false, false),
  ('clinic.patient.first-access.password.bind', 'CLINIC', 'PATIENT_FIRST_ACCESS_OTP', 'CUSTOM',
   'system.internal', 'HIGH', false, false)
on conflict (command_type) do update set
  domain = excluded.domain,
  record_type = excluded.record_type,
  mutation_mode = excluded.mutation_mode,
  required_capability = excluded.required_capability,
  risk_class = excluded.risk_class,
  requires_human_approval = excluded.requires_human_approval,
  external_effect = false,
  active = true;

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

  select * into v_handoff from private.eva_patient_whatsapp_clinic_guest_handoffs
   where id = p_handoff_id
     and guest_state = 'FIRST_CONSULTATION_PENDING'
     and expires_at > now()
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
     and a.status = 'completed'
   for update of r, a;
  if not found then
    return jsonb_build_object('outcome', 'NOT_COMPLETED');
  end if;

  select * into v_receipt
    from private.eva_clinic_provider_completion_receipts
   where appointment_request_id = v_request.id and handoff_id = v_handoff.id
   for update;
  if found then
    if v_receipt.provider_completion_ref = btrim(p_provider_completion_ref)
       and v_receipt.receipt_sha256 = p_receipt_sha256 then
      return jsonb_build_object('outcome', 'COMPLETED', 'receiptId', v_receipt.id, 'replayed', true);
    end if;
    raise exception 'clinic_provider_completion_conflict' using errcode = '23505';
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

create or replace function public.eva_patient_first_access_otp_issue(
  p_handoff_id uuid,
  p_otp_sha256 text
) returns jsonb
language plpgsql security definer
set search_path = pg_catalog, public, private, auth
as $$
declare
  v_handoff private.eva_patient_whatsapp_clinic_guest_handoffs;
  v_receipt private.eva_clinic_provider_completion_receipts;
  v_otp private.eva_patient_first_access_otp_challenges;
  v_command_id uuid := gen_random_uuid();
begin
  if auth.role() is distinct from 'service_role' or p_handoff_id is null
    or p_otp_sha256 !~ '^[0-9a-f]{64}$' then
    raise exception 'patient_first_access_otp_issue_denied' using errcode = '42501';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('patient-first-access-otp:' || p_handoff_id::text, 0));
  select * into v_handoff
    from private.eva_patient_whatsapp_clinic_guest_handoffs
   where id = p_handoff_id and guest_state = 'FIRST_CONSULTATION_PENDING' and expires_at > now()
   for update;
  if not found then return jsonb_build_object('outcome', 'UNAVAILABLE'); end if;

  select c.* into v_receipt
    from private.eva_clinic_provider_completion_receipts c
   where c.handoff_id = v_handoff.id
   for share of c;
  if not found then return jsonb_build_object('outcome', 'NOT_COMPLETED'); end if;

  select * into v_otp from private.eva_patient_first_access_otp_challenges
   where handoff_id = v_handoff.id for update;
  if found and v_otp.status = 'ISSUED' and v_otp.expires_at > now() then
    return jsonb_build_object('outcome', 'PENDING_DELIVERY', 'otpId', v_otp.id, 'replayed', true);
  end if;
  if found and v_otp.status in ('VERIFIED', 'COMPLETED') then
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;
  if found then
    update private.eva_patient_first_access_otp_challenges set
      completion_receipt_id = v_receipt.id, otp_sha256 = p_otp_sha256, status = 'ISSUED',
      expires_at = now() + interval '10 minutes', verification_attempts = 0,
      verified_at = null, completed_at = null, updated_at = now()
    where id = v_otp.id returning * into v_otp;
  else
    insert into private.eva_patient_first_access_otp_challenges (
      handoff_id, completion_receipt_id, otp_sha256, expires_at
    ) values (v_handoff.id, v_receipt.id, p_otp_sha256, now() + interval '10 minutes')
    returning * into v_otp;
  end if;
  insert into public.eva_commands (
    id, empresa_id, product_id, command_type, aggregate_type, aggregate_id,
    idempotency_key, payload, status, required_capability, risk_class,
    external_effect, dry_run, reason_code, result
  ) values (
    v_command_id, v_handoff.empresa_id, v_handoff.product_id,
    'clinic.patient.first-access.otp.issue', 'clinic.patient_first_access_otp', v_otp.id,
    'patient-first-access-otp:' || v_otp.id::text, jsonb_build_object('delivery', 'PENDING_EXTERNAL_DISPATCH'),
    'EXECUTED', 'system.internal', 'HIGH', false, false, 'CLINIC_OPERATION',
    jsonb_build_object('delivery', 'PENDING_EXTERNAL_DISPATCH', 'externalEffects', false)
  );
  insert into public.eva_event_ledger (
    empresa_id, product_id, aggregate_type, aggregate_id, event_type, reason_code, payload, causation_id
  ) values (
    v_handoff.empresa_id, v_handoff.product_id, 'clinic.patient_first_access_otp', v_otp.id,
    'clinic.patient.first-access.otp-issued', 'CLINIC_OPERATION',
    jsonb_build_object('delivery', 'PENDING_EXTERNAL_DISPATCH', 'externalEffects', false), v_command_id
  );
  return jsonb_build_object('outcome', 'PENDING_DELIVERY', 'otpId', v_otp.id, 'replayed', false);
end;
$$;

create or replace function public.eva_patient_first_access_otp_verify(
  p_otp_id uuid, p_otp_sha256 text, p_cpf_digits text
) returns jsonb
language plpgsql security definer
set search_path = pg_catalog, public, private, auth
as $$
declare
  v_otp private.eva_patient_first_access_otp_challenges;
  v_handoff private.eva_patient_whatsapp_clinic_guest_handoffs;
  v_cpf text := regexp_replace(coalesce(p_cpf_digits, ''), '[^0-9]', '', 'g');
begin
  if auth.role() is distinct from 'service_role' or p_otp_id is null
    or p_otp_sha256 !~ '^[0-9a-f]{64}$' or not private.eva_clinic_valid_cpf(v_cpf) then
    raise exception 'patient_first_access_otp_verify_denied' using errcode = '42501';
  end if;
  select * into v_otp from private.eva_patient_first_access_otp_challenges
   where id = p_otp_id for update;
  if not found then
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;
  select * into v_handoff from private.eva_patient_whatsapp_clinic_guest_handoffs
   where id = v_otp.handoff_id for update;
  if not found or v_handoff.guest_state <> 'FIRST_CONSULTATION_PENDING' or v_handoff.expires_at <= now() then
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;
  if v_otp.status <> 'ISSUED' or v_otp.expires_at <= now() then
    if v_otp.status = 'ISSUED' then
      update private.eva_patient_first_access_otp_challenges set status = 'EXPIRED', updated_at = now() where id = v_otp.id;
    end if;
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;
  if v_otp.verification_attempts >= 5 then
    update private.eva_patient_first_access_otp_challenges set status = 'REVOKED', updated_at = now() where id = v_otp.id;
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;
  if v_handoff.cpf_sha256 <> encode(sha256(convert_to(v_cpf, 'UTF8')), 'hex')
     or v_otp.otp_sha256 <> p_otp_sha256 then
    update private.eva_patient_first_access_otp_challenges
       set verification_attempts = verification_attempts + 1, updated_at = now()
     where id = v_otp.id;
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;
  update private.eva_patient_first_access_otp_challenges
     set status = 'VERIFIED', verified_at = now(), updated_at = now()
   where id = v_otp.id;
  return jsonb_build_object('outcome', 'VERIFIED', 'otpId', v_otp.id);
end;
$$;

create or replace function public.eva_patient_first_access_otp_bind_account(
  p_otp_id uuid, p_user_id uuid, p_email text, p_cpf_digits text, p_cnpj_digits text default null
) returns jsonb
language plpgsql security definer
set search_path = pg_catalog, public, private, auth
as $$
declare
  v_otp private.eva_patient_first_access_otp_challenges;
  v_handoff private.eva_patient_whatsapp_clinic_guest_handoffs;
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_cpf text := regexp_replace(coalesce(p_cpf_digits, ''), '[^0-9]', '', 'g');
  v_cnpj text := nullif(regexp_replace(coalesce(p_cnpj_digits, ''), '[^0-9]', '', 'g'), '');
  v_phone text;
begin
  if auth.role() is distinct from 'service_role' or p_otp_id is null or p_user_id is null
    or position('@' in v_email) <= 1 or length(v_email) > 320
    or not private.eva_clinic_valid_cpf(v_cpf)
    or (v_cnpj is not null and v_cnpj !~ '^[0-9]{14}$') then
    raise exception 'patient_first_access_account_bind_denied' using errcode = '42501';
  end if;
  select * into v_otp from private.eva_patient_first_access_otp_challenges
   where id = p_otp_id for update;
  if not found then
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;
  select * into v_handoff from private.eva_patient_whatsapp_clinic_guest_handoffs
   where id = v_otp.handoff_id for update;
  if not found or v_otp.status <> 'VERIFIED' or v_handoff.guest_state <> 'FIRST_CONSULTATION_PENDING' or v_handoff.expires_at <= now() or v_otp.expires_at <= now()
    or v_handoff.cpf_sha256 <> encode(sha256(convert_to(v_cpf, 'UTF8')), 'hex') then
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;
  select regexp_replace(coalesce(l.contact_number, ''), '[^0-9]', '', 'g') into v_phone
    from public.crm_leads l
   where l.id = v_handoff.lead_id and l.empresa_id = v_handoff.empresa_id for share;
  if v_phone is null or length(v_phone) not between 10 and 15 then
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;
  if exists (
    select 1 from public.eva_identity_profiles p
     where lower(p.email) = v_email or p.cpf_digits = v_cpf
       or (v_cnpj is not null and p.cnpj_digits = v_cnpj)
       or regexp_replace(coalesce(p.phone, ''), '[^0-9]', '', 'g') = v_phone
  ) then
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;
  insert into public.eva_identity_profiles (
    user_id, email, phone, cpf_digits, cnpj_digits, login_name, eva_role, status, identity_source
  ) values (p_user_id, v_email, v_phone, v_cpf, v_cnpj, v_cpf, 'client', 'active', 'whatsapp_completed_consultation');
  insert into public.eva_client_auth_links (empresa_id, client_id, user_id, status, created_by)
  values (v_handoff.empresa_id, v_handoff.lead_id, p_user_id, 'ACTIVE', p_user_id)
  on conflict (empresa_id, client_id) do nothing;
  if not exists (
    select 1 from public.eva_client_auth_links
     where empresa_id = v_handoff.empresa_id and client_id = v_handoff.lead_id
       and user_id = p_user_id and status = 'ACTIVE'
  ) then
    raise exception 'patient_first_access_account_link_conflict' using errcode = '23505';
  end if;
  update private.eva_patient_first_access_otp_challenges
     set status = 'COMPLETED', completed_at = now(), updated_at = now()
   where id = v_otp.id;
  update private.eva_patient_whatsapp_clinic_guest_handoffs
     set guest_state = 'EXPIRED', updated_at = now()
   where id = v_handoff.id;
  return jsonb_build_object('outcome', 'COMPLETED');
end;
$$;

create or replace function public.eva_auth_login_resolve_identifier(p_identifier text)
returns jsonb language plpgsql security definer
set search_path = pg_catalog, public, private, auth
as $$
declare
  v_identifier text := lower(btrim(coalesce(p_identifier, '')));
  v_digits text := regexp_replace(v_identifier, '[^0-9]', '', 'g');
  v_profile public.eva_identity_profiles;
  v_count integer;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'auth_login_resolve_denied' using errcode = '42501'; end if;
  if position('@' in v_identifier) > 1 then
    select count(*) into v_count from public.eva_identity_profiles where lower(email) = v_identifier;
    select * into v_profile from public.eva_identity_profiles where lower(email) = v_identifier limit 1;
  elsif length(v_digits) between 10 and 15 then
    select count(*) into v_count from public.eva_identity_profiles p
      where p.cpf_digits = v_digits or p.cnpj_digits = v_digits
        or regexp_replace(coalesce(p.phone, ''), '[^0-9]', '', 'g') = v_digits;
    select * into v_profile from public.eva_identity_profiles p
      where p.cpf_digits = v_digits or p.cnpj_digits = v_digits
        or regexp_replace(coalesce(p.phone, ''), '[^0-9]', '', 'g') = v_digits limit 1;
  else return jsonb_build_object('outcome', 'UNAVAILABLE'); end if;
  if v_count <> 1 then return jsonb_build_object('outcome', 'UNAVAILABLE'); end if;
  return jsonb_build_object('outcome', 'AVAILABLE', 'email', v_profile.email, 'status', v_profile.status);
end;
$$;

revoke all on function public.eva_clinic_provider_completion_record(uuid, uuid, text, text, timestamptz)
  from public, anon, authenticated;
grant execute on function public.eva_clinic_provider_completion_record(uuid, uuid, text, text, timestamptz) to service_role;
revoke all on function public.eva_patient_first_access_otp_issue(uuid, text) from public, anon, authenticated;
grant execute on function public.eva_patient_first_access_otp_issue(uuid, text) to service_role;
revoke all on function public.eva_patient_first_access_otp_verify(uuid, text, text) from public, anon, authenticated;
grant execute on function public.eva_patient_first_access_otp_verify(uuid, text, text) to service_role;
revoke all on function public.eva_patient_first_access_otp_bind_account(uuid, uuid, text, text, text)
  from public, anon, authenticated;
grant execute on function public.eva_patient_first_access_otp_bind_account(uuid, uuid, text, text, text) to service_role;
revoke all on function public.eva_auth_login_resolve_identifier(text) from public, anon, authenticated;
grant execute on function public.eva_auth_login_resolve_identifier(text) to service_role;

commit;
