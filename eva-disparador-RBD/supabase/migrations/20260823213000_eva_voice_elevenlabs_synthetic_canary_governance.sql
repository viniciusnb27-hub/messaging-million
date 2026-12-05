-- ElevenLabs synthetic-canary governance only. This migration deliberately
-- cannot transmit audio, enable the provider, expose a secret, or persist raw
-- audio/transcript material. A later provider consumer must separately prove
-- every gate below before it may read an armed authorization.
begin;

create table if not exists private.eva_voice_transcription_canary_authorizations (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  idempotency_key_hash text not null check (idempotency_key_hash ~ '^[0-9a-f]{64}$'),
  synthetic_audio_sha256 text not null check (synthetic_audio_sha256 ~ '^[0-9a-f]{64}$'),
  model_id text not null default 'scribe_v2' check (model_id = 'scribe_v2'),
  max_attempts integer not null default 1 check (max_attempts between 1 and 3),
  used_attempts integer not null default 0 check (used_attempts between 0 and max_attempts),
  state text not null default 'draft' check (state in ('draft', 'armed', 'revoked')),
  provider_network_allowed boolean not null default false check (provider_network_allowed = false),
  external_effects_enabled boolean not null default false check (external_effects_enabled = false),
  reason text not null check (char_length(btrim(reason)) between 2 and 240),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  armed_at timestamptz,
  armed_by uuid references auth.users(id) on delete set null,
  arming_preflight_sha text,
  arming_evidence_hash text,
  revoked_at timestamptz,
  revoked_reason text,
  constraint eva_voice_transcription_canary_arm_integrity_check check (
    (state = 'draft' and armed_at is null and armed_by is null
      and arming_preflight_sha is null and arming_evidence_hash is null
      and revoked_at is null and revoked_reason is null)
    or (state = 'armed' and armed_at is not null and armed_by is not null
      and arming_preflight_sha ~ '^[0-9a-f]{40}$'
      and arming_evidence_hash ~ '^[0-9a-f]{64}$'
      and revoked_at is null and revoked_reason is null)
    or (state = 'revoked' and revoked_at is not null
      and char_length(btrim(coalesce(revoked_reason, ''))) between 2 and 240)
  ),
  unique (empresa_id, idempotency_key_hash)
);

alter table private.eva_voice_transcription_canary_authorizations enable row level security;
revoke all on private.eva_voice_transcription_canary_authorizations
  from public, anon, authenticated, service_role;

comment on table private.eva_voice_transcription_canary_authorizations is
  'Service-only, tenant-scoped synthetic-audio canary authorization. Hashes and evidence only; no raw audio, transcript, URL, credential, or provider permission is stored.';
comment on column private.eva_voice_transcription_canary_authorizations.provider_network_allowed is
  'Intentionally constrained false. Arming an authorization is not permission to call ElevenLabs.';

