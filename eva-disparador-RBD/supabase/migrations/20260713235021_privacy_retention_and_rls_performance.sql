begin;

create schema if not exists private;

create or replace function private.normalize_privacy_subject(p_phone text)
returns text
language sql
immutable
strict
set search_path = public, private
as $$
  select nullif(regexp_replace(p_phone, '\\D', '', 'g'), '')
$$;

create or replace function private.hash_privacy_subject(p_phone text)
returns text
language sql
immutable
strict
set search_path = public, private, extensions
as $$
  select encode(extensions.digest(private.normalize_privacy_subject(p_phone), 'sha256'), 'hex')
$$;

alter table public.conversations
  add column if not exists privacy_subject_hash text;
alter table public.blast_contacts
  add column if not exists privacy_subject_hash text;

update public.conversations
set privacy_subject_hash = private.hash_privacy_subject(contact_number)
where privacy_subject_hash is null;

update public.blast_contacts
set privacy_subject_hash = private.hash_privacy_subject(phone)
where privacy_subject_hash is null;

create or replace function private.assign_privacy_subject_hash()
returns trigger
language plpgsql
security definer
set search_path = public, private
as $$
begin
  if tg_table_name = 'conversations' then
    new.privacy_subject_hash := case
      when new.contact_number like 'anonymized:%' then null
      else private.hash_privacy_subject(new.contact_number)
    end;
  elsif tg_table_name = 'blast_contacts' then
    new.privacy_subject_hash := case
      when new.phone like 'anonymized:%' then null
      else private.hash_privacy_subject(new.phone)
    end;
  end if;
  return new;
end;
$$;

drop trigger if exists set_conversation_privacy_subject_hash on public.conversations;
create trigger set_conversation_privacy_subject_hash
  before insert or update of contact_number on public.conversations
  for each row execute function private.assign_privacy_subject_hash();

drop trigger if exists set_blast_contact_privacy_subject_hash on public.blast_contacts;
create trigger set_blast_contact_privacy_subject_hash
  before insert or update of phone on public.blast_contacts
  for each row execute function private.assign_privacy_subject_hash();

create index if not exists idx_conversations_privacy_subject_hash
  on public.conversations (privacy_subject_hash)
  where privacy_subject_hash is not null;
create index if not exists idx_blast_contacts_privacy_subject_hash
  on public.blast_contacts (privacy_subject_hash)
  where privacy_subject_hash is not null;
create index if not exists idx_conversations_device_contact_active
  on public.conversations (device_id, contact_number)
  where status in ('active', 'paused', 'transferred');
create index if not exists idx_messages_conversation_created_at
  on public.messages (conversation_id, created_at);

create table if not exists public.privacy_subject_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  subject_hash text not null,
  action text not null check (action in ('export', 'erasure')),
  status text not null default 'pending'
    check (status in ('pending', 'processing', 'completed', 'rejected', 'legal_hold')),
  requested_at timestamptz not null default now(),
  completed_at timestamptz,
  requested_by uuid not null references auth.users(id) on delete restrict,
  processing_note text,
  legal_hold_reason text,
  constraint privacy_subject_requests_completed_at_check
    check ((status = 'completed') = (completed_at is not null))
);

alter table public.privacy_subject_requests enable row level security;
grant select, insert on public.privacy_subject_requests to authenticated;
grant all on public.privacy_subject_requests to service_role;

drop policy if exists "Users read own privacy requests" on public.privacy_subject_requests;
create policy "Users read own privacy requests"
  on public.privacy_subject_requests for select to authenticated
  using (user_id = (select auth.uid()));
drop policy if exists "Users create own privacy requests" on public.privacy_subject_requests;
create policy "Users create own privacy requests"
  on public.privacy_subject_requests for insert to authenticated
  with check (user_id = (select auth.uid()) and requested_by = (select auth.uid()));

create unique index if not exists privacy_subject_requests_open_unique
  on public.privacy_subject_requests (user_id, subject_hash, action)
  where status in ('pending', 'processing', 'legal_hold');
create index if not exists idx_privacy_subject_requests_status_requested
  on public.privacy_subject_requests (status, requested_at);

create table if not exists private.data_retention_runs (
  id uuid primary key default gen_random_uuid(),
  started_at timestamptz not null default now(),
  completed_at timestamptz,
  status text not null check (status in ('running', 'completed', 'failed')),
  conversations_anonymized integer not null default 0,
  messages_redacted integer not null default 0,
  blast_contacts_anonymized integer not null default 0,
  safe_error text
);
alter table private.data_retention_runs enable row level security;
revoke all on private.data_retention_runs from public, anon, authenticated;
grant all on private.data_retention_runs to service_role;

