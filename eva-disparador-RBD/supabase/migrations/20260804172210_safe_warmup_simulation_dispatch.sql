begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- Simulation-only lane. Existing campaigns preserve their legacy path while
-- warmup_enabled remains false (the safe default).
alter table public.blast_campaigns
  add column if not exists warmup_enabled boolean not null default false,
  add column if not exists warmup_mode text not null default 'single',
  add column if not exists warmup_maturation_hours integer not null default 24,
  add column if not exists warmup_daily_cap integer not null default 10,
  add column if not exists warmup_min_interval_seconds integer not null default 300,
  add column if not exists warmup_max_interval_seconds integer not null default 900;

alter table public.blast_campaigns
  drop constraint if exists blast_campaigns_warmup_mode_check,
  add constraint blast_campaigns_warmup_mode_check
    check (warmup_mode in ('single', 'progressive')),
  drop constraint if exists blast_campaigns_warmup_maturation_check,
  add constraint blast_campaigns_warmup_maturation_check
    check (warmup_maturation_hours >= 24),
  drop constraint if exists blast_campaigns_warmup_daily_cap_check,
  add constraint blast_campaigns_warmup_daily_cap_check
    check (warmup_daily_cap between 1 and 1000),
  drop constraint if exists blast_campaigns_warmup_interval_check,
  add constraint blast_campaigns_warmup_interval_check
    check (
      warmup_min_interval_seconds >= 60
      and warmup_max_interval_seconds >= warmup_min_interval_seconds
      and warmup_max_interval_seconds <= 86400
    );

alter table public.blast_contacts
  add column if not exists warmup_state text not null default 'pending',
  add column if not exists warmup_added_at timestamptz not null default now(),
  add column if not exists warmup_ready_at timestamptz,
  add column if not exists warmup_simulated_at timestamptz,
  add column if not exists warmup_device_id uuid references public.devices(id) on delete set null,
  add column if not exists dispatch_released_at timestamptz;

alter table public.blast_contacts
  drop constraint if exists blast_contacts_warmup_state_check,
  add constraint blast_contacts_warmup_state_check
    check (warmup_state in ('pending', 'ready', 'processing'));

create index if not exists blast_contacts_warmup_ready_idx
  on public.blast_contacts (campaign_id, warmup_added_at, id)
  where warmup_state in ('pending', 'ready');

create table if not exists public.device_warmup_events (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  campaign_id uuid not null references public.blast_campaigns(id) on delete cascade,
  contact_id uuid not null references public.blast_contacts(id) on delete cascade,
  device_id uuid not null references public.devices(id) on delete restrict,
  worker_id uuid not null,
  event_type text not null default 'simulated' check (event_type = 'simulated'),
  occurred_at timestamptz not null default now(),
  metadata jsonb not null default '{}'::jsonb,
  unique (campaign_id, contact_id, event_type)
);

create index if not exists device_warmup_events_device_day_idx
  on public.device_warmup_events (device_id, occurred_at desc);
create index if not exists device_warmup_events_empresa_day_idx
  on public.device_warmup_events (empresa_id, occurred_at desc);

alter table public.device_warmup_events enable row level security;
revoke all on public.device_warmup_events from public, anon;
grant select on public.device_warmup_events to authenticated;
grant all on public.device_warmup_events to service_role;
drop policy if exists device_warmup_events_tenant_select on public.device_warmup_events;
create policy device_warmup_events_tenant_select
  on public.device_warmup_events for select to authenticated
  using (private.crm_has_empresa_access(empresa_id));

-- A campaign may set a stricter maturation period, never a shorter one.
create or replace function public.promote_ready_warmup_contacts(p_limit integer default 50)
returns integer
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  promoted_count integer;
begin
  if auth.role() <> 'service_role' then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  if p_limit is null or p_limit < 1 or p_limit > 50 then
    raise exception 'invalid promotion request' using errcode = '22023';
  end if;
  with candidates as (
    select contact.id
    from public.blast_contacts as contact
    join public.blast_campaigns as campaign on campaign.id = contact.campaign_id
    where campaign.warmup_enabled
      and contact.status = 'pending'
      and contact.warmup_state = 'pending'
      and contact.warmup_added_at <= now()
        - make_interval(hours => greatest(24, campaign.warmup_maturation_hours))
    order by contact.warmup_added_at, contact.id
    for update of contact skip locked
    limit p_limit
  )
  update public.blast_contacts as contact
  set warmup_state = 'ready', warmup_ready_at = now()
  from candidates
  where contact.id = candidates.id;
  get diagnostics promoted_count = row_count;
  return promoted_count;
