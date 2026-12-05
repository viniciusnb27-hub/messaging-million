-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200027_custom_fields_forms.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

create table if not exists gestor.custom_field_definitions (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid references gestor.organizations(id),
  vertical_template_code citext,
  entity_type citext not null,
  code citext not null,
  label text not null,
  description text,
  field_type text not null check (field_type in (
    'TEXT','LONG_TEXT','INTEGER','DECIMAL','MONEY','DATE','DATETIME','BOOLEAN',
    'SINGLE_SELECT','MULTI_SELECT','EMAIL','PHONE','CPF','CNPJ','FILE',
    'CUSTOMER_REFERENCE','ASSET_REFERENCE'
  )),
  required boolean not null default false,
  searchable boolean not null default false,
  sensitive boolean not null default false,
  default_value jsonb,
  validation jsonb not null default '{}'::jsonb,
  status text not null default 'ACTIVE' check (status in ('DRAFT','ACTIVE','RETIRED')),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);

create unique index if not exists custom_field_definition_scope_unique
  on gestor.custom_field_definitions(coalesce(organization_id, '00000000-0000-0000-0000-000000000000'::uuid), entity_type, code);

create table if not exists gestor.custom_field_options (
  id uuid primary key default gen_random_uuid(),
  field_definition_id uuid not null references gestor.custom_field_definitions(id) on delete cascade,
  value text not null,
  label text not null,
  sort_order integer not null default 0,
  active boolean not null default true,
  unique (field_definition_id, value)
);

create table if not exists gestor.custom_field_values (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  field_definition_id uuid not null references gestor.custom_field_definitions(id),
  entity_type citext not null,
  entity_id uuid not null,
  value_text text,
  value_number numeric,
  value_money_cents bigint,
  value_date date,
  value_datetime timestamptz,
  value_boolean boolean,
  value_json jsonb,
  encrypted_value text,
  value_hash text,
  updated_by uuid references gestor.profiles(id),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (field_definition_id, entity_id)
);

create index if not exists custom_field_values_entity_idx
  on gestor.custom_field_values(organization_id, entity_type, entity_id);
create index if not exists custom_field_values_hash_idx
  on gestor.custom_field_values(organization_id, field_definition_id, value_hash);

create table if not exists gestor.form_definitions (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid references gestor.organizations(id),
  vertical_template_code citext,
  code citext not null,
  name text not null,
  entity_type citext not null,
  purpose text not null default 'BACKOFFICE' check (purpose in ('BACKOFFICE','PUBLIC','PORTAL','IMPORT_REVIEW')),
  status text not null default 'ACTIVE' check (status in ('DRAFT','ACTIVE','RETIRED')),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);

create unique index if not exists form_definition_scope_unique
  on gestor.form_definitions(coalesce(organization_id, '00000000-0000-0000-0000-000000000000'::uuid), code);

create table if not exists gestor.form_versions (
  id uuid primary key default gen_random_uuid(),
  form_definition_id uuid not null references gestor.form_definitions(id) on delete cascade,
  version integer not null check (version > 0),
  status text not null default 'DRAFT' check (status in ('DRAFT','ACTIVE','RETIRED')),
  schema_snapshot jsonb not null,
  checksum text not null,
  effective_from timestamptz,
  effective_to timestamptz,
  created_by uuid references gestor.profiles(id),
  approved_by uuid references gestor.profiles(id),
  approved_at timestamptz,
  created_at timestamptz not null default timezone('utc', now()),
  unique (form_definition_id, version)
);

create table if not exists gestor.form_sections (
  id uuid primary key default gen_random_uuid(),
  form_version_id uuid not null references gestor.form_versions(id) on delete cascade,
  code citext not null,
  title text not null,
  description text,
  sort_order integer not null default 0,
  unique (form_version_id, code)
);

create table if not exists gestor.form_fields (
  id uuid primary key default gen_random_uuid(),
  form_section_id uuid not null references gestor.form_sections(id) on delete cascade,
  field_definition_id uuid not null references gestor.custom_field_definitions(id),
  label_override text,
  required_override boolean,
  visible_when jsonb,
  width integer not null default 12 check (width in (1,2,3,4,6,12)),
  sort_order integer not null default 0,
  configuration jsonb not null default '{}'::jsonb,
  unique (form_section_id, field_definition_id)
);

create table if not exists gestor.form_submissions (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  form_version_id uuid not null references gestor.form_versions(id),
  entity_type citext not null,
  entity_id uuid,
  status text not null default 'DRAFT' check (status in ('DRAFT','SUBMITTED','VALIDATED','REJECTED','APPLIED')),
  submitted_values jsonb not null default '{}'::jsonb,
  validation_result jsonb not null default '{}'::jsonb,
  submitted_by uuid references gestor.profiles(id),
  submitted_at timestamptz,
  applied_at timestamptz,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);

