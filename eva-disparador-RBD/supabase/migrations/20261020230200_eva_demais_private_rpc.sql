-- elevenlabs-voice-control, eva-public-data, eva-public-data-config,
-- asaas-nominal-pix and eva-voice-library-render stop reaching the private schema
-- through PostgREST.
--
-- Production PostgREST exposes only public and graphql_public, so their
-- supabase-js `.schema("private")` calls answered 406 PGRST106: the C-Level voice
-- control could not prepare, arm or revoke an authorization, every public-data
-- lookup failed with evidence_registry_unavailable, the BrasilAPI settings
-- screen could not load or save, and the C-Level owner check of the nominal PIX
-- and voice-library tools always denied. The private schema stays unexposed: one public
-- RPC per operation, SECURITY DEFINER with an empty search_path and fully
-- qualified names, executable only by service_role. The voice wrappers delegate
-- to the existing private functions (same checks, errors and auth.role() gate).
-- product-sso-handoff uses the existing public.eva_product_control_handoff_issue
-- and needs nothing here. No table, flag, secret or provider changes.

begin;

-- elevenlabs-voice-control: prepare / arm / revoke for the audited C-Level actor.
create or replace function public.eva_voice_egress_prepare_for_actor(
  p_actor_user_id uuid,
  p_empresa_id uuid,
  p_device_id uuid,
  p_idempotency_key_hash text,
  p_synthetic_audio_sha256 text,
  p_max_attempts integer,
  p_reason text
) returns uuid
language sql
security definer
set search_path = ''
as $$
  select private.eva_voice_transcription_egress_prepare_for_actor(
    p_actor_user_id, p_empresa_id, p_device_id, p_idempotency_key_hash,
    p_synthetic_audio_sha256, p_max_attempts, p_reason
  );
$$;

create or replace function public.eva_voice_egress_arm_for_actor(
  p_actor_user_id uuid,
  p_authorization_id uuid,
  p_preflight_sha text,
  p_evidence_hash text
) returns boolean
language sql
security definer
set search_path = ''
as $$
  select private.eva_voice_transcription_egress_arm_for_actor(
    p_actor_user_id, p_authorization_id, p_preflight_sha, p_evidence_hash
  );
$$;

create or replace function public.eva_voice_egress_revoke_for_actor(
  p_actor_user_id uuid,
  p_authorization_id uuid,
  p_reason text
) returns boolean
language sql
security definer
set search_path = ''
as $$
  select private.eva_voice_transcription_egress_revoke_for_actor(
    p_actor_user_id, p_authorization_id, p_reason
  );
$$;

-- eva-public-data: provenance receipt, upsert by evidence_id (same columns the
-- Edge upsert sent).
create or replace function public.eva_public_data_record_provenance(
  p_row jsonb
) returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_row is null or jsonb_typeof(p_row) <> 'object' then
    raise exception 'public_data_provenance_invalid' using errcode = '22023';
  end if;

  insert into private.eva_public_data_provenance (
    evidence_id, empresa_id, capability, subject_hash, source_class, source_id, authority,
    retrieved_at, fresh_until, normalization_version, confidence, trace_id, conflicts, warnings
  )
  select
    row_data.evidence_id, row_data.empresa_id, row_data.capability, row_data.subject_hash,
    row_data.source_class, row_data.source_id, row_data.authority, row_data.retrieved_at,
    row_data.fresh_until, row_data.normalization_version, row_data.confidence, row_data.trace_id,
    row_data.conflicts, row_data.warnings
  from jsonb_populate_record(null::private.eva_public_data_provenance, p_row) row_data
  on conflict (evidence_id) do update set
    empresa_id = excluded.empresa_id,
    capability = excluded.capability,
    subject_hash = excluded.subject_hash,
    source_class = excluded.source_class,
    source_id = excluded.source_id,
    authority = excluded.authority,
    retrieved_at = excluded.retrieved_at,
    fresh_until = excluded.fresh_until,
    normalization_version = excluded.normalization_version,
    confidence = excluded.confidence,
    trace_id = excluded.trace_id,
    conflicts = excluded.conflicts,
    warnings = excluded.warnings;
end;
$$;

