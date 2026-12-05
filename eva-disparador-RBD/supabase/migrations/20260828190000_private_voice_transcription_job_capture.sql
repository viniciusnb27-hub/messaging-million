-- Private, capture-only receipt for a future voice transcription worker.
-- This migration intentionally cannot download a media object, call a
-- provider, persist a transcript, or enable an external effect.
begin;

create table if not exists private.eva_voice_transcription_jobs (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  device_id uuid not null references public.devices(id) on delete restrict,
  idempotency_key_hash text not null check (idempotency_key_hash ~ '^[0-9a-f]{64}$'),
  source text not null default 'evolution_webhook'
    check (source = 'evolution_webhook'),
  mime_type text not null check (mime_type in (
    'audio/ogg', 'audio/opus', 'audio/mpeg', 'audio/mp4', 'audio/wav', 'audio/webm'
  )),
  byte_length bigint not null check (byte_length between 0 and 20971520),
  state text not null default 'captured' check (state = 'captured'),
  provider_network_allowed boolean not null default false
    check (provider_network_allowed = false),
  external_effects_enabled boolean not null default false
    check (external_effects_enabled = false),
  created_at timestamptz not null default now(),
  unique (empresa_id, device_id, idempotency_key_hash)
);

alter table private.eva_voice_transcription_jobs enable row level security;
revoke all on private.eva_voice_transcription_jobs
  from public, anon, authenticated, service_role;

comment on table private.eva_voice_transcription_jobs is
  'Private capture-only receipt. It has no object locator, binary payload, transcript, credential, provider endpoint, worker claim, or execution permission.';
comment on column private.eva_voice_transcription_jobs.idempotency_key_hash is
  'SHA-256 of an inbound provider message identity. The original identifier is never stored.';

create or replace function private.eva_voice_transcription_capture_job(
  p_empresa_id uuid,
  p_device_id uuid,
  p_idempotency_key_hash text,
  p_mime_type text,
  p_byte_length bigint
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_job private.eva_voice_transcription_jobs%rowtype;
  v_job_id uuid;
  v_mime_type text := lower(btrim(coalesce(p_mime_type, '')));
begin
  if (select auth.role()) is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_empresa_id is null
    or p_device_id is null
    or p_idempotency_key_hash !~ '^[0-9a-f]{64}$'
    or v_mime_type not in ('audio/ogg', 'audio/opus', 'audio/mpeg', 'audio/mp4', 'audio/wav', 'audio/webm')
    or p_byte_length is null
    or p_byte_length not between 0 and 20971520 then
    raise exception 'invalid_voice_transcription_capture_scope' using errcode = '22023';
  end if;

  if not exists (
    select 1 from public.crm_empresas empresa
    where empresa.id = p_empresa_id and empresa.active
  ) then
    raise exception 'voice_transcription_empresa_inactive' using errcode = '22023';
  end if;

  -- The active assignment is the tenant/device authority. An unassigned,
  -- released, or cross-tenant device cannot create a capture receipt.
  if not exists (
    select 1 from public.device_empresa_assignments assignment_row
    where assignment_row.device_id = p_device_id
      and assignment_row.empresa_id = p_empresa_id
      and assignment_row.released_at is null
  ) then
    raise exception 'voice_transcription_device_empresa_mismatch' using errcode = '42501';
  end if;

  insert into private.eva_voice_transcription_jobs (
    empresa_id, device_id, idempotency_key_hash, mime_type, byte_length
  ) values (
    p_empresa_id, p_device_id, p_idempotency_key_hash, v_mime_type, p_byte_length
  ) on conflict (empresa_id, device_id, idempotency_key_hash) do nothing
  returning id into v_job_id;
  if v_job_id is not null then return v_job_id; end if;

  select * into v_job
  from private.eva_voice_transcription_jobs job_row
  where job_row.empresa_id = p_empresa_id
    and job_row.device_id = p_device_id
    and job_row.idempotency_key_hash = p_idempotency_key_hash
  for update;
  if v_job.mime_type <> v_mime_type or v_job.byte_length <> p_byte_length then
    raise exception 'voice_transcription_capture_scope_conflict' using errcode = '55000';
  end if;
  return v_job.id;
end;
$$;

revoke all on function private.eva_voice_transcription_capture_job(uuid, uuid, text, text, bigint)
  from public, anon, authenticated;
grant execute on function private.eva_voice_transcription_capture_job(uuid, uuid, text, text, bigint)
  to service_role;

commit;
