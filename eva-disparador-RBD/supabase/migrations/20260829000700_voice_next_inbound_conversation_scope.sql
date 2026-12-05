begin;

-- WhatsApp may report an inbound contact through an LID instead of its
-- MSISDN.  A one-shot voice authorization therefore has a second, stricter
-- form: it is pinned to the already resolved EVA conversation as well as the
-- device and empresa.  This remains an egress authorization only; it does
-- not enable a provider or permit an outbound reply.
alter table private.eva_voice_transcription_egress_authorizations
  add column if not exists conversation_id uuid references public.conversations(id) on delete restrict;

alter table private.eva_voice_transcription_egress_authorizations
  drop constraint if exists eva_voice_egress_mode_check;
alter table private.eva_voice_transcription_egress_authorizations
  add constraint eva_voice_egress_mode_check
  check (authorization_mode in ('synthetic', 'next_inbound', 'next_inbound_conversation'));

alter table private.eva_voice_transcription_egress_authorizations
  drop constraint if exists eva_voice_egress_next_scope_check;
alter table private.eva_voice_transcription_egress_authorizations
  add constraint eva_voice_egress_next_scope_check check (
    (authorization_mode = 'synthetic'
      and phone_hash is null
      and conversation_id is null)
    or
    (authorization_mode = 'next_inbound'
      and phone_hash ~ '^[0-9a-f]{64}$'
      and conversation_id is null
      and expires_at is not null
      and max_attempts = 1
      and external_effects_enabled = false)
    or
    (authorization_mode = 'next_inbound_conversation'
      and phone_hash is null
      and conversation_id is not null
      and expires_at is not null
      and max_attempts = 1
      and external_effects_enabled = false)
  );

create index if not exists eva_voice_egress_next_inbound_conversation_armed_idx
  on private.eva_voice_transcription_egress_authorizations
    (empresa_id, device_id, conversation_id, expires_at asc)
  where state = 'armed' and authorization_mode = 'next_inbound_conversation';

-- Keep the existing four-argument resolver for already-deployed callers.
-- The five-argument overload is used by the capture path and does not hash or
-- compare an LID.  It can only consume an authorization whose conversation is
-- exactly the inbound conversation resolved by EVA.
create or replace function private.eva_voice_transcription_resolve_armed_authorization_for_inbound(
  p_empresa_id uuid,
  p_device_id uuid,
  p_idempotency_key_hash text,
  p_phone_hash text,
  p_conversation_id uuid
)
returns table(authorization_id uuid, synthetic_audio_sha256 text)
language plpgsql security definer set search_path = pg_catalog, private, public as $$
declare
  v_next private.eva_voice_transcription_egress_authorizations%rowtype;
begin
  if auth.role() <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;

  return query
    select a.id, a.synthetic_audio_sha256
    from private.eva_voice_transcription_egress_authorizations a
    where a.empresa_id = p_empresa_id
      and a.device_id = p_device_id
      and a.state = 'armed'
      and a.transcription_egress_authorized
      and a.external_effects_enabled = false
      and a.used_attempts < a.max_attempts
      and a.authorization_mode = 'synthetic'
      and a.idempotency_key_hash = p_idempotency_key_hash;
  if found then return; end if;

  select a.* into v_next
    from private.eva_voice_transcription_egress_authorizations a
    join public.conversations c
      on c.id = a.conversation_id
     and c.device_id = p_device_id
    where a.empresa_id = p_empresa_id
      and a.device_id = p_device_id
      and a.state = 'armed'
      and a.transcription_egress_authorized
      and a.external_effects_enabled = false
      and a.used_attempts < a.max_attempts
      and a.authorization_mode = 'next_inbound_conversation'
      and a.conversation_id = p_conversation_id
      and a.expires_at > now()
    order by a.created_at asc
    limit 1
    for update of a skip locked;
  if found then
    update private.eva_voice_transcription_egress_authorizations
       set idempotency_key_hash = p_idempotency_key_hash
     where id = v_next.id;
    return query select v_next.id, null::text;
    return;
  end if;

  -- Retain the original, hash-bound canary behaviour while callers migrate.
  select a.* into v_next
    from private.eva_voice_transcription_egress_authorizations a
    where a.empresa_id = p_empresa_id
      and a.device_id = p_device_id
      and a.state = 'armed'
      and a.transcription_egress_authorized
      and a.external_effects_enabled = false
      and a.used_attempts < a.max_attempts
      and a.authorization_mode = 'next_inbound'
      and a.phone_hash = p_phone_hash
      and a.expires_at > now()
    order by a.created_at asc
    limit 1
    for update skip locked;
  if not found then return; end if;

  update private.eva_voice_transcription_egress_authorizations
     set idempotency_key_hash = p_idempotency_key_hash
   where id = v_next.id;
  return query select v_next.id, null::text;
