begin;

create table if not exists public.seller_team_members (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations(id),
  team_id uuid not null references public.seller_teams(id) on delete cascade,
  seller_id uuid not null references public.sellers(id) on delete cascade,
  member_role text not null default 'SELLER'
    check (member_role in ('SELLER','SUPERVISOR','ASSISTANT')),
  status text not null default 'ACTIVE'
    check (status in ('ACTIVE','INACTIVE')),
  joined_at timestamptz not null default timezone('utc', now()),
  left_at timestamptz,
  created_at timestamptz not null default timezone('utc', now()),
  unique (team_id, seller_id)
);

insert into public.seller_team_members (
  organization_id,
  team_id,
  seller_id,
  member_role,
  status
)
select
  s.organization_id,
  s.team_id,
  s.id,
  'SELLER',
  case when s.status = 'ACTIVE' then 'ACTIVE' else 'INACTIVE' end
from public.sellers s
where s.team_id is not null
on conflict (team_id, seller_id) do nothing;

create index seller_team_members_seller_idx
  on public.seller_team_members(seller_id, status);

alter table public.seller_team_members enable row level security;

create policy seller_team_members_member_read
on public.seller_team_members for select
to authenticated
using (app.is_active_member(organization_id));

create policy seller_team_members_authorized_write
on public.seller_team_members for all
to authenticated
using (
  app.has_permission(organization_id, 'sales.write')
)
with check (
  app.has_permission(organization_id, 'sales.write')
);

commit;
