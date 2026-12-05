begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- A WhatsApp device can serve only one CRM company at a time. Assignment is
-- intentionally service-managed so a browser client cannot move an instance
-- between tenants by writing this table directly.
create table if not exists public.device_empresa_assignments (
  id uuid primary key default gen_random_uuid(),
  device_id uuid not null references public.devices(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  assigned_by uuid references auth.users(id) on delete set null,
  assigned_at timestamptz not null default now(),
  released_at timestamptz,
  released_by uuid references auth.users(id) on delete set null,
  release_reason text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (released_at is null or released_at >= assigned_at),
  check (released_at is not null or (released_by is null and release_reason is null))
);

create unique index if not exists device_empresa_assignments_one_active_device
  on public.device_empresa_assignments (device_id)
  where released_at is null;

create index if not exists device_empresa_assignments_empresa_active_idx
  on public.device_empresa_assignments (empresa_id, assigned_at desc)
  where released_at is null;

alter table public.device_empresa_assignments enable row level security;

revoke all on public.device_empresa_assignments from public, anon, authenticated;
grant select on public.device_empresa_assignments to authenticated;
grant all on public.device_empresa_assignments to service_role;

create policy device_empresa_assignments_member_select
  on public.device_empresa_assignments
  for select to authenticated
  using (private.crm_has_empresa_access(empresa_id));

commit;
