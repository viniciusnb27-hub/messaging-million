-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200011_imports.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

create table if not exists gestor.imports (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  import_type text not null,
  file_hash text not null,
  status text not null default 'UPLOADED'
    check (status in ('UPLOADED','VALIDATING','VALIDATED','PROCESSING','COMPLETED','FAILED','ROLLED_BACK')),
  total_rows integer not null default 0,
  valid_rows integer not null default 0,
  error_rows integer not null default 0,
  metadata jsonb not null default '{}'::jsonb,
  requested_by uuid references gestor.profiles(id),
  started_at timestamptz not null default timezone('utc', now()),
  completed_at timestamptz,
  error_message text,
  unique (organization_id, import_type, file_hash)
);

create table if not exists gestor.import_row_results (
  id bigint generated always as identity primary key,
  import_id uuid not null references gestor.imports(id) on delete cascade,
  row_number integer not null,
  status text not null check (status in ('VALID','INVALID','IMPORTED','SKIPPED','ROLLED_BACK')),
  external_key text,
  entity_type text,
  entity_id uuid,
  normalized_data jsonb,
  errors jsonb not null default '[]'::jsonb,
  created_at timestamptz not null default timezone('utc', now()),
  unique (import_id, row_number)
);

alter table gestor.imports enable row level security;
alter table gestor.import_row_results enable row level security;

create policy imports_member_read
on gestor.imports for select to authenticated
using (gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null));

create policy imports_authorized_write
on gestor.imports for all to authenticated
using (
  gestor_private.has_permission(organization_id, 'customers.write')
  or gestor_private.has_permission(organization_id, 'admin.full')
)
with check (
  gestor_private.has_permission(organization_id, 'customers.write')
  or gestor_private.has_permission(organization_id, 'admin.full')
);

create policy import_rows_member_read
on gestor.import_row_results for select to authenticated
using (
  exists (
    select 1 from gestor.imports i
    where i.id = import_id
      and (gestor_private.is_active_member(i.organization_id) or gestor_private.is_platform_member(null))
  )
);

commit;

reset search_path;
