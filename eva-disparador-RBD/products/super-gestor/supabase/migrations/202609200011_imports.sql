begin;

create table if not exists public.imports (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations(id),
  import_type text not null,
  file_hash text not null,
  status text not null default 'UPLOADED'
    check (status in ('UPLOADED','VALIDATING','VALIDATED','PROCESSING','COMPLETED','FAILED','ROLLED_BACK')),
  total_rows integer not null default 0,
  valid_rows integer not null default 0,
  error_rows integer not null default 0,
  metadata jsonb not null default '{}'::jsonb,
  requested_by uuid references public.profiles(id),
  started_at timestamptz not null default timezone('utc', now()),
  completed_at timestamptz,
  error_message text,
  unique (organization_id, import_type, file_hash)
);

create table if not exists public.import_row_results (
  id bigint generated always as identity primary key,
  import_id uuid not null references public.imports(id) on delete cascade,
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

alter table public.imports enable row level security;
alter table public.import_row_results enable row level security;

create policy imports_member_read
on public.imports for select to authenticated
using (app.is_active_member(organization_id) or app.is_platform_member(null));

create policy imports_authorized_write
on public.imports for all to authenticated
using (
  app.has_permission(organization_id, 'customers.write')
  or app.has_permission(organization_id, 'admin.full')
)
with check (
  app.has_permission(organization_id, 'customers.write')
  or app.has_permission(organization_id, 'admin.full')
);

create policy import_rows_member_read
on public.import_row_results for select to authenticated
using (
  exists (
    select 1 from public.imports i
    where i.id = import_id
      and (app.is_active_member(i.organization_id) or app.is_platform_member(null))
  )
);

commit;
