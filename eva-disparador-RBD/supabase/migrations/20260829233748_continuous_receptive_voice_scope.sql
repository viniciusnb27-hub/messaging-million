begin;

-- A device-wide spontaneous-inbound reply scope is the operator-controlled
-- authority for a receptive channel.  Derive a fresh, one-message ElevenLabs
-- authorization from that scope instead of requiring the operator to arm each
-- caller separately.  The resulting authorization remains tenant/device/
-- conversation bound, expires quickly, and never enables a WhatsApp send by
-- itself.
alter table private.eva_voice_transcription_egress_authorizations
  drop constraint if exists eva_voice_egress_mode_check;
alter table private.eva_voice_transcription_egress_authorizations
  add constraint eva_voice_egress_mode_check
  check (authorization_mode in (
    'synthetic', 'next_inbound', 'next_inbound_conversation', 'receptive_inbound'
  ));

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
    (authorization_mode in ('next_inbound_conversation', 'receptive_inbound')
      and phone_hash is null
      and conversation_id is not null
      and expires_at is not null
      and max_attempts = 1
      and external_effects_enabled = false)
  );

-- Some production histories retained the original non-null synthetic hash
-- check under a generated constraint name.  Keep the nullable format check and
-- remove only the obsolete check that rejects real inbound audio.
do $$
declare
  v_constraint record;
begin
  for v_constraint in
    select candidate.conname
    from pg_catalog.pg_constraint candidate
    where candidate.conrelid =
      'private.eva_voice_transcription_egress_authorizations'::regclass
      and candidate.contype = 'c'
      and pg_catalog.pg_get_constraintdef(candidate.oid)
        like '%synthetic_audio_sha256 ~%'
      and pg_catalog.pg_get_constraintdef(candidate.oid)
        not like '%IS NULL%'
  loop
    execute format(
      'alter table private.eva_voice_transcription_egress_authorizations drop constraint %I',
      v_constraint.conname
    );
  end loop;
end;
$$;

alter table private.eva_voice_transcription_egress_authorizations
  drop constraint if exists eva_voice_transcription_egress_arm_integrity_check;
alter table private.eva_voice_transcription_egress_authorizations
  add constraint eva_voice_transcription_egress_arm_integrity_check check (
    (state = 'draft'
      and transcription_egress_authorized = false
      and armed_at is null and armed_by is null
      and arming_preflight_sha is null and arming_evidence_hash is null
      and revoked_at is null and revoked_reason is null)
    or
    (state = 'armed'
      and transcription_egress_authorized = true
      and armed_at is not null
      and (
        (authorization_mode = 'receptive_inbound' and armed_by is null)
        or
        (authorization_mode <> 'receptive_inbound' and armed_by is not null)
      )
      and arming_preflight_sha ~ '^[0-9a-f]{40}$'
      and arming_evidence_hash ~ '^[0-9a-f]{64}$'
      and revoked_at is null and revoked_reason is null)
    or
    (state = 'revoked'
      and transcription_egress_authorized = false
      and revoked_at is not null
      and char_length(btrim(coalesce(revoked_reason, ''))) between 2 and 240)
  );

