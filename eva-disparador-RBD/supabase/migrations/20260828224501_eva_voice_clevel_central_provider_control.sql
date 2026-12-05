-- C-Level control plane for the single EVA ElevenLabs integration.
--
-- The provider credential remains an EVA runtime secret. empresa_id/device_id
-- only isolate the inbound message and never select or own a provider key.
-- This migration creates no authorization rows and enables no provider egress.

begin;

alter table private.eva_voice_transcription_egress_authorizations
  add column if not exists revoked_by uuid references auth.users(id) on delete set null;

comment on column private.eva_voice_transcription_egress_authorizations.revoked_by is
  'Audited single-EVA C-Level actor; never a tenant or franchise provider owner.';

create or replace function private.eva_voice_transcription_egress_prepare_for_actor(
  p_actor_user_id uuid,
  p_empresa_id uuid,
  p_device_id uuid,
  p_idempotency_key_hash text,
  p_synthetic_audio_sha256 text,
  p_max_attempts integer,
  p_reason text
)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog, private, public
as $$
declare
  v_existing private.eva_voice_transcription_egress_authorizations%rowtype;
  v_id uuid;
begin
  if (select auth.role()) is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_actor_user_id is null or not private.eva_is_c_level_owner(p_actor_user_id) then
    raise exception 'eva_c_level_owner_required' using errcode = '42501';
  end if;
  if p_empresa_id is null or p_device_id is null
    or p_idempotency_key_hash !~ '^[0-9a-f]{64}$'
    or p_synthetic_audio_sha256 !~ '^[0-9a-f]{64}$'
    or p_max_attempts not between 1 and 3
    or char_length(btrim(coalesce(p_reason, ''))) not between 2 and 240 then
    raise exception 'invalid_voice_transcription_egress_scope' using errcode = '22023';
  end if;
  if not exists (
    select 1
    from public.crm_empresas empresa
    where empresa.id = p_empresa_id and empresa.active
  ) then
    raise exception 'voice_transcription_egress_empresa_inactive' using errcode = '22023';
  end if;
  if not exists (
    select 1
    from public.device_empresa_assignments assignment_row
    where assignment_row.device_id = p_device_id
      and assignment_row.empresa_id = p_empresa_id
      and assignment_row.released_at is null
  ) then
    raise exception 'voice_transcription_egress_device_empresa_mismatch' using errcode = '42501';
  end if;

  insert into private.eva_voice_transcription_egress_authorizations (
    empresa_id, device_id, idempotency_key_hash, synthetic_audio_sha256,
    max_attempts, reason, created_by
  ) values (
    p_empresa_id, p_device_id, p_idempotency_key_hash, p_synthetic_audio_sha256,
    p_max_attempts, btrim(p_reason), p_actor_user_id
  )
  on conflict (empresa_id, device_id, idempotency_key_hash) do nothing
  returning id into v_id;

  if v_id is not null then
    return v_id;
  end if;

  select * into v_existing
  from private.eva_voice_transcription_egress_authorizations authorization_row
  where authorization_row.empresa_id = p_empresa_id
    and authorization_row.device_id = p_device_id
    and authorization_row.idempotency_key_hash = p_idempotency_key_hash
  for update;

  if v_existing.state = 'revoked'
    or v_existing.synthetic_audio_sha256 <> p_synthetic_audio_sha256
    or v_existing.max_attempts <> p_max_attempts
    or v_existing.reason <> btrim(p_reason)
    or v_existing.created_by <> p_actor_user_id then
    raise exception 'voice_transcription_egress_scope_conflict' using errcode = '55000';
  end if;
  return v_existing.id;
end;
$$;

create or replace function private.eva_voice_transcription_egress_arm_for_actor(
  p_actor_user_id uuid,
  p_authorization_id uuid,
  p_preflight_sha text,
  p_evidence_hash text
)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog, private, public
as $$
declare
  v_authorization private.eva_voice_transcription_egress_authorizations%rowtype;
