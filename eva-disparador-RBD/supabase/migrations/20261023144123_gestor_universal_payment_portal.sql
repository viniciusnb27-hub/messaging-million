-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200039_universal_payment_portal.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- One privacy-preserving directory shared by all Yatta products.
create table if not exists gestor.payment_portal_subjects (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  customer_account_id uuid not null references gestor.customer_accounts(id) on delete cascade,
  counterparty_id uuid references gestor.counterparties(id),
  identifier_type text not null check (identifier_type in ('CPF','CNPJ')),
  identifier_hash text not null,
  identifier_last4 text,
  delivery_channel text not null check (delivery_channel in ('WHATSAPP','SMS','EMAIL')),
  delivery_destination_ciphertext text not null,
  delivery_destination_hash text,
  delivery_destination_masked text not null,
  status text not null default 'ACTIVE' check (status in ('ACTIVE','BLOCKED','INACTIVE')),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, identifier_type, identifier_hash)
);

create index if not exists payment_portal_subjects_account_idx
  on gestor.payment_portal_subjects(organization_id, customer_account_id, status);

alter table gestor.public_payment_challenges
  alter column counterparty_id drop not null,
  add column if not exists customer_account_id uuid references gestor.customer_accounts(id),
  add column if not exists payment_portal_subject_id uuid references gestor.payment_portal_subjects(id);

alter table gestor.public_payment_sessions
  alter column counterparty_id drop not null,
  add column if not exists customer_account_id uuid references gestor.customer_accounts(id),
  add column if not exists payment_portal_subject_id uuid references gestor.payment_portal_subjects(id);

alter table gestor.public_payment_copy_requests
  alter column counterparty_id drop not null,
  alter column receivable_installment_id drop not null,
  add column if not exists customer_account_id uuid references gestor.customer_accounts(id),
  add column if not exists receivable_obligation_id uuid references gestor.receivable_obligations(id),
  add column if not exists receivable_source text not null default 'LEGACY_ASSET'
    check (receivable_source in ('LEGACY_ASSET','UNIVERSAL'));

alter table gestor.charge_reissues
  alter column receivable_installment_id drop not null,
  add column if not exists receivable_obligation_id uuid references gestor.receivable_obligations(id),
  add column if not exists receivable_source text not null default 'LEGACY_ASSET'
    check (receivable_source in ('LEGACY_ASSET','UNIVERSAL'));

alter table gestor.public_payment_access_logs
  add column if not exists customer_account_id uuid references gestor.customer_accounts(id),
  add column if not exists payment_portal_subject_id uuid references gestor.payment_portal_subjects(id);

update gestor.public_payment_challenges c
set customer_account_id = ca.id
from gestor.customer_accounts ca
where c.customer_account_id is null
  and c.counterparty_id is not null
  and ca.organization_id = c.organization_id
  and ca.counterparty_id = c.counterparty_id;

update gestor.public_payment_sessions s
set customer_account_id = ca.id
from gestor.customer_accounts ca
where s.customer_account_id is null
  and s.counterparty_id is not null
  and ca.organization_id = s.organization_id
  and ca.counterparty_id = s.counterparty_id;

update gestor.public_payment_copy_requests r
set customer_account_id = ca.id
from gestor.customer_accounts ca
where r.customer_account_id is null
  and r.counterparty_id is not null
  and ca.organization_id = r.organization_id
  and ca.counterparty_id = r.counterparty_id;

create unique index if not exists public_payment_copy_requests_universal_open_unique_idx
  on gestor.public_payment_copy_requests(session_id, receivable_obligation_id, requested_method)
  where receivable_obligation_id is not null
    and status in ('REQUESTED','PROCESSING','ISSUED');

create unique index if not exists payment_allocations_positive_unique_idx
  on gestor.payment_allocations(payment_transaction_id, receivable_obligation_id)
  where reversal_of_id is null;