-- eva-public-data: normalized cache, upsert by (empresa_id, capability, subject_hash).
create or replace function public.eva_public_data_store_cache(
  p_row jsonb
) returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_row is null or jsonb_typeof(p_row) <> 'object' then
    raise exception 'public_data_cache_invalid' using errcode = '22023';
  end if;

  insert into private.eva_public_data_cache (
    empresa_id, capability, subject_hash, normalized_value, evidence_id, source_id,
    retrieved_at, fresh_until, stale_until, updated_at
  )
  select
    row_data.empresa_id, row_data.capability, row_data.subject_hash, row_data.normalized_value,
    row_data.evidence_id, row_data.source_id, row_data.retrieved_at, row_data.fresh_until,
    row_data.stale_until, row_data.updated_at
  from jsonb_populate_record(null::private.eva_public_data_cache, p_row) row_data
  on conflict (empresa_id, capability, subject_hash) do update set
    normalized_value = excluded.normalized_value,
    evidence_id = excluded.evidence_id,
    source_id = excluded.source_id,
    retrieved_at = excluded.retrieved_at,
    fresh_until = excluded.fresh_until,
    stale_until = excluded.stale_until,
    updated_at = excluded.updated_at;
end;
$$;

-- eva-public-data-config: the BRASILAPI settings of one operation, or null.
create or replace function public.eva_public_data_provider_config_read(
  p_empresa_id uuid
) returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'provider_id', config.provider_id,
    'mode', config.mode,
    'timeout_ms', config.timeout_ms,
    'max_retries', config.max_retries,
    'circuit_failure_threshold', config.circuit_failure_threshold,
    'circuit_cooldown_seconds', config.circuit_cooldown_seconds,
    'stale_cache_allowed', config.stale_cache_allowed,
    'kill_switch_reason', config.kill_switch_reason,
    'updated_at', config.updated_at
  )
  from private.eva_public_data_provider_config config
  where config.provider_id = 'BRASILAPI'
    and config.empresa_id = p_empresa_id;
$$;

-- eva-public-data-config: save the full BRASILAPI settings (the Edge merges the
-- defaults with the request), upsert by (provider_id, empresa_id).
-- endpoint_origin is NOT NULL and its check allows only the BrasilAPI origin; the
-- old PostgREST upsert omitted it, so every save failed the NOT NULL check (an
-- INSERT ... ON CONFLICT checks it before the conflict). It is set here and never
-- updated.
create or replace function public.eva_public_data_provider_config_save(
  p_empresa_id uuid,
  p_config jsonb,
  p_updated_by uuid
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_saved private.eva_public_data_provider_config;
begin
  if p_empresa_id is null or p_config is null or jsonb_typeof(p_config) <> 'object' then
    raise exception 'public_data_config_invalid' using errcode = '22023';
  end if;

  insert into private.eva_public_data_provider_config (
    provider_id, empresa_id, endpoint_origin, mode, timeout_ms, max_retries, circuit_failure_threshold,
    circuit_cooldown_seconds, stale_cache_allowed, kill_switch_reason, updated_by, updated_at
  ) values (
    'BRASILAPI',
    p_empresa_id,
    'https://brasilapi.com.br',
    p_config->>'mode',
    (p_config->>'timeout_ms')::integer,
    (p_config->>'max_retries')::integer,
    (p_config->>'circuit_failure_threshold')::integer,
    (p_config->>'circuit_cooldown_seconds')::integer,
    (p_config->>'stale_cache_allowed')::boolean,
    p_config->>'kill_switch_reason',
    p_updated_by,
    pg_catalog.now()
  )
  on conflict (provider_id, empresa_id) do update set
    mode = excluded.mode,
    timeout_ms = excluded.timeout_ms,
    max_retries = excluded.max_retries,
    circuit_failure_threshold = excluded.circuit_failure_threshold,
    circuit_cooldown_seconds = excluded.circuit_cooldown_seconds,
    stale_cache_allowed = excluded.stale_cache_allowed,
    kill_switch_reason = excluded.kill_switch_reason,
    updated_by = excluded.updated_by,
    updated_at = excluded.updated_at
  returning * into v_saved;

  return jsonb_build_object(
    'provider_id', v_saved.provider_id,
    'mode', v_saved.mode,
    'timeout_ms', v_saved.timeout_ms,
    'max_retries', v_saved.max_retries,
    'circuit_failure_threshold', v_saved.circuit_failure_threshold,
    'circuit_cooldown_seconds', v_saved.circuit_cooldown_seconds,
    'stale_cache_allowed', v_saved.stale_cache_allowed,
    'kill_switch_reason', v_saved.kill_switch_reason,
    'updated_at', v_saved.updated_at
  );
end;
$$;

-- asaas-nominal-pix and eva-voice-library-render: the audited C-Level owner check
-- for a given user (server-side actor), delegating to the private authority.
create or replace function public.eva_service_is_c_level_owner(
  p_user_id uuid
) returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(private.eva_is_c_level_owner(p_user_id), false);
$$;

-- eva-voice-library-render: approved library items still without a ready audio
-- (same filter, order and 10-row limit as the Edge read).
create or replace function public.eva_voice_library_pending_items(
  p_product_id uuid
) returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'id', pending.id,
        'intent_code', pending.intent_code,
        'approved_text', pending.approved_text,
        'content_sha256', pending.content_sha256
      )
      order by pending.intent_code
    ),
    '[]'::jsonb
  )
  from (
    select item.id, item.intent_code, item.approved_text, item.content_sha256
    from private.eva_product_voice_response_library item
    where item.product_id = p_product_id
      and item.approval_status = 'approved'
      and item.voice_status <> 'ready'
    order by item.intent_code
    limit 10
  ) pending;
