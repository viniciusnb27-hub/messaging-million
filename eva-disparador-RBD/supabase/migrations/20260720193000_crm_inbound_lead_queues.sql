-- Incoming leads remain in a shared, auditable queue until an eligible seller
-- deliberately claims them. This avoids automatic account creation and keeps
-- the existing CRM pipeline and seller assignment model intact.

create table if not exists public.crm_lead_intake_queues (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  name text not null check (char_length(btrim(name)) between 2 and 120),
  commercial_team_id uuid references public.commercial_teams(id) on delete set null,
  is_default_inbound boolean not null default false,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, name)
);

create unique index if not exists crm_lead_intake_queues_default_idx
  on public.crm_lead_intake_queues (empresa_id)
  where is_default_inbound and active;

create table if not exists public.crm_lead_intake_queue_members (
  queue_id uuid not null references public.crm_lead_intake_queues(id) on delete cascade,
  seller_user_id uuid not null references public.profiles(id) on delete cascade,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (queue_id, seller_user_id)
);

create index if not exists crm_lead_intake_queue_members_seller_idx
  on public.crm_lead_intake_queue_members (seller_user_id)
  where active;

alter table public.crm_leads
  add column if not exists lead_queue_id uuid references public.crm_lead_intake_queues(id) on delete set null,
  add column if not exists claimed_from_queue_id uuid references public.crm_lead_intake_queues(id) on delete set null,
  add column if not exists claimed_at timestamptz;

create index if not exists crm_leads_queue_open_idx
  on public.crm_leads (lead_queue_id, created_at desc)
  where assigned_seller_id is null;

-- Queue assignment intentionally suppresses the legacy round-robin trigger.
-- Normal manually-created leads keep their established round-robin behavior.
create or replace function private.assign_crm_lead_round_robin()
returns trigger
language plpgsql
security definer
set search_path = public, private
as $$
declare
  seller_count integer;
  next_index integer;
  next_seller uuid;
begin
  if new.assigned_seller_id is not null or new.lead_queue_id is not null then return new; end if;

  select count(*) into seller_count
  from public.pipeline_sellers
  where pipeline_id = new.pipeline_id;
  if seller_count = 0 then return new; end if;

  insert into public.pipeline_rr_state (pipeline_id, last_index)
  values (new.pipeline_id, -1)
  on conflict (pipeline_id) do nothing;

  select (last_index + 1) % seller_count into next_index
  from public.pipeline_rr_state
  where pipeline_id = new.pipeline_id
  for update;

  select seller_id into next_seller
  from public.pipeline_sellers
  where pipeline_id = new.pipeline_id
  order by position, seller_id
  offset next_index limit 1;

  new.assigned_seller_id := next_seller;
  update public.pipeline_rr_state set last_index = next_index where pipeline_id = new.pipeline_id;
  return new;
end;
$$;

create or replace function public.claim_crm_lead_from_queue(p_lead_id uuid)
returns public.crm_leads
language plpgsql
security definer
set search_path = public, private
as $$
declare
  lead_row public.crm_leads;
begin
  select * into lead_row
  from public.crm_leads
  where id = p_lead_id
  for update;

  if lead_row.id is null then raise exception 'Lead não encontrado' using errcode = 'P0002'; end if;
  if not private.crm_has_empresa_access(lead_row.empresa_id) then
    raise exception 'Acesso à empresa não autorizado' using errcode = '42501';
  end if;
  if lead_row.assigned_seller_id is not null or lead_row.lead_queue_id is null then
    raise exception 'Lead não está disponível para retirada' using errcode = 'P0001';
  end if;
  if not exists (
    select 1
    from public.crm_lead_intake_queue_members member
    join public.crm_empresa_members empresa_member
      on empresa_member.empresa_id = lead_row.empresa_id
     and empresa_member.user_id = member.seller_user_id
     and empresa_member.active
    join public.pipeline_sellers seller
      on seller.pipeline_id = lead_row.pipeline_id
     and seller.seller_id = member.seller_user_id
    where member.queue_id = lead_row.lead_queue_id
      and member.seller_user_id = auth.uid()
      and member.active
  ) then
    raise exception 'Vendedor não faz parte desta fila' using errcode = '42501';
  end if;

  update public.crm_leads
  set assigned_seller_id = auth.uid(),
      claimed_from_queue_id = lead_queue_id,
      lead_queue_id = null,
      claimed_at = now(),
      updated_at = now()
  where id = lead_row.id
  returning * into lead_row;

  insert into public.crm_lead_audit_events (empresa_id, lead_id, actor_user_id, source, action, metadata)
  values (lead_row.empresa_id, lead_row.id, auth.uid(), 'crm_queue', 'lead_claimed',
    jsonb_build_object('queue_id', lead_row.claimed_from_queue_id));

  return lead_row;
