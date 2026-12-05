-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200017_public_payment_portal.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

create table if not exists gestor.public_payment_challenges (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  counterparty_id uuid not null references gestor.counterparties(id),
  identifier_type text not null check (identifier_type in ('CPF', 'CNPJ')),
  identifier_hash text not null,
  delivery_channel text not null check (delivery_channel in ('WHATSAPP', 'SMS', 'EMAIL')),
  delivery_destination_masked text not null,
  otp_hash text not null,
  attempts integer not null default 0 check (attempts >= 0),
  max_attempts integer not null default 5 check (max_attempts between 1 and 10),
  status text not null default 'PENDING'
    check (status in ('PENDING', 'VERIFIED', 'EXPIRED', 'BLOCKED', 'CANCELLED')),
  expires_at timestamptz not null,
  verified_at timestamptz,
  request_ip_hash text,
  user_agent_hash text,
  created_at timestamptz not null default timezone('utc', now())
);

create index if not exists public_payment_challenges_lookup_idx
  on gestor.public_payment_challenges(
    organization_id,
    identifier_hash,
    status,
    expires_at
  );

create table if not exists gestor.public_payment_sessions (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  counterparty_id uuid not null references gestor.counterparties(id),
  challenge_id uuid not null references gestor.public_payment_challenges(id),
  token_hash text not null unique,
  status text not null default 'ACTIVE'
    check (status in ('ACTIVE', 'EXPIRED', 'REVOKED')),
  expires_at timestamptz not null,
  last_used_at timestamptz,
  revoked_at timestamptz,
  created_at timestamptz not null default timezone('utc', now())
);

create index if not exists public_payment_sessions_active_idx
  on gestor.public_payment_sessions(token_hash, status, expires_at);

create table if not exists gestor.public_payment_copy_requests (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  session_id uuid not null references gestor.public_payment_sessions(id),
  counterparty_id uuid not null references gestor.counterparties(id),
  receivable_installment_id uuid not null references gestor.receivable_installments(id),
  source_charge_id uuid references gestor.charges(id),
  replacement_charge_id uuid references gestor.charges(id),
  requested_method text not null check (requested_method in ('PIX', 'BOLETO')),
  updated_amount_cents bigint not null check (updated_amount_cents >= 0),
  calculation_snapshot jsonb not null,
  status text not null default 'REQUESTED'
    check (status in (
      'REQUESTED',
      'PROCESSING',
      'ISSUED',
      'FAILED',
      'EXPIRED',
      'CANCELLED'
    )),
  provider_error text,
  requested_at timestamptz not null default timezone('utc', now()),
  issued_at timestamptz,
  expires_at timestamptz
);

create index if not exists public_payment_copy_requests_counterparty_idx
  on gestor.public_payment_copy_requests(
    organization_id,
    counterparty_id,
    requested_at desc
  );

create unique index if not exists public_payment_copy_requests_open_unique_idx
  on gestor.public_payment_copy_requests(
    session_id,
    receivable_installment_id,
    requested_method
  )
  where status in ('REQUESTED', 'PROCESSING', 'ISSUED');

create table if not exists gestor.charge_reissues (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  source_charge_id uuid references gestor.charges(id),
  replacement_charge_id uuid references gestor.charges(id),
  receivable_installment_id uuid not null references gestor.receivable_installments(id),
  reason text not null check (reason in (
    'SECOND_COPY',
    'OVERDUE_UPDATE',
    'METHOD_CHANGE',
    'RENEGOTIATION',
    'PROVIDER_REPLACEMENT'
  )),
  old_amount_cents bigint,
  new_amount_cents bigint not null check (new_amount_cents >= 0),
  calculation_snapshot jsonb not null,
  created_at timestamptz not null default timezone('utc', now())
);

create table if not exists gestor.public_payment_access_logs (
  id bigint generated always as identity primary key,
  organization_id uuid not null references gestor.organizations(id),
  counterparty_id uuid references gestor.counterparties(id),
  challenge_id uuid references gestor.public_payment_challenges(id),
  session_id uuid references gestor.public_payment_sessions(id),
  action text not null check (action in (
    'LOOKUP_REQUESTED',
    'OTP_SENT',
    'OTP_VERIFIED',
    'OTP_FAILED',
    'RECEIVABLES_VIEWED',
    'SECOND_COPY_REQUESTED',
    'SECOND_COPY_ISSUED',
    'SESSION_REVOKED'
  )),
  success boolean not null,
  request_ip_hash text,
  user_agent_hash text,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default timezone('utc', now())
);

create or replace view gestor.app_public_receivable_directory
with (security_invoker = true)
as
select
  i.id as installment_id,
  i.organization_id,
  rp.counterparty_id,
  ag.number as agreement_number,
  ag.agreement_type,
  a.name as asset_name,
  i.sequence,
  i.due_date,
  i.original_amount_cents,
  i.paid_amount_cents,
  i.status,
  calc.days_late,
  calc.days_until_due,
  calc.discount_cents,
  calc.late_fee_cents,
  calc.interest_cents,
  calc.correction_cents,
  calc.updated_amount_cents
from gestor.receivable_installments i
join gestor.receivable_plans rp on rp.id = i.receivable_plan_id
join gestor.asset_agreements ag on ag.id = rp.agreement_id
join gestor.business_assets a on a.id = ag.asset_id
left join lateral gestor_private.calculate_receivable_amount(i.id, current_date) calc on true
where i.status in ('OPEN', 'PARTIALLY_PAID', 'OVERDUE')
  and rp.status = 'ACTIVE'
  and ag.status in ('ACTIVE', 'OVERDUE');

-- Tables are service-role only. The public never receives direct access.
alter table gestor.public_payment_challenges enable row level security;
alter table gestor.public_payment_sessions enable row level security;
alter table gestor.public_payment_copy_requests enable row level security;
alter table gestor.charge_reissues enable row level security;
alter table gestor.public_payment_access_logs enable row level security;

create policy public_payment_challenges_admin_read
on gestor.public_payment_challenges for select
to authenticated
using (gestor_private.has_permission(organization_id, 'public_payment.manage'));

create policy public_payment_sessions_admin_read
on gestor.public_payment_sessions for select
to authenticated
using (gestor_private.has_permission(organization_id, 'public_payment.manage'));

create policy public_payment_copy_requests_admin_read
on gestor.public_payment_copy_requests for select
to authenticated
using (
  gestor_private.has_permission(organization_id, 'public_payment.manage')
  or gestor_private.has_permission(organization_id, 'finance.read')
);

create policy charge_reissues_finance_read
on gestor.charge_reissues for select
to authenticated
using (gestor_private.has_permission(organization_id, 'finance.read'));

create policy public_payment_access_logs_admin_read
on gestor.public_payment_access_logs for select
to authenticated
using (
  gestor_private.has_permission(organization_id, 'public_payment.manage')
  or gestor_private.has_permission(organization_id, 'audit.read')
);

commit;

reset search_path;
