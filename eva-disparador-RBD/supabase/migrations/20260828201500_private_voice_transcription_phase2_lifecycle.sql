-- Phase 2 lifecycle for the private voice preprocessor.
-- This is additive: the capture migration is already applied and remains
-- immutable. No raw media, transcript, URL, credential, or provider response
-- is stored here. Provider egress is separately scoped to one tenant/device.
begin;

alter table private.eva_voice_transcription_jobs
  add column if not exists incoming_message_id uuid references public.messages(id) on delete cascade,
  add column if not exists conversation_id uuid references public.conversations(id) on delete cascade,
  add column if not exists agent_id uuid references public.agents(id) on delete cascade,
  add column if not exists egress_authorization_id uuid,
  add column if not exists attempt_count integer not null default 0,
  add column if not exists next_attempt_at timestamptz not null default now(),
  add column if not exists claimed_at timestamptz,
  add column if not exists claim_token uuid,
  add column if not exists last_error_category text,
  add column if not exists last_safe_error text,
  add column if not exists updated_at timestamptz not null default now(),
  add column if not exists processed_at timestamptz;

alter table private.eva_voice_transcription_jobs
  drop constraint if exists eva_voice_transcription_jobs_state_check;

alter table private.eva_voice_transcription_jobs
  add constraint eva_voice_transcription_jobs_state_check
  check (state in ('captured', 'processing', 'retryable', 'succeeded', 'failed', 'skipped'));

alter table private.eva_voice_transcription_jobs
  add constraint eva_voice_transcription_jobs_attempt_count_check
  check (attempt_count between 0 and 3),
  add constraint eva_voice_transcription_jobs_error_category_check
  check (last_error_category is null or last_error_category ~ '^[a-z][a-z0-9_]{0,63}$'),
  add constraint eva_voice_transcription_jobs_safe_error_check
  check (last_safe_error is null or char_length(last_safe_error) between 1 and 240);

create unique index if not exists eva_voice_transcription_jobs_message_key
  on private.eva_voice_transcription_jobs (incoming_message_id)
  where incoming_message_id is not null;

create index if not exists eva_voice_transcription_jobs_due_idx
  on private.eva_voice_transcription_jobs (next_attempt_at, id)
  where state in ('captured', 'retryable');

comment on column private.eva_voice_transcription_jobs.incoming_message_id is
  'Opaque UUID reference to the canonical inbound message; no message content is duplicated.';
comment on column private.eva_voice_transcription_jobs.egress_authorization_id is
  'Private, tenant/device-scoped ElevenLabs authorization; never a global effects flag.';

create table if not exists private.eva_voice_transcription_egress_authorizations (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  device_id uuid not null references public.devices(id) on delete cascade,
  idempotency_key_hash text not null check (idempotency_key_hash ~ '^[0-9a-f]{64}$'),
  synthetic_audio_sha256 text not null check (synthetic_audio_sha256 ~ '^[0-9a-f]{64}$'),
  model_id text not null default 'scribe_v2' check (model_id = 'scribe_v2'),
  max_attempts integer not null default 1 check (max_attempts between 1 and 3),
  used_attempts integer not null default 0 check (used_attempts between 0 and max_attempts),
  state text not null default 'draft' check (state in ('draft', 'armed', 'revoked')),
  transcription_egress_authorized boolean not null default false,
  external_effects_enabled boolean not null default false
    check (external_effects_enabled = false),
  reason text not null check (char_length(btrim(reason)) between 2 and 240),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  armed_at timestamptz,
  armed_by uuid references auth.users(id) on delete set null,
  arming_preflight_sha text,
  arming_evidence_hash text,
  revoked_at timestamptz,
  revoked_reason text,
  constraint eva_voice_transcription_egress_arm_integrity_check check (
    (state = 'draft' and transcription_egress_authorized = false
      and armed_at is null and armed_by is null
      and arming_preflight_sha is null and arming_evidence_hash is null
      and revoked_at is null and revoked_reason is null)
    or (state = 'armed' and transcription_egress_authorized = true
      and armed_at is not null and armed_by is not null
      and arming_preflight_sha ~ '^[0-9a-f]{40}$'
      and arming_evidence_hash ~ '^[0-9a-f]{64}$'
      and revoked_at is null and revoked_reason is null)
    or (state = 'revoked' and transcription_egress_authorized = false
      and revoked_at is not null
      and char_length(btrim(coalesce(revoked_reason, ''))) between 2 and 240)
  ),
  unique (empresa_id, device_id, idempotency_key_hash)
);

