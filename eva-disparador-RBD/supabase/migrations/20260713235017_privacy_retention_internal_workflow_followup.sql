begin;

create schema if not exists private;
revoke all on schema private from public, anon, authenticated;
grant usage on schema private to service_role;

do $$
begin
  if exists (
    select 1
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public'
      and c.relname = 'privacy_subject_requests'
  ) then
    execute 'revoke select, insert on public.privacy_subject_requests from authenticated';
  end if;

  if exists (
    select 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'request_privacy_subject_action'
      and pg_get_function_identity_arguments(p.oid) = 'text, text'
  ) then
    execute 'revoke all on function public.request_privacy_subject_action(text, text) from public, anon, authenticated, service_role';
  end if;

  if exists (
    select 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'get_privacy_subject_export'
      and pg_get_function_identity_arguments(p.oid) = 'text'
  ) then
    execute 'revoke all on function public.get_privacy_subject_export(text) from public, anon, authenticated, service_role';
  end if;

  if exists (
    select 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'set_privacy_request_legal_hold'
      and pg_get_function_identity_arguments(p.oid) = 'uuid, boolean, text'
  ) then
    execute 'revoke all on function public.set_privacy_request_legal_hold(uuid, boolean, text) from public, anon, authenticated, service_role';
  end if;

  if exists (
    select 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'run_data_retention'
      and pg_get_function_identity_arguments(p.oid) = 'integer'
  ) then
    execute 'revoke all on function public.run_data_retention(integer) from public, anon, authenticated, service_role';
  end if;
end;
$$;

create table if not exists private.privacy_audit_events (
  id uuid primary key default gen_random_uuid(),
  owner_user_id uuid references public.profiles(id) on delete set null,
  subject_type text not null,
  subject_id uuid,
  event_type text not null,
  actor_user_id uuid,
  actor_role text not null default coalesce(nullif(current_setting('request.jwt.claim.role', true), ''), current_user),
  payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

alter table private.privacy_audit_events enable row level security;
revoke all on private.privacy_audit_events from public, anon, authenticated;
grant all on private.privacy_audit_events to service_role;

create index if not exists idx_privacy_audit_events_owner_created
  on private.privacy_audit_events (owner_user_id, created_at desc);

create table if not exists private.privacy_legal_holds (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  scope jsonb not null default '{}'::jsonb,
  reason text not null,
  external_reference text,
  placed_at timestamptz not null default now(),
  placed_by text not null default coalesce(nullif(current_setting('request.jwt.claim.role', true), ''), current_user),
  released_at timestamptz,
  released_reason text,
  released_by text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint privacy_legal_holds_scope_object_check
    check (jsonb_typeof(scope) = 'object'),
  constraint privacy_legal_holds_release_pair_check
    check (
      (released_at is null and released_reason is null and released_by is null)
      or released_at is not null
    )
);

alter table private.privacy_legal_holds enable row level security;
revoke all on private.privacy_legal_holds from public, anon, authenticated;
grant all on private.privacy_legal_holds to service_role;

create index if not exists idx_privacy_legal_holds_active_user
  on private.privacy_legal_holds (user_id, placed_at desc)
  where released_at is null;

create table if not exists public.privacy_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  requested_by uuid not null references public.profiles(id) on delete restrict,
  request_type text not null
    check (request_type in ('export', 'erasure')),
  status text not null default 'requested'
    check (status in ('requested', 'processing', 'blocked_legal_hold', 'completed', 'cancelled', 'failed')),
  scope jsonb not null default '{}'::jsonb,
  idempotency_key text not null,
  status_detail jsonb not null default '{}'::jsonb,
  requested_at timestamptz not null default now(),
  last_status_at timestamptz not null default now(),
  claimed_at timestamptz,
  claim_token uuid,
  legal_hold_blocked_at timestamptz,
  processed_at timestamptz,
  closed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint privacy_requests_scope_object_check
    check (jsonb_typeof(scope) = 'object'),
  constraint privacy_requests_status_detail_object_check
    check (jsonb_typeof(status_detail) = 'object')
);

