begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: the INSERT into public.blast_dispatch_settings that backfilled
-- one default settings row for every existing public.crm_empresas row (data
-- backfill of production tenants, not schema).

create table if not exists public.blast_dispatch_settings (
  empresa_id uuid primary key references public.crm_empresas(id) on delete cascade,
  min_interval_seconds integer not null default 180,
  daily_limit_per_device integer not null default 200,
  max_concurrent_campaigns integer not null default 1,
  followup_interval_minutes integer not null default 1440,
  max_followups integer not null default 2,
  updated_at timestamptz not null default now(),
  updated_by uuid references auth.users(id) on delete set null,
  constraint blast_dispatch_settings_interval_check
    check (min_interval_seconds between 5 and 86400),
  constraint blast_dispatch_settings_daily_limit_check
    check (daily_limit_per_device between 1 and 10000),
  constraint blast_dispatch_settings_concurrent_check
    check (max_concurrent_campaigns between 1 and 100),
  constraint blast_dispatch_settings_followup_interval_check
    check (followup_interval_minutes between 5 and 10080),
  constraint blast_dispatch_settings_max_followups_check
    check (max_followups between 0 and 20)
);

create index if not exists blast_dispatch_settings_updated_idx
  on public.blast_dispatch_settings (updated_at desc);

alter table public.blast_dispatch_settings enable row level security;

revoke all on public.blast_dispatch_settings from public, anon;
grant select, insert, update on public.blast_dispatch_settings to authenticated;
grant all on public.blast_dispatch_settings to service_role;

drop policy if exists blast_dispatch_settings_member_read on public.blast_dispatch_settings;
create policy blast_dispatch_settings_member_read
  on public.blast_dispatch_settings
  for select to authenticated
  using (private.crm_can_access_empresa(empresa_id));

drop policy if exists blast_dispatch_settings_manager_write on public.blast_dispatch_settings;
create policy blast_dispatch_settings_manager_write
  on public.blast_dispatch_settings
  for all to authenticated
  using (private.crm_can_manage_empresa(empresa_id))
  with check (private.crm_can_manage_empresa(empresa_id));

drop trigger if exists update_blast_dispatch_settings_updated_at
  on public.blast_dispatch_settings;
create trigger update_blast_dispatch_settings_updated_at
  before update on public.blast_dispatch_settings
  for each row execute function public.update_updated_at_column();

create or replace function public.start_blast_campaign(p_campaign_id uuid)
returns public.blast_campaigns
language plpgsql
security definer
set search_path = public, private
as $$
declare
  campaign_row public.blast_campaigns;
  dispatch_row public.blast_dispatch_settings;
  effective_interval integer;
  concurrent_count integer;
begin
  select * into campaign_row
  from public.blast_campaigns
  where id = p_campaign_id
  for update;

  if campaign_row.id is null or campaign_row.user_id <> (select auth.uid()) then
    raise exception 'Campaign not found';
  end if;
  if campaign_row.approval_status <> 'approved' then
    raise exception 'Campaign approval is required before sending';
  end if;
  if campaign_row.status = 'completed' then
    raise exception 'Completed campaigns cannot be restarted';
  end if;
  if campaign_row.error_message like 'Cancelamento em andamento%' then
    raise exception 'Campaign cancellation is still in progress';
  end if;
  if exists (
    select 1 from public.blast_contacts
    where campaign_id = p_campaign_id and status = 'delivery_unknown'
  ) then
    raise exception 'Resolve unknown deliveries before restarting the campaign';
  end if;

  select * into dispatch_row
  from public.blast_dispatch_settings
  where empresa_id = campaign_row.empresa_id;

  effective_interval := greatest(
    coalesce(campaign_row.interval_seconds, 5),
    coalesce(dispatch_row.min_interval_seconds, 180),
    5
  );

  select count(*)::integer into concurrent_count
  from public.blast_campaigns running
  where running.empresa_id = campaign_row.empresa_id
    and running.status = 'running'
    and running.id <> campaign_row.id;

  if concurrent_count >= coalesce(dispatch_row.max_concurrent_campaigns, 1)
     and campaign_row.status <> 'running' then
    raise exception 'Limite global de campanhas simultâneas atingido';
  end if;

  with ordered_contacts as (
    select contact.id,
      row_number() over (order by contact.next_attempt_at nulls first, contact.id) - 1 as position
    from public.blast_contacts contact
    where contact.campaign_id = p_campaign_id
      and contact.status = 'pending'
  )
  update public.blast_contacts contact
  set next_attempt_at = greatest(
        now(),
        coalesce(campaign_row.scheduled_at, now())
      ) + make_interval(secs => ordered_contacts.position::integer * effective_interval),
      claimed_at = null,
      claim_token = null,
      error_message = null
  from ordered_contacts
  where contact.id = ordered_contacts.id;

  update public.blast_campaigns
  set status = 'running',
      started_at = coalesce(started_at, now()),
      completed_at = null,
      error_message = null
  where id = p_campaign_id
  returning * into campaign_row;
  return campaign_row;
end;
$$;

revoke all on function public.start_blast_campaign(uuid) from public, anon;
grant execute on function public.start_blast_campaign(uuid) to authenticated;

commit;
