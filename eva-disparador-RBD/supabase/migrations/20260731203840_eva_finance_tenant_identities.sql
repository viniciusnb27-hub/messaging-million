-- Keep legal identity separate from display names.  Companies are resolved by CNPJ,
-- while users are resolved by CPF in the central identity model.
create table if not exists public.eva_finance_tenant_legal_identities (
  empresa_id uuid primary key references public.crm_empresas(id) on delete restrict,
  cnpj text not null,
  legal_name text,
  source text not null default 'eva',
  verified_at timestamptz,
  verified_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (cnpj ~ '^[0-9]{14}$'),
  unique (cnpj)
);

alter table public.eva_finance_tenant_legal_identities enable row level security;
create policy eva_finance_tenant_identity_read
  on public.eva_finance_tenant_legal_identities for select to authenticated
  using (private.eva_finance_can_access(empresa_id, false));
create policy eva_finance_tenant_identity_write
  on public.eva_finance_tenant_legal_identities for all to authenticated
  using (private.eva_finance_can_access(empresa_id, true))
  with check (private.eva_finance_can_access(empresa_id, true));
grant select, insert, update, delete on public.eva_finance_tenant_legal_identities to authenticated;
