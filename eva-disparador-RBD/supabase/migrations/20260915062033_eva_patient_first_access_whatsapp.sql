-- A WhatsApp inbound message proves control of that WhatsApp conversation only.
-- It never creates a provider patient, financial entitlement, or clinical access.
-- The signed URL returned from this service-only claim is merely a short-lived
-- bridge to the EVA first-access screen, where e-mail possession is verified.
begin;

create table private.eva_patient_first_access_challenges (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  lead_id uuid not null references public.crm_leads(id) on delete restrict,
  conversation_id uuid not null references public.conversations(id) on delete restrict,
  inbound_message_id uuid not null references public.messages(id) on delete restrict,
  agent_id uuid not null references public.agents(id) on delete restrict,
  device_id uuid not null references public.devices(id) on delete restrict,
  command_id uuid not null references public.eva_commands(id) on delete restrict,
  status text not null default 'ISSUED' check (status in ('ISSUED','EMAIL_DISPATCH_CLAIMED','COMPLETED','EXPIRED','REVOKED')),
  expires_at timestamptz not null,
  consumed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((status = 'COMPLETED') = (consumed_at is not null)),
  unique (empresa_id, inbound_message_id)
);

create index eva_patient_first_access_challenges_active_idx
  on private.eva_patient_first_access_challenges (id, expires_at)
  where status = 'ISSUED';

alter table private.eva_patient_first_access_challenges enable row level security;
revoke all on private.eva_patient_first_access_challenges from public, anon, authenticated, service_role;

insert into public.eva_command_catalog (
  command_type, domain, record_type, mutation_mode, required_capability,
  risk_class, requires_human_approval, external_effect
) values (
  'clinic.patient.first-access.issue', 'CLINIC', 'PATIENT_FIRST_ACCESS', 'CUSTOM',
  'system.internal', 'HIGH', false, false
) on conflict (command_type) do update set
  domain = excluded.domain,
  record_type = excluded.record_type,
  mutation_mode = excluded.mutation_mode,
  required_capability = excluded.required_capability,
  risk_class = excluded.risk_class,
  requires_human_approval = excluded.requires_human_approval,
  external_effect = excluded.external_effect,
  active = true;

