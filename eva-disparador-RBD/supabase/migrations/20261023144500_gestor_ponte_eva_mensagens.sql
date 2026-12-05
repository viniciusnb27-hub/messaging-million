-- GestorFlow -> EVA no mesmo banco: mensagens (WhatsApp/e-mail) da EVA para empresas do GestorFlow.
-- Portado do PR 575 (cruzeiro/eva-ponte, 20261020120000_super_gestor_messages.sql) com timestamp novo, depois das migrations do main.
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
-- No banco único o GestorFlow chama estas RPCs direto como service_role (gestor-integration-worker),
-- sem as Edge Functions HMAC super-gestor-*; as tabelas de nonce ficam só como proteção de
-- repetição para uma futura chamada externa e não são usadas pela chamada interna.
--
-- Super Gestor messages through EVA (WhatsApp, e-mail and access codes).
--
-- Additive only: new private tables and narrow service-role RPCs used by the
-- HMAC-authenticated super-gestor-messages Edge Function. Nothing that EVA
-- already does changes. A partner (tenant_slug + organization_id) can send only
-- after the audited C-Level owner links it to an active EVA empresa and to that
-- empresa's own sender (an assigned WhatsApp device and/or a verified e-mail
-- address). EVA's existing external-effect switch for the empresa still applies,
-- and WhatsApp follows the same destination release rule as every other EVA
-- WhatsApp send: global release, or an owner-allowed test destination.
begin;

create table if not exists private.sg_message_links (
  id uuid primary key default gen_random_uuid(),
  tenant_slug text not null check (tenant_slug ~ '^[a-z0-9]+(?:-[a-z0-9]+)*$'),
  organization_id uuid not null,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  display_name text not null check (char_length(btrim(display_name)) between 2 and 80
    and display_name !~ '[<>\r\n]'),
  whatsapp_device_id uuid references public.devices(id) on delete set null,
  whatsapp_enabled boolean not null default false,
  email_from_address text check (
    email_from_address is null
    or (char_length(email_from_address) <= 254
      and email_from_address ~ '^[a-z0-9._%+-]+@[a-z0-9-]+(\.[a-z0-9-]+)+$')
  ),
  email_reply_to text check (
    email_reply_to is null
    or (char_length(email_reply_to) <= 254
      and email_reply_to ~ '^[a-z0-9._%+-]+@[a-z0-9-]+(\.[a-z0-9-]+)+$')
  ),
  email_enabled boolean not null default false,
  enabled boolean not null default false,
  created_by uuid references auth.users(id) on delete set null,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_slug, organization_id)
);

create table if not exists private.sg_message_link_events (
  id uuid primary key default gen_random_uuid(),
  link_id uuid not null references private.sg_message_links(id) on delete restrict,
  organization_id uuid not null,
  actor_user_id uuid not null references auth.users(id) on delete restrict,
  action text not null check (action in (
    'CREATED', 'UPDATED', 'ENABLED', 'DISABLED', 'DESTINATION_ALLOWED', 'DESTINATION_REVOKED'
  )),
  reason text not null check (char_length(btrim(reason)) between 8 and 500),
  previous_empresa_id uuid,
  next_empresa_id uuid not null,
  snapshot jsonb not null default '{}'::jsonb check (jsonb_typeof(snapshot) = 'object'),
  created_at timestamptz not null default now()
);

-- Separate from the CNPJ lookup replay guard: each signed endpoint keeps its
-- own nonce space (the signed path already binds a signature to one endpoint).
create table if not exists private.sg_message_nonces (
  nonce uuid primary key,
  received_at timestamptz not null default now(),
  signed_at timestamptz not null,
  expires_at timestamptz not null default (now() + interval '24 hours')
);

create index if not exists sg_message_nonces_expiry_idx
  on private.sg_message_nonces (expires_at);

-- Opt-outs recorded for a partner (for example a "SAIR" received by EVA for a
-- Super Gestor number). EVA's own crm_contact_suppressions are honored as well.
create table if not exists private.sg_message_optouts (
  id uuid primary key default gen_random_uuid(),
  link_id uuid not null references private.sg_message_links(id) on delete restrict,
  organization_id uuid not null,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  channel text not null check (channel in ('WHATSAPP', 'EMAIL', 'ALL')),
  destination_hash text not null check (destination_hash ~ '^[0-9a-f]{64}$'),
  reason text not null check (char_length(btrim(reason)) between 2 and 160),
  source text not null check (char_length(btrim(source)) between 2 and 100),
  active boolean not null default true,
  created_at timestamptz not null default now(),
  lifted_at timestamptz
);

create unique index if not exists sg_message_optouts_active_unique
  on private.sg_message_optouts (link_id, channel, destination_hash)
  where active;

