-- A verified WhatsApp handoff is a short-lived bearer bridge into the patient
-- app, never a patient account or clinical entitlement.  This forward-only
-- contract replaces the e-mail-dispatch use of a first-access challenge only
-- after the patient explicitly redeems it with a checksum-valid CPF.
--
-- The pre-sales CRM authority has no canonical CPF for a new lead.  Therefore
-- the CPF below is deliberately recorded as a *self-asserted* identity proof
-- (hash only), not as an Auth credential, provider identity, or payment
-- identity.  Downstream permanent access must perform its own verified proof.
begin;

alter table private.eva_patient_first_access_challenges
  drop constraint if exists eva_patient_first_access_challenges_status_check,
  drop constraint if exists eva_patient_first_access_challenges_check;

alter table private.eva_patient_first_access_challenges
  add constraint eva_patient_first_access_challenges_status_check
    check (status in (
      'ISSUED', 'EMAIL_DISPATCH_CLAIMED', 'COMPLETED', 'EXPIRED', 'REVOKED',
      'CLINIC_HANDOFF_REDEEMED'
    )),
  add constraint eva_patient_first_access_challenges_consumption_check
    check (
      (status in ('COMPLETED', 'CLINIC_HANDOFF_REDEEMED')) = (consumed_at is not null)
    );

create table private.eva_patient_whatsapp_clinic_guest_handoffs (
  id uuid primary key default gen_random_uuid(),
  challenge_id uuid not null unique
    references private.eva_patient_first_access_challenges(id) on delete restrict,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  lead_id uuid not null references public.crm_leads(id) on delete restrict,
  conversation_id uuid not null references public.conversations(id) on delete restrict,
  command_id uuid not null references public.eva_commands(id) on delete restrict,
  cpf_sha256 text not null check (cpf_sha256 ~ '^[0-9a-f]{64}$'),
  identity_evidence text not null default 'CPF_SELF_ASSERTED'
    check (identity_evidence = 'CPF_SELF_ASSERTED'),
  guest_state text not null default 'FIRST_CONSULTATION_PENDING'
    check (guest_state in ('FIRST_CONSULTATION_PENDING', 'REVOKED', 'EXPIRED')),
  redeemed_at timestamptz not null default now(),
  expires_at timestamptz not null,
  revoked_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (
    (guest_state = 'REVOKED') = (revoked_at is not null)
    and expires_at > redeemed_at
  )
);

create index eva_patient_whatsapp_clinic_guest_handoffs_active_idx
  on private.eva_patient_whatsapp_clinic_guest_handoffs (id, expires_at)
  where guest_state = 'FIRST_CONSULTATION_PENDING';

alter table private.eva_patient_whatsapp_clinic_guest_handoffs enable row level security;
revoke all on private.eva_patient_whatsapp_clinic_guest_handoffs
  from public, anon, authenticated, service_role;

insert into public.eva_command_catalog (
  command_type, domain, record_type, mutation_mode, required_capability,
  risk_class, requires_human_approval, external_effect
) values (
  'clinic.patient.whatsapp-handoff.redeem', 'CLINIC', 'PATIENT_GUEST_HANDOFF', 'CUSTOM',
  'system.internal', 'HIGH', false, false
) on conflict (command_type) do update set
  domain = excluded.domain,
  record_type = excluded.record_type,
  mutation_mode = excluded.mutation_mode,
  required_capability = excluded.required_capability,
  risk_class = excluded.risk_class,
  requires_human_approval = excluded.requires_human_approval,
  external_effect = false,
  active = true;

