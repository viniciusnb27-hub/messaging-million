-- CANDIDATE COMPANION FOR DB3.
-- Immutable franchise share adjustments for reversals/chargebacks after accrual or payout.

create table if not exists private.eva_franchise_share_adjustments (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id),
  business_unit_id uuid not null references private.eva_business_units(id),
  share_entry_id uuid not null references private.eva_franchise_share_entries(id),
  payment_id uuid not null references public.eva_finance_payments(id),
  amount_cents bigint not null,
  adjustment_type text not null check(adjustment_type in ('reversal','manual_correction')),
  reason text not null,
  status text not null default 'open' check(status in ('open','applied','cancelled')),
  created_at timestamptz not null default now(),
  applied_closing_id uuid references private.eva_franchise_monthly_closings(id),
  unique(share_entry_id,adjustment_type)
);
create index if not exists eva_franchise_share_adjustments_open_idx
  on private.eva_franchise_share_adjustments(empresa_id,business_unit_id,status,created_at)
  where status='open';