create or replace function public.request_privacy_subject_action(
  p_subject_phone text,
  p_action text
)
returns public.privacy_subject_requests
language plpgsql
security definer
set search_path = public, private
as $$
declare
  requester_id uuid := (select auth.uid());
  subject_hash_value text;
  request_row public.privacy_subject_requests;
begin
  if requester_id is null then
    raise exception 'Authentication required';
  end if;
  if p_action not in ('export', 'erasure') then
    raise exception 'Unsupported privacy request action';
  end if;

  subject_hash_value := private.hash_privacy_subject(p_subject_phone);
  if subject_hash_value is null then
    raise exception 'A valid subject phone is required';
  end if;

  if not exists (
    select 1
    from public.conversations conversation
    join public.agents agent on agent.id = conversation.agent_id
    where agent.user_id = requester_id
      and conversation.privacy_subject_hash = subject_hash_value
    union all
    select 1
    from public.blast_contacts contact
    join public.blast_campaigns campaign on campaign.id = contact.campaign_id
    where campaign.user_id = requester_id
      and contact.privacy_subject_hash = subject_hash_value
  ) then
    raise exception 'Subject not found';
  end if;

  insert into public.privacy_subject_requests (
    user_id, subject_hash, action, requested_by
  ) values (
    requester_id, subject_hash_value, p_action, requester_id
  )
  on conflict (user_id, subject_hash, action)
    where status in ('pending', 'processing', 'legal_hold')
  do update set requested_at = excluded.requested_at
  returning * into request_row;

  return request_row;
end;
$$;
revoke all on function public.request_privacy_subject_action(text, text) from public, anon;
grant execute on function public.request_privacy_subject_action(text, text) to authenticated;

create or replace function public.get_privacy_subject_export(p_subject_phone text)
returns jsonb
language plpgsql
security definer
set search_path = public, private
as $$
declare
  requester_id uuid := (select auth.uid());
  subject_hash_value text;
begin
  if requester_id is null then
    raise exception 'Authentication required';
  end if;
  subject_hash_value := private.hash_privacy_subject(p_subject_phone);
  if subject_hash_value is null then
    raise exception 'A valid subject phone is required';
  end if;
  if not exists (
    select 1
    from public.conversations conversation
    join public.agents agent on agent.id = conversation.agent_id
    where agent.user_id = requester_id
      and conversation.privacy_subject_hash = subject_hash_value
    union all
    select 1
    from public.blast_contacts contact
    join public.blast_campaigns campaign on campaign.id = contact.campaign_id
    where campaign.user_id = requester_id
      and contact.privacy_subject_hash = subject_hash_value
  ) then
    raise exception 'Subject not found';
  end if;

  return jsonb_build_object(
    'generated_at', now(),
    'conversations', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', conversation.id,
        'contact_name', conversation.contact_name,
        'contact_number', conversation.contact_number,
        'status', conversation.status,
        'created_at', conversation.created_at,
        'messages', coalesce((
          select jsonb_agg(jsonb_build_object(
            'role', message.role,
            'content', message.content,
            'media_url', message.media_url,
            'media_type', message.media_type,
            'created_at', message.created_at
          ) order by message.created_at asc)
          from (
            select * from public.messages
            where conversation_id = conversation.id
            order by created_at asc
            limit 500
          ) message
        ), '[]'::jsonb)
      ) order by conversation.created_at desc)
      from (
        select * from public.conversations
        where privacy_subject_hash = subject_hash_value
        order by created_at desc
        limit 100
      ) conversation
      join public.agents agent on agent.id = conversation.agent_id
      where agent.user_id = requester_id
    ), '[]'::jsonb),
    'campaign_contacts', coalesce((
      select jsonb_agg(jsonb_build_object(
        'campaign_id', campaign.id,
        'campaign_name', campaign.name,
        'phone', contact.phone,
        'name', contact.name,
        'status', contact.status,
        'sent_at', contact.sent_at,
        'created_at', contact.created_at
      ) order by contact.created_at desc)
      from public.blast_contacts contact
      join public.blast_campaigns campaign on campaign.id = contact.campaign_id
      where campaign.user_id = requester_id
        and contact.privacy_subject_hash = subject_hash_value
    ), '[]'::jsonb)
  );
end;
$$;
revoke all on function public.get_privacy_subject_export(text) from public, anon;
grant execute on function public.get_privacy_subject_export(text) to authenticated;