-- This is callable only by the server-side Edge boundary after it verifies the
-- signed WhatsApp challenge.  It consumes a challenge atomically and returns
-- no CRM, clinical, finance, e-mail, or Auth data.
create or replace function public.eva_patient_whatsapp_clinic_handoff_redeem(
  p_challenge_id uuid,
  p_cpf_digits text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private, auth
as $$
declare
  v_challenge private.eva_patient_first_access_challenges;
  v_handoff private.eva_patient_whatsapp_clinic_guest_handoffs;
  v_conversation public.conversations;
  v_config public.eva_clinic_product_config;
  v_cpf_digits text := regexp_replace(coalesce(p_cpf_digits, ''), '[^0-9]', '', 'g');
  v_cpf_sha256 text;
  v_command_id uuid := gen_random_uuid();
begin
  if auth.role() is distinct from 'service_role'
    or p_challenge_id is null
    or not private.eva_clinic_valid_cpf(v_cpf_digits) then
    raise exception 'patient_whatsapp_clinic_handoff_denied' using errcode = '42501';
  end if;

  perform pg_advisory_xact_lock(
    hashtextextended('patient-whatsapp-clinic-handoff:' || p_challenge_id::text, 0)
  );

  select * into v_challenge
    from private.eva_patient_first_access_challenges
   where id = p_challenge_id
   for update;
  if not found
    or v_challenge.status <> 'ISSUED'
    or v_challenge.expires_at <= now() then
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;

  -- Recheck the authority snapshot at redemption time.  A stale, archived,
  -- reassigned, or disabled product conversation never yields a guest session.
  select * into v_conversation
    from public.conversations
   where id = v_challenge.conversation_id
     and empresa_id = v_challenge.empresa_id
     and status = 'active'
     and archived_at is null
   for share;
  if not found
    or not exists (
      select 1 from public.crm_leads l
       where l.id = v_challenge.lead_id
         and l.empresa_id = v_challenge.empresa_id
         and l.conversation_id = v_challenge.conversation_id
    ) then
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;

  select c.* into v_config
    from public.eva_clinic_product_config c
    join public.eva_products p on p.id = c.product_id
      and p.code = 'MOBIMEDICAL'
      and p.status = 'active'
   where c.empresa_id = v_challenge.empresa_id
     and c.product_id = v_challenge.product_id
     and c.provider_key = 'MOBIMEDICAL'
     and c.enabled
   for share;
  if not found then
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;

  v_cpf_sha256 := encode(sha256(convert_to(v_cpf_digits, 'UTF8')), 'hex');
  select * into v_handoff
    from private.eva_patient_whatsapp_clinic_guest_handoffs
   where challenge_id = v_challenge.id
   for update;
  if found then
    -- This branch is defensive for partially applied/manual reconciliation:
    -- an existing handoff can never be rebound to a different CPF.
    if v_handoff.cpf_sha256 is distinct from v_cpf_sha256 then
      raise exception 'patient_whatsapp_clinic_handoff_idempotency_conflict' using errcode = '23505';
    end if;
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;

  insert into public.eva_commands (
    id, empresa_id, product_id, command_type, aggregate_type, aggregate_id,
    idempotency_key, payload, status, required_capability, risk_class,
    external_effect, dry_run, reason_code, result
  ) values (
    v_command_id, v_challenge.empresa_id, v_challenge.product_id,
    'clinic.patient.whatsapp-handoff.redeem', 'clinic.patient_guest_handoff', p_challenge_id,
    'patient-whatsapp-clinic-handoff:' || p_challenge_id::text,
    jsonb_build_object('identityEvidence', 'CPF_SELF_ASSERTED'),
    'EXECUTED', 'system.internal', 'HIGH', false, false, 'CLINIC_OPERATION',
    jsonb_build_object('guestState', 'FIRST_CONSULTATION_PENDING', 'externalEffects', false)
  );

  insert into private.eva_patient_whatsapp_clinic_guest_handoffs (
    challenge_id, empresa_id, product_id, lead_id, conversation_id, command_id,
    cpf_sha256, expires_at
  ) values (
    v_challenge.id, v_challenge.empresa_id, v_challenge.product_id,
    v_challenge.lead_id, v_challenge.conversation_id, v_command_id,
    v_cpf_sha256, now() + interval '2 hours'
  ) returning * into v_handoff;

  -- Marking the prior challenge consumed blocks its legacy e-mail/Auth flow.
  update private.eva_patient_first_access_challenges
     set status = 'CLINIC_HANDOFF_REDEEMED',
         consumed_at = now(),
         updated_at = now()
   where id = v_challenge.id
     and status = 'ISSUED';
  if not found then
    raise exception 'patient_whatsapp_clinic_handoff_consume_conflict' using errcode = '40001';
  end if;

  insert into public.eva_event_ledger (
    empresa_id, product_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, causation_id
  ) values (
    v_handoff.empresa_id, v_handoff.product_id,
    'clinic.patient_guest_handoff', v_handoff.id,
    'clinic.patient.whatsapp-handoff.redeemed', 'CLINIC_OPERATION',
    jsonb_build_object(
      'guestState', v_handoff.guest_state,
      'identityEvidence', v_handoff.identity_evidence,
      'expiresAt', v_handoff.expires_at,
      'externalEffects', false
    ),
    v_command_id
  );

  return jsonb_build_object(
    'outcome', 'REDEEMED',
    'handoffId', v_handoff.id,
    'guestState', v_handoff.guest_state,
    'identityEvidence', v_handoff.identity_evidence,
    'expiresAt', v_handoff.expires_at,
    'externalEffects', false
  );
end;
$$;

-- The Edge boundary uses this only to validate the short-lived signed handoff
-- token.  It intentionally reveals no lead, phone, CPF, provider, financial,
-- appointment, account, or e-mail data.
create or replace function public.eva_patient_whatsapp_clinic_handoff_guest_context(
  p_handoff_id uuid
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private, auth
as $$
declare
  v_handoff private.eva_patient_whatsapp_clinic_guest_handoffs;
begin
  if auth.role() is distinct from 'service_role' or p_handoff_id is null then
    raise exception 'patient_whatsapp_clinic_handoff_context_denied' using errcode = '42501';
  end if;

  select * into v_handoff
    from private.eva_patient_whatsapp_clinic_guest_handoffs
   where id = p_handoff_id
     and guest_state = 'FIRST_CONSULTATION_PENDING'
     and expires_at > now()
   for share;
  if not found then
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;

  return jsonb_build_object(
    'outcome', 'AVAILABLE',
    'handoffId', v_handoff.id,
    'guestState', 'FIRST_CONSULTATION_PENDING',
    'expiresAt', v_handoff.expires_at,
    'externalEffects', false
  );
end;
$$;

revoke all on function public.eva_patient_whatsapp_clinic_handoff_redeem(uuid, text)
  from public, anon, authenticated;
grant execute on function public.eva_patient_whatsapp_clinic_handoff_redeem(uuid, text)
  to service_role;
revoke all on function public.eva_patient_whatsapp_clinic_handoff_guest_context(uuid)
  from public, anon, authenticated;
grant execute on function public.eva_patient_whatsapp_clinic_handoff_guest_context(uuid)
  to service_role;

commit;