create or replace function public.eva_patient_first_access_whatsapp_issue(
  p_conversation_id uuid,
  p_inbound_message_id uuid,
  p_agent_id uuid,
  p_device_id uuid
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private, auth
as $$
declare
  v_conversation public.conversations;
  v_lead public.crm_leads;
  v_config public.eva_clinic_product_config;
  v_challenge private.eva_patient_first_access_challenges;
  v_command public.eva_commands;
begin
  if auth.role() is distinct from 'service_role'
    or p_conversation_id is null
    or p_inbound_message_id is null
    or p_agent_id is null
    or p_device_id is null then
    raise exception 'patient_first_access_issue_denied' using errcode = '42501';
  end if;

  select * into v_conversation
    from public.conversations
   where id = p_conversation_id
     and agent_id = p_agent_id
     and device_id = p_device_id
     and archived_at is null
     and status = 'active'
   for share;
  if v_conversation.id is null then
    return jsonb_build_object('outcome', 'DENIED');
  end if;

  perform 1 from public.messages
   where id = p_inbound_message_id
     and conversation_id = p_conversation_id
     and source_device_id = p_device_id
     and role = 'user';
  if not found then
    return jsonb_build_object('outcome', 'DENIED');
  end if;

  select * into v_lead
    from public.crm_leads
   where conversation_id = p_conversation_id
     and empresa_id = v_conversation.empresa_id
   for share;
  if v_lead.id is null
    or regexp_replace(coalesce(v_lead.contact_number, ''), '[^0-9]', '', 'g')
       <> regexp_replace(coalesce(v_conversation.contact_number, ''), '[^0-9]', '', 'g') then
    return jsonb_build_object('outcome', 'DENIED');
  end if;

  select c.* into v_config
    from public.eva_clinic_product_config c
    join public.eva_products p on p.id = c.product_id
      and p.code = 'MOBIMEDICAL' and p.status = 'active'
   where c.empresa_id = v_conversation.empresa_id
     and c.provider_key = 'MOBIMEDICAL'
     and c.enabled
     and c.default_agent_id = p_agent_id
   for share;
  if v_config.id is null
    or not exists (
      select 1
        from public.agents a
       where a.id = p_agent_id
         and a.empresa_id = v_conversation.empresa_id
         and a.status = 'active'
    )
    or not exists (
      select 1 from public.devices d
      join public.device_empresa_assignments assignment
        on assignment.device_id = d.id
       and assignment.empresa_id = v_conversation.empresa_id
       and assignment.released_at is null
     where d.id = p_device_id
       and d.status = 'connected'
       and d.provider = 'uazapi'
    ) then
    return jsonb_build_object('outcome', 'DENIED');
  end if;

  perform pg_advisory_xact_lock(
    hashtextextended('patient-first-access:' || v_conversation.empresa_id::text || ':' || p_inbound_message_id::text, 0)
  );
  select * into v_challenge
    from private.eva_patient_first_access_challenges
   where empresa_id = v_conversation.empresa_id
     and inbound_message_id = p_inbound_message_id
   for update;
  if found then
    if v_challenge.conversation_id <> p_conversation_id
      or v_challenge.agent_id <> p_agent_id
      or v_challenge.device_id <> p_device_id then
      raise exception 'patient_first_access_idempotency_conflict' using errcode = '23505';
    end if;
    if v_challenge.status = 'ISSUED' and v_challenge.expires_at > now() then
      return jsonb_build_object('outcome', 'ISSUED', 'challengeId', v_challenge.id, 'expiresAt', v_challenge.expires_at, 'replayed', true);
    end if;
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;

  insert into public.eva_commands (
    empresa_id, product_id, command_type, aggregate_type, aggregate_id,
    idempotency_key, payload, status, required_capability, risk_class,
    external_effect, dry_run, reason_code, result
  ) values (
    v_conversation.empresa_id, v_config.product_id, 'clinic.patient.first-access.issue',
    'clinic.patient_first_access', p_inbound_message_id,
    'patient-first-access:' || p_inbound_message_id::text,
    jsonb_build_object('conversationId', p_conversation_id, 'leadId', v_lead.id),
    'EXECUTED', 'system.internal', 'HIGH', false, false, 'CLINIC_OPERATION',
    jsonb_build_object('externalEffects', false)
  ) returning * into v_command;

  insert into private.eva_patient_first_access_challenges (
    empresa_id, product_id, lead_id, conversation_id, inbound_message_id,
    agent_id, device_id, command_id, expires_at
  ) values (
    v_conversation.empresa_id, v_config.product_id, v_lead.id, p_conversation_id,
    p_inbound_message_id, p_agent_id, p_device_id, v_command.id, now() + interval '20 minutes'
  ) returning * into v_challenge;

  insert into public.eva_event_ledger (
    empresa_id, product_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, causation_id
  ) values (
    v_conversation.empresa_id, v_config.product_id, 'clinic.patient_first_access',
    v_challenge.id, 'clinic.patient.first-access.issued', 'CLINIC_OPERATION',
    jsonb_build_object('conversationId', p_conversation_id, 'expiresAt', v_challenge.expires_at, 'externalEffects', false),
    v_command.id
  );

  return jsonb_build_object('outcome', 'ISSUED', 'challengeId', v_challenge.id, 'expiresAt', v_challenge.expires_at, 'replayed', false);
end;
$$;

-- The browser submits an e-mail only to the Edge Function. This RPC compares
-- it against the canonical CRM lead and reserves one invite attempt. It emits
-- no e-mail or other direct identifier in the ledger.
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
   for share;
  if not found
    or lower(btrim(coalesce(v_lead.primary_email, ''))) <> v_email then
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
    'CLINIC_OPERATION', jsonb_build_object('externalEffects', false), v_challenge.command_id
  );

  return jsonb_build_object(
    'outcome', 'READY',
    'challengeId', v_challenge.id,
    'empresaId', v_challenge.empresa_id,
    'productId', v_challenge.product_id,
    'leadId', v_challenge.lead_id,
    'externalEffects', false
  );
end;
$$;