-- Delivery receipts. The message text, the raw destination and access codes
-- are never stored: only a destination fingerprint, its last four characters
-- and a fingerprint of the signed content.
create table if not exists private.sg_message_deliveries (
  id uuid primary key default gen_random_uuid(),
  link_id uuid not null references private.sg_message_links(id) on delete restrict,
  tenant_slug text not null,
  organization_id uuid not null,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  external_message_id uuid,
  idempotency_key text not null check (char_length(idempotency_key) between 8 and 200),
  channel text not null check (channel in ('WHATSAPP', 'EMAIL')),
  category text not null check (category in ('TRANSACTIONAL', 'COLLECTION', 'ACCESS_CODE')),
  destination_hash text not null check (destination_hash ~ '^[0-9a-f]{64}$'),
  destination_last4 text not null check (char_length(destination_last4) between 1 and 4),
  content_fingerprint text not null check (content_fingerprint ~ '^[0-9a-f]{64}$'),
  status text not null check (status in (
    'SENDING', 'SENT', 'FAILED', 'REJECTED', 'SUPPRESSED', 'DELIVERY_UNKNOWN'
  )),
  provider text check (provider is null or provider in ('UAZAPI', 'EVOLUTION', 'RESEND')),
  provider_message_id text check (provider_message_id is null or char_length(provider_message_id) <= 200),
  error_code text check (error_code is null or error_code ~ '^[a-z0-9_.-]{1,100}$'),
  attempt_count integer not null default 1 check (attempt_count between 0 and 100),
  -- true once an attempt may have reached the provider without confirmation.
  outcome_uncertain boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  sent_at timestamptz,
  unique (link_id, idempotency_key)
);

create index if not exists sg_message_deliveries_org_time_idx
  on private.sg_message_deliveries (organization_id, created_at desc);

-- WhatsApp destination guard for the controlled-test phase. It mirrors EVA's
-- private.eva_whatsapp_destination_allowlist (which is keyed by campaign):
-- while EVA WhatsApp is not globally released, a partner message goes only to
-- a destination the C-Level owner allowed here, with expiry and an attempt
-- cap. Raw numbers are never stored.
create table if not exists private.sg_message_destination_allowlist (
  link_id uuid not null references private.sg_message_links(id) on delete restrict,
  organization_id uuid not null,
  channel text not null default 'WHATSAPP' check (channel = 'WHATSAPP'),
  destination_hash text not null check (destination_hash ~ '^[0-9a-f]{64}$'),
  active boolean not null default true,
  max_attempts integer not null default 1 check (max_attempts between 1 and 10),
  used_attempts integer not null default 0 check (used_attempts >= 0),
  expires_at timestamptz not null,
  allowed_by uuid references auth.users(id) on delete set null,
  reason text not null check (char_length(btrim(reason)) between 8 and 500),
  last_delivery_id uuid,
  last_used_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (link_id, channel, destination_hash),
  check (used_attempts <= max_attempts)
);

-- Canonical destination used for fingerprints. WhatsApp follows the EVA rule
-- (digits; a national number gains 55 and a 12-digit Brazilian number gains
-- the mobile ninth digit), so the hash matches
-- public.crm_contact_suppressions.destination_hash. E-mail is trimmed and
-- lower-cased.
create or replace function private.sg_message_canonical_destination(
  p_channel text,
  p_destination text
)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_value text;
begin
  if p_channel = 'WHATSAPP' then
    v_value := regexp_replace(coalesce(p_destination, ''), '\D', '', 'g');
    -- A national number (DDD + number) gains the Brazilian country code.
    if char_length(v_value) in (10, 11) then
      v_value := '55' || v_value;
    end if;
    if v_value like '55%' and char_length(v_value) = 12 then
      v_value := left(v_value, 4) || '9' || substr(v_value, 5);
    end if;
    if char_length(v_value) < 12 or char_length(v_value) > 15 then
      return null;
    end if;
    return v_value;
  elsif p_channel = 'EMAIL' then
    v_value := lower(btrim(coalesce(p_destination, '')));
    if char_length(v_value) > 320 or v_value !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' then
      return null;
    end if;
    return v_value;
  end if;
  return null;
end;
$$;

revoke all on function private.sg_message_canonical_destination(text, text)
  from public, anon, authenticated, service_role;

create or replace function private.sg_message_destination_suppressed(
  p_link_id uuid,
  p_empresa_id uuid,
  p_channel text,
  p_canonical text
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from private.sg_message_optouts as optout
    where optout.link_id = p_link_id
      and optout.active
      and optout.channel in ('ALL', p_channel)
      and optout.destination_hash = encode(extensions.digest(p_canonical, 'sha256'), 'hex')
  )
  or exists (
    select 1
    from public.crm_contact_suppressions as suppression
    where suppression.empresa_id = p_empresa_id
      and suppression.active
      and suppression.channel in ('all', lower(p_channel))
      and (
        suppression.destination_hash = encode(extensions.digest(p_canonical, 'sha256'), 'hex')
        or (
          suppression.lead_id is not null
          and exists (
            select 1
            from public.crm_lead_identities as identity_row
            where identity_row.empresa_id = p_empresa_id
              and identity_row.lead_id = suppression.lead_id
              and identity_row.kind = case when p_channel = 'WHATSAPP' then 'phone' else 'email' end
              and identity_row.canonical_value = p_canonical
          )
        )
      )
  )
