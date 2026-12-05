-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200031_import_mapping.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

create table if not exists gestor.import_mapping_profiles (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid references gestor.organizations(id),
  vertical_template_code citext,
  code citext not null,
  name text not null,
  target_entity_type citext not null,
  source_format text not null default 'CSV' check (source_format in ('CSV','XLSX','JSON')),
  delimiter text,
  header_row integer not null default 1 check (header_row > 0),
  status text not null default 'ACTIVE' check (status in ('DRAFT','ACTIVE','RETIRED')),
  duplicate_policy text not null default 'REVIEW' check (duplicate_policy in ('SKIP','UPDATE','REVIEW','REJECT')),
  configuration jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);
create unique index if not exists import_mapping_profile_scope_unique
  on gestor.import_mapping_profiles(coalesce(organization_id, '00000000-0000-0000-0000-000000000000'::uuid), code);

create table if not exists gestor.import_column_mappings (
  id uuid primary key default gen_random_uuid(),
  mapping_profile_id uuid not null references gestor.import_mapping_profiles(id) on delete cascade,
  source_column text not null,
  target_path text not null,
  required boolean not null default false,
  default_value jsonb,
  transformations jsonb not null default '[]'::jsonb,
  sort_order integer not null default 0,
  unique (mapping_profile_id, source_column)
);

create table if not exists gestor.import_duplicate_rules (
  id uuid primary key default gen_random_uuid(),
  mapping_profile_id uuid not null references gestor.import_mapping_profiles(id) on delete cascade,
  rule_code citext not null,
  match_paths text[] not null,
  weight integer not null check (weight between 1 and 100),
  exact boolean not null default true,
  configuration jsonb not null default '{}'::jsonb,
  unique (mapping_profile_id, rule_code)
);

create table if not exists gestor.import_dry_runs (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  import_id uuid references gestor.imports(id),
  import_job_id uuid references gestor.import_jobs(id),
  mapping_profile_id uuid not null references gestor.import_mapping_profiles(id),
  status text not null default 'RUNNING' check (status in ('RUNNING','COMPLETED','FAILED','CANCELLED')),
  summary jsonb not null default '{}'::jsonb,
  sample_rows jsonb not null default '[]'::jsonb,
  started_by uuid references gestor.profiles(id),
  started_at timestamptz not null default timezone('utc', now()),
  completed_at timestamptz,
  error_message text
);

create table if not exists gestor.import_rollback_entries (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  import_id uuid references gestor.imports(id),
  import_job_id uuid references gestor.import_jobs(id),
  entity_type citext not null,
  entity_id uuid not null,
  operation text not null check (operation in ('INSERT','UPDATE','LINK','DOCUMENT_ATTACH')),
  before_snapshot jsonb,
  after_snapshot jsonb,
  rolled_back_at timestamptz,
  rolled_back_by uuid references gestor.profiles(id),
  created_at timestamptz not null default timezone('utc', now())
);

create trigger import_mapping_profiles_touch_updated_at
before update on gestor.import_mapping_profiles
for each row execute function gestor_private.touch_updated_at();

alter table gestor.import_mapping_profiles enable row level security;
alter table gestor.import_column_mappings enable row level security;
alter table gestor.import_duplicate_rules enable row level security;
alter table gestor.import_dry_runs enable row level security;
alter table gestor.import_rollback_entries enable row level security;

create policy import_mapping_profiles_read on gestor.import_mapping_profiles for select to authenticated
using (organization_id is null or gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null));
create policy import_mapping_profiles_write on gestor.import_mapping_profiles for all to authenticated
using (gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']) or (organization_id is not null and gestor_private.has_permission(organization_id, 'customers.write')))
with check (gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']) or (organization_id is not null and gestor_private.has_permission(organization_id, 'customers.write')));
create policy import_dry_runs_read on gestor.import_dry_runs for select to authenticated
using (gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null));
create policy import_rollback_entries_read on gestor.import_rollback_entries for select to authenticated
using (gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null));

create policy import_column_mappings_read on gestor.import_column_mappings for select to authenticated
using (exists (select 1 from gestor.import_mapping_profiles p where p.id=mapping_profile_id and (p.organization_id is null or gestor_private.is_active_member(p.organization_id) or gestor_private.is_platform_member(null))));
create policy import_duplicate_rules_read on gestor.import_duplicate_rules for select to authenticated
using (exists (select 1 from gestor.import_mapping_profiles p where p.id=mapping_profile_id and (p.organization_id is null or gestor_private.is_active_member(p.organization_id) or gestor_private.is_platform_member(null))));

commit;

reset search_path;