alter table private.eva_voice_transcription_egress_authorizations enable row level security;
revoke all on private.eva_voice_transcription_egress_authorizations
  from public, anon, authenticated, service_role;

create index if not exists eva_voice_transcription_egress_active_scope_idx
  on private.eva_voice_transcription_egress_authorizations (empresa_id, device_id, state)
  where state = 'armed' and transcription_egress_authorized = true;

do $$
begin
  if not exists (
    select 1
    from pg_catalog.pg_constraint constraint_row
    where constraint_row.conname = 'eva_voice_transcription_jobs_egress_authorization_fkey'
      and constraint_row.conrelid = 'private.eva_voice_transcription_jobs'::regclass
  ) then
    alter table private.eva_voice_transcription_jobs
      add constraint eva_voice_transcription_jobs_egress_authorization_fkey
      foreign key (egress_authorization_id)
      references private.eva_voice_transcription_egress_authorizations(id)
      on delete restrict;
  end if;
end;
$$;

create or replace function private.eva_voice_transcription_link_job(
  p_job_id uuid,
  p_incoming_message_id uuid,
  p_conversation_id uuid,
  p_agent_id uuid,
  p_egress_authorization_id uuid
)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog, private, public
as $$
declare
  v_job private.eva_voice_transcription_jobs%rowtype;
begin
  if (select auth.role()) is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;

  select * into v_job
  from private.eva_voice_transcription_jobs job_row
  where job_row.id = p_job_id
  for update;
  if not found then return false; end if;
  if v_job.state not in ('captured', 'retryable') then return false; end if;

  if not exists (
    select 1
    from public.messages message_row
    join public.conversations conversation_row
      on conversation_row.id = message_row.conversation_id
    join public.agents agent_row
      on agent_row.id = conversation_row.agent_id
    join public.device_empresa_assignments assignment_row
      on assignment_row.device_id = conversation_row.device_id
     and assignment_row.empresa_id = conversation_row.empresa_id
     and assignment_row.released_at is null
    where message_row.id = p_incoming_message_id
      and message_row.conversation_id = p_conversation_id
      and message_row.role = 'user'::public.message_role
      and conversation_row.agent_id = p_agent_id
      and conversation_row.device_id = v_job.device_id
      and conversation_row.empresa_id = v_job.empresa_id
      and agent_row.empresa_id = v_job.empresa_id
  ) then
    raise exception 'voice_transcription_reference_scope_mismatch' using errcode = '42501';
  end if;

  if not exists (
    select 1
    from private.eva_voice_transcription_egress_authorizations authorization_row
    join public.device_empresa_assignments assignment_row
      on assignment_row.device_id = authorization_row.device_id
     and assignment_row.empresa_id = authorization_row.empresa_id
     and assignment_row.released_at is null
    where authorization_row.id = p_egress_authorization_id
      and authorization_row.empresa_id = v_job.empresa_id
      and authorization_row.device_id = v_job.device_id
      and authorization_row.state = 'armed'
      and authorization_row.transcription_egress_authorized = true
      and authorization_row.external_effects_enabled = false
  ) then
    raise exception 'voice_transcription_egress_scope_mismatch' using errcode = '42501';
  end if;

  update private.eva_voice_transcription_jobs job_row
  set incoming_message_id = p_incoming_message_id,
      conversation_id = p_conversation_id,
      agent_id = p_agent_id,
      egress_authorization_id = p_egress_authorization_id,
      updated_at = now()
  where job_row.id = p_job_id
    and job_row.state in ('captured', 'retryable');
  return found;
end;
$$;