$$;

revoke all on function private.sg_message_destination_suppressed(uuid, uuid, text, text)
  from public, anon, authenticated, service_role;

create or replace function public.sg_consume_message_nonce(
  p_nonce uuid,
  p_signed_at timestamptz
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_inserted uuid;
begin
  if p_nonce is null or p_signed_at is null then
    raise exception 'sg_message_nonce_invalid' using errcode = '22023';
  end if;

  delete from private.sg_message_nonces where expires_at < now();
  insert into private.sg_message_nonces (nonce, signed_at)
  values (p_nonce, p_signed_at)
  on conflict (nonce) do nothing
  returning nonce into v_inserted;
  return v_inserted is not null;
end;
$$;

-- Resolves the partner and its configured sender for one channel. Returns
-- null when the partner is not linked (or the link/empresa is inactive), and
-- {configured:false, reason} when the channel has no usable sender. Device
-- credentials are never returned here; the Edge Function loads them through
-- the existing get_device_credentials_for_service boundary.
create or replace function public.sg_resolve_message_sender(
  p_tenant_slug text,
  p_organization_id uuid,
  p_channel text
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_link private.sg_message_links%rowtype;
  v_device record;
  v_effect text;
  v_base jsonb;
begin
  if p_channel is null or p_channel not in ('WHATSAPP', 'EMAIL') then
    raise exception 'sg_message_channel_invalid' using errcode = '22023';
  end if;

  select link.* into v_link
  from private.sg_message_links as link
  join public.crm_empresas as empresa
    on empresa.id = link.empresa_id
   and empresa.active
  where link.tenant_slug = p_tenant_slug
    and link.organization_id = p_organization_id
    and link.enabled
  limit 1;

  if not found then
    return null;
  end if;

  v_base := jsonb_build_object(
    'link_id', v_link.id,
    'empresa_id', v_link.empresa_id,
    'display_name', v_link.display_name,
    'channel', p_channel
  );
  v_effect := case when p_channel = 'WHATSAPP' then 'whatsapp' else 'email' end;

  if p_channel = 'WHATSAPP' then
    if not v_link.whatsapp_enabled then
      return v_base || jsonb_build_object('configured', false, 'reason', 'channel_disabled');
    end if;
    if v_link.whatsapp_device_id is null then
      return v_base || jsonb_build_object('configured', false, 'reason', 'whatsapp_sender_missing');
    end if;
    select device.id, device.provider, device.instance_name, device.status::text as status
      into v_device
    from public.devices as device
    join public.device_empresa_assignments as assignment
      on assignment.device_id = device.id
     and assignment.empresa_id = v_link.empresa_id
     and assignment.released_at is null
    where device.id = v_link.whatsapp_device_id
    limit 1;
    if not found then
      return v_base || jsonb_build_object('configured', false, 'reason', 'whatsapp_device_not_assigned');
    end if;
    if private.eva_external_effect_allowed_internal(v_effect, v_link.empresa_id) is distinct from true then
      return v_base || jsonb_build_object('configured', false, 'reason', 'external_effect_disabled');
    end if;
    return v_base || jsonb_build_object(
      'configured', true,
      'device_id', v_device.id,
      'device_provider', v_device.provider,
      'device_instance_name', v_device.instance_name,
      'device_status', v_device.status
    );
  end if;

  if not v_link.email_enabled then
    return v_base || jsonb_build_object('configured', false, 'reason', 'channel_disabled');
  end if;
  if v_link.email_from_address is null then
    return v_base || jsonb_build_object('configured', false, 'reason', 'email_sender_missing');
  end if;
  if private.eva_external_effect_allowed_internal(v_effect, v_link.empresa_id) is distinct from true then
    return v_base || jsonb_build_object('configured', false, 'reason', 'external_effect_disabled');
  end if;
  return v_base || jsonb_build_object(
    'configured', true,
    'email_from_address', v_link.email_from_address,
    'email_reply_to', v_link.email_reply_to
  );
end;
$$;

-- Same release rule as EVA's eva_whatsapp_destination_allowed_internal: a
-- WhatsApp message leaves only when EVA WhatsApp is globally released for the
-- empresa (mode enabled + global_allowed + global dispatch policy), or, in the
-- allowlist test mode with the empresa allowed, when the owner allowed this
-- destination for this partner link. A successful reservation consumes one
-- attempt. E-mail has no destination guard in EVA; its empresa-level
-- external-effect switch is checked in sg_resolve_message_sender.
create or replace function private.sg_message_reserve_destination(
  p_link_id uuid,
  p_empresa_id uuid,
  p_channel text,
  p_destination_hash text,
  p_delivery_id uuid
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_mode text;
  v_reserved boolean := false;
begin
  if p_channel = 'EMAIL' then
    return private.eva_external_effect_allowed_internal('email', p_empresa_id) is not distinct from true;
  end if;
  if p_channel is distinct from 'WHATSAPP' then
    return false;
  end if;

  -- Lock mode/policy against a concurrent activation or revocation.
  select control.mode into v_mode
  from private.eva_external_effect_controls as control
  where control.effect = 'whatsapp'
  for share;
  perform 1 from private.eva_whatsapp_global_dispatch_policy as policy
  where policy.singleton
  for share;

  if private.eva_whatsapp_global_dispatch_enabled(p_empresa_id) is not distinct from true then
    return true;
  end if;
  if v_mode is distinct from 'allowlist'
     or private.eva_external_effect_allowed_internal('whatsapp', p_empresa_id) is distinct from true then
    return false;
  end if;

  update private.sg_message_destination_allowlist as destination
  set used_attempts = destination.used_attempts + 1,
      last_delivery_id = p_delivery_id,
      last_used_at = now(),
      updated_at = now()
  where destination.link_id = p_link_id
    and destination.channel = 'WHATSAPP'
    and destination.destination_hash = p_destination_hash
    and destination.active
    and destination.expires_at > now()
    and destination.used_attempts < destination.max_attempts
  returning true into v_reserved;
  return coalesce(v_reserved, false);
end;
$$;

revoke all on function private.sg_message_reserve_destination(uuid, uuid, text, text, uuid)
  from public, anon, authenticated, service_role;

-- Opens (or reopens) one delivery for an idempotency key. The opt-out check
-- and the WhatsApp destination guard run in the same transaction. Outcomes:
--   NEW / RETRY             -> the caller sends now (row is SENDING)
--   DUPLICATE_SENT          -> already sent; return the stored provider id, do not resend
--   IN_FLIGHT               -> another attempt is sending right now
--   DELIVERY_UNKNOWN        -> an earlier attempt may have reached the provider; never resent
--   SUPPRESSED              -> destination opted out; terminal
--   DESTINATION_NOT_ALLOWED -> EVA WhatsApp is not released for this destination
--   CONFLICT                -> same key with different destination/content
--   ATTEMPTS_EXHAUSTED      -> too many attempts for one key
create or replace function public.sg_begin_message_delivery(
  p_link_id uuid,
  p_tenant_slug text,
  p_organization_id uuid,
  p_external_message_id uuid,
  p_idempotency_key text,
  p_channel text,
  p_category text,
  p_destination text,
  p_content_fingerprint text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_link private.sg_message_links%rowtype;
  v_canonical text;
  v_hash text;
  v_row private.sg_message_deliveries%rowtype;
  v_suppressed boolean;
  v_new_id uuid := gen_random_uuid();
  -- Resend keeps an idempotency key for 24 hours; stay safely inside it.
  v_email_retry_window interval := interval '23 hours';
begin
  if p_channel is null or p_channel not in ('WHATSAPP', 'EMAIL')
     or p_category is null or p_category not in ('TRANSACTIONAL', 'COLLECTION', 'ACCESS_CODE')
     or p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 200
     or p_content_fingerprint is null or p_content_fingerprint !~ '^[0-9a-f]{64}$' then
    raise exception 'sg_message_delivery_invalid' using errcode = '22023';
  end if;

  select link.* into v_link
  from private.sg_message_links as link
  where link.id = p_link_id
    and link.tenant_slug = p_tenant_slug
    and link.organization_id = p_organization_id
    and link.enabled;
  if not found then
    raise exception 'sg_message_link_unavailable' using errcode = '42501';
  end if;

  v_canonical := private.sg_message_canonical_destination(p_channel, p_destination);
  if v_canonical is null then
    raise exception 'sg_message_destination_invalid' using errcode = '22023';
  end if;
  v_hash := encode(extensions.digest(v_canonical, 'sha256'), 'hex');
  v_suppressed := private.sg_message_destination_suppressed(
    v_link.id, v_link.empresa_id, p_channel, v_canonical
  );

  -- Serialize attempts for one key so the guard is consumed at most once.
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_link.id::text || ':' || p_idempotency_key, 0)
  );

  select * into v_row
  from private.sg_message_deliveries
  where link_id = v_link.id and idempotency_key = p_idempotency_key
  for update;

  if not found then
    if v_suppressed then
      insert into private.sg_message_deliveries (
        id, link_id, tenant_slug, organization_id, empresa_id, external_message_id,
        idempotency_key, channel, category, destination_hash, destination_last4,
        content_fingerprint, status, error_code, attempt_count
      ) values (
        v_new_id, v_link.id, v_link.tenant_slug, v_link.organization_id, v_link.empresa_id,
        p_external_message_id, p_idempotency_key, p_channel, p_category, v_hash,
        right(v_canonical, 4), p_content_fingerprint, 'SUPPRESSED', 'recipient_opted_out', 0
      );
      return jsonb_build_object('delivery_id', v_new_id, 'outcome', 'SUPPRESSED', 'status', 'SUPPRESSED');
    end if;
    if not private.sg_message_reserve_destination(
      v_link.id, v_link.empresa_id, p_channel, v_hash, v_new_id
    ) then
      -- Recorded as REJECTED (nothing sent): once the owner allows the
      -- destination, a retry with the same key goes through the RETRY path.
      insert into private.sg_message_deliveries (
        id, link_id, tenant_slug, organization_id, empresa_id, external_message_id,
        idempotency_key, channel, category, destination_hash, destination_last4,
        content_fingerprint, status, error_code, attempt_count
      ) values (
        v_new_id, v_link.id, v_link.tenant_slug, v_link.organization_id, v_link.empresa_id,
        p_external_message_id, p_idempotency_key, p_channel, p_category, v_hash,
        right(v_canonical, 4), p_content_fingerprint, 'REJECTED',
        lower(p_channel) || '_destination_not_allowed', 0
      );
      return jsonb_build_object(
        'delivery_id', v_new_id, 'outcome', 'DESTINATION_NOT_ALLOWED', 'status', 'REJECTED'
      );
    end if;
    insert into private.sg_message_deliveries (
      id, link_id, tenant_slug, organization_id, empresa_id, external_message_id,
      idempotency_key, channel, category, destination_hash, destination_last4,
      content_fingerprint, status, attempt_count
    ) values (
      v_new_id, v_link.id, v_link.tenant_slug, v_link.organization_id, v_link.empresa_id,
      p_external_message_id, p_idempotency_key, p_channel, p_category, v_hash,
      right(v_canonical, 4), p_content_fingerprint, 'SENDING', 1
    );
    return jsonb_build_object('delivery_id', v_new_id, 'outcome', 'NEW', 'status', 'SENDING');
  end if;

  if v_row.channel <> p_channel
     or v_row.category <> p_category
     or v_row.destination_hash <> v_hash
     or v_row.content_fingerprint <> p_content_fingerprint then
    return jsonb_build_object('delivery_id', v_row.id, 'outcome', 'CONFLICT', 'status', v_row.status);
  end if;

  if v_row.status = 'SENT' then
    return jsonb_build_object(
      'delivery_id', v_row.id,
      'outcome', 'DUPLICATE_SENT',
      'status', v_row.status,
      'provider', v_row.provider,
      'provider_message_id', v_row.provider_message_id
    );
  end if;
  if v_row.status in ('SUPPRESSED', 'DELIVERY_UNKNOWN') then
    return jsonb_build_object('delivery_id', v_row.id, 'outcome', v_row.status, 'status', v_row.status);
  end if;
  if v_row.status = 'SENDING' then
    if v_row.updated_at > now() - interval '2 minutes' then
      return jsonb_build_object('delivery_id', v_row.id, 'outcome', 'IN_FLIGHT', 'status', v_row.status);
    end if;
    -- A stale SENDING row may already have reached the provider. WhatsApp is
    -- never resent. E-mail may be retried while Resend still deduplicates the
    -- per-delivery idempotency key; the attempt is then marked uncertain.
    if v_row.channel <> 'EMAIL' or v_row.created_at <= now() - v_email_retry_window then
      update private.sg_message_deliveries
      set status = 'DELIVERY_UNKNOWN', error_code = 'stale_sending_attempt',
          outcome_uncertain = true, updated_at = now()
      where id = v_row.id;
      return jsonb_build_object('delivery_id', v_row.id, 'outcome', 'DELIVERY_UNKNOWN', 'status', 'DELIVERY_UNKNOWN');
    end if;
    v_row.outcome_uncertain := true;
  end if;

  -- An uncertain e-mail attempt outside the provider deduplication window is
  -- never resent.
  if v_row.channel = 'EMAIL' and v_row.outcome_uncertain
     and v_row.created_at <= now() - v_email_retry_window then
    update private.sg_message_deliveries
    set status = 'DELIVERY_UNKNOWN', error_code = 'email_retry_window_expired', updated_at = now()
    where id = v_row.id;
    return jsonb_build_object('delivery_id', v_row.id, 'outcome', 'DELIVERY_UNKNOWN', 'status', 'DELIVERY_UNKNOWN');
  end if;

  -- FAILED, REJECTED or a stale e-mail SENDING: retry with fresh checks.
  if v_suppressed then
    update private.sg_message_deliveries
    set status = 'SUPPRESSED', error_code = 'recipient_opted_out',
        outcome_uncertain = v_row.outcome_uncertain, updated_at = now()
    where id = v_row.id;
    return jsonb_build_object('delivery_id', v_row.id, 'outcome', 'SUPPRESSED', 'status', 'SUPPRESSED');
  end if;
  if v_row.attempt_count >= 100 then
    return jsonb_build_object('delivery_id', v_row.id, 'outcome', 'ATTEMPTS_EXHAUSTED', 'status', v_row.status);
  end if;
  if not private.sg_message_reserve_destination(
    v_link.id, v_link.empresa_id, p_channel, v_hash, v_row.id
  ) then
    update private.sg_message_deliveries
    set status = 'REJECTED', error_code = lower(p_channel) || '_destination_not_allowed',
        outcome_uncertain = v_row.outcome_uncertain, updated_at = now()
    where id = v_row.id;
    return jsonb_build_object(
      'delivery_id', v_row.id, 'outcome', 'DESTINATION_NOT_ALLOWED', 'status', 'REJECTED'
    );
  end if;
  update private.sg_message_deliveries
  set status = 'SENDING',
      error_code = null,
      attempt_count = attempt_count + 1,
      outcome_uncertain = v_row.outcome_uncertain,
      external_message_id = coalesce(p_external_message_id, external_message_id),
      updated_at = now()
  where id = v_row.id;
  return jsonb_build_object('delivery_id', v_row.id, 'outcome', 'RETRY', 'status', 'SENDING');
end;
$$;

create or replace function public.sg_finish_message_delivery(
  p_delivery_id uuid,
  p_status text,
  p_provider text,
  p_provider_message_id text,
  p_error_code text,
  p_outcome_uncertain boolean
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_updated uuid;
begin
  if p_status is null or p_status not in ('SENT', 'FAILED', 'REJECTED', 'DELIVERY_UNKNOWN') then
    raise exception 'sg_message_delivery_status_invalid' using errcode = '22023';
  end if;
  if p_status = 'SENT' and (p_provider_message_id is null or btrim(p_provider_message_id) = '') then
    raise exception 'sg_message_delivery_provider_id_required' using errcode = '22023';
  end if;
  update private.sg_message_deliveries
  set status = p_status,
      provider = p_provider,
      provider_message_id = left(p_provider_message_id, 200),
      error_code = case when p_status = 'SENT' then null else p_error_code end,
      outcome_uncertain = outcome_uncertain
        or coalesce(p_outcome_uncertain, false)
        or p_status = 'DELIVERY_UNKNOWN',
      sent_at = case when p_status = 'SENT' then now() else sent_at end,
      updated_at = now()
  where id = p_delivery_id
    and status = 'SENDING'
  returning id into v_updated;
  return v_updated is not null;
end;
$$;

create or replace function public.sg_record_message_optout(
  p_tenant_slug text,
  p_organization_id uuid,
  p_channel text,
  p_destination text,
  p_reason text,
  p_source text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_link private.sg_message_links%rowtype;
  v_canonical text;
  v_hash text;
  v_id uuid;
begin
  if p_channel is null or p_channel not in ('WHATSAPP', 'EMAIL', 'ALL') then
    raise exception 'sg_message_channel_invalid' using errcode = '22023';
  end if;
  select * into v_link
  from private.sg_message_links
  where tenant_slug = p_tenant_slug and organization_id = p_organization_id;
  if not found then
    raise exception 'sg_message_link_unavailable' using errcode = '42501';
  end if;
  v_canonical := private.sg_message_canonical_destination(
    case when p_channel = 'ALL' then
      case when position('@' in coalesce(p_destination, '')) > 0 then 'EMAIL' else 'WHATSAPP' end
    else p_channel end,
    p_destination
  );
  if v_canonical is null then
    raise exception 'sg_message_destination_invalid' using errcode = '22023';
  end if;
  v_hash := encode(extensions.digest(v_canonical, 'sha256'), 'hex');
  insert into private.sg_message_optouts (
    link_id, organization_id, empresa_id, channel, destination_hash, reason, source
  ) values (
    v_link.id, v_link.organization_id, v_link.empresa_id, p_channel, v_hash,
    left(btrim(coalesce(p_reason, '')), 160), left(btrim(coalesce(p_source, '')), 100)
  )
  on conflict (link_id, channel, destination_hash) where active do nothing
  returning id into v_id;
  return jsonb_build_object('recorded', v_id is not null, 'destination_hash', v_hash);
end;
$$;

revoke all on function public.sg_consume_message_nonce(uuid, timestamptz)
  from public, anon, authenticated, service_role;
revoke all on function public.sg_resolve_message_sender(text, uuid, text)
  from public, anon, authenticated, service_role;
revoke all on function public.sg_begin_message_delivery(
  uuid, text, uuid, uuid, text, text, text, text, text
) from public, anon, authenticated, service_role;
revoke all on function public.sg_finish_message_delivery(uuid, text, text, text, text, boolean)
  from public, anon, authenticated, service_role;
revoke all on function public.sg_record_message_optout(text, uuid, text, text, text, text)
  from public, anon, authenticated, service_role;
grant execute on function public.sg_consume_message_nonce(uuid, timestamptz) to service_role;
grant execute on function public.sg_resolve_message_sender(text, uuid, text) to service_role;
grant execute on function public.sg_begin_message_delivery(
  uuid, text, uuid, uuid, text, text, text, text, text
) to service_role;
grant execute on function public.sg_finish_message_delivery(uuid, text, text, text, text, boolean)
  to service_role;
grant execute on function public.sg_record_message_optout(text, uuid, text, text, text, text)
  to service_role;

alter table private.sg_message_links enable row level security;
alter table private.sg_message_link_events enable row level security;
alter table private.sg_message_nonces enable row level security;
alter table private.sg_message_optouts enable row level security;
alter table private.sg_message_deliveries enable row level security;
alter table private.sg_message_destination_allowlist enable row level security;

-- [gestor] policy explícita (no PR 575 estas tabelas tinham RLS sem policy); só service_role acessa.
drop policy if exists sg_message_links_no_direct_access on private.sg_message_links;
create policy sg_message_links_no_direct_access on private.sg_message_links for all using (false) with check (false);
drop policy if exists sg_message_link_events_no_direct_access on private.sg_message_link_events;
create policy sg_message_link_events_no_direct_access on private.sg_message_link_events for all using (false) with check (false);
drop policy if exists sg_message_nonces_no_direct_access on private.sg_message_nonces;
create policy sg_message_nonces_no_direct_access on private.sg_message_nonces for all using (false) with check (false);
drop policy if exists sg_message_optouts_no_direct_access on private.sg_message_optouts;
create policy sg_message_optouts_no_direct_access on private.sg_message_optouts for all using (false) with check (false);
drop policy if exists sg_message_deliveries_no_direct_access on private.sg_message_deliveries;
create policy sg_message_deliveries_no_direct_access on private.sg_message_deliveries for all using (false) with check (false);
drop policy if exists sg_message_destination_allowlist_no_direct_access on private.sg_message_destination_allowlist;
create policy sg_message_destination_allowlist_no_direct_access on private.sg_message_destination_allowlist for all using (false) with check (false);

revoke all on private.sg_message_links,
  private.sg_message_link_events,
  private.sg_message_nonces,
  private.sg_message_optouts,
  private.sg_message_deliveries,
  private.sg_message_destination_allowlist
  from public, anon, authenticated;
grant usage on schema private to service_role;
grant all on private.sg_message_links,
  private.sg_message_link_events,
  private.sg_message_nonces,
  private.sg_message_optouts,
  private.sg_message_deliveries,
  private.sg_message_destination_allowlist
  to service_role;

-- Audited owner-only configuration, same authority model as the CNPJ link.
create or replace function public.admin_set_sg_message_link(
  p_tenant_slug text,
  p_organization_id uuid,
  p_empresa_id uuid,
  p_display_name text,
  p_whatsapp_device_id uuid,
  p_whatsapp_enabled boolean,
  p_email_from_address text,
  p_email_reply_to text,
  p_email_enabled boolean,
  p_enabled boolean,
  p_reason text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_slug text := lower(btrim(p_tenant_slug));
  v_reason text := btrim(p_reason);
  v_from text := nullif(lower(btrim(coalesce(p_email_from_address, ''))), '');
  v_reply text := nullif(lower(btrim(coalesce(p_email_reply_to, ''))), '');
  v_link private.sg_message_links%rowtype;
  v_previous_empresa uuid;
  v_was_enabled boolean;
  v_action text;
begin
  if v_actor is null or not private.eva_is_c_level_owner(v_actor) then
    raise exception 'sg_message_admin_required' using errcode = '42501';
  end if;
  if v_slug is null or v_slug !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$'
     or p_organization_id is null or p_empresa_id is null
     or p_whatsapp_enabled is null or p_email_enabled is null or p_enabled is null then
    raise exception 'sg_message_mapping_invalid' using errcode = '22023';
  end if;
  if v_reason is null or char_length(v_reason) not between 8 and 500 then
    raise exception 'sg_message_mapping_reason_required' using errcode = '22023';
  end if;
  if p_enabled and not exists (
    select 1 from public.crm_empresas where id = p_empresa_id and active
  ) then
    raise exception 'sg_message_eva_empresa_inactive' using errcode = '23503';
  end if;
  if p_whatsapp_enabled and p_whatsapp_device_id is null then
    raise exception 'sg_message_whatsapp_sender_required' using errcode = '22023';
  end if;
  if p_whatsapp_device_id is not null and not exists (
    select 1
    from public.device_empresa_assignments as assignment
    where assignment.device_id = p_whatsapp_device_id
      and assignment.empresa_id = p_empresa_id
      and assignment.released_at is null
  ) then
    raise exception 'sg_message_whatsapp_device_not_assigned' using errcode = '23503';
  end if;
  if p_email_enabled and v_from is null then
    raise exception 'sg_message_email_sender_required' using errcode = '22023';
  end if;

  select * into v_link
  from private.sg_message_links
  where tenant_slug = v_slug and organization_id = p_organization_id
  for update;

  if not found then
    insert into private.sg_message_links (
      tenant_slug, organization_id, empresa_id, display_name, whatsapp_device_id,
      whatsapp_enabled, email_from_address, email_reply_to, email_enabled, enabled,
      created_by, updated_by
    ) values (
      v_slug, p_organization_id, p_empresa_id, btrim(p_display_name), p_whatsapp_device_id,
      p_whatsapp_enabled, v_from, v_reply, p_email_enabled, p_enabled, v_actor, v_actor
    ) returning * into v_link;
    v_action := 'CREATED';
  else
    v_previous_empresa := v_link.empresa_id;
    v_was_enabled := v_link.enabled;
    update private.sg_message_links
    set empresa_id = p_empresa_id,
        display_name = btrim(p_display_name),
        whatsapp_device_id = p_whatsapp_device_id,
        whatsapp_enabled = p_whatsapp_enabled,
        email_from_address = v_from,
        email_reply_to = v_reply,
        email_enabled = p_email_enabled,
        enabled = p_enabled,
        updated_by = v_actor,
        updated_at = now()
    where id = v_link.id
    returning * into v_link;
    v_action := case
      when v_was_enabled is distinct from p_enabled and p_enabled then 'ENABLED'
      when v_was_enabled is distinct from p_enabled and not p_enabled then 'DISABLED'
      else 'UPDATED'
    end;
  end if;

  insert into private.sg_message_link_events (
    link_id, organization_id, actor_user_id, action, reason, previous_empresa_id,
    next_empresa_id, snapshot
  ) values (
    v_link.id, v_link.organization_id, v_actor, v_action, v_reason, v_previous_empresa,
    v_link.empresa_id,
    jsonb_build_object(
      'enabled', v_link.enabled,
      'whatsapp_enabled', v_link.whatsapp_enabled,
      'whatsapp_device_id', v_link.whatsapp_device_id,
      'email_enabled', v_link.email_enabled,
      'email_from_address', v_link.email_from_address
    )
  );
  return v_link.id;
end;
$$;

revoke all on function public.admin_set_sg_message_link(
  text, uuid, uuid, text, uuid, boolean, text, text, boolean, boolean, text
) from public, anon, authenticated;
grant execute on function public.admin_set_sg_message_link(
  text, uuid, uuid, text, uuid, boolean, text, text, boolean, boolean, text
) to authenticated;

-- Audited owner-only WhatsApp test destination for one partner link. Needed
-- only while EVA WhatsApp is in allowlist mode (not globally released). The
-- raw number is hashed with the EVA canonical rule and never stored.
create or replace function public.admin_set_sg_message_destination(
  p_tenant_slug text,
  p_organization_id uuid,
  p_destination text,
  p_active boolean,
  p_max_attempts integer,
  p_valid_hours integer,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_reason text := btrim(p_reason);
  v_link private.sg_message_links%rowtype;
  v_canonical text;
  v_hash text;
  v_expires timestamptz;
begin
  if v_actor is null or not private.eva_is_c_level_owner(v_actor) then
    raise exception 'sg_message_admin_required' using errcode = '42501';
  end if;
  if p_active is null
     or (p_active and (p_max_attempts is null or p_max_attempts not between 1 and 10
       or p_valid_hours is null or p_valid_hours not between 1 and 720)) then
    raise exception 'sg_message_destination_policy_invalid' using errcode = '22023';
  end if;
  if v_reason is null or char_length(v_reason) not between 8 and 500 then
    raise exception 'sg_message_mapping_reason_required' using errcode = '22023';
  end if;
  select * into v_link
  from private.sg_message_links
  where tenant_slug = lower(btrim(p_tenant_slug)) and organization_id = p_organization_id;
  if not found then
    raise exception 'sg_message_link_unavailable' using errcode = '42501';
  end if;
  v_canonical := private.sg_message_canonical_destination('WHATSAPP', p_destination);
  if v_canonical is null then
    raise exception 'sg_message_destination_invalid' using errcode = '22023';
  end if;
  v_hash := encode(extensions.digest(v_canonical, 'sha256'), 'hex');

  if p_active then
    v_expires := now() + make_interval(hours => p_valid_hours);
    insert into private.sg_message_destination_allowlist (
      link_id, organization_id, channel, destination_hash, active, max_attempts,
      used_attempts, expires_at, allowed_by, reason
    ) values (
      v_link.id, v_link.organization_id, 'WHATSAPP', v_hash, true, p_max_attempts,
      0, v_expires, v_actor, v_reason
    )
    on conflict (link_id, channel, destination_hash) do update
      set active = true,
          max_attempts = excluded.max_attempts,
          used_attempts = 0,
          expires_at = excluded.expires_at,
          allowed_by = excluded.allowed_by,
          reason = excluded.reason,
          updated_at = now();
  else
    update private.sg_message_destination_allowlist
    set active = false, allowed_by = v_actor, reason = v_reason, updated_at = now()
    where link_id = v_link.id and channel = 'WHATSAPP' and destination_hash = v_hash;
  end if;

  insert into private.sg_message_link_events (
    link_id, organization_id, actor_user_id, action, reason, previous_empresa_id,
    next_empresa_id, snapshot
  ) values (
    v_link.id, v_link.organization_id, v_actor,
    case when p_active then 'DESTINATION_ALLOWED' else 'DESTINATION_REVOKED' end,
    v_reason, v_link.empresa_id, v_link.empresa_id,
    jsonb_build_object(
      'channel', 'WHATSAPP',
      'destination_hash', v_hash,
      'max_attempts', case when p_active then p_max_attempts else null end,
      'expires_at', v_expires
    )
  );
  return jsonb_build_object('destination_hash', v_hash, 'active', p_active, 'expires_at', v_expires);
end;
$$;

revoke all on function public.admin_set_sg_message_destination(
  text, uuid, text, boolean, integer, integer, text
) from public, anon, authenticated;
grant execute on function public.admin_set_sg_message_destination(
  text, uuid, text, boolean, integer, integer, text
) to authenticated;

commit;
