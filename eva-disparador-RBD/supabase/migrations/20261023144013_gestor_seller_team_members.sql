-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200002_seller_team_members.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

create table if not exists gestor.seller_team_members (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  team_id uuid not null references gestor.seller_teams(id) on delete cascade,
  seller_id uuid not null references gestor.sellers(id) on delete cascade,
  member_role text not null default 'SELLER'
    check (member_role in ('SELLER','SUPERVISOR','ASSISTANT')),
  status text not null default 'ACTIVE'
    check (status in ('ACTIVE','INACTIVE')),
  joined_at timestamptz not null default timezone('utc', now()),
  left_at timestamptz,
  created_at timestamptz not null default timezone('utc', now()),
  unique (team_id, seller_id)
);

insert into gestor.seller_team_members (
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
from gestor.sellers s
where s.team_id is not null
on conflict (team_id, seller_id) do nothing;

create index seller_team_members_seller_idx
  on gestor.seller_team_members(seller_id, status);

alter table gestor.seller_team_members enable row level security;

create policy seller_team_members_member_read
on gestor.seller_team_members for select
to authenticated
using (gestor_private.is_active_member(organization_id));

create policy seller_team_members_authorized_write
on gestor.seller_team_members for all
to authenticated
using (
  gestor_private.has_permission(organization_id, 'sales.write')
)
with check (
  gestor_private.has_permission(organization_id, 'sales.write')
);

commit;

reset search_path;
