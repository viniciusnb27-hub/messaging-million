-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200019_assets_ui_views.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Directory used by the shared customer screen when the tenant enables the
-- Patrimônio e Recebíveis vertical.
create or replace view gestor.app_counterparty_directory
with (security_invoker = true)
as
with agreement_summary as (
  select
    ag.organization_id,
    ag.counterparty_id,
    count(*) filter (
      where ag.status in ('AWAITING_SIGNATURE', 'ACTIVE', 'OVERDUE', 'SUSPENDED')
    )::integer as active_agreements,
    string_agg(
      distinct case ag.agreement_type
        when 'VEHICLE_SALE' then 'Venda de veículo'
        when 'PROPERTY_LEASE' then 'Locação de imóvel'
        when 'VEHICLE_RENTAL' then 'Locação de veículo'
        else ag.agreement_type
      end,
      ', '
      order by case ag.agreement_type
        when 'VEHICLE_SALE' then 'Venda de veículo'
        when 'PROPERTY_LEASE' then 'Locação de imóvel'
        when 'VEHICLE_RENTAL' then 'Locação de veículo'
        else ag.agreement_type
      end
    ) as relationship_summary
  from gestor.asset_agreements ag
  group by ag.organization_id, ag.counterparty_id
),
open_balance as (
  select
    rp.organization_id,
    rp.counterparty_id,
    coalesce(sum(calc.updated_amount_cents), 0)::bigint as open_balance_cents,
    count(*) filter (where i.status = 'OVERDUE')::integer as overdue_installments
  from gestor.receivable_installments i
  join gestor.receivable_plans rp on rp.id = i.receivable_plan_id
  left join lateral gestor_private.calculate_receivable_amount(i.id, current_date) calc on true
  where i.status in ('OPEN', 'PARTIALLY_PAID', 'OVERDUE')
  group by rp.organization_id, rp.counterparty_id
)
select
  cp.id,
  cp.organization_id,
  cp.display_name,
  cp.identifier_type,
  cp.identifier_last4,
  case
    when cp.identifier_type = 'CPF' then '***.***.***-' || cp.identifier_last4
    else '**.***.***/****-' || cp.identifier_last4
  end as identifier_masked,
  cp.billing_contact_masked,
  cp.billing_email_masked,
  coalesce(ags.active_agreements, 0) as active_agreements,
  coalesce(ags.relationship_summary, 'Sem contrato ativo') as relationship_summary,
  coalesce(ob.open_balance_cents, 0)::bigint as open_balance_cents,
  case
    when coalesce(ob.overdue_installments, 0) > 0 then 'OVERDUE'
    when coalesce(ob.open_balance_cents, 0) > 0 then 'OPEN'
    else 'CURRENT'
  end as financial_status,
  cp.status,
  cp.updated_at
from gestor.counterparties cp
left join agreement_summary ags
  on ags.organization_id = cp.organization_id
 and ags.counterparty_id = cp.id
left join open_balance ob
  on ob.organization_id = cp.organization_id
 and ob.counterparty_id = cp.id;

