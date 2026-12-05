begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

create table public.eva_finance_asaas_receivables (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  external_reference text not null check (length(btrim(external_reference)) between 1 and 120),
  asaas_payment_id text,
  billing_type text not null check (billing_type in ('PIX', 'BOLETO', 'CREDIT_CARD', 'UNDEFINED')),
  amount_cents bigint not null check (amount_cents > 0),
  due_date date not null,
  status text not null default 'creating'
    check (status in ('creating', 'pending', 'received', 'confirmed', 'overdue', 'cancelled', 'failed')),
  invoice_url text,
  provider_metadata jsonb not null default '{}'::jsonb check (jsonb_typeof(provider_metadata) = 'object'),
  created_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, external_reference),
  unique (empresa_id, asaas_payment_id)
);

alter table public.eva_finance_asaas_receivables enable row level security;
alter table public.eva_finance_asaas_receivables force row level security;
revoke all on table public.eva_finance_asaas_receivables from public, anon, authenticated;
grant select on public.eva_finance_asaas_receivables to authenticated;
grant all on public.eva_finance_asaas_receivables to service_role;
create policy eva_finance_asaas_receivables_c_level_read
  on public.eva_finance_asaas_receivables for select to authenticated
  using (private.eva_finance_is_c_level(empresa_id));

create or replace function public.eva_finance_can_operate_asaas(p_empresa_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select p_empresa_id is not null and private.eva_finance_is_c_level(p_empresa_id)
$$;
revoke all on function public.eva_finance_can_operate_asaas(uuid) from public, anon;
grant execute on function public.eva_finance_can_operate_asaas(uuid) to authenticated;

create index eva_finance_asaas_receivables_empresa_status_idx
  on public.eva_finance_asaas_receivables (empresa_id, status, created_at desc);

comment on table public.eva_finance_asaas_receivables is
  'Idempotent Asaas receivables ledger. It records only server-created charges; outgoing transfers are excluded.';

commit;
