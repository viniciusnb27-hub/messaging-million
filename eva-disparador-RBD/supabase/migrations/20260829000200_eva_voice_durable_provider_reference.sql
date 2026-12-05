-- Durable retry receipt for the single, already-authorized inbound UAZAPI
-- canary.  This stores an opaque provider message identifier only: never
-- audio, a media URL, a transcript, provider response, or credential.
begin;

alter table private.eva_voice_transcription_jobs
  add column if not exists provider text,
  add column if not exists provider_message_reference text;

alter table private.eva_voice_transcription_jobs
  drop constraint if exists eva_voice_transcription_jobs_provider_reference_check;

alter table private.eva_voice_transcription_jobs
  add constraint eva_voice_transcription_jobs_provider_reference_check check (
    (provider is null and provider_message_reference is null)
    or (provider = 'uazapi'
      and char_length(btrim(provider_message_reference)) between 1 and 512)
  );

comment on column private.eva_voice_transcription_jobs.provider is
  'Private provider namespace for a governed retry; currently only UAZAPI supports an opaque re-fetch reference.';
comment on column private.eva_voice_transcription_jobs.provider_message_reference is
  'Opaque provider message identifier required to re-fetch bounded media in memory. It is not media, a URL, transcript, or credential.';

create or replace function private.eva_voice_transcription_record_provider_reference(
  p_job_id uuid,
  p_provider text,
  p_provider_message_reference text
)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog, private
as $$
begin
  if (select auth.role()) is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_job_id is null or p_provider <> 'uazapi'
    or char_length(btrim(coalesce(p_provider_message_reference, ''))) not between 1 and 512 then
    raise exception 'invalid_voice_transcription_provider_reference' using errcode = '22023';
  end if;

  update private.eva_voice_transcription_jobs job_row
  set provider = p_provider,
      provider_message_reference = btrim(p_provider_message_reference),
      updated_at = now()
  where job_row.id = p_job_id
    and job_row.state in ('captured', 'retryable');
  return found;
end;
$$;

-- A failed media acquisition or transcription remains retryable and must not
-- spend the one scoped egress authorization. Consumption happens only after a
-- successful transcript has been produced and immediately before canonical
-- handoff, so retries reuse the same opaque provider reference idempotently.
create or replace function private.eva_voice_transcription_egress_consume(
  p_authorization_id uuid,
  p_empresa_id uuid,
  p_device_id uuid,
  p_idempotency_key_hash text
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
  update private.eva_voice_transcription_egress_authorizations authorization_row
  set used_attempts = used_attempts + 1
  where authorization_row.id = p_authorization_id
    and authorization_row.empresa_id = p_empresa_id
    and authorization_row.device_id = p_device_id
    and authorization_row.idempotency_key_hash = p_idempotency_key_hash
    and authorization_row.state = 'armed'
    and authorization_row.transcription_egress_authorized = true
    and authorization_row.external_effects_enabled = false
    and (authorization_row.authorization_mode <> 'next_inbound'
      or authorization_row.expires_at > now())
    and authorization_row.used_attempts < authorization_row.max_attempts
    and exists (
      select 1 from public.device_empresa_assignments assignment_row
      where assignment_row.device_id = authorization_row.device_id
        and assignment_row.empresa_id = authorization_row.empresa_id
        and assignment_row.released_at is null
    );
  return found;
end;
$$;

-- Read-only control-plane receipt. It deliberately returns no provider
-- reference, audio, transcript, URL, or secret. The C-Level caller can see
-- whether the governed canary is armed and its latest terminal job outcome.
create or replace function private.eva_voice_transcription_canary_receipt(
  p_authorization_id uuid
)
returns table(
  authorization_id uuid,
  authorization_state text,
  expires_at timestamptz,
  used_attempts integer,
  job_state text,
  last_error_category text,
  processed_at timestamptz
)
language plpgsql
security definer
set search_path = pg_catalog, private
as $$
begin
  if (select auth.role()) is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  return query
  select authorization_row.id, authorization_row.state, authorization_row.expires_at,
         authorization_row.used_attempts, job_row.state, job_row.last_error_category,
         job_row.processed_at
  from private.eva_voice_transcription_egress_authorizations authorization_row
  left join private.eva_voice_transcription_jobs job_row
    on job_row.egress_authorization_id = authorization_row.id
  where authorization_row.id = p_authorization_id;
end;
$$;

revoke all on function private.eva_voice_transcription_record_provider_reference(uuid, text, text)
  from public, anon, authenticated;
grant execute on function private.eva_voice_transcription_record_provider_reference(uuid, text, text)
  to service_role;
revoke all on function private.eva_voice_transcription_egress_consume(uuid, uuid, uuid, text)
  from public, anon, authenticated;
grant execute on function private.eva_voice_transcription_egress_consume(uuid, uuid, uuid, text)
  to service_role;
revoke all on function private.eva_voice_transcription_canary_receipt(uuid)
  from public, anon, authenticated;
grant execute on function private.eva_voice_transcription_canary_receipt(uuid)
  to service_role;

commit;
