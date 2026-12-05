-- Deterministic legacy-to-EVA tenant mapping.  A name-only match is never sufficient.
create table if not exists public.eva_finance_legacy_tenant_mappings (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  legacy_source text not null,
  legacy_empresa_id text not null,
  legacy_document text,
  status text not null default 'pending' check (status in ('pending', 'verified', 'rejected')),
  verified_by uuid references public.profiles(id) on delete set null,
  verified_at timestamptz,
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (legacy_source, legacy_empresa_id),
  unique nulls not distinct (empresa_id, legacy_source, legacy_document)
);

create table if not exists public.eva_finance_import_exceptions (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid references public.crm_empresas(id) on delete restrict,
  legacy_source text not null,
  legacy_entity text not null,
  legacy_id text not null,
  reason_code text not null,
  details jsonb not null default '{}'::jsonb,
  status text not null default 'open' check (status in ('open', 'resolved', 'ignored')),
  resolved_by uuid references public.profiles(id) on delete set null,
  resolved_at timestamptz,
  created_at timestamptz not null default now(),
  unique (legacy_source, legacy_entity, legacy_id, reason_code)
);

create index if not exists eva_finance_legacy_mapping_empresa_idx
  on public.eva_finance_legacy_tenant_mappings (empresa_id, status);
create index if not exists eva_finance_import_exceptions_empresa_idx
  on public.eva_finance_import_exceptions (empresa_id, status, created_at desc);

alter table public.eva_finance_legacy_tenant_mappings enable row level security;
alter table public.eva_finance_import_exceptions enable row level security;

create policy eva_finance_legacy_mapping_read
  on public.eva_finance_legacy_tenant_mappings for select to authenticated
  using (private.eva_finance_can_access(empresa_id, false));
create policy eva_finance_legacy_mapping_write
  on public.eva_finance_legacy_tenant_mappings for all to authenticated
  using (private.eva_finance_can_access(empresa_id, true))
  with check (private.eva_finance_can_access(empresa_id, true));
create policy eva_finance_import_exceptions_read
  on public.eva_finance_import_exceptions for select to authenticated
  using (empresa_id is not null and private.eva_finance_can_access(empresa_id, false));
create policy eva_finance_import_exceptions_write
  on public.eva_finance_import_exceptions for all to authenticated
  using (empresa_id is not null and private.eva_finance_can_access(empresa_id, true))
  with check (empresa_id is not null and private.eva_finance_can_access(empresa_id, true));

grant select, insert, update, delete on public.eva_finance_legacy_tenant_mappings,
  public.eva_finance_import_exceptions to authenticated;