create or replace view gestor.app_assets_dashboard_summary
with (security_invoker = true)
as
with asset_totals as (
  select
    organization_id,
    count(*) filter (where asset_type = 'VEHICLE')::integer as vehicles_total,
    count(*) filter (where asset_type = 'PROPERTY')::integer as properties_total,
    count(*) filter (where status = 'AVAILABLE')::integer as assets_available,
    count(*) filter (where status in ('LEASED', 'RENTED'))::integer as assets_rented,
    count(*) filter (where status = 'SOLD')::integer as assets_sold,
    coalesce(sum(current_value_cents), 0)::bigint as portfolio_value_cents
  from gestor.business_assets
  group by organization_id
),
agreement_totals as (
  select
    organization_id,
    count(*) filter (
      where agreement_type = 'VEHICLE_SALE'
        and status in ('ACTIVE', 'OVERDUE', 'SUSPENDED', 'COMPLETED')
    )::integer as vehicle_sales_total,
    count(*) filter (
      where agreement_type = 'PROPERTY_LEASE'
        and status in ('ACTIVE', 'OVERDUE', 'SUSPENDED')
    )::integer as property_leases_active,
    count(*) filter (
      where agreement_type = 'VEHICLE_RENTAL'
        and status in ('ACTIVE', 'OVERDUE', 'SUSPENDED')
    )::integer as vehicle_rentals_active
  from gestor.asset_agreements
  group by organization_id
),
receivable_totals as (
  select
    rp.organization_id,
    coalesce(sum(calc.updated_amount_cents), 0)::bigint as open_receivables_cents,
    coalesce(sum(calc.updated_amount_cents) filter (where i.status = 'OVERDUE'), 0)::bigint
      as overdue_receivables_cents,
    count(*) filter (where i.status = 'OVERDUE')::integer as overdue_installments
  from gestor.receivable_installments i
  join gestor.receivable_plans rp on rp.id = i.receivable_plan_id
  left join lateral gestor_private.calculate_receivable_amount(i.id, current_date) calc on true
  where i.status in ('OPEN', 'PARTIALLY_PAID', 'OVERDUE')
  group by rp.organization_id
)
select
  o.id as organization_id,
  coalesce(a.vehicles_total, 0) as vehicles_total,
  coalesce(a.properties_total, 0) as properties_total,
  coalesce(a.assets_available, 0) as assets_available,
  coalesce(a.assets_rented, 0) as assets_rented,
  coalesce(a.assets_sold, 0) as assets_sold,
  coalesce(a.portfolio_value_cents, 0)::bigint as portfolio_value_cents,
  coalesce(g.vehicle_sales_total, 0) as vehicle_sales_total,
  coalesce(g.property_leases_active, 0) as property_leases_active,
  coalesce(g.vehicle_rentals_active, 0) as vehicle_rentals_active,
  coalesce(r.open_receivables_cents, 0)::bigint as open_receivables_cents,
  coalesce(r.overdue_receivables_cents, 0)::bigint as overdue_receivables_cents,
  coalesce(r.overdue_installments, 0) as overdue_installments
from gestor.organizations o
left join asset_totals a on a.organization_id = o.id
left join agreement_totals g on g.organization_id = o.id
left join receivable_totals r on r.organization_id = o.id;

-- Current and future payments that can be exposed only after an authenticated
-- public-payment session or to an authorized backoffice user.
create or replace view gestor.app_receivable_schedule_directory
with (security_invoker = true)
as
select
  i.id,
  i.organization_id,
  rp.id as receivable_plan_id,
  rp.counterparty_id,
  cp.display_name as customer,
  ag.id as agreement_id,
  ag.number as agreement_number,
  ag.agreement_type,
  a.id as asset_id,
  a.name as asset,
  i.sequence,
  rp.installment_count,
  i.due_date,
  i.original_amount_cents,
  i.paid_amount_cents,
  greatest(i.original_amount_cents - i.paid_amount_cents, 0)::bigint as principal_balance_cents,
  i.status,
  calc.days_late,
  calc.late_fee_cents,
  calc.interest_cents,
  calc.correction_cents,
  calc.updated_amount_cents,
  i.invoice_id,
  i.updated_at
from gestor.receivable_installments i
join gestor.receivable_plans rp on rp.id = i.receivable_plan_id
join gestor.asset_agreements ag on ag.id = rp.agreement_id
join gestor.counterparties cp on cp.id = rp.counterparty_id
join gestor.business_assets a on a.id = ag.asset_id
left join lateral gestor_private.calculate_receivable_amount(i.id, current_date) calc on true;


create or replace view gestor.app_asset_contract_directory
with (security_invoker = true)
as
select
  c.id,
  c.organization_id,
  c.number,
  cp.display_name as customer,
  c.contract_type as type,
  a.name as asset,
  c.status,
  coalesce(c.template_snapshot->>'version', 'v1') as version,
  ag.id as agreement_id,
  ag.agreement_type,
  c.updated_at
from gestor.contracts c
join gestor.asset_agreements ag on ag.contract_id = c.id
join gestor.counterparties cp on cp.id = ag.counterparty_id
join gestor.business_assets a on a.id = ag.asset_id;

commit;

reset search_path;
