begin;

create table public.import_jobs (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations(id),
  import_type text not null check (import_type in (
    'CUSTOMERS',
    'DEPENDENTS',
    'LEGACY_CONTRACTS',
    'OPEN_BALANCES',
    'SELLERS'
  )),
  file_name text not null,
  file_sha256 text not null,
  status text not null default 'UPLOADED' check (status in (
    'UPLOADED',
    'VALIDATING',
    'VALIDATED',
    'IMPORTING',
    'COMPLETED',
    'COMPLETED_WITH_ERRORS',
    'FAILED',
    'CANCELLED'
  )),
  total_rows integer not null default 0,
  valid_rows integer not null default 0,
  invalid_rows integer not null default 0,
  imported_rows integer not null default 0,
  report jsonb not null default '{}'::jsonb,
  started_by uuid references public.profiles(id),
  started_at timestamptz,
  completed_at timestamptz,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, import_type, file_sha256)
);

create table public.import_rows (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations(id),
  import_job_id uuid not null references public.import_jobs(id) on delete cascade,
  row_number integer not null check (row_number > 0),
  raw_data jsonb not null,
  normalized_data jsonb,
  status text not null default 'PENDING' check (status in (
    'PENDING',
    'VALID',
    'INVALID',
    'DUPLICATE',
    'IMPORTED',
    'SKIPPED',
    'FAILED'
  )),
  errors jsonb not null default '[]'::jsonb,
  target_entity_type text,
  target_entity_id uuid,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (import_job_id, row_number)
);

create index import_jobs_status_idx
  on public.import_jobs(organization_id, status, created_at desc);
create index import_rows_status_idx
  on public.import_rows(import_job_id, status, row_number);

create trigger import_jobs_touch_updated_at
before update on public.import_jobs
for each row execute function app.touch_updated_at();

create trigger import_rows_touch_updated_at
before update on public.import_rows
for each row execute function app.touch_updated_at();

alter table public.import_jobs enable row level security;
alter table public.import_rows enable row level security;

create policy import_jobs_member_read
on public.import_jobs for select to authenticated
using (app.is_active_member(organization_id));

create policy import_jobs_authorized_write
on public.import_jobs for all to authenticated
using (app.has_permission(organization_id, 'customers.write'))
with check (app.has_permission(organization_id, 'customers.write'));

create policy import_rows_member_read
on public.import_rows for select to authenticated
using (app.is_active_member(organization_id));

create policy import_rows_authorized_write
on public.import_rows for all to authenticated
using (app.has_permission(organization_id, 'customers.write'))
with check (app.has_permission(organization_id, 'customers.write'));

commit;