create or replace view gestor.app_public_payment_directory_v2
with (security_invoker = true)
as
with universal as (
  select
    'UNIVERSAL'::text as receivable_source,
    ro.id as receivable_id,
    null::uuid as legacy_installment_id,
    ro.id as receivable_obligation_id,
    ro.organization_id,
    ba.customer_account_id,
    ba.counterparty_id,
    ba.number as agreement_number,
    ba.agreement_kind as agreement_type,
    coalesce(a.name, p.name, pv.name, ba.terms_snapshot->>'displayName', 'Contrato') as asset_name,
    ro.sequence,
    ro.due_date,
    ro.original_amount_cents,
    ro.paid_amount_cents,
    ro.status,
    greatest(current_date - ro.due_date, 0) as days_late,
    greatest(ro.due_date - current_date, 0) as days_until_due,
    0::bigint as discount_cents,
    case
      when current_date > ro.due_date + ba.grace_days
      then round(greatest(ro.original_amount_cents - ro.paid_amount_cents, 0) * ba.late_fee_basis_points / 10000.0)::bigint
      else 0::bigint
    end as late_fee_cents,
    case
      when current_date > ro.due_date + ba.grace_days
      then round(greatest(ro.original_amount_cents - ro.paid_amount_cents, 0)
        * ba.daily_interest_basis_points
        * greatest(current_date - ro.due_date - ba.grace_days, 0) / 10000.0)::bigint
      else 0::bigint
    end as interest_cents,
    ro.correction_cents + coalesce(adj.adjustment_cents,0)::bigint as correction_cents,
    greatest(
      ro.original_amount_cents + ro.correction_cents + coalesce(adj.adjustment_cents,0)
      - ro.paid_amount_cents - ro.waived_amount_cents,
      0
    )::bigint
    + case when current_date > ro.due_date + ba.grace_days
      then round(greatest(ro.original_amount_cents - ro.paid_amount_cents,0) * ba.late_fee_basis_points / 10000.0)::bigint
      else 0::bigint end
    + case when current_date > ro.due_date + ba.grace_days
      then round(greatest(ro.original_amount_cents - ro.paid_amount_cents,0)
        * ba.daily_interest_basis_points
        * greatest(current_date - ro.due_date - ba.grace_days,0) / 10000.0)::bigint
      else 0::bigint end as updated_amount_cents
  from gestor.receivable_obligations ro
  join gestor.billing_agreements ba on ba.id = ro.billing_agreement_id
  left join gestor.asset_agreements aa on aa.id = ba.asset_agreement_id
  left join gestor.business_assets a on a.id = aa.asset_id
  left join gestor.subscriptions s on s.id = ba.subscription_id
  left join gestor.products p on p.id = s.product_id
  left join gestor.product_versions pv on pv.id = s.product_version_id
  left join lateral (
    select sum(ra.amount_cents)::bigint as adjustment_cents
    from gestor.receivable_adjustments ra
    where ra.receivable_obligation_id = ro.id
  ) adj on true
  where ro.status in ('OPEN','PARTIALLY_PAID','OVERDUE')
    and ba.status in ('ACTIVE','SUSPENDED')
), legacy as (
  select
    'LEGACY_ASSET'::text as receivable_source,
    d.installment_id as receivable_id,
    d.installment_id as legacy_installment_id,
    null::uuid as receivable_obligation_id,
    d.organization_id,
    ca.id as customer_account_id,
    d.counterparty_id,
    d.agreement_number,
    d.agreement_type,
    d.asset_name,
    d.sequence,
    d.due_date,
    d.original_amount_cents,
    d.paid_amount_cents,
    d.status,
    d.days_late,
    d.days_until_due,
    d.discount_cents,
    d.late_fee_cents,
    d.interest_cents,
    d.correction_cents,
    d.updated_amount_cents
  from gestor.app_public_receivable_directory d
  join gestor.customer_accounts ca
    on ca.organization_id = d.organization_id and ca.counterparty_id = d.counterparty_id
)
select * from universal
union all
select * from legacy;