end;
$$;

revoke all on function public.claim_crm_lead_from_queue(uuid) from public, anon;
grant execute on function public.claim_crm_lead_from_queue(uuid) to authenticated;

alter table public.crm_lead_intake_queues enable row level security;
alter table public.crm_lead_intake_queue_members enable row level security;
revoke all on public.crm_lead_intake_queues, public.crm_lead_intake_queue_members from anon;
grant select on public.crm_lead_intake_queues, public.crm_lead_intake_queue_members to authenticated;
grant insert, update, delete on public.crm_lead_intake_queues, public.crm_lead_intake_queue_members to authenticated;
grant all on public.crm_lead_intake_queues, public.crm_lead_intake_queue_members to service_role;

create policy crm_lead_intake_queues_read on public.crm_lead_intake_queues
  for select to authenticated using (private.crm_can_access_empresa(empresa_id));
create policy crm_lead_intake_queues_manage on public.crm_lead_intake_queues
  for all to authenticated using (private.crm_can_manage_empresa(empresa_id))
  with check (private.crm_can_manage_empresa(empresa_id));
create policy crm_lead_intake_queue_members_read on public.crm_lead_intake_queue_members
  for select to authenticated using (
    exists (select 1 from public.crm_lead_intake_queues queue where queue.id = queue_id and private.crm_can_access_empresa(queue.empresa_id))
  );
create policy crm_lead_intake_queue_members_manage on public.crm_lead_intake_queue_members
  for all to authenticated using (
    exists (select 1 from public.crm_lead_intake_queues queue where queue.id = queue_id and private.crm_can_manage_empresa(queue.empresa_id))
  ) with check (
    exists (select 1 from public.crm_lead_intake_queues queue where queue.id = queue_id and private.crm_can_manage_empresa(queue.empresa_id))
  );

-- The legacy CRM policy only exposes leads already assigned to a seller. Queue
-- members additionally need to see unclaimed leads in their own intake queue.
create policy crm_sellers_view_claimable_queued_leads on public.crm_leads
  for select to authenticated using (
    assigned_seller_id is null
    and lead_queue_id is not null
    and exists (
      select 1
      from public.crm_lead_intake_queue_members member
      where member.queue_id = crm_leads.lead_queue_id
        and member.seller_user_id = auth.uid()
        and member.active
    )
  );

drop trigger if exists update_crm_lead_intake_queues_updated_at on public.crm_lead_intake_queues;
create trigger update_crm_lead_intake_queues_updated_at before update on public.crm_lead_intake_queues
  for each row execute function public.update_updated_at_column();
drop trigger if exists update_crm_lead_intake_queue_members_updated_at on public.crm_lead_intake_queue_members;
create trigger update_crm_lead_intake_queue_members_updated_at before update on public.crm_lead_intake_queue_members
  for each row execute function public.update_updated_at_column();

-- Existing MobiMedical commercial supervision identifies Juliana's team. The
-- seed is deliberately idempotent and remains configurable through the CRM.
insert into public.crm_lead_intake_queues (empresa_id, name, commercial_team_id, is_default_inbound, active)
select team.empresa_id, 'Fila de entrada - Equipe Juliana', team.id, true, true
from public.commercial_teams team
where team.empresa_id = '8669ed16-61bf-41e1-a95a-35d27ea2972e'
  and team.supervisor_user_id = '7d79bcab-ac10-4fbb-aa0c-e4e2f785fffd'
on conflict (empresa_id, name) do update
set commercial_team_id = excluded.commercial_team_id,
    is_default_inbound = true,
    active = true,
    updated_at = now();

insert into public.crm_lead_intake_queue_members (queue_id, seller_user_id, active)
select queue.id, team_member.seller_user_id, true
from public.crm_lead_intake_queues queue
join public.commercial_teams team on team.id = queue.commercial_team_id
join public.commercial_team_members team_member on team_member.team_id = team.id and team_member.active
where queue.empresa_id = '8669ed16-61bf-41e1-a95a-35d27ea2972e'
  and queue.name = 'Fila de entrada - Equipe Juliana'
on conflict (queue_id, seller_user_id) do update set active = true, updated_at = now();