create or replace function public.set_privacy_request_legal_hold(
  p_request_id uuid,
  p_active boolean,
  p_reason text default null
)
returns public.privacy_subject_requests
language plpgsql
security definer
set search_path = public, private
as $$
declare
  request_row public.privacy_subject_requests;
begin
  if (select auth.uid()) is null
    or not private.has_role((select auth.uid()), 'admin'::public.app_role) then
    raise exception 'Administrator role required';
  end if;

  update public.privacy_subject_requests
  set status = case when p_active then 'legal_hold' else 'pending' end,
      legal_hold_reason = case when p_active then left(coalesce(p_reason, 'Legal hold'), 500) else null end,
      completed_at = null,
      processing_note = null
  where id = p_request_id
    and status <> 'completed'
  returning * into request_row;

  if request_row.id is null then
    raise exception 'Privacy request not found or already completed';
  end if;
  return request_row;
end;
$$;
revoke all on function public.set_privacy_request_legal_hold(uuid, boolean, text) from public, anon;
grant execute on function public.set_privacy_request_legal_hold(uuid, boolean, text) to authenticated;

create or replace function public.run_data_retention(p_limit integer default 250)
returns jsonb
language plpgsql
security definer
set search_path = public, private
as $$
declare
  run_id uuid;
  cutoff timestamptz := now() - interval '12 months';
  conversation_count integer := 0;
  message_count integer := 0;
  contact_count integer := 0;
begin
  if p_limit < 1 or p_limit > 1000 then
    raise exception 'Retention limit must be between 1 and 1000';
  end if;

  insert into private.data_retention_runs (status)
  values ('running')
  returning id into run_id;

  with candidates as (
    select conversation.id
    from public.conversations conversation
    where conversation.created_at < cutoff
      and conversation.status in ('closed', 'transferred')
      and conversation.privacy_subject_hash is not null
      and not exists (
        select 1
        from public.privacy_subject_requests request
        where request.subject_hash = conversation.privacy_subject_hash
          and request.status = 'legal_hold'
      )
    order by conversation.created_at
    limit p_limit
    for update skip locked
  ), redacted_messages as (
    update public.messages message
    set content = null,
        media_url = null,
        media_type = null
    where message.conversation_id in (select id from candidates)
    returning message.id
  ), redacted_conversations as (
    update public.conversations conversation
    set contact_number = 'anonymized:' || conversation.id::text,
        contact_name = null,
        lead_data = '{}'::jsonb,
        privacy_subject_hash = null
    where conversation.id in (select id from candidates)
    returning conversation.id
  )
  select
    (select count(*)::integer from redacted_conversations),
    (select count(*)::integer from redacted_messages)
  into conversation_count, message_count;

  with candidates as (
    select contact.id
    from public.blast_contacts contact
    join public.blast_campaigns campaign on campaign.id = contact.campaign_id
    where campaign.completed_at < cutoff
      and contact.privacy_subject_hash is not null
      and not exists (
        select 1
        from public.privacy_subject_requests request
        where request.subject_hash = contact.privacy_subject_hash
          and request.status = 'legal_hold'
      )
    order by campaign.completed_at
    limit p_limit
    for update of contact skip locked
  )
  update public.blast_contacts contact
  set phone = 'anonymized:' || contact.id::text,
      name = null,
      custom_vars = null,
      metadata = jsonb_build_object('retention', 'anonymized'),
      error_message = null,
      privacy_subject_hash = null
  where contact.id in (select id from candidates);
  get diagnostics contact_count = row_count;

  update private.data_retention_runs
  set status = 'completed',
      completed_at = now(),
      conversations_anonymized = conversation_count,
      messages_redacted = message_count,
      blast_contacts_anonymized = contact_count
  where id = run_id;

  return jsonb_build_object(
    'run_id', run_id,
    'conversations_anonymized', conversation_count,
    'messages_redacted', message_count,
    'blast_contacts_anonymized', contact_count
  );
exception when others then
  update private.data_retention_runs
  set status = 'failed', completed_at = now(), safe_error = 'retention_failed'
  where id = run_id;
  raise;
end;
$$;
revoke all on function public.run_data_retention(integer) from public, anon, authenticated;
grant execute on function public.run_data_retention(integer) to service_role;

alter table public.pipeline_sellers
  drop constraint if exists pipeline_sellers_pipeline_seller_key;

do $$
declare
  policy_row record;
begin
  for policy_row in
    select schemaname, tablename, policyname, qual, with_check
    from pg_policies
    where schemaname = 'public'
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