end;
$$;
revoke all on function private.eva_voice_transcription_resolve_armed_authorization_for_inbound(uuid, uuid, text, text, uuid)
  from public, anon, authenticated;
grant execute on function private.eva_voice_transcription_resolve_armed_authorization_for_inbound(uuid, uuid, text, text, uuid)
  to service_role;

create or replace function public.eva_voice_transcription_service_resolve_armed_authorization_for_inbound(
  p_empresa_id uuid,
  p_device_id uuid,
  p_idempotency_key_hash text,
  p_phone_hash text,
  p_conversation_id uuid
)
returns table(authorization_id uuid, synthetic_audio_sha256 text)
language plpgsql security definer set search_path = '' as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  return query select *
    from private.eva_voice_transcription_resolve_armed_authorization_for_inbound(
      p_empresa_id, p_device_id, p_idempotency_key_hash, p_phone_hash, p_conversation_id
    );
end;
$$;
revoke all on function public.eva_voice_transcription_service_resolve_armed_authorization_for_inbound(uuid, uuid, text, text, uuid)
  from public, anon, authenticated;
grant execute on function public.eva_voice_transcription_service_resolve_armed_authorization_for_inbound(uuid, uuid, text, text, uuid)
  to service_role;

create or replace function private.eva_voice_transcription_egress_arm_next_inbound_conversation_for_actor(
  p_actor_user_id uuid,
  p_empresa_id uuid,
  p_device_id uuid,
  p_conversation_id uuid,
  p_ttl_seconds integer,
  p_reason text
)
returns uuid
language plpgsql security definer set search_path = pg_catalog, private, public as $$
declare
  v_id uuid;
  v_nonce text := gen_random_uuid()::text || clock_timestamp()::text;
begin
  if auth.role() <> 'service_role'
     or p_actor_user_id is null
     or not private.eva_is_c_level_owner(p_actor_user_id) then
    raise exception 'eva_c_level_owner_required' using errcode = '42501';
  end if;
  if p_empresa_id is null or p_device_id is null or p_conversation_id is null
     or p_ttl_seconds not between 60 and 900
     or char_length(btrim(coalesce(p_reason, ''))) not between 8 and 240 then
    raise exception 'invalid_voice_transcription_next_inbound_conversation_scope' using errcode = '22023';
  end if;
  if not exists (
    select 1 from public.device_empresa_assignments assignment
    where assignment.device_id = p_device_id
      and assignment.empresa_id = p_empresa_id
      and assignment.released_at is null
  ) or not exists (
    select 1 from public.conversations conversation
    where conversation.id = p_conversation_id
      and conversation.device_id = p_device_id
      and conversation.status = 'active'
  ) then
    raise exception 'voice_transcription_egress_conversation_device_empresa_mismatch' using errcode = '42501';
  end if;
  if exists (
    select 1
    from private.eva_voice_transcription_egress_authorizations authorization_row
    where authorization_row.empresa_id = p_empresa_id
      and authorization_row.device_id = p_device_id
      and authorization_row.conversation_id = p_conversation_id
      and authorization_row.authorization_mode = 'next_inbound_conversation'
      and authorization_row.state = 'armed'
      and authorization_row.used_attempts < authorization_row.max_attempts
      and authorization_row.expires_at > now()
  ) then
    raise exception 'voice_transcription_egress_conversation_already_armed' using errcode = '55000';
  end if;

  insert into private.eva_voice_transcription_egress_authorizations (
    empresa_id, device_id, conversation_id, idempotency_key_hash,
    synthetic_audio_sha256, max_attempts, reason, created_by, phone_hash,
    expires_at, authorization_mode, state, transcription_egress_authorized,
    armed_at, armed_by, arming_preflight_sha, arming_evidence_hash
  ) values (
    p_empresa_id, p_device_id, p_conversation_id, encode(sha256(v_nonce::bytea), 'hex'),
    null, 1, btrim(p_reason), p_actor_user_id, null,
    now() + make_interval(secs => p_ttl_seconds), 'next_inbound_conversation', 'armed', true,
    now(), p_actor_user_id, encode(extensions.digest(v_nonce::bytea, 'sha1'), 'hex'),
    encode(sha256((p_empresa_id::text || ':' || p_device_id::text || ':' || p_conversation_id::text || ':' || v_nonce)::bytea), 'hex')
  ) returning id into v_id;
  return v_id;