alter table public.privacy_requests enable row level security;
revoke all on public.privacy_requests from public, anon, authenticated;
grant select on public.privacy_requests to authenticated;
grant all on public.privacy_requests to service_role;

drop policy if exists "Users read own privacy requests" on public.privacy_requests;
create policy "Users read own privacy requests"
on public.privacy_requests for select to authenticated
using (user_id = (select auth.uid()));

create unique index if not exists idx_privacy_requests_open_idempotency
  on public.privacy_requests (user_id, request_type, idempotency_key)
  where status in ('requested', 'processing', 'blocked_legal_hold');

create index if not exists idx_privacy_requests_status_requested
  on public.privacy_requests (status, requested_at, id);

create index if not exists idx_privacy_requests_user_requested
  on public.privacy_requests (user_id, requested_at desc, id);

create table if not exists private.retention_candidates (
  id uuid primary key default gen_random_uuid(),
  policy_key text not null default 'default_12_month_owner_review',
  owner_user_id uuid not null references public.profiles(id) on delete cascade,
  source_table text not null,
  source_id uuid not null,
  source_recorded_at timestamptz not null,
  eligible_at timestamptz not null,
  status text not null default 'pending_review'
    check (status in ('pending_review', 'processing', 'held', 'reviewed', 'skipped')),
  active_legal_hold boolean not null default false,
  claim_token uuid,
  claimed_at timestamptz,
  processed_at timestamptz,
  process_result jsonb not null default '{}'::jsonb,
  first_seen_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint retention_candidates_process_result_object_check
    check (jsonb_typeof(process_result) = 'object'),
  constraint retention_candidates_unique_source
    unique (policy_key, source_table, source_id)
);

alter table private.retention_candidates enable row level security;
revoke all on private.retention_candidates from public, anon, authenticated;
grant all on private.retention_candidates to service_role;

create index if not exists idx_retention_candidates_status_eligible
  on private.retention_candidates (status, eligible_at, id);

create index if not exists idx_retention_candidates_owner_status
  on private.retention_candidates (owner_user_id, status, eligible_at);

create or replace function private.audit_privacy_requests()
returns trigger
language plpgsql
security definer
set search_path = private, public
as $$
begin
  insert into private.privacy_audit_events (
    owner_user_id,
    subject_type,
    subject_id,
    event_type,
    actor_user_id,
    payload
  )
  values (
    new.user_id,
    'privacy_request',
    new.id,
    case
      when tg_op = 'INSERT' then 'privacy_request.created'
      when old.status is distinct from new.status then 'privacy_request.status_changed'
      else 'privacy_request.updated'
    end,
    (select auth.uid()),
    jsonb_build_object(
      'request_type', new.request_type,
      'status', new.status,
      'previous_status', case when tg_op = 'UPDATE' then old.status else null end,
      'scope', new.scope,
      'idempotency_key', new.idempotency_key
    )
  );

  return new;
end;
$$;

create or replace function private.audit_privacy_legal_holds()
returns trigger
language plpgsql
security definer
set search_path = private, public
as $$
begin
  insert into private.privacy_audit_events (
    owner_user_id,
    subject_type,
    subject_id,
    event_type,
    actor_user_id,
    payload
  )
  values (
    new.user_id,
    'privacy_legal_hold',
    new.id,
    case
      when tg_op = 'INSERT' then 'privacy_legal_hold.placed'
      when old.released_at is null and new.released_at is not null then 'privacy_legal_hold.released'
      else 'privacy_legal_hold.updated'
    end,
    (select auth.uid()),
    jsonb_build_object(
      'scope', new.scope,
      'reason', new.reason,
      'external_reference', new.external_reference,
      'released_at', new.released_at,
      'released_reason', new.released_reason
    )
  );

  return new;
end;
$$;