-- A failed invite is safe to retry only because no profile/link was created.
-- This cannot revive an expired, consumed, or revoked challenge.
create or replace function public.eva_patient_first_access_whatsapp_dispatch_failed(
  p_challenge_id uuid
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private, auth
as $$
declare
  v_challenge private.eva_patient_first_access_challenges;
begin
  if auth.role() is distinct from 'service_role' or p_challenge_id is null then
    raise exception 'patient_first_access_email_dispatch_denied' using errcode = '42501';
  end if;

  select * into v_challenge
    from private.eva_patient_first_access_challenges
   where id = p_challenge_id
   for update;
  if not found or v_challenge.status <> 'EMAIL_DISPATCH_CLAIMED' then
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;
  if v_challenge.expires_at <= now() then
    update private.eva_patient_first_access_challenges
       set status = 'EXPIRED', updated_at = now()
     where id = v_challenge.id;
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;

  update private.eva_patient_first_access_challenges
     set status = 'ISSUED', updated_at = now()
   where id = v_challenge.id;
  insert into public.eva_event_ledger(
    empresa_id, product_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, causation_id
  ) values (
    v_challenge.empresa_id, v_challenge.product_id, 'clinic.patient_first_access',
    v_challenge.id, 'clinic.patient.first-access.email-dispatch-failed',
    'CLINIC_OPERATION', jsonb_build_object('externalEffects', false), v_challenge.command_id
  );
  return jsonb_build_object('outcome', 'RETRYABLE', 'externalEffects', false);
end;
$$;

-- InviteUserByEmail creates the Auth user and lets Supabase perform its own
-- confirmation flow. This finalizer deliberately does not read or write any
-- e-mail-confirmation attribute; it only links the exact, newly-created user.
create or replace function public.eva_patient_first_access_whatsapp_complete_email_dispatch(
  p_challenge_id uuid,
  p_user_id uuid,
  p_email text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private, auth
as $$
declare
  v_challenge private.eva_patient_first_access_challenges;
  v_lead public.crm_leads;
  v_identity public.eva_identity_profiles;
  v_client_link public.eva_client_auth_links;
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_actor_user_id uuid;
begin
  if auth.role() is distinct from 'service_role'
    or p_challenge_id is null
    or p_user_id is null
    or length(v_email) not between 3 and 320
    or position('@' in v_email) <= 1 then
    raise exception 'patient_first_access_email_dispatch_denied' using errcode = '42501';
  end if;

  select * into v_challenge
    from private.eva_patient_first_access_challenges
   where id = p_challenge_id
   for update;
  if not found then
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;

  select * into v_lead
    from public.crm_leads
   where id = v_challenge.lead_id
     and empresa_id = v_challenge.empresa_id
     and conversation_id = v_challenge.conversation_id
   for share;
  if not found
    or lower(btrim(coalesce(v_lead.primary_email, ''))) <> v_email
    or not exists (
      select 1 from auth.users u
       where u.id = p_user_id
         and lower(btrim(coalesce(u.email, ''))) = v_email
    ) then
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;

  -- inviteUserByEmail deliberately creates only the Auth subject. Materialize
  -- the minimum EVA identity projection here, after the exact lead/e-mail
  -- match, so a confirmed invite can enter the patient-only surface.
  insert into public.profiles(id, name, email, active)
  values (p_user_id, nullif(btrim(v_lead.contact_name), ''), v_email, true)
  on conflict (id) do update
    set email = excluded.email,
        name = coalesce(public.profiles.name, excluded.name),
        active = true,
        updated_at = now();
  insert into public.user_roles(user_id, role)
  values (p_user_id, 'client'::public.app_role)
  on conflict (user_id, role) do nothing;

  v_actor_user_id := private.eva_resolve_profile_user_id(p_user_id);
  if v_actor_user_id is null or not private.eva_profile_is_active(v_actor_user_id) then
    raise exception 'patient_first_access_profile_unavailable' using errcode = '42501';
  end if;

  if v_challenge.status = 'COMPLETED' then
    select * into v_client_link
      from public.eva_client_auth_links
     where empresa_id = v_challenge.empresa_id
       and client_id = v_challenge.lead_id
     for share;
    if found and v_client_link.user_id = v_actor_user_id and v_client_link.status = 'ACTIVE' then
      return jsonb_build_object('outcome', 'COMPLETED', 'replayed', true, 'externalEffects', false);
    end if;
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;
  if v_challenge.status <> 'EMAIL_DISPATCH_CLAIMED' or v_challenge.expires_at <= now() then
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;

  -- Different WhatsApp messages for the same lead must not race to bind
  -- distinct Auth users before the per-company unique constraints arbitrate.
  perform pg_advisory_xact_lock(
    hashtextextended(
      'patient-first-access-auth-link:' || v_challenge.empresa_id::text || ':' || v_challenge.lead_id::text,
      0
    )
  );

  select * into v_identity from public.eva_identity_profiles
   where user_id = v_actor_user_id for update;
  if found then
    if lower(btrim(v_identity.email)) <> v_email or v_identity.status <> 'active' then
      raise exception 'patient_first_access_identity_conflict' using errcode = '42501';
    end if;
  elsif exists (
    select 1 from public.eva_identity_profiles identity_row
     where lower(btrim(identity_row.email)) = v_email
  ) then
    raise exception 'patient_first_access_identity_conflict' using errcode = '42501';
  else
    insert into public.eva_identity_profiles(
      user_id, email, eva_role, status, identity_source
    ) values (
      v_actor_user_id, v_email, 'client', 'active', 'whatsapp_first_access'
    );
  end if;

  select * into v_client_link from public.eva_client_auth_links
   where empresa_id = v_challenge.empresa_id
     and client_id = v_challenge.lead_id for update;
  if found then
    if v_client_link.user_id <> v_actor_user_id or v_client_link.status <> 'ACTIVE' then
      raise exception 'patient_first_access_auth_link_conflict' using errcode = '42501';
    end if;
  elsif exists (
    select 1 from public.eva_client_auth_links link_row
     where link_row.empresa_id = v_challenge.empresa_id
       and link_row.user_id = v_actor_user_id
  ) then
    raise exception 'patient_first_access_auth_link_conflict' using errcode = '42501';
  else
    insert into public.eva_client_auth_links(
      empresa_id, client_id, user_id, status, created_by
    ) values (
      v_challenge.empresa_id, v_challenge.lead_id, v_actor_user_id, 'ACTIVE', v_actor_user_id
    );
  end if;

  update private.eva_patient_first_access_challenges
     set status = 'COMPLETED', consumed_at = now(), updated_at = now()
   where id = v_challenge.id;
  update public.eva_commands
     set result = jsonb_build_object('externalEffects', false, 'emailDispatchCompleted', true),
         updated_at = now()
   where id = v_challenge.command_id;
  insert into public.eva_event_ledger(
    empresa_id, product_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, causation_id
  ) values (
    v_challenge.empresa_id, v_challenge.product_id, 'clinic.patient_first_access',
    v_challenge.id, 'clinic.patient.first-access.email-dispatch-completed',
    'CLINIC_OPERATION', jsonb_build_object('externalEffects', false), v_challenge.command_id
  );
  return jsonb_build_object('outcome', 'COMPLETED', 'replayed', false, 'externalEffects', false);
end;
$$;

revoke all on function public.eva_patient_first_access_whatsapp_issue(uuid, uuid, uuid, uuid)
  from public, anon, authenticated;
grant execute on function public.eva_patient_first_access_whatsapp_issue(uuid, uuid, uuid, uuid)
  to service_role;
revoke all on function public.eva_patient_first_access_whatsapp_begin_email_dispatch(uuid, text)
  from public, anon, authenticated;
grant execute on function public.eva_patient_first_access_whatsapp_begin_email_dispatch(uuid, text)
  to service_role;
revoke all on function public.eva_patient_first_access_whatsapp_dispatch_failed(uuid)
  from public, anon, authenticated;
grant execute on function public.eva_patient_first_access_whatsapp_dispatch_failed(uuid)
  to service_role;
revoke all on function public.eva_patient_first_access_whatsapp_complete_email_dispatch(uuid, uuid, text)
  from public, anon, authenticated;
grant execute on function public.eva_patient_first_access_whatsapp_complete_email_dispatch(uuid, uuid, text)
  to service_role;

commit;