create or replace function private.eva_voice_transcription_canary_authorize(
  p_empresa_id uuid,
  p_idempotency_key_hash text,
  p_synthetic_audio_sha256 text,
  p_max_attempts integer,
  p_reason text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_existing private.eva_voice_transcription_canary_authorizations%rowtype;
  v_id uuid;
begin
  if (select auth.role()) is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_empresa_id is null
    or p_idempotency_key_hash !~ '^[0-9a-f]{64}$'
    or p_synthetic_audio_sha256 !~ '^[0-9a-f]{64}$'
    or p_max_attempts not between 1 and 3
    or char_length(btrim(coalesce(p_reason, ''))) not between 2 and 240 then
    raise exception 'invalid_voice_transcription_canary_scope' using errcode = '22023';
  end if;
  if not exists (
    select 1 from public.crm_empresas empresa
    where empresa.id = p_empresa_id and empresa.active
  ) then
    raise exception 'voice_transcription_canary_empresa_inactive' using errcode = '22023';
  end if;

  insert into private.eva_voice_transcription_canary_authorizations (
    empresa_id, idempotency_key_hash, synthetic_audio_sha256, max_attempts, reason, created_by
  ) values (
    p_empresa_id, p_idempotency_key_hash, p_synthetic_audio_sha256, p_max_attempts,
    btrim(p_reason), auth.uid()
  ) on conflict (empresa_id, idempotency_key_hash) do nothing
  returning id into v_id;
  if v_id is not null then return v_id; end if;

  select * into v_existing
  from private.eva_voice_transcription_canary_authorizations authorization_row
  where authorization_row.empresa_id = p_empresa_id
    and authorization_row.idempotency_key_hash = p_idempotency_key_hash
  for update;
  if v_existing.state = 'revoked'
    or v_existing.synthetic_audio_sha256 <> p_synthetic_audio_sha256
    or v_existing.max_attempts <> p_max_attempts
    or v_existing.reason <> btrim(p_reason) then
    raise exception 'voice_transcription_canary_scope_conflict' using errcode = '55000';
  end if;
  return v_existing.id;
end;
$$;

create or replace function private.eva_voice_transcription_canary_arm(
  p_authorization_id uuid,
  p_preflight_sha text,
  p_evidence_hash text
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_authorization private.eva_voice_transcription_canary_authorizations%rowtype;
begin
  if (select auth.role()) is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_authorization_id is null
    or p_preflight_sha !~ '^[0-9a-f]{40}$'
    or p_evidence_hash !~ '^[0-9a-f]{64}$' then
    raise exception 'invalid_voice_transcription_canary_arm_evidence' using errcode = '22023';
  end if;
  if auth.uid() is null then
    raise exception 'voice_transcription_canary_human_actor_required' using errcode = '42501';
  end if;

  select * into v_authorization
  from private.eva_voice_transcription_canary_authorizations authorization_row
  where authorization_row.id = p_authorization_id
  for update;
  if not found then raise exception 'voice_transcription_canary_not_found' using errcode = '22023'; end if;
  if v_authorization.state = 'revoked' then raise exception 'voice_transcription_canary_revoked' using errcode = '55000'; end if;
  if v_authorization.state = 'armed' then
    if v_authorization.arming_preflight_sha = p_preflight_sha
      and v_authorization.arming_evidence_hash = p_evidence_hash then return true; end if;
    raise exception 'voice_transcription_canary_arm_scope_conflict' using errcode = '55000';
  end if;

  update private.eva_voice_transcription_canary_authorizations authorization_row
  set state = 'armed', armed_at = now(), armed_by = auth.uid(),
      arming_preflight_sha = p_preflight_sha, arming_evidence_hash = p_evidence_hash
  where authorization_row.id = p_authorization_id and authorization_row.state = 'draft';

  insert into public.eva_event_ledger(
    empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id
  ) values (
    v_authorization.empresa_id, 'voice.transcription_canary', p_authorization_id,
    'voice.transcription_canary.armed', 'CLEVEL_DECISION',
    jsonb_build_object(
      'idempotencyKeyHash', v_authorization.idempotency_key_hash,
      'syntheticAudioSha256', v_authorization.synthetic_audio_sha256,
      'modelId', v_authorization.model_id,
      'maxAttempts', v_authorization.max_attempts,
      'providerNetworkAllowed', false,
      'externalEffectsEnabled', false,
      'providerCalled', false
    ), auth.uid()
  );
  return true;
end;
$$;

create or replace function private.eva_voice_transcription_canary_status(
  p_authorization_id uuid
)
returns table(
  authorization_id uuid,
  empresa_id uuid,
  state text,
  max_attempts integer,
  used_attempts integer,
  provider_network_allowed boolean,
  external_effects_enabled boolean,
  provider_call_allowed boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select authorization_row.id, authorization_row.empresa_id, authorization_row.state,
    authorization_row.max_attempts, authorization_row.used_attempts,
    authorization_row.provider_network_allowed, authorization_row.external_effects_enabled,
    false
  from private.eva_voice_transcription_canary_authorizations authorization_row
  where authorization_row.id = p_authorization_id;
$$;

revoke all on function private.eva_voice_transcription_canary_authorize(uuid, text, text, integer, text)
  from public, anon, authenticated;
grant execute on function private.eva_voice_transcription_canary_authorize(uuid, text, text, integer, text)
  to service_role;
revoke all on function private.eva_voice_transcription_canary_arm(uuid, text, text)
  from public, anon, authenticated;
grant execute on function private.eva_voice_transcription_canary_arm(uuid, text, text) to service_role;
revoke all on function private.eva_voice_transcription_canary_status(uuid)
  from public, anon, authenticated;
grant execute on function private.eva_voice_transcription_canary_status(uuid) to service_role;

commit;
