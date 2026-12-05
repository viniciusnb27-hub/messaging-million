begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- No DML was removed: the original statement is DDL, functions, triggers,
-- policies and grants only.
-- Adaptation: production stored an unqualified digest() call in
-- private.crm_enqueue_campaign_journey, which fails with "function
-- digest(text, unknown) does not exist" because pgcrypto lives in schema
-- extensions. Production fixed it in 20260729143006 (fix_campaign_journey_hash)
-- by adding extensions to the search_path. The call is schema-qualified here so
-- a replay that stops at this batch is valid; the later version still replaces
-- the function with production's final text.

-- Campaign audiences from EVA Leads are frozen when selected. This keeps the
-- delivery queue reproducible even when the source base changes later.

alter table public.blast_campaigns
  add column if not exists source_type text not null default 'upload'
    check (source_type in ('upload', 'eva_leads_ifood', 'eva_leads_receita')),
  add column if not exists source_query jsonb not null default '{}'::jsonb,
  add column if not exists source_snapshot jsonb not null default '{}'::jsonb,
  add column if not exists offered_product text,
  add column if not exists estimated_duration_seconds integer,
  add column if not exists estimated_response_rate numeric(7, 6),
  add column if not exists estimated_conversion_rate numeric(7, 6),
  add column if not exists empresa_id uuid references public.crm_empresas(id) on delete restrict;

alter table public.blast_contacts
  add column if not exists source_system text,
  add column if not exists source_lead_id bigint,
  add column if not exists source_cnpj_digits text,
  add column if not exists source_person_type text not null default 'pf'
    check (source_person_type in ('pf', 'pj'));

create index if not exists blast_campaigns_empresa_created_idx
  on public.blast_campaigns (empresa_id, created_at desc);
create index if not exists blast_contacts_source_identity_idx
  on public.blast_contacts (source_system, source_lead_id)
  where source_lead_id is not null;

create table if not exists public.crm_campaign_lead_journey (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid references public.crm_empresas(id) on delete restrict,
  campaign_id uuid not null references public.blast_campaigns(id) on delete cascade,
  contact_id uuid references public.blast_contacts(id) on delete set null,
  source_system text not null default 'upload',
  source_lead_id bigint,
  source_cnpj_digits text,
  person_type text not null check (person_type in ('pf', 'pj')),
  phone_hash text,
  event_type text not null check (event_type in ('reserved', 'sent', 'replied', 'qualified', 'converted', 'lost', 'invalid_contact', 'opted_out', 'failed', 'cancelled')),
  offered_product text,
  message_variant text,
  response_text text,
  qualification jsonb not null default '{}'::jsonb,
  occurred_at timestamptz not null default now(),
  recorded_by uuid references auth.users(id) on delete set null,
  idempotency_key text not null unique,
  created_at timestamptz not null default now()
);

create index if not exists crm_campaign_lead_journey_campaign_idx
  on public.crm_campaign_lead_journey (campaign_id, occurred_at desc);
create index if not exists crm_campaign_lead_journey_empresa_idx
  on public.crm_campaign_lead_journey (empresa_id, occurred_at desc);
create index if not exists crm_campaign_lead_journey_source_idx
  on public.crm_campaign_lead_journey (source_system, source_lead_id, occurred_at desc)
  where source_lead_id is not null;

