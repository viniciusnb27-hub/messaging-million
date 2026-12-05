begin;

-- PostgREST exposes `public`, while the voice job/authorization state remains
-- sealed in `private`.  These adapters are deliberately service-role-only
-- bridges for trusted Edge Functions; they are not browser, C-Level, or
-- tenant APIs, and they never expose media, transcripts, locators, or secrets.
create or replace function public.eva_voice_transcription_service_capture_job(
  p_empresa_id uuid, p_device_id uuid, p_idempotency_key_hash text,
  p_mime_type text, p_byte_length bigint
) returns uuid
language plpgsql security definer set search_path = '' as $$
begin
  if auth.role() is distinct from 'service_role' then raise exception 'service_role_required' using errcode = '42501'; end if;
  return private.eva_voice_transcription_capture_job(p_empresa_id, p_device_id, p_idempotency_key_hash, p_mime_type, p_byte_length);
end;
$$;

create or replace function public.eva_voice_transcription_service_record_provider_reference(
  p_job_id uuid, p_provider text, p_provider_message_reference text
) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  if auth.role() is distinct from 'service_role' then raise exception 'service_role_required' using errcode = '42501'; end if;
  return private.eva_voice_transcription_record_provider_reference(p_job_id, p_provider, p_provider_message_reference);
end;
$$;

create or replace function public.eva_voice_transcription_service_resolve_armed_authorization_for_inbound(
  p_empresa_id uuid, p_device_id uuid, p_idempotency_key_hash text, p_phone_hash text
) returns table(authorization_id uuid, synthetic_audio_sha256 text)
language plpgsql security definer set search_path = '' as $$
begin
  if auth.role() is distinct from 'service_role' then raise exception 'service_role_required' using errcode = '42501'; end if;
  return query select * from private.eva_voice_transcription_resolve_armed_authorization_for_inbound(
    p_empresa_id, p_device_id, p_idempotency_key_hash, p_phone_hash
  );
end;
$$;

create or replace function public.eva_voice_transcription_service_link_job(
  p_job_id uuid, p_incoming_message_id uuid, p_conversation_id uuid,
  p_agent_id uuid, p_egress_authorization_id uuid
) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  if auth.role() is distinct from 'service_role' then raise exception 'service_role_required' using errcode = '42501'; end if;
  return private.eva_voice_transcription_link_job(
    p_job_id, p_incoming_message_id, p_conversation_id, p_agent_id, p_egress_authorization_id
  );
end;
$$;

create or replace function public.eva_voice_transcription_service_claim_jobs(
  p_limit integer, p_worker_id uuid
) returns table(
  id uuid, empresa_id uuid, device_id uuid, idempotency_key_hash text,
  mime_type text, byte_length bigint, incoming_message_id uuid,
  conversation_id uuid, agent_id uuid, egress_authorization_id uuid,
  claim_token uuid, provider text, provider_message_reference text
)
language plpgsql security definer set search_path = '' as $$
begin
  if auth.role() is distinct from 'service_role' then raise exception 'service_role_required' using errcode = '42501'; end if;
  return query
  select job.id, job.empresa_id, job.device_id, job.idempotency_key_hash,
         job.mime_type, job.byte_length, job.incoming_message_id,
         job.conversation_id, job.agent_id, job.egress_authorization_id,
         job.claim_token, job.provider, job.provider_message_reference
  from private.eva_voice_transcription_claim_jobs(p_limit, p_worker_id) job;
end;
$$;

create or replace function public.eva_voice_transcription_service_mark_succeeded(
  p_job_id uuid, p_claim_token uuid
) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  if auth.role() is distinct from 'service_role' then raise exception 'service_role_required' using errcode = '42501'; end if;
  return private.eva_voice_transcription_mark_succeeded(p_job_id, p_claim_token);
end;
$$;

create or replace function public.eva_voice_transcription_service_mark_retryable(
  p_job_id uuid, p_claim_token uuid, p_error_category text, p_safe_error text
) returns text
language plpgsql security definer set search_path = '' as $$
begin
  if auth.role() is distinct from 'service_role' then raise exception 'service_role_required' using errcode = '42501'; end if;
  return private.eva_voice_transcription_mark_retryable(p_job_id, p_claim_token, p_error_category, p_safe_error);
end;
$$;

create or replace function public.eva_voice_transcription_service_mark_skipped(
  p_job_id uuid, p_claim_token uuid, p_reason text
) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  if auth.role() is distinct from 'service_role' then raise exception 'service_role_required' using errcode = '42501'; end if;
  return private.eva_voice_transcription_mark_skipped(p_job_id, p_claim_token, p_reason);
end;
$$;

create or replace function public.eva_voice_transcription_service_egress_consume(
  p_authorization_id uuid, p_empresa_id uuid, p_device_id uuid, p_idempotency_key_hash text
) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  if auth.role() is distinct from 'service_role' then raise exception 'service_role_required' using errcode = '42501'; end if;
  return private.eva_voice_transcription_egress_consume(
    p_authorization_id, p_empresa_id, p_device_id, p_idempotency_key_hash
  );
end;
$$;

revoke all on function public.eva_voice_transcription_service_capture_job(uuid, uuid, text, text, bigint) from public, anon, authenticated;
revoke all on function public.eva_voice_transcription_service_record_provider_reference(uuid, text, text) from public, anon, authenticated;
revoke all on function public.eva_voice_transcription_service_resolve_armed_authorization_for_inbound(uuid, uuid, text, text) from public, anon, authenticated;
revoke all on function public.eva_voice_transcription_service_link_job(uuid, uuid, uuid, uuid, uuid) from public, anon, authenticated;
revoke all on function public.eva_voice_transcription_service_claim_jobs(integer, uuid) from public, anon, authenticated;
revoke all on function public.eva_voice_transcription_service_mark_succeeded(uuid, uuid) from public, anon, authenticated;
revoke all on function public.eva_voice_transcription_service_mark_retryable(uuid, uuid, text, text) from public, anon, authenticated;
revoke all on function public.eva_voice_transcription_service_mark_skipped(uuid, uuid, text) from public, anon, authenticated;
revoke all on function public.eva_voice_transcription_service_egress_consume(uuid, uuid, uuid, text) from public, anon, authenticated;

grant execute on function public.eva_voice_transcription_service_capture_job(uuid, uuid, text, text, bigint) to service_role;
grant execute on function public.eva_voice_transcription_service_record_provider_reference(uuid, text, text) to service_role;
grant execute on function public.eva_voice_transcription_service_resolve_armed_authorization_for_inbound(uuid, uuid, text, text) to service_role;
grant execute on function public.eva_voice_transcription_service_link_job(uuid, uuid, uuid, uuid, uuid) to service_role;
grant execute on function public.eva_voice_transcription_service_claim_jobs(integer, uuid) to service_role;
grant execute on function public.eva_voice_transcription_service_mark_succeeded(uuid, uuid) to service_role;
grant execute on function public.eva_voice_transcription_service_mark_retryable(uuid, uuid, text, text) to service_role;
grant execute on function public.eva_voice_transcription_service_mark_skipped(uuid, uuid, text) to service_role;
grant execute on function public.eva_voice_transcription_service_egress_consume(uuid, uuid, uuid, text) to service_role;

commit;
