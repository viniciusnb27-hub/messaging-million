begin;

-- Preserve the existing directory contract and append masked debtor/contact
-- fields and the applied late-interest rules for the shared management view.
create or replace view public.app_property_lease_directory
with (security_invoker = true)
as
select
  ag.id,
  ag.organization_id,
  ag.number,
  cp.display_name as tenant,
  a.name as property,
  pl.monthly_rent_cents,
  pl.security_deposit_cents,
  pl.guarantee_type,
  ag.status,
  ag.starts_at,
  ag.ends_at,
  ag.due_day,
  cp.identifier_type as debtor_type,
  cp.billing_contact_masked as debtor_phone_masked,
  rp.late_fee_basis_points,
  rp.daily_interest_basis_points
from public.asset_agreements ag
join public.property_leases pl on pl.agreement_id = ag.id
join public.counterparties cp on cp.id = ag.counterparty_id
join public.business_assets a on a.id = ag.asset_id
left join lateral (
  select
    plan.late_fee_basis_points,
    plan.daily_interest_basis_points
  from public.receivable_plans plan
  where plan.agreement_id = ag.id
    and plan.organization_id = ag.organization_id
    and plan.schedule_type = 'PROPERTY_RENT'
  order by plan.created_at desc
  limit 1
) rp on true;

commit;