end;
$$;

-- One simulation is claimed at a time. The chosen device is same-tenant,
-- connected, inside the campaign window, and below its persisted daily cap.
create or replace function public.claim_warmup_contacts(p_limit integer, p_worker_id uuid)
returns setof public.blast_contacts
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if auth.role() <> 'service_role' then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  if p_limit is distinct from 1 or p_worker_id is null then
    raise exception 'warmup claims must request exactly one contact' using errcode = '22023';
  end if;
  return query
  with candidates as (
    select contact.id, selected_device.id as device_id
    from public.blast_contacts as contact
    join public.blast_campaigns as campaign on campaign.id = contact.campaign_id
    join lateral (
      select device.id
      from public.agent_devices as binding
      join public.devices as device on device.id = binding.device_id
      join public.device_empresa_assignments as assignment
        on assignment.device_id = device.id
       and assignment.empresa_id = campaign.empresa_id
       and assignment.released_at is null
      where binding.agent_id = campaign.agent_id
        and binding.lifecycle = 'active'
        and device.status = 'connected'
        and (
          select count(*)
          from public.device_warmup_events as event
          where event.device_id = device.id
            and event.occurred_at >= now() - interval '24 hours'
        ) < campaign.warmup_daily_cap
      order by device.health_score desc nulls last, device.id
      for update of device skip locked
      limit 1
    ) as selected_device on true
    where campaign.warmup_enabled
      and campaign.status = 'running'
      and public.blast_send_window_open(
        campaign.send_timezone, campaign.send_window_start,
        campaign.send_window_end, campaign.send_weekdays, now()
      )
      and contact.status = 'pending'
      and contact.warmup_state = 'ready'
      and contact.warmup_simulated_at is null
      and contact.warmup_added_at <= now() - interval '24 hours'
    order by contact.warmup_ready_at, contact.id
    for update of contact skip locked
    limit 1
  )
  update public.blast_contacts as contact
  set status = 'processing',
      warmup_state = 'processing',
      warmup_device_id = candidates.device_id,
      claimed_at = now(),
      claim_token = p_worker_id,
      attempt_count = contact.attempt_count + 1,
      last_attempt_at = now(),
      error_message = null
  from candidates
  where contact.id = candidates.id
  returning contact.*;
end;
$$;

create or replace function public.complete_warmup_simulation(
  p_contact_id uuid, p_worker_id uuid
)
returns public.blast_contacts
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  contact_row public.blast_contacts;
  campaign_row public.blast_campaigns;
begin
  if auth.role() <> 'service_role' then
    raise exception 'forbidden' using errcode = '42501';
  end if;
  select contact.* into contact_row
  from public.blast_contacts as contact
  where contact.id = p_contact_id
  for update;
  if contact_row.id is null then
    raise exception 'warmup contact not found' using errcode = '55000';
  end if;
  select campaign.* into campaign_row
  from public.blast_campaigns as campaign
  where campaign.id = contact_row.campaign_id;
  if contact_row.status <> 'processing'
     or contact_row.warmup_state <> 'processing'
     or contact_row.claim_token <> p_worker_id
     or contact_row.warmup_device_id is null
     or not campaign_row.warmup_enabled then
    raise exception 'warmup claim is not active' using errcode = '55000';
  end if;
  if not exists (
    select 1
    from public.agent_devices as binding
    join public.device_empresa_assignments as assignment
      on assignment.device_id = binding.device_id
     and assignment.empresa_id = campaign_row.empresa_id
     and assignment.released_at is null
    where binding.agent_id = campaign_row.agent_id
      and binding.device_id = contact_row.warmup_device_id
      and binding.lifecycle = 'active'
  ) then
    raise exception 'warmup device is outside the campaign empresa' using errcode = '23514';
  end if;
  insert into public.device_warmup_events (
    empresa_id, campaign_id, contact_id, device_id, worker_id, metadata
  ) values (
    campaign_row.empresa_id, campaign_row.id, contact_row.id,
    contact_row.warmup_device_id, p_worker_id,
    jsonb_build_object('mode', campaign_row.warmup_mode, 'simulated', true)
  ) on conflict (campaign_id, contact_id, event_type) do nothing;
  update public.blast_contacts
  set status = 'pending',
      warmup_state = 'ready',
      warmup_simulated_at = now(),
      claimed_at = null,
      claim_token = null,
      next_attempt_at = now(),
      error_message = null
  where id = contact_row.id
  returning * into contact_row;
  return contact_row;