$$;

-- eva-voice-library-render: record one render result (failed with its code, or
-- ready with the audio receipt). Returns whether the item exists.
create or replace function public.eva_voice_library_record_render(
  p_item_id uuid,
  p_status text,
  p_failure_code text default null,
  p_voice_id text default null,
  p_voice_model text default null,
  p_audio_object_path text default null,
  p_audio_sha256 text default null,
  p_audio_byte_length integer default null,
  p_generated_by uuid default null
) returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_status = 'failed' then
    update private.eva_product_voice_response_library
    set voice_status = 'failed',
        failure_code = p_failure_code,
        updated_at = pg_catalog.now()
    where id = p_item_id;
  elsif p_status = 'ready' then
    update private.eva_product_voice_response_library
    set voice_status = 'ready',
        voice_id = p_voice_id,
        voice_model = p_voice_model,
        audio_object_path = p_audio_object_path,
        audio_sha256 = p_audio_sha256,
        audio_byte_length = p_audio_byte_length,
        generated_at = pg_catalog.now(),
        generated_by = p_generated_by,
        failure_code = null,
        updated_at = pg_catalog.now()
    where id = p_item_id;
  else
    raise exception 'voice_library_status_invalid' using errcode = '22023';
  end if;
  return found;
end;
$$;

revoke all on function public.eva_service_is_c_level_owner(uuid) from public, anon, authenticated;
revoke all on function public.eva_voice_library_pending_items(uuid) from public, anon, authenticated;
revoke all on function public.eva_voice_library_record_render(uuid, text, text, text, text, text, text, integer, uuid) from public, anon, authenticated;
revoke all on function public.eva_voice_egress_prepare_for_actor(uuid, uuid, uuid, text, text, integer, text) from public, anon, authenticated;
revoke all on function public.eva_voice_egress_arm_for_actor(uuid, uuid, text, text) from public, anon, authenticated;
revoke all on function public.eva_voice_egress_revoke_for_actor(uuid, uuid, text) from public, anon, authenticated;
revoke all on function public.eva_public_data_record_provenance(jsonb) from public, anon, authenticated;
revoke all on function public.eva_public_data_store_cache(jsonb) from public, anon, authenticated;
revoke all on function public.eva_public_data_provider_config_read(uuid) from public, anon, authenticated;
revoke all on function public.eva_public_data_provider_config_save(uuid, jsonb, uuid) from public, anon, authenticated;

grant execute on function public.eva_service_is_c_level_owner(uuid) to service_role;
grant execute on function public.eva_voice_library_pending_items(uuid) to service_role;
grant execute on function public.eva_voice_library_record_render(uuid, text, text, text, text, text, text, integer, uuid) to service_role;
grant execute on function public.eva_voice_egress_prepare_for_actor(uuid, uuid, uuid, text, text, integer, text) to service_role;
grant execute on function public.eva_voice_egress_arm_for_actor(uuid, uuid, text, text) to service_role;
grant execute on function public.eva_voice_egress_revoke_for_actor(uuid, uuid, text) to service_role;
grant execute on function public.eva_public_data_record_provenance(jsonb) to service_role;
grant execute on function public.eva_public_data_store_cache(jsonb) to service_role;
grant execute on function public.eva_public_data_provider_config_read(uuid) to service_role;
grant execute on function public.eva_public_data_provider_config_save(uuid, jsonb, uuid) to service_role;

commit;