create table if not exists private.crm_campaign_lead_sync_outbox (
  id uuid primary key default gen_random_uuid(),
  journey_id uuid not null unique references public.crm_campaign_lead_journey(id) on delete cascade,
  status text not null default 'pending' check (status in ('pending', 'processing', 'delivered', 'failed')),
  attempts integer not null default 0,
  next_attempt_at timestamptz not null default now(),
  last_error text,
  delivered_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists crm_campaign_lead_sync_outbox_ready_idx
  on private.crm_campaign_lead_sync_outbox (next_attempt_at, created_at)
  where status in ('pending', 'failed');

alter table public.crm_campaign_lead_journey enable row level security;
alter table private.crm_campaign_lead_sync_outbox enable row level security;
revoke all on private.crm_campaign_lead_sync_outbox from public, anon, authenticated;
grant select on public.crm_campaign_lead_journey to authenticated;
grant all on public.crm_campaign_lead_journey, private.crm_campaign_lead_sync_outbox to service_role;

drop policy if exists "Campaign members read lead journey" on public.crm_campaign_lead_journey;
create policy "Campaign members read lead journey"
  on public.crm_campaign_lead_journey for select to authenticated
  using (
    exists (
      select 1 from public.blast_campaigns campaign
      where campaign.id = crm_campaign_lead_journey.campaign_id
        and campaign.user_id = (select auth.uid())
    )
  );

create or replace function private.crm_campaign_company_from_agent()
returns trigger
language plpgsql security definer
set search_path = pg_catalog, public, private
as $$
begin
  if new.empresa_id is null then
    select agent.empresa_id into new.empresa_id
    from public.agents agent
    where agent.id = new.agent_id;
  end if;
  return new;
end;
$$;

drop trigger if exists crm_campaign_company_from_agent on public.blast_campaigns;
create trigger crm_campaign_company_from_agent
  before insert or update of agent_id on public.blast_campaigns
  for each row execute function private.crm_campaign_company_from_agent();

create or replace function private.crm_enqueue_campaign_journey(
  p_campaign_id uuid,
  p_contact_id uuid,
  p_event_type text,
  p_response_text text default null,
  p_message_variant text default null,
  p_key_suffix text default null
)
returns void
language plpgsql security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_campaign public.blast_campaigns%rowtype;
  v_contact public.blast_contacts%rowtype;
  v_journey_id uuid;
  v_key text;
begin
  select * into v_campaign from public.blast_campaigns where id = p_campaign_id;
  select * into v_contact from public.blast_contacts where id = p_contact_id;
  if v_campaign.id is null or v_contact.id is null then return; end if;

  v_key := concat('campaign:', p_campaign_id::text, ':contact:', p_contact_id::text, ':', p_event_type, ':', coalesce(p_key_suffix, '0'));
  insert into public.crm_campaign_lead_journey (
    empresa_id, campaign_id, contact_id, source_system, source_lead_id,
    source_cnpj_digits, person_type, phone_hash, event_type, offered_product,
    message_variant, response_text, recorded_by, idempotency_key
  ) values (
    v_campaign.empresa_id, p_campaign_id, p_contact_id,
    coalesce(v_contact.source_system, case when v_contact.source_cnpj_digits is not null then 'eva_leads' else 'upload' end),
    v_contact.source_lead_id, v_contact.source_cnpj_digits,
    coalesce(v_contact.source_person_type, case when v_contact.source_cnpj_digits ~ '^[0-9]{14}$' then 'pj' else 'pf' end),
    encode(extensions.digest(regexp_replace(coalesce(v_contact.phone, ''), '\D', '', 'g'), 'sha256'), 'hex'),
    p_event_type, v_campaign.offered_product, p_message_variant,
    nullif(left(coalesce(p_response_text, ''), 5000), ''), v_campaign.user_id, v_key
  ) on conflict (idempotency_key) do update set response_text = excluded.response_text
    where crm_campaign_lead_journey.response_text is null and excluded.response_text is not null
  returning id into v_journey_id;

  if v_journey_id is not null then
    insert into private.crm_campaign_lead_sync_outbox (journey_id)
    values (v_journey_id)
    on conflict (journey_id) do nothing;
  end if;
end;
$$;

create or replace function private.crm_track_blast_contact_journey()
returns trigger
language plpgsql security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_event text;
begin
  if tg_op = 'INSERT' then
    perform private.crm_enqueue_campaign_journey(new.campaign_id, new.id, 'reserved', null, null, 'created');
    return new;
  end if;

  if new.status is distinct from old.status then
    v_event := case new.status::text
      when 'sent' then 'sent'
      when 'replied' then 'replied'
      when 'error' then 'failed'
      when 'cancelled' then 'cancelled'
      else null
    end;
    if v_event is not null then
      perform private.crm_enqueue_campaign_journey(new.campaign_id, new.id, v_event, null,
        new.metadata ->> 'message_variation_index', coalesce(new.attempt_count::text, '0'));
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists crm_track_blast_contact_journey on public.blast_contacts;
create trigger crm_track_blast_contact_journey
  after insert or update of status on public.blast_contacts
  for each row execute function private.crm_track_blast_contact_journey();

create or replace function private.crm_track_blast_reply_journey()
returns trigger
language plpgsql security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_contact_id uuid;
  v_campaign_id uuid;
begin
  if new.role::text <> 'user' then return new; end if;
  select contact.id, contact.campaign_id into v_contact_id, v_campaign_id
  from public.conversations conversation
  join public.blast_campaigns campaign on campaign.agent_id = conversation.agent_id
  join public.blast_contacts contact on contact.campaign_id = campaign.id
    and regexp_replace(contact.phone, '\D', '', 'g') = regexp_replace(conversation.contact_number, '\D', '', 'g')
  where conversation.id = new.conversation_id
  order by contact.sent_at desc nulls last, contact.created_at desc
  limit 1;
  if v_contact_id is not null then
    update public.blast_contacts set status = 'replied' where id = v_contact_id and status = 'sent';
    perform private.crm_enqueue_campaign_journey(v_campaign_id, v_contact_id, 'replied', new.content, null, new.id::text);
  end if;
  return new;
end;
$$;

drop trigger if exists crm_track_blast_reply_journey on public.messages;
create trigger crm_track_blast_reply_journey
  after insert on public.messages
  for each row execute function private.crm_track_blast_reply_journey();

create or replace function public.crm_claim_campaign_lead_sync_outbox(p_limit integer default 100)
returns table (
  outbox_id uuid, idempotency_key text, source_system text, source_lead_id bigint,
  source_cnpj_digits text, person_type text, phone_hash text, empresa_id uuid,
  client_company_name text, campaign_id uuid, campaign_name text, offered_product text,
  event_type text, response_text text, qualification jsonb, occurred_at timestamptz
)
language plpgsql security definer
set search_path = pg_catalog, public, private
as $$
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Apenas o worker interno pode sincronizar leads' using errcode = '42501';
  end if;
  return query
  with picked as (
    select outbox.id
    from private.crm_campaign_lead_sync_outbox outbox
    where outbox.status in ('pending', 'failed') and outbox.next_attempt_at <= now()
    order by outbox.created_at
    for update skip locked
    limit least(greatest(coalesce(p_limit, 100), 1), 250)
  ), claimed as (
    update private.crm_campaign_lead_sync_outbox outbox
    set status = 'processing', attempts = attempts + 1, updated_at = now()
    from picked where outbox.id = picked.id
    returning outbox.id, outbox.journey_id
  )
  select claimed.id, journey.idempotency_key, journey.source_system, journey.source_lead_id,
    journey.source_cnpj_digits, journey.person_type, journey.phone_hash, journey.empresa_id,
    empresa.name, journey.campaign_id, campaign.name, journey.offered_product, journey.event_type,
    journey.response_text, journey.qualification, journey.occurred_at
  from claimed
  join public.crm_campaign_lead_journey journey on journey.id = claimed.journey_id
  join public.blast_campaigns campaign on campaign.id = journey.campaign_id
  left join public.crm_empresas empresa on empresa.id = journey.empresa_id;
end;
$$;

create or replace function public.crm_complete_campaign_lead_sync_outbox(
  p_outbox_id uuid, p_delivered boolean, p_error text default null
)
returns boolean
language plpgsql security definer
set search_path = pg_catalog, public, private
as $$
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Apenas o worker interno pode sincronizar leads' using errcode = '42501';
  end if;
  update private.crm_campaign_lead_sync_outbox
  set status = case when p_delivered then 'delivered' else 'failed' end,
      delivered_at = case when p_delivered then now() else null end,
      last_error = case when p_delivered then null else left(coalesce(p_error, 'Falha de integracao'), 500) end,
      next_attempt_at = case when p_delivered then now() else now() + make_interval(secs => least(3600, 30 * (2 ^ least(attempts, 6))::integer)) end,
      updated_at = now()
  where id = p_outbox_id and status = 'processing';
  return found;
end;
$$;

revoke all on function private.crm_campaign_company_from_agent() from public, anon, authenticated;
revoke all on function private.crm_enqueue_campaign_journey(uuid, uuid, text, text, text, text) from public, anon, authenticated;
revoke all on function private.crm_track_blast_contact_journey() from public, anon, authenticated;
revoke all on function private.crm_track_blast_reply_journey() from public, anon, authenticated;
revoke all on function public.crm_claim_campaign_lead_sync_outbox(integer) from public, anon, authenticated;
revoke all on function public.crm_complete_campaign_lead_sync_outbox(uuid, boolean, text) from public, anon, authenticated;
grant execute on function public.crm_claim_campaign_lead_sync_outbox(integer) to service_role;
grant execute on function public.crm_complete_campaign_lead_sync_outbox(uuid, boolean, text) to service_role;

commit;