end;
$$;

-- Explicit release is state-only. The pre-existing external-effect gate still
-- controls whether the legacy dispatcher can ever claim the contact.
create or replace function public.release_warmed_dispatch(p_campaign_id uuid)
returns integer
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  campaign_row public.blast_campaigns;
  released_count integer;
begin
  select * into campaign_row
  from public.blast_campaigns
  where id = p_campaign_id
  for update;
  if campaign_row.id is null
     or not private.user_has_empresa_capability(
       (select auth.uid()), campaign_row.empresa_id, 'campaigns:manage'
     ) then
    raise exception 'Campaign not found';
  end if;
  if not campaign_row.warmup_enabled then
    raise exception 'Warmup is disabled for this campaign' using errcode = '55000';
  end if;
  update public.blast_contacts as contact
  set dispatch_released_at = coalesce(contact.dispatch_released_at, now())
  where contact.campaign_id = campaign_row.id
    and contact.warmup_state = 'ready'
    and contact.warmup_simulated_at is not null
    and contact.warmup_added_at <= now() - interval '24 hours';
  get diagnostics released_count = row_count;
  return released_count;
end;
$$;

-- Legacy dispatch is unchanged unless a campaign explicitly enables warmup.
-- For an opted-in campaign, the DB itself requires ready + 24h + single or
-- an explicit dispatch release before any external worker can claim it.
create or replace function public.claim_blast_contacts(
  p_campaign_id uuid, p_limit integer, p_worker_id uuid
)
returns setof public.blast_contacts
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  campaign_row public.blast_campaigns;
begin
  if p_limit is null or p_limit < 1 or p_limit > 50 or p_worker_id is null then
    raise exception 'invalid claim request' using errcode = '22023';
  end if;
  select * into campaign_row from public.blast_campaigns where id = p_campaign_id;
  if campaign_row.id is null
     or not private.eva_external_effect_allowed_internal('whatsapp', campaign_row.empresa_id) then
    return;
  end if;
  if not public.blast_send_window_open(
    campaign_row.send_timezone, campaign_row.send_window_start,
    campaign_row.send_window_end, campaign_row.send_weekdays, now()
  ) then
    return;
  end if;
  return query
  with candidates as (
    select contact.id
    from public.blast_contacts as contact
    join public.blast_campaigns as campaign on campaign.id = contact.campaign_id
    where campaign.id = p_campaign_id
      and campaign.status = 'running'
      and (
        not campaign.warmup_enabled
        or (
          contact.warmup_state = 'ready'
          and contact.warmup_simulated_at is not null
          and contact.warmup_added_at <= now() - interval '24 hours'
          and (
            campaign.warmup_mode = 'single'
            or contact.dispatch_released_at is not null
          )
        )
      )
      and (
        (contact.status = 'pending' and coalesce(contact.next_attempt_at, now()) <= now())
        or (contact.status = 'processing' and contact.claimed_at < now() - interval '10 minutes')
      )
    order by coalesce(contact.next_attempt_at, contact.claimed_at, campaign.created_at), contact.id
    for update of contact skip locked
    limit p_limit
  )
  update public.blast_contacts as contact
  set status = 'processing',
      claimed_at = now(),
      claim_token = p_worker_id,
      attempt_count = contact.attempt_count + 1,
      last_attempt_at = now(),
      error_message = null
  from candidates
  where contact.id = candidates.id
  returning contact.*;
end;
$$;

revoke all on function public.promote_ready_warmup_contacts(integer) from public, anon, authenticated;
revoke all on function public.claim_warmup_contacts(integer, uuid) from public, anon, authenticated;
revoke all on function public.complete_warmup_simulation(uuid, uuid) from public, anon, authenticated;
revoke all on function public.release_warmed_dispatch(uuid) from public, anon;
revoke all on function public.claim_blast_contacts(uuid, integer, uuid) from public, anon, authenticated;
grant execute on function public.promote_ready_warmup_contacts(integer) to service_role;
grant execute on function public.claim_warmup_contacts(integer, uuid) to service_role;
grant execute on function public.complete_warmup_simulation(uuid, uuid) to service_role;
grant execute on function public.release_warmed_dispatch(uuid) to authenticated;
grant execute on function public.claim_blast_contacts(uuid, integer, uuid) to service_role;

comment on table public.device_warmup_events is
  'Simulation-only warmup audit. It never represents a provider delivery.';

commit;
