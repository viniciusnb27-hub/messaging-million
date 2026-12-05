-- Scheduler-only claim path for durable UAZAPI voice receipts.
-- It deliberately excludes Evolution jobs, whose media envelope is ephemeral.

create or replace function public.eva_voice_claim_durable_uazapi_jobs(
  p_limit integer,
  p_worker_id uuid
)
returns table(
  id uuid, empresa_id uuid, device_id uuid, idempotency_key_hash text,
  mime_type text, byte_length bigint, incoming_message_id uuid,
  conversation_id uuid, agent_id uuid, egress_authorization_id uuid,
  claim_token uuid, provider text, provider_message_reference text
)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_limit is null or p_limit < 1 or p_limit > 25 or p_worker_id is null then
    raise exception 'invalid_voice_transcription_claim_scope' using errcode = '22023';
  end if;

  return query
  with candidates as (
    select job_row.id
    from private.eva_voice_transcription_jobs job_row
    where job_row.provider = 'uazapi'
      and nullif(btrim(job_row.provider_message_reference), '') is not null
      and job_row.incoming_message_id is not null
      and job_row.conversation_id is not null
      and job_row.agent_id is not null
      and job_row.egress_authorization_id is not null
      and (
        (job_row.state in ('captured', 'retryable')
          and job_row.next_attempt_at <= now()
          and job_row.attempt_count < 3)
        or (job_row.state = 'processing'
          and job_row.claimed_at < now() - interval '10 minutes'
          and job_row.attempt_count < 3)
      )
    order by job_row.next_attempt_at, job_row.id
    for update of job_row skip locked
    limit p_limit
  )
  update private.eva_voice_transcription_jobs job_row
  set state = 'processing',
      claimed_at = now(),
      claim_token = p_worker_id,
      attempt_count = job_row.attempt_count + 1,
      last_error_category = null,
      last_safe_error = null,
      updated_at = now()
  from candidates
  where job_row.id = candidates.id
  returning job_row.id, job_row.empresa_id, job_row.device_id,
    job_row.idempotency_key_hash, job_row.mime_type, job_row.byte_length,
    job_row.incoming_message_id, job_row.conversation_id, job_row.agent_id,
    job_row.egress_authorization_id, job_row.claim_token, job_row.provider,
    job_row.provider_message_reference;
end;
$$;

revoke all on function public.eva_voice_claim_durable_uazapi_jobs(integer, uuid)
  from public, anon, authenticated;
grant execute on function public.eva_voice_claim_durable_uazapi_jobs(integer, uuid)
  to service_role;