create or replace function private.audit_retention_candidates()
returns trigger
language plpgsql
security definer
set search_path = private, public
as $$
begin
  insert into private.privacy_audit_events (
    owner_user_id,
    subject_type,
    subject_id,
    event_type,
    actor_user_id,
    payload
  )
  values (
    new.owner_user_id,
    'retention_candidate',
    new.id,
    case
      when tg_op = 'INSERT' then 'retention_candidate.detected'
      when old.status is distinct from new.status then 'retention_candidate.status_changed'
      else 'retention_candidate.refreshed'
    end,
    (select auth.uid()),
    jsonb_build_object(
      'policy_key', new.policy_key,
      'source_table', new.source_table,
      'source_id', new.source_id,
      'status', new.status,
      'previous_status', case when tg_op = 'UPDATE' then old.status else null end,
      'active_legal_hold', new.active_legal_hold,
      'eligible_at', new.eligible_at,
      'process_result', new.process_result
    )
  );

  return new;
end;
$$;

drop trigger if exists privacy_requests_audit_trigger on public.privacy_requests;
create trigger privacy_requests_audit_trigger
  after insert or update on public.privacy_requests
  for each row execute function private.audit_privacy_requests();

drop trigger if exists privacy_legal_holds_audit_trigger on private.privacy_legal_holds;
create trigger privacy_legal_holds_audit_trigger
  after insert or update on private.privacy_legal_holds
  for each row execute function private.audit_privacy_legal_holds();

drop trigger if exists retention_candidates_audit_trigger on private.retention_candidates;
create trigger retention_candidates_audit_trigger
  after insert or update on private.retention_candidates
  for each row execute function private.audit_retention_candidates();

drop trigger if exists update_privacy_requests_updated_at on public.privacy_requests;
create trigger update_privacy_requests_updated_at
  before update on public.privacy_requests
  for each row execute function public.update_updated_at_column();

drop trigger if exists update_privacy_legal_holds_updated_at on private.privacy_legal_holds;
create trigger update_privacy_legal_holds_updated_at
  before update on private.privacy_legal_holds
  for each row execute function public.update_updated_at_column();

drop trigger if exists update_retention_candidates_updated_at on private.retention_candidates;
create trigger update_retention_candidates_updated_at
  before update on private.retention_candidates
  for each row execute function public.update_updated_at_column();

create or replace function public.submit_privacy_request(
  p_request_type text,
  p_scope jsonb default '{}'::jsonb,
  p_idempotency_key text default null
)
returns public.privacy_requests
language plpgsql
security definer
set search_path = public, private
as $$
declare
  requester_id uuid := (select auth.uid());
  normalized_scope jsonb := coalesce(p_scope, '{}'::jsonb);
  normalized_key text;
  request_row public.privacy_requests;
begin
  if requester_id is null then
    raise exception 'authentication required' using errcode = '42501';
  end if;

  if p_request_type not in ('export', 'erasure') then
    raise exception 'unsupported privacy request type' using errcode = '22023';
  end if;

  if jsonb_typeof(normalized_scope) <> 'object' then
    raise exception 'privacy request scope must be a json object' using errcode = '22023';
  end if;

  normalized_key := left(
    coalesce(
      nullif(trim(p_idempotency_key), ''),
      md5(p_request_type || ':' || normalized_scope::text)
    ),
    120
  );

  select *
  into request_row
  from public.privacy_requests
  where user_id = requester_id
    and request_type = p_request_type
    and idempotency_key = normalized_key
    and status in ('requested', 'processing', 'blocked_legal_hold')
  order by requested_at desc
  limit 1;

  if request_row.id is not null then
    return request_row;
  end if;

  insert into public.privacy_requests (
    user_id,
    requested_by,
    request_type,
    scope,
    idempotency_key
  )
  values (
    requester_id,
    requester_id,
    p_request_type,
    normalized_scope,
    normalized_key
  )
  returning * into request_row;

  return request_row;
end;
$$;

revoke all on function public.submit_privacy_request(text, jsonb, text) from public, anon;
grant execute on function public.submit_privacy_request(text, jsonb, text) to authenticated;

create or replace function public.place_privacy_legal_hold_for_service(
  p_user_id uuid,
  p_reason text,
  p_scope jsonb default '{}'::jsonb,
  p_external_reference text default null
)
returns private.privacy_legal_holds
language plpgsql
security definer
set search_path = private, public
as $$
declare
  normalized_scope jsonb := coalesce(p_scope, '{}'::jsonb);
  hold_row private.privacy_legal_holds;