create or replace function gestor_private.rebuild_payment_portal_subjects(target_organization_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_counterparties integer := 0;
  v_households integer := 0;
begin
  insert into gestor.payment_portal_subjects (
    organization_id, customer_account_id, counterparty_id,
    identifier_type, identifier_hash, identifier_last4,
    delivery_channel, delivery_destination_ciphertext,
    delivery_destination_hash, delivery_destination_masked, status
  )
  select
    ca.organization_id, ca.id, c.id,
    c.identifier_type, c.identifier_hash, c.identifier_last4,
    case when c.billing_contact_ciphertext is not null then 'WHATSAPP' else 'EMAIL' end,
    coalesce(c.billing_contact_ciphertext, c.billing_email_ciphertext),
    c.billing_contact_hash,
    coalesce(c.billing_contact_masked, c.billing_email_masked, '***'),
    case when c.status='ACTIVE' then 'ACTIVE' else 'INACTIVE' end
  from gestor.customer_accounts ca
  join gestor.counterparties c on c.id = ca.counterparty_id
  where ca.organization_id = target_organization_id
    and coalesce(c.billing_contact_ciphertext, c.billing_email_ciphertext) is not null
  on conflict (organization_id, identifier_type, identifier_hash) do update
  set customer_account_id = excluded.customer_account_id,
      counterparty_id = excluded.counterparty_id,
      delivery_channel = excluded.delivery_channel,
      delivery_destination_ciphertext = excluded.delivery_destination_ciphertext,
      delivery_destination_hash = excluded.delivery_destination_hash,
      delivery_destination_masked = excluded.delivery_destination_masked,
      status = excluded.status,
      updated_at = timezone('utc', now());
  get diagnostics v_counterparties = row_count;

  insert into gestor.payment_portal_subjects (
    organization_id, customer_account_id, counterparty_id,
    identifier_type, identifier_hash, identifier_last4,
    delivery_channel, delivery_destination_ciphertext,
    delivery_destination_hash, delivery_destination_masked, status
  )
  select
    ca.organization_id, ca.id, null,
    'CPF', p.cpf_hash, p.cpf_last4,
    case when pc.kind='PHONE' then 'SMS' else pc.kind end,
    pc.value_ciphertext,
    pc.value_hash,
    pc.value_masked,
    case when ca.status='ACTIVE' then 'ACTIVE' else 'INACTIVE' end
  from gestor.customer_accounts ca
  join gestor.households h on h.id = ca.household_id
  join gestor.people p on p.id = h.primary_person_id
  join lateral (
    select c.kind, c.value_ciphertext, c.value_hash, c.value_masked
    from gestor.person_contacts c
    where c.person_id = p.id and c.kind in ('WHATSAPP','EMAIL','PHONE')
    order by c.is_primary desc, case c.kind when 'WHATSAPP' then 1 when 'EMAIL' then 2 else 3 end
    limit 1
  ) pc on true
  where ca.organization_id = target_organization_id
    and p.cpf_hash is not null
  on conflict (organization_id, identifier_type, identifier_hash) do update
  set customer_account_id = excluded.customer_account_id,
      delivery_channel = excluded.delivery_channel,
      delivery_destination_ciphertext = excluded.delivery_destination_ciphertext,
      delivery_destination_hash = excluded.delivery_destination_hash,
      delivery_destination_masked = excluded.delivery_destination_masked,
      status = excluded.status,
      updated_at = timezone('utc', now());
  get diagnostics v_households = row_count;

  return jsonb_build_object('counterparties',v_counterparties,'households',v_households);
end;
$$;

alter table gestor.payment_portal_subjects enable row level security;
create policy payment_portal_subjects_manage
on gestor.payment_portal_subjects for select to authenticated
using (gestor_private.has_permission(organization_id,'public_payment.manage') or gestor_private.has_permission(organization_id,'finance.read') or gestor_private.is_platform_member(null));

revoke all on function gestor_private.rebuild_payment_portal_subjects(uuid) from public, anon, authenticated;
grant execute on function gestor_private.rebuild_payment_portal_subjects(uuid) to service_role;

commit;

reset search_path;
