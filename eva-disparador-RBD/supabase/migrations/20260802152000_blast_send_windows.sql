begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- Global safety window used by follow-ups and as the default for new campaigns.
alter table public.blast_dispatch_settings
  add column if not exists send_window_start time not null default time '09:00',
  add column if not exists send_window_end time not null default time '18:00',
  add column if not exists send_weekdays smallint[] not null default array[1,2,3,4,5]::smallint[],
  add column if not exists send_timezone text not null default 'America/Sao_Paulo';

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'blast_dispatch_settings_window_check'
  ) then
    alter table public.blast_dispatch_settings
      add constraint blast_dispatch_settings_window_check
      check (
        send_window_start < send_window_end
        and cardinality(send_weekdays) between 1 and 7
        and send_weekdays <@ array[1,2,3,4,5,6,7]::smallint[]
      );
  end if;
end
$$;

-- Each campaign can override the global window while retaining safe defaults.
alter table public.blast_campaigns
  add column if not exists send_window_start time not null default time '09:00',
  add column if not exists send_window_end time not null default time '18:00',
  add column if not exists send_weekdays smallint[] not null default array[1,2,3,4,5]::smallint[],
  add column if not exists send_timezone text not null default 'America/Sao_Paulo';

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'blast_campaigns_window_check'
  ) then
    alter table public.blast_campaigns
      add constraint blast_campaigns_window_check
      check (
        send_window_start < send_window_end
        and cardinality(send_weekdays) between 1 and 7
        and send_weekdays <@ array[1,2,3,4,5,6,7]::smallint[]
      );
  end if;
end
$$;

create or replace function public.blast_send_window_open(
  p_timezone text,
  p_window_start time,
  p_window_end time,
  p_weekdays smallint[],
  p_at timestamptz default now()
)
returns boolean
language plpgsql
stable
set search_path = public
as $$
declare
  local_now timestamp without time zone;
begin
  local_now := p_at at time zone coalesce(nullif(p_timezone, ''), 'America/Sao_Paulo');
  return extract(isodow from local_now)::smallint = any(coalesce(p_weekdays, array[1,2,3,4,5]::smallint[]))
    and local_now::time >= coalesce(p_window_start, time '09:00')
    and local_now::time < coalesce(p_window_end, time '18:00');
exception when invalid_parameter_value then
  return false;
end;
$$;

revoke all on function public.blast_send_window_open(text, time, time, smallint[], timestamptz)
  from public, anon, authenticated;
grant execute on function public.blast_send_window_open(text, time, time, smallint[], timestamptz)
  to service_role;

-- Defense in depth: no caller can claim a contact outside the campaign window.
create or replace function public.claim_blast_contacts(
  p_campaign_id uuid,
  p_limit integer,
  p_worker_id uuid
)
returns setof public.blast_contacts
language plpgsql
security definer
set search_path = public
as $$
declare
  campaign_row public.blast_campaigns;
begin
  if p_limit < 1 or p_limit > 50 then
    raise exception 'Invalid claim limit';
  end if;

  select * into campaign_row
  from public.blast_campaigns
  where id = p_campaign_id;

  if campaign_row.id is null then
    return;
  end if;

  if not public.blast_send_window_open(
    campaign_row.send_timezone,
    campaign_row.send_window_start,
    campaign_row.send_window_end,
    campaign_row.send_weekdays,
    now()
  ) then
    return;
  end if;

  return query
  with candidates as (
    select contact.id
    from public.blast_contacts contact
    join public.blast_campaigns campaign on campaign.id = contact.campaign_id
    where campaign.id = p_campaign_id
      and campaign.status = 'running'
      and (
        (
          contact.status = 'pending'
          and coalesce(contact.next_attempt_at, now()) <= now()
        )
        or (
          contact.status = 'processing'
          and contact.claimed_at < now() - interval '10 minutes'
        )
      )
    order by coalesce(contact.next_attempt_at, contact.claimed_at, campaign.created_at), contact.id
    for update of contact skip locked
    limit p_limit
  )
  update public.blast_contacts contact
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

revoke all on function public.claim_blast_contacts(uuid, integer, uuid)
  from public, anon, authenticated;
grant execute on function public.claim_blast_contacts(uuid, integer, uuid)
  to service_role;

commit;