create or replace function private.eva_voice_transcription_claim_jobs(
  p_limit integer,
  p_worker_id uuid
)
returns setof private.eva_voice_transcription_jobs
language plpgsql
security definer
set search_path = pg_catalog, private, public
as $$
begin
  if p_limit is null or p_limit < 1 or p_limit > 25 or p_worker_id is null then
    raise exception 'invalid_voice_transcription_claim_scope' using errcode = '22023';
  end if;

  return query
  with candidates as (
    select job_row.id
    from private.eva_voice_transcription_jobs job_row
    where job_row.incoming_message_id is not null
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
      -- A stale processing claim represents an attempt that did not reach a
      -- terminal receipt. Count it again so a crashing worker cannot retain
      -- the same job forever without exhausting the bounded retry budget.
      attempt_count = job_row.attempt_count + 1,
      last_error_category = null,
      last_safe_error = null,
      updated_at = now()
  from candidates
  where job_row.id = candidates.id
  returning job_row.*;
end;
$$;

create or replace function private.eva_voice_transcription_mark_succeeded(
  p_job_id uuid,
  p_claim_token uuid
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
  update private.eva_voice_transcription_jobs job_row
  set state = 'succeeded', processed_at = now(), claimed_at = null,
      claim_token = null, last_error_category = null, last_safe_error = null,
      updated_at = now()
  where job_row.id = p_job_id and job_row.state = 'processing'
    and job_row.claim_token = p_claim_token;
  return found;
end;
$$;

create or replace function private.eva_voice_transcription_mark_retryable(
  p_job_id uuid,
  p_claim_token uuid,
  p_error_category text,
  p_safe_error text
)
returns text
language plpgsql
security definer
set search_path = pg_catalog, private, public
as $$
declare
  v_state text;
begin
  if (select auth.role()) is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_error_category is null or p_error_category !~ '^[a-z][a-z0-9_]{0,63}$'
    or p_safe_error is null or char_length(btrim(p_safe_error)) not between 1 and 240 then
    raise exception 'invalid_voice_transcription_error' using errcode = '22023';
  end if;
  update private.eva_voice_transcription_jobs job_row
  set state = case when job_row.attempt_count >= 3 then 'failed' else 'retryable' end,
      next_attempt_at = now() + case
        when job_row.attempt_count <= 1 then interval '15 seconds'
        else interval '2 minutes'
      end,
      claimed_at = null, claim_token = null,
      last_error_category = p_error_category,
      last_safe_error = btrim(p_safe_error), updated_at = now()
  where job_row.id = p_job_id and job_row.state = 'processing'
    and job_row.claim_token = p_claim_token
  returning job_row.state into v_state;
  return v_state;
end;
$$;

create or replace function private.eva_voice_transcription_mark_skipped(
  p_job_id uuid,
  p_claim_token uuid,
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
  if p_reason is null or char_length(btrim(p_reason)) not between 2 and 240 then
    raise exception 'invalid_voice_transcription_skip_reason' using errcode = '22023';
  end if;
  update private.eva_voice_transcription_jobs job_row
  set state = 'skipped', claimed_at = null, claim_token = null,
      last_error_category = 'skipped', last_safe_error = btrim(p_reason),
      updated_at = now()
  where job_row.id = p_job_id and job_row.state = 'processing'
    and job_row.claim_token = p_claim_token;
  return found;
end;
$$;

create or replace function private.eva_voice_transcription_egress_authorize(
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
  if p_empresa_id is null or p_device_id is null
    or p_idempotency_key_hash !~ '^[0-9a-f]{64}$'
    or p_synthetic_audio_sha256 !~ '^[0-9a-f]{64}$'
    or p_max_attempts not between 1 and 3
    or char_length(btrim(coalesce(p_reason, ''))) not between 2 and 240 then
    raise exception 'invalid_voice_transcription_egress_scope' using errcode = '22023';
  end if;
  if not exists (
    select 1 from public.crm_empresas empresa
    where empresa.id = p_empresa_id and empresa.active
  ) then
    raise exception 'voice_transcription_egress_empresa_inactive' using errcode = '22023';
  end if;
  if not exists (
    select 1 from public.device_empresa_assignments assignment_row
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
    p_max_attempts, btrim(p_reason), auth.uid()
  ) on conflict (empresa_id, device_id, idempotency_key_hash) do nothing
  returning id into v_id;
  if v_id is not null then return v_id; end if;

  select * into v_existing
  from private.eva_voice_transcription_egress_authorizations authorization_row
  where authorization_row.empresa_id = p_empresa_id
    and authorization_row.device_id = p_device_id
    and authorization_row.idempotency_key_hash = p_idempotency_key_hash
  for update;
  if v_existing.state = 'revoked'
    or v_existing.synthetic_audio_sha256 <> p_synthetic_audio_sha256
    or v_existing.max_attempts <> p_max_attempts
    or v_existing.reason <> btrim(p_reason) then
    raise exception 'voice_transcription_egress_scope_conflict' using errcode = '55000';
  end if;
  return v_existing.id;
end;
$$;

create or replace function private.eva_voice_transcription_egress_arm(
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
  if auth.uid() is null or p_authorization_id is null
    or p_preflight_sha !~ '^[0-9a-f]{40}$'
    or p_evidence_hash !~ '^[0-9a-f]{64}$' then
    raise exception 'invalid_voice_transcription_egress_arm_evidence' using errcode = '42501';
  end if;
  select * into v_authorization
  from private.eva_voice_transcription_egress_authorizations authorization_row
  where authorization_row.id = p_authorization_id
  for update;
  if not found then raise exception 'voice_transcription_egress_not_found' using errcode = '22023'; end if;
  if v_authorization.state = 'revoked' then
    raise exception 'voice_transcription_egress_revoked' using errcode = '55000';
  end if;
  if not exists (
    select 1 from public.device_empresa_assignments assignment_row
    where assignment_row.device_id = v_authorization.device_id
      and assignment_row.empresa_id = v_authorization.empresa_id
      and assignment_row.released_at is null
  ) then
    raise exception 'voice_transcription_egress_device_released' using errcode = '42501';
  end if;
  if v_authorization.state = 'armed' then
    if v_authorization.arming_preflight_sha = p_preflight_sha
      and v_authorization.arming_evidence_hash = p_evidence_hash then return true; end if;
    raise exception 'voice_transcription_egress_arm_scope_conflict' using errcode = '55000';
  end if;
  update private.eva_voice_transcription_egress_authorizations authorization_row
  set state = 'armed', transcription_egress_authorized = true,
      armed_at = now(), armed_by = auth.uid(),
      arming_preflight_sha = p_preflight_sha, arming_evidence_hash = p_evidence_hash
  where authorization_row.id = p_authorization_id
    and authorization_row.state = 'draft';
  return found;
end;
$$;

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

revoke all on function private.eva_voice_transcription_link_job(uuid, uuid, uuid, uuid, uuid)
  from public, anon, authenticated;
grant execute on function private.eva_voice_transcription_link_job(uuid, uuid, uuid, uuid, uuid)
  to service_role;
revoke all on function private.eva_voice_transcription_claim_jobs(integer, uuid)
  from public, anon, authenticated;
grant execute on function private.eva_voice_transcription_claim_jobs(integer, uuid)
  to service_role;
revoke all on function private.eva_voice_transcription_mark_succeeded(uuid, uuid)
  from public, anon, authenticated;
grant execute on function private.eva_voice_transcription_mark_succeeded(uuid, uuid)
  to service_role;
revoke all on function private.eva_voice_transcription_mark_retryable(uuid, uuid, text, text)
  from public, anon, authenticated;
grant execute on function private.eva_voice_transcription_mark_retryable(uuid, uuid, text, text)
  to service_role;
revoke all on function private.eva_voice_transcription_mark_skipped(uuid, uuid, text)
  from public, anon, authenticated;
grant execute on function private.eva_voice_transcription_mark_skipped(uuid, uuid, text)
  to service_role;
revoke all on function private.eva_voice_transcription_egress_authorize(uuid, uuid, text, text, integer, text)
  from public, anon, authenticated;
grant execute on function private.eva_voice_transcription_egress_authorize(uuid, uuid, text, text, integer, text)
  to service_role;
revoke all on function private.eva_voice_transcription_egress_arm(uuid, text, text)
  from public, anon, authenticated;
grant execute on function private.eva_voice_transcription_egress_arm(uuid, text, text)
  to service_role;
revoke all on function private.eva_voice_transcription_egress_consume(uuid, uuid, uuid, text)
  from public, anon, authenticated;
grant execute on function private.eva_voice_transcription_egress_consume(uuid, uuid, uuid, text)
  to service_role;

commit;