create trigger custom_field_definitions_touch_updated_at
before update on gestor.custom_field_definitions
for each row execute function gestor_private.touch_updated_at();
create trigger custom_field_values_touch_updated_at
before update on gestor.custom_field_values
for each row execute function gestor_private.touch_updated_at();
create trigger form_definitions_touch_updated_at
before update on gestor.form_definitions
for each row execute function gestor_private.touch_updated_at();
create trigger form_submissions_touch_updated_at
before update on gestor.form_submissions
for each row execute function gestor_private.touch_updated_at();

alter table gestor.custom_field_definitions enable row level security;
alter table gestor.custom_field_options enable row level security;
alter table gestor.custom_field_values enable row level security;
alter table gestor.form_definitions enable row level security;
alter table gestor.form_versions enable row level security;
alter table gestor.form_sections enable row level security;
alter table gestor.form_fields enable row level security;
alter table gestor.form_submissions enable row level security;

create policy custom_fields_read
on gestor.custom_field_definitions for select to authenticated
using (organization_id is null or gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null));
create policy custom_fields_platform_write
on gestor.custom_field_definitions for all to authenticated
using (gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']) or (organization_id is not null and gestor_private.has_permission(organization_id, 'settings.write')))
with check (gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']) or (organization_id is not null and gestor_private.has_permission(organization_id, 'settings.write')));

create policy custom_field_options_read
on gestor.custom_field_options for select to authenticated
using (exists (select 1 from gestor.custom_field_definitions d where d.id = field_definition_id and (d.organization_id is null or gestor_private.is_active_member(d.organization_id) or gestor_private.is_platform_member(null))));
create policy custom_field_options_write
on gestor.custom_field_options for all to authenticated
using (exists (select 1 from gestor.custom_field_definitions d where d.id = field_definition_id and (gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']) or (d.organization_id is not null and gestor_private.has_permission(d.organization_id, 'settings.write')))))
with check (exists (select 1 from gestor.custom_field_definitions d where d.id = field_definition_id and (gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']) or (d.organization_id is not null and gestor_private.has_permission(d.organization_id, 'settings.write')))));

create policy custom_field_values_read
on gestor.custom_field_values for select to authenticated
using (gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null));
create policy custom_field_values_write
on gestor.custom_field_values for all to authenticated
using (gestor_private.has_permission(organization_id, 'customers.write') or gestor_private.has_permission(organization_id, 'admin.full'))
with check (gestor_private.has_permission(organization_id, 'customers.write') or gestor_private.has_permission(organization_id, 'admin.full'));

create policy form_definitions_read
on gestor.form_definitions for select to authenticated
using (organization_id is null or gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null));
create policy form_definitions_write
on gestor.form_definitions for all to authenticated
using (gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']) or (organization_id is not null and gestor_private.has_permission(organization_id, 'settings.write')))
with check (gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']) or (organization_id is not null and gestor_private.has_permission(organization_id, 'settings.write')));

create policy form_versions_read
on gestor.form_versions for select to authenticated
using (exists (select 1 from gestor.form_definitions f where f.id = form_definition_id and (f.organization_id is null or gestor_private.is_active_member(f.organization_id) or gestor_private.is_platform_member(null))));
create policy form_versions_write
on gestor.form_versions for all to authenticated
using (exists (select 1 from gestor.form_definitions f where f.id = form_definition_id and (gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']) or (f.organization_id is not null and gestor_private.has_permission(f.organization_id, 'settings.write')))))
with check (exists (select 1 from gestor.form_definitions f where f.id = form_definition_id and (gestor_private.is_platform_member(array['PLATFORM_OWNER','PLATFORM_ADMIN']) or (f.organization_id is not null and gestor_private.has_permission(f.organization_id, 'settings.write')))));

create policy form_submissions_read
on gestor.form_submissions for select to authenticated
using (gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null));
create policy form_submissions_write
on gestor.form_submissions for all to authenticated
using (gestor_private.is_active_member(organization_id))
with check (gestor_private.is_active_member(organization_id));

-- Child layout tables inherit access from their parent form/version.
create policy form_sections_read on gestor.form_sections for select to authenticated
using (exists (select 1 from gestor.form_versions v join gestor.form_definitions f on f.id=v.form_definition_id where v.id=form_version_id and (f.organization_id is null or gestor_private.is_active_member(f.organization_id) or gestor_private.is_platform_member(null))));
create policy form_fields_read on gestor.form_fields for select to authenticated
using (exists (select 1 from gestor.form_sections s join gestor.form_versions v on v.id=s.form_version_id join gestor.form_definitions f on f.id=v.form_definition_id where s.id=form_section_id and (f.organization_id is null or gestor_private.is_active_member(f.organization_id) or gestor_private.is_platform_member(null))));

commit;

reset search_path;