create or replace function private.eva_voice_resolve_receptive_inbound_authorization(
  p_empresa_id uuid,
  p_device_id uuid,
  p_idempotency_key_hash text,
  p_conversation_id uuid
)
returns table(authorization_id uuid, synthetic_audio_sha256 text)
language plpgsql
security definer
set search_path = pg_catalog, private, public
as $$
declare
  v_scope_id uuid;
  v_authorization_id uuid;
  v_seed text;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_empresa_id is null or p_device_id is null or p_conversation_id is null
    or p_idempotency_key_hash !~ '^[0-9a-f]{64}$' then
    return;
  end if;

  select scope.id into v_scope_id
  from private.eva_whatsapp_agent_reply_scopes scope
  join public.device_empresa_assignments assignment
    on assignment.device_id = scope.device_id
   and assignment.empresa_id = scope.empresa_id
   and assignment.released_at is null
  join public.conversations conversation
    on conversation.id = p_conversation_id
   and conversation.device_id = scope.device_id
   and conversation.empresa_id = scope.empresa_id
   and conversation.agent_id = scope.agent_id
  join public.agents agent
    on agent.id = conversation.agent_id
   and agent.empresa_id = scope.empresa_id
  where scope.empresa_id = p_empresa_id
    and scope.device_id = p_device_id
    and scope.route_kind = 'spontaneous_inbound'
    and scope.campaign_id is null
    and (scope.conversation_id is null or scope.conversation_id = p_conversation_id)
    and scope.active
    and scope.starts_at <= now()
    and scope.expires_at > now()
    and scope.used_attempts < scope.max_attempts
    and conversation.status = 'active'
    and conversation.agent_paused = false
    and conversation.campaign_id is null
    and conversation.blast_contact_id is null
    and agent.type = 'receptive'
    and agent.status = 'active'
    and private.eva_external_effect_allowed_internal(
      'whatsapp_agent_reply', p_empresa_id
    )
  order by scope.expires_at desc, scope.created_at desc
  limit 1;
  if v_scope_id is null then return; end if;

  v_seed := v_scope_id::text || ':' || p_conversation_id::text || ':' ||
    p_idempotency_key_hash;
  insert into private.eva_voice_transcription_egress_authorizations (
    empresa_id, device_id, conversation_id, idempotency_key_hash,
    synthetic_audio_sha256, max_attempts, used_attempts, state,
    transcription_egress_authorized, external_effects_enabled, reason,
    created_by, armed_at, armed_by, arming_preflight_sha,
    arming_evidence_hash, expires_at, authorization_mode
  ) values (
    p_empresa_id, p_device_id, p_conversation_id, p_idempotency_key_hash,
    null, 1, 0, 'armed', true, false,
    'Áudio inbound sob canal receptivo ativo',
    null, now(), null,
    encode(extensions.digest(v_seed::bytea, 'sha1'), 'hex'),
    encode(extensions.digest(('receptive-inbound:' || v_seed)::bytea, 'sha256'), 'hex'),
    now() + interval '15 minutes', 'receptive_inbound'
  )
  on conflict (empresa_id, device_id, idempotency_key_hash) do nothing
  returning id into v_authorization_id;

  if v_authorization_id is null then
    select authorization_row.id into v_authorization_id
    from private.eva_voice_transcription_egress_authorizations authorization_row
    where authorization_row.empresa_id = p_empresa_id
      and authorization_row.device_id = p_device_id
      and authorization_row.conversation_id = p_conversation_id
      and authorization_row.idempotency_key_hash = p_idempotency_key_hash
      and authorization_row.authorization_mode = 'receptive_inbound'
      and authorization_row.state = 'armed'
      and authorization_row.transcription_egress_authorized
      and authorization_row.external_effects_enabled = false
    limit 1;
  end if;
  if v_authorization_id is null then return; end if;
  return query select v_authorization_id, null::text;
end;
$$;

revoke all on function private.eva_voice_resolve_receptive_inbound_authorization(
  uuid, uuid, text, uuid
) from public, anon, authenticated;
grant execute on function private.eva_voice_resolve_receptive_inbound_authorization(
  uuid, uuid, text, uuid
) to service_role;

create or replace function public.eva_voice_capture_resolve_conversation(
  p_empresa_id uuid,
  p_device_id uuid,
  p_idempotency_key_hash text,
  p_phone_hash text,
  p_conversation_id uuid
)
returns table(authorization_id uuid, synthetic_audio_sha256 text)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  return query
    select *
    from private.eva_voice_transcription_resolve_armed_authorization_for_inbound(
      p_empresa_id, p_device_id, p_idempotency_key_hash, p_phone_hash,
      p_conversation_id
    );
  if found then return; end if;
  return query
    select *
    from private.eva_voice_resolve_receptive_inbound_authorization(
      p_empresa_id, p_device_id, p_idempotency_key_hash, p_conversation_id
    );
end;
$$;

revoke all on function public.eva_voice_capture_resolve_conversation(
  uuid, uuid, text, text, uuid
) from public, anon, authenticated;
grant execute on function public.eva_voice_capture_resolve_conversation(
  uuid, uuid, text, text, uuid
) to service_role;

commit;