end;
$$;
revoke all on function private.eva_voice_transcription_egress_arm_next_inbound_conversation_for_actor(uuid, uuid, uuid, uuid, integer, text)
  from public, anon, authenticated;
grant execute on function private.eva_voice_transcription_egress_arm_next_inbound_conversation_for_actor(uuid, uuid, uuid, uuid, integer, text)
  to service_role;

create or replace function public.eva_voice_transcription_arm_next_inbound_conversation_for_actor(
  p_actor_user_id uuid,
  p_empresa_id uuid,
  p_device_id uuid,
  p_conversation_id uuid,
  p_ttl_seconds integer,
  p_reason text
)
returns uuid
language sql security definer set search_path = '' as $$
  select private.eva_voice_transcription_egress_arm_next_inbound_conversation_for_actor(
    p_actor_user_id, p_empresa_id, p_device_id, p_conversation_id, p_ttl_seconds, p_reason
  )
$$;
revoke all on function public.eva_voice_transcription_arm_next_inbound_conversation_for_actor(uuid, uuid, uuid, uuid, integer, text)
  from public, anon, authenticated;
grant execute on function public.eva_voice_transcription_arm_next_inbound_conversation_for_actor(uuid, uuid, uuid, uuid, integer, text)
  to service_role;

-- The C-Level UI already holds a reviewed test phone. Resolve it here, before
-- the webhook receives the provider LID, and pin the resulting EVA
-- conversation.  The raw phone never becomes part of the egress record.
create or replace function private.eva_voice_transcription_arm_next_inbound_conversation_for_actor_by_phone(
  p_actor_user_id uuid,
  p_empresa_id uuid,
  p_device_id uuid,
  p_phone_hash text,
  p_ttl_seconds integer,
  p_reason text
)
returns uuid
language plpgsql security definer set search_path = pg_catalog, private, public as $$
declare
  v_conversation_id uuid;
  v_count integer;
begin
  if auth.role() <> 'service_role'
     or p_actor_user_id is null
     or not private.eva_is_c_level_owner(p_actor_user_id) then
    raise exception 'eva_c_level_owner_required' using errcode = '42501';
  end if;
  if p_phone_hash !~ '^[0-9a-f]{64}$' then
    raise exception 'invalid_voice_transcription_next_inbound_conversation_scope' using errcode = '22023';
  end if;
  select count(*), (array_agg(c.id order by c.id))[1]
    into v_count, v_conversation_id
  from public.conversations c
  where c.device_id = p_device_id
    and c.status = 'active'
    and c.campaign_id is null
    and c.blast_contact_id is null
    and encode(extensions.digest(private.eva_canonical_blast_contact_phone_strict(c.contact_number), 'sha256'), 'hex') = p_phone_hash;
  if v_count <> 1 then
    raise exception 'voice_transcription_egress_conversation_ambiguous' using errcode = '55000';
  end if;
  return private.eva_voice_transcription_egress_arm_next_inbound_conversation_for_actor(
    p_actor_user_id, p_empresa_id, p_device_id, v_conversation_id, p_ttl_seconds, p_reason
  );
end;
$$;
revoke all on function private.eva_voice_transcription_arm_next_inbound_conversation_for_actor_by_phone(uuid, uuid, uuid, text, integer, text)
  from public, anon, authenticated;
grant execute on function private.eva_voice_transcription_arm_next_inbound_conversation_for_actor_by_phone(uuid, uuid, uuid, text, integer, text)
  to service_role;

create or replace function public.eva_voice_transcription_arm_next_inbound_conversation_for_actor_by_phone(
  p_actor_user_id uuid,
  p_empresa_id uuid,
  p_device_id uuid,
  p_phone_hash text,
  p_ttl_seconds integer,
  p_reason text
)
returns uuid
language sql security definer set search_path = '' as $$
  select private.eva_voice_transcription_arm_next_inbound_conversation_for_actor_by_phone(
    p_actor_user_id, p_empresa_id, p_device_id, p_phone_hash, p_ttl_seconds, p_reason
  )
$$;
revoke all on function public.eva_voice_transcription_arm_next_inbound_conversation_for_actor_by_phone(uuid, uuid, uuid, text, integer, text)
  from public, anon, authenticated;
grant execute on function public.eva_voice_transcription_arm_next_inbound_conversation_for_actor_by_phone(uuid, uuid, uuid, text, integer, text)
  to service_role;

commit;