begin
  if (select auth.role()) is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_actor_user_id is null or not private.eva_is_c_level_owner(p_actor_user_id) then
    raise exception 'eva_c_level_owner_required' using errcode = '42501';
  end if;
  if p_authorization_id is null
    or p_preflight_sha !~ '^[0-9a-f]{40}$'
    or p_evidence_hash !~ '^[0-9a-f]{64}$' then
    raise exception 'invalid_voice_transcription_egress_arm_evidence' using errcode = '22023';
  end if;

  select * into v_authorization
  from private.eva_voice_transcription_egress_authorizations authorization_row
  where authorization_row.id = p_authorization_id
  for update;
  if not found then
    raise exception 'voice_transcription_egress_not_found' using errcode = '22023';
  end if;
  if v_authorization.state = 'revoked' then
    raise exception 'voice_transcription_egress_revoked' using errcode = '55000';
  end if;
  if v_authorization.created_by <> p_actor_user_id then
    raise exception 'voice_transcription_egress_actor_mismatch' using errcode = '42501';
  end if;
  if not exists (
    select 1
    from public.device_empresa_assignments assignment_row
    where assignment_row.device_id = v_authorization.device_id
      and assignment_row.empresa_id = v_authorization.empresa_id
      and assignment_row.released_at is null
  ) then
    raise exception 'voice_transcription_egress_device_released' using errcode = '42501';
  end if;
  if v_authorization.state = 'armed' then
    if v_authorization.arming_preflight_sha = p_preflight_sha
      and v_authorization.arming_evidence_hash = p_evidence_hash
      and v_authorization.armed_by = p_actor_user_id then
      return true;
    end if;
    raise exception 'voice_transcription_egress_arm_scope_conflict' using errcode = '55000';
  end if;

  update private.eva_voice_transcription_egress_authorizations authorization_row
  set state = 'armed',
      transcription_egress_authorized = true,
      armed_at = now(),
      armed_by = p_actor_user_id,
      arming_preflight_sha = p_preflight_sha,
      arming_evidence_hash = p_evidence_hash
  where authorization_row.id = p_authorization_id
    and authorization_row.state = 'draft'
    and authorization_row.external_effects_enabled = false;
  return found;
end;
$$;

create or replace function private.eva_voice_transcription_egress_revoke_for_actor(
  p_actor_user_id uuid,
  p_authorization_id uuid,
  p_reason text
)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog, private, public
as $$
begin
  if (select auth.role()) is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_actor_user_id is null or not private.eva_is_c_level_owner(p_actor_user_id) then
    raise exception 'eva_c_level_owner_required' using errcode = '42501';
  end if;
  if p_authorization_id is null
    or char_length(btrim(coalesce(p_reason, ''))) not between 2 and 240 then
    raise exception 'invalid_voice_transcription_egress_revoke' using errcode = '22023';
  end if;

  update private.eva_voice_transcription_egress_authorizations authorization_row
  set state = 'revoked',
      transcription_egress_authorized = false,
      revoked_at = now(),
      revoked_by = p_actor_user_id,
      revoked_reason = btrim(p_reason)
  where authorization_row.id = p_authorization_id
    and authorization_row.state in ('draft', 'armed');
  return found;
end;
$$;

create or replace function private.eva_voice_transcription_resolve_armed_authorization(
  p_empresa_id uuid,
  p_device_id uuid,
  p_idempotency_key_hash text
)
returns table (authorization_id uuid, synthetic_audio_sha256 text)
language plpgsql
stable
security definer
set search_path = pg_catalog, private, public
as $$
begin
  if (select auth.role()) is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_empresa_id is null or p_device_id is null
    or p_idempotency_key_hash !~ '^[0-9a-f]{64}$' then
    raise exception 'invalid_voice_transcription_egress_scope' using errcode = '22023';
  end if;

  return query
  select authorization_row.id, authorization_row.synthetic_audio_sha256
  from private.eva_voice_transcription_egress_authorizations authorization_row
  join public.device_empresa_assignments assignment_row
    on assignment_row.device_id = authorization_row.device_id
   and assignment_row.empresa_id = authorization_row.empresa_id
   and assignment_row.released_at is null
  where authorization_row.empresa_id = p_empresa_id
    and authorization_row.device_id = p_device_id
    and authorization_row.idempotency_key_hash = p_idempotency_key_hash
    and authorization_row.state = 'armed'
    and authorization_row.transcription_egress_authorized = true
    and authorization_row.external_effects_enabled = false
    and authorization_row.used_attempts < authorization_row.max_attempts;
end;
$$;

-- Retire the old service-role-plus-auth.uid() authoring path. Worker-only
-- consumption remains service-role scoped through its unchanged function.
revoke all on function private.eva_voice_transcription_egress_authorize(uuid, uuid, text, text, integer, text)
  from public, anon, authenticated, service_role;
revoke all on function private.eva_voice_transcription_egress_arm(uuid, text, text)
  from public, anon, authenticated, service_role;

revoke all on function private.eva_voice_transcription_egress_prepare_for_actor(uuid, uuid, uuid, text, text, integer, text)
  from public, anon, authenticated;
grant execute on function private.eva_voice_transcription_egress_prepare_for_actor(uuid, uuid, uuid, text, text, integer, text)
  to service_role;
revoke all on function private.eva_voice_transcription_egress_arm_for_actor(uuid, uuid, text, text)
  from public, anon, authenticated;
grant execute on function private.eva_voice_transcription_egress_arm_for_actor(uuid, uuid, text, text)
  to service_role;
revoke all on function private.eva_voice_transcription_egress_revoke_for_actor(uuid, uuid, text)
  from public, anon, authenticated;
grant execute on function private.eva_voice_transcription_egress_revoke_for_actor(uuid, uuid, text)
  to service_role;
revoke all on function private.eva_voice_transcription_resolve_armed_authorization(uuid, uuid, text)
  from public, anon, authenticated;
grant execute on function private.eva_voice_transcription_resolve_armed_authorization(uuid, uuid, text)
  to service_role;

commit;