begin
  if p_user_id is null then
    raise exception 'user_id is required' using errcode = '22023';
  end if;

  if nullif(trim(coalesce(p_reason, '')), '') is null then
    raise exception 'legal hold reason is required' using errcode = '22023';
  end if;

  if jsonb_typeof(normalized_scope) <> 'object' then
    raise exception 'legal hold scope must be a json object' using errcode = '22023';
  end if;

  select *
  into hold_row
  from private.privacy_legal_holds
  where user_id = p_user_id
    and released_at is null
    and scope = normalized_scope
    and coalesce(external_reference, '') = coalesce(p_external_reference, '')
  order by placed_at desc
  limit 1;

  if hold_row.id is not null then
    return hold_row;
  end if;

  insert into private.privacy_legal_holds (
    user_id,
    scope,
    reason,
    external_reference
  )
  values (
    p_user_id,
    normalized_scope,
    left(trim(p_reason), 500),
    nullif(trim(coalesce(p_external_reference, '')), '')
  )
  returning * into hold_row;

  return hold_row;
end;
$$;

revoke all on function public.place_privacy_legal_hold_for_service(uuid, text, jsonb, text) from public, anon, authenticated;
grant execute on function public.place_privacy_legal_hold_for_service(uuid, text, jsonb, text) to service_role;

create or replace function public.release_privacy_legal_hold_for_service(
  p_hold_id uuid,
  p_release_reason text default null
)
returns private.privacy_legal_holds
language plpgsql
security definer
set search_path = private, public
as $$
declare
  hold_row private.privacy_legal_holds;
begin
  update private.privacy_legal_holds
  set released_at = coalesce(released_at, now()),
      released_reason = case
        when released_at is null then nullif(left(trim(coalesce(p_release_reason, 'released')), 500), '')
        else released_reason
      end,
      released_by = case
        when released_at is null then coalesce(nullif(current_setting('request.jwt.claim.role', true), ''), current_user)
        else released_by
      end
  where id = p_hold_id
    and released_at is null
  returning * into hold_row;

  if hold_row.id is not null then
    return hold_row;
  end if;

  select *
  into hold_row
  from private.privacy_legal_holds
  where id = p_hold_id;

  if hold_row.id is null then
    raise exception 'legal hold not found' using errcode = 'P0002';
  end if;

  return hold_row;
end;
$$;

revoke all on function public.release_privacy_legal_hold_for_service(uuid, text) from public, anon, authenticated;
grant execute on function public.release_privacy_legal_hold_for_service(uuid, text) to service_role;

create or replace function public.claim_privacy_requests_for_service(
  p_limit integer,
  p_worker_id uuid
)
returns setof public.privacy_requests
language plpgsql
security definer
set search_path = public, private
as $$
begin
  if p_limit < 1 or p_limit > 100 then
    raise exception 'invalid claim limit' using errcode = '22023';
  end if;

  update public.privacy_requests request_row
  set status = 'blocked_legal_hold',
      legal_hold_blocked_at = coalesce(request_row.legal_hold_blocked_at, now()),
      last_status_at = now(),
      status_detail = request_row.status_detail || jsonb_build_object('legal_hold', 'active')
  where request_row.status = 'requested'
    and request_row.request_type = 'erasure'
    and exists (
      select 1
      from private.privacy_legal_holds hold_row
      where hold_row.user_id = request_row.user_id
        and hold_row.released_at is null
    );

  update public.privacy_requests request_row
  set status = 'requested',
      legal_hold_blocked_at = null,
      last_status_at = now(),
      status_detail = request_row.status_detail - 'legal_hold'
  where request_row.status = 'blocked_legal_hold'
    and not exists (
      select 1
      from private.privacy_legal_holds hold_row
      where hold_row.user_id = request_row.user_id
        and hold_row.released_at is null
    );

  return query
  with candidates as (
    select request_row.id
    from public.privacy_requests request_row
    where request_row.status = 'requested'
      or (
        request_row.status = 'processing'
        and request_row.claimed_at < now() - interval '10 minutes'
      )
    order by request_row.requested_at, request_row.id
    for update of request_row skip locked
    limit p_limit
  )
  update public.privacy_requests request_row
  set status = 'processing',
      claimed_at = now(),
      claim_token = p_worker_id,
      last_status_at = now()
  from candidates
  where request_row.id = candidates.id
  returning request_row.*;
