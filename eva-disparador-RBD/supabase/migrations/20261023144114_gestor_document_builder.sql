-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200030_document_builder.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

alter table gestor.document_templates
  drop constraint if exists document_templates_document_type_check;

alter table gestor.document_templates
  add constraint document_templates_document_type_check check (document_type in (
    'FUNERAL_TERM','TELEMEDICINE_TERM','PRIVACY_NOTICE','PAYMENT_AUTHORIZATION',
    'VEHICLE_SALE','PROPERTY_LEASE','VEHICLE_RENTAL','RENEGOTIATION','SETTLEMENT',
    'INSPECTION','ADDENDUM','CANCELLATION','RECEIPT','OTHER'
  ));

alter table gestor.document_templates
  add column if not exists template_format text not null default 'HTML'
    check (template_format in ('HTML','MARKDOWN','JSON')),
  add column if not exists approval_status text not null default 'DRAFT'
    check (approval_status in ('DRAFT','IN_REVIEW','APPROVED','REJECTED','RETIRED')),
  add column if not exists approved_by uuid references gestor.profiles(id),
  add column if not exists approved_at timestamptz,
  add column if not exists checksum text,
  add column if not exists vertical_template_code citext,
  add column if not exists locale text not null default 'pt-BR';

create table if not exists gestor.document_template_variables (
  id uuid primary key default gen_random_uuid(),
  template_id uuid not null references gestor.document_templates(id) on delete cascade,
  variable_path text not null,
  label text not null,
  value_type text not null check (value_type in ('TEXT','NUMBER','MONEY','DATE','BOOLEAN','LIST','OBJECT')),
  required boolean not null default false,
  example_value jsonb,
  description text,
  unique (template_id, variable_path)
);

create table if not exists gestor.document_template_approvals (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  template_id uuid not null references gestor.document_templates(id),
  approval_role text not null check (approval_role in ('BUSINESS','LEGAL','PRIVACY','FINANCE','PLATFORM')),
  status text not null default 'PENDING' check (status in ('PENDING','APPROVED','REJECTED','EXPIRED')),
  notes text,
  evidence jsonb not null default '{}'::jsonb,
  approved_by uuid references gestor.profiles(id),
  approved_at timestamptz,
  expires_at timestamptz,
  created_at timestamptz not null default timezone('utc', now()),
  unique (template_id, approval_role)
);

create table if not exists gestor.document_render_jobs (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  template_id uuid not null references gestor.document_templates(id),
  entity_type text not null,
  entity_id uuid not null,
  idempotency_key text not null,
  input_snapshot jsonb not null,
  status text not null default 'QUEUED' check (status in ('QUEUED','PROCESSING','RENDERED','ARCHIVED','FAILED','CANCELLED')),
  rendered_file_id uuid references gestor.uploaded_files(id),
  output_sha256 text,
  error_message text,
  created_by uuid references gestor.profiles(id),
  created_at timestamptz not null default timezone('utc', now()),
  completed_at timestamptz,
  unique (organization_id, idempotency_key)
);

create table if not exists gestor.document_preview_sessions (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  template_id uuid not null references gestor.document_templates(id),
  sample_data jsonb not null,
  rendered_html text,
  validation_errors jsonb not null default '[]'::jsonb,
  expires_at timestamptz not null,
  created_by uuid not null references gestor.profiles(id),
  created_at timestamptz not null default timezone('utc', now())
);

alter table gestor.document_template_variables enable row level security;
alter table gestor.document_template_approvals enable row level security;
alter table gestor.document_render_jobs enable row level security;
alter table gestor.document_preview_sessions enable row level security;

create policy document_variables_read on gestor.document_template_variables for select to authenticated
using (exists (select 1 from gestor.document_templates d where d.id=template_id and gestor_private.is_active_member(d.organization_id)));
create policy document_approvals_read on gestor.document_template_approvals for select to authenticated
using (gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null));
create policy document_approvals_write on gestor.document_template_approvals for all to authenticated
using (gestor_private.has_permission(organization_id, 'contracts.write') or gestor_private.has_permission(organization_id, 'admin.full'))
with check (gestor_private.has_permission(organization_id, 'contracts.write') or gestor_private.has_permission(organization_id, 'admin.full'));
create policy document_render_jobs_read on gestor.document_render_jobs for select to authenticated
using (gestor_private.is_active_member(organization_id) or gestor_private.is_platform_member(null));
create policy document_render_jobs_write on gestor.document_render_jobs for all to authenticated
using (gestor_private.has_permission(organization_id, 'contracts.write'))
with check (gestor_private.has_permission(organization_id, 'contracts.write'));
create policy document_preview_sessions_own on gestor.document_preview_sessions for all to authenticated
using (created_by = (select auth.uid())) with check (created_by = (select auth.uid()));

commit;

reset search_path;