end;
$$;

revoke all on function public.claim_privacy_requests_for_service(integer, uuid) from public, anon, authenticated;
grant execute on function public.claim_privacy_requests_for_service(integer, uuid) to service_role;

create or replace function public.resolve_privacy_request_for_service(
  p_request_id uuid,
  p_status text,
  p_status_detail jsonb default '{}'::jsonb
)
returns public.privacy_requests
language plpgsql
security definer
set search_path = public, private
as $$
declare
  request_row public.privacy_requests;
  normalized_detail jsonb := coalesce(p_status_detail, '{}'::jsonb);
begin
  if p_status not in ('completed', 'cancelled', 'failed', 'blocked_legal_hold') then
    raise exception 'invalid privacy request resolution status' using errcode = '22023';
  end if;

  if jsonb_typeof(normalized_detail) <> 'object' then
    raise exception 'privacy request status detail must be a json object' using errcode = '22023';
  end if;

  update public.privacy_requests
  set status = p_status,
      status_detail = normalized_detail,
      legal_hold_blocked_at = case when p_status = 'blocked_legal_hold' then coalesce(legal_hold_blocked_at, now()) else legal_hold_blocked_at end,
      processed_at = case when p_status in ('completed', 'cancelled', 'failed') then now() else processed_at end,
      closed_at = case when p_status in ('completed', 'cancelled', 'failed') then now() else null end,
      claimed_at = null,
      claim_token = null,
      last_status_at = now()
  where id = p_request_id
  returning * into request_row;

  if request_row.id is null then
    raise exception 'privacy request not found' using errcode = 'P0002';
  end if;

  return request_row;
end;
$$;

revoke all on function public.resolve_privacy_request_for_service(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function public.resolve_privacy_request_for_service(uuid, text, jsonb) to service_role;

create or replace function public.refresh_retention_candidates_for_service(
  p_limit integer default 500,
  p_owner_user_id uuid default null
)
returns integer
language plpgsql
security definer
set search_path = public, private
as $$
declare
  upsert_count integer := 0;
begin
  if p_limit < 1 or p_limit > 1000 then
    raise exception 'retention refresh limit must be between 1 and 1000' using errcode = '22023';
  end if;

  with source_rows as (
    select *
    from (
      select
        agent.user_id as owner_user_id,
        'conversations'::text as source_table,
        conversation.id as source_id,
        coalesce(conversation.last_message_at, conversation.created_at) as source_recorded_at,
        coalesce(conversation.last_message_at, conversation.created_at) + interval '12 months' as eligible_at
      from public.conversations conversation
      join public.agents agent on agent.id = conversation.agent_id
      where conversation.status in ('closed', 'transferred')
        and coalesce(conversation.last_message_at, conversation.created_at) <= now() - interval '12 months'
        and (p_owner_user_id is null or agent.user_id = p_owner_user_id)

      union all

      select
        agent.user_id as owner_user_id,
        'messages'::text as source_table,
        message.id as source_id,
        message.created_at as source_recorded_at,
        message.created_at + interval '12 months' as eligible_at
      from public.messages message
      join public.conversations conversation on conversation.id = message.conversation_id
      join public.agents agent on agent.id = conversation.agent_id
      where conversation.status in ('closed', 'transferred')
        and message.created_at <= now() - interval '12 months'
        and (p_owner_user_id is null or agent.user_id = p_owner_user_id)

      union all

      select
        campaign.user_id as owner_user_id,
        'blast_campaigns'::text as source_table,
        campaign.id as source_id,
        coalesce(campaign.completed_at, campaign.started_at, campaign.created_at) as source_recorded_at,
        coalesce(campaign.completed_at, campaign.started_at, campaign.created_at) + interval '12 months' as eligible_at
      from public.blast_campaigns campaign
      where campaign.status in ('completed', 'error', 'paused')
        and coalesce(campaign.completed_at, campaign.started_at, campaign.created_at) <= now() - interval '12 months'
        and (p_owner_user_id is null or campaign.user_id = p_owner_user_id)

      union all

      select
        campaign.user_id as owner_user_id,
        'blast_contacts'::text as source_table,
        contact.id as source_id,
        coalesce(contact.sent_at, contact.created_at) as source_recorded_at,
        coalesce(contact.sent_at, contact.created_at) + interval '12 months' as eligible_at
      from public.blast_contacts contact
      join public.blast_campaigns campaign on campaign.id = contact.campaign_id
      where campaign.status in ('completed', 'error', 'paused')
        and coalesce(contact.sent_at, contact.created_at) <= now() - interval '12 months'
        and (p_owner_user_id is null or campaign.user_id = p_owner_user_id)

      union all

      select
        appointment.user_id as owner_user_id,
        'appointments'::text as source_table,
        appointment.id as source_id,
        coalesce(appointment.end_time, appointment.start_time, appointment.created_at) as source_recorded_at,
        coalesce(appointment.end_time, appointment.start_time, appointment.created_at) + interval '12 months' as eligible_at
      from public.appointments appointment
      where appointment.status in ('completed', 'cancelled')
        and coalesce(appointment.end_time, appointment.start_time, appointment.created_at) <= now() - interval '12 months'
        and (p_owner_user_id is null or appointment.user_id = p_owner_user_id)

      union all

      select
        blacklist.user_id as owner_user_id,
        'blacklist'::text as source_table,
        blacklist.id as source_id,
        blacklist.created_at as source_recorded_at,
        blacklist.created_at + interval '12 months' as eligible_at
      from public.blacklist blacklist
      where blacklist.created_at <= now() - interval '12 months'
        and (p_owner_user_id is null or blacklist.user_id = p_owner_user_id)

      union all

      select
        warmup.user_id as owner_user_id,
        'chip_warmups'::text as source_table,
        warmup.id as source_id,
        warmup.created_at as source_recorded_at,
        warmup.created_at + interval '12 months' as eligible_at
      from public.chip_warmups warmup
      where warmup.created_at <= now() - interval '12 months'
        and (p_owner_user_id is null or warmup.user_id = p_owner_user_id)
    ) eligible_rows
    order by eligible_at, source_table, source_id
    limit p_limit
  ),
  upserted as (
    insert into private.retention_candidates (
      policy_key,
      owner_user_id,
      source_table,
      source_id,
      source_recorded_at,
      eligible_at,
      status,
      active_legal_hold,
      first_seen_at,
      last_seen_at
    )
    select
      'default_12_month_owner_review',
      source_row.owner_user_id,
      source_row.source_table,
      source_row.source_id,
      source_row.source_recorded_at,
      source_row.eligible_at,
      case
        when exists (
          select 1
          from private.privacy_legal_holds hold_row
          where hold_row.user_id = source_row.owner_user_id
            and hold_row.released_at is null
        ) then 'held'
        else 'pending_review'
      end,
      exists (
        select 1
        from private.privacy_legal_holds hold_row
        where hold_row.user_id = source_row.owner_user_id
          and hold_row.released_at is null
      ),
      now(),
      now()
    from source_rows source_row
    on conflict (policy_key, source_table, source_id) do update
    set owner_user_id = excluded.owner_user_id,
        source_recorded_at = excluded.source_recorded_at,
        eligible_at = excluded.eligible_at,
        active_legal_hold = excluded.active_legal_hold,
        last_seen_at = now(),
        status = case
          when excluded.active_legal_hold then 'held'
          when private.retention_candidates.status = 'held' and not excluded.active_legal_hold then 'pending_review'
          else private.retention_candidates.status
        end,
        claim_token = case
          when excluded.active_legal_hold then null
          when private.retention_candidates.status = 'held' and not excluded.active_legal_hold then null
          else private.retention_candidates.claim_token
        end,
        claimed_at = case
          when excluded.active_legal_hold then null
          when private.retention_candidates.status = 'held' and not excluded.active_legal_hold then null
          else private.retention_candidates.claimed_at
        end
    returning 1
  )
  select count(*)::integer into upsert_count from upserted;

  return upsert_count;
end;
$$;

revoke all on function public.refresh_retention_candidates_for_service(integer, uuid) from public, anon, authenticated;
grant execute on function public.refresh_retention_candidates_for_service(integer, uuid) to service_role;

create or replace function public.claim_retention_candidates_for_service(
  p_limit integer,
  p_worker_id uuid
)
returns setof private.retention_candidates
language plpgsql
security definer
set search_path = private, public
as $$
begin
  if p_limit < 1 or p_limit > 250 then
    raise exception 'invalid claim limit' using errcode = '22023';
  end if;

  return query
  with candidates as (
    select candidate.id
    from private.retention_candidates candidate
    where candidate.active_legal_hold = false
      and (
        candidate.status = 'pending_review'
        or (
          candidate.status = 'processing'
          and candidate.claimed_at < now() - interval '10 minutes'
        )
      )
    order by candidate.eligible_at, candidate.source_table, candidate.source_id
    for update of candidate skip locked
    limit p_limit
  )
  update private.retention_candidates candidate
  set status = 'processing',
      claim_token = p_worker_id,
      claimed_at = now()
  from candidates
  where candidate.id = candidates.id
  returning candidate.*;
end;
$$;

revoke all on function public.claim_retention_candidates_for_service(integer, uuid) from public, anon, authenticated;
grant execute on function public.claim_retention_candidates_for_service(integer, uuid) to service_role;

create or replace function public.resolve_retention_candidate_for_service(
  p_candidate_id uuid,
  p_status text,
  p_process_result jsonb default '{}'::jsonb
)
returns private.retention_candidates
language plpgsql
security definer
set search_path = private, public
as $$
declare
  candidate_row private.retention_candidates;
  normalized_result jsonb := coalesce(p_process_result, '{}'::jsonb);
begin
  if p_status not in ('reviewed', 'held', 'skipped') then
    raise exception 'invalid retention candidate resolution status' using errcode = '22023';
  end if;

  if jsonb_typeof(normalized_result) <> 'object' then
    raise exception 'retention candidate result must be a json object' using errcode = '22023';
  end if;

  update private.retention_candidates
  set status = case
        when active_legal_hold then 'held'
        else p_status
      end,
      process_result = normalized_result,
      processed_at = now(),
      claim_token = null,
      claimed_at = null
  where id = p_candidate_id
  returning * into candidate_row;

  if candidate_row.id is null then
    raise exception 'retention candidate not found' using errcode = 'P0002';
  end if;

  return candidate_row;
end;
$$;

revoke all on function public.resolve_retention_candidate_for_service(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function public.resolve_retention_candidate_for_service(uuid, text, jsonb) to service_role;

create index if not exists idx_agent_message_jobs_conversation_updated
  on public.agent_message_jobs (conversation_id, updated_at desc, id);

create index if not exists idx_blast_campaigns_user_created
  on public.blast_campaigns (user_id, created_at desc, id);

create index if not exists idx_blast_contacts_campaign_sent_desc
  on public.blast_contacts (campaign_id, sent_at desc, id);

alter table public.pipeline_sellers
  drop constraint if exists pipeline_sellers_pipeline_seller_key;

do $$
declare
  policy_row record;
begin
  for policy_row in
    select schemaname, tablename, policyname, qual, with_check
    from pg_policies
    where schemaname in ('public', 'storage')
      and (
        coalesce(qual, '') like '%auth.uid()%' or
        coalesce(with_check, '') like '%auth.uid()%'
      )
  loop
    if policy_row.qual is not null then
      execute format(
        'alter policy %I on %I.%I using (%s)',
        policy_row.policyname,
        policy_row.schemaname,
        policy_row.tablename,
        replace(policy_row.qual, 'auth.uid()', '(select auth.uid())')
      );
    end if;

    if policy_row.with_check is not null then
      execute format(
        'alter policy %I on %I.%I with check (%s)',
        policy_row.policyname,
        policy_row.schemaname,
        policy_row.tablename,
        replace(policy_row.with_check, 'auth.uid()', '(select auth.uid())')
      );
    end if;
  end loop;
end;
$$;

commit;
