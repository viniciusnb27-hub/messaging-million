begin;

create or replace view public.customer_directory
with (security_invoker = true)
as
select
  h.organization_id,
  h.id,
  h.display_name,
  p.full_name as holder_name,
  coalesce((
    select pc.value_masked
    from public.person_contacts pc
    where pc.person_id = h.primary_person_id
      and pc.kind in ('WHATSAPP','PHONE')
    order by pc.is_primary desc, pc.created_at
    limit 1
  ), '—') as phone_masked,
  coalesce((
    select s.status
    from public.subscriptions s
    where s.household_id = h.id and s.product_code = 'FUNERAL'
    order by s.created_at desc
    limit 1
  ), 'NOT_CONTRACTED') as funeral_status,
  coalesce((
    select s.status
    from public.subscriptions s
    where s.household_id = h.id and s.product_code = 'TELEMEDICINE'
    order by s.created_at desc
    limit 1
  ), 'NOT_CONTRACTED') as telemedicine_status,
  coalesce((
    select pp.full_name
    from public.orders o
    join public.sellers seller on seller.id = o.seller_id
    join public.employees employee on employee.id = seller.employee_id
    join public.people pp on pp.id = employee.person_id
    where o.household_id = h.id
    order by o.created_at desc
    limit 1
  ), 'Sem vendedor') as seller_name,
  case
    when exists (
      select 1 from public.invoices i
      where i.household_id = h.id
        and i.status = 'OVERDUE'
        and i.balance_cents > 0
    ) then 'OVERDUE'
    else 'CURRENT'
  end as financial_status,
  h.created_at,
  h.updated_at
from public.households h
left join public.people p on p.id = h.primary_person_id
where h.status = 'ACTIVE';

create or replace view public.sales_directory
with (security_invoker = true)
as
select
  o.organization_id,
  o.id,
  o.number,
  o.created_at,
  coalesce(p.full_name, h.display_name) as customer_name,
  offer.name as offer_name,
  coalesce(sp.full_name, 'Sem vendedor') as seller_name,
  o.source,
  o.status,
  o.total_first_cycle_cents,
  o.recurring_total_cents,
  o.correlation_id
from public.orders o
join public.households h on h.id = o.household_id
left join public.people p on p.id = h.primary_person_id
left join public.proposals proposal on proposal.id = o.proposal_id
left join public.offers offer on offer.id = proposal.offer_id
left join public.sellers seller on seller.id = o.seller_id
left join public.employees employee on employee.id = seller.employee_id
left join public.people sp on sp.id = employee.person_id;

create or replace view public.contract_directory
with (security_invoker = true)
as
select
  c.organization_id,
  c.id,
  c.number,
  coalesce(p.full_name, h.display_name) as customer_name,
  c.contract_type,
  c.status,
  c.signed_at,
  c.active_at,
  c.legacy_source,
  c.created_at,
  c.updated_at,
  coalesce((
    select max(cd.version)
    from public.contract_documents cd
    where cd.contract_id = c.id
  ), 1) as document_version
from public.contracts c
join public.households h on h.id = c.household_id
left join public.people p on p.id = h.primary_person_id;

create or replace view public.invoice_directory
with (security_invoker = true)
as
select
  i.organization_id,
  i.id,
  i.number,
  coalesce(p.full_name, h.display_name) as customer_name,
  i.issue_date,
  i.due_date,
  i.status,
  i.total_cents,
  i.paid_cents,
  i.balance_cents,
  coalesce((
    select string_agg(distinct ii.product_code, ' + ' order by ii.product_code)
    from public.invoice_items ii
    where ii.invoice_id = i.id
  ), '—') as products,
  coalesce((
    select c.method
    from public.charges c
    where c.invoice_id = i.id
    order by c.created_at desc
    limit 1
  ), 'PENDING') as payment_method
from public.invoices i
join public.households h on h.id = i.household_id
left join public.people p on p.id = h.primary_person_id;

create or replace view public.commission_directory
with (security_invoker = true)
as
select
  ce.organization_id,
  ce.id,
  ce.seller_id,
  coalesce(p.full_name, 'Vendedor') as seller_name,
  oi.product_code,
  o.number as order_number,
  ce.amount_cents,
  ce.status,
  ce.eligible_at,
  ce.created_at
from public.commission_entries ce
join public.sellers s on s.id = ce.seller_id
join public.employees e on e.id = s.employee_id
left join public.people p on p.id = e.person_id
join public.order_items oi on oi.id = ce.order_item_id
join public.orders o on o.id = oi.order_id;

create or replace view public.telemedicine_directory
with (security_invoker = true)
as
select
  te.organization_id,
  te.id,
  sm.person_id,
  p.full_name as person_name,
  h.display_name as household_name,
  te.external_id,
  te.status,
  te.provisioned_at,
  te.last_synced_at,
  te.error_code,
  case
    when te.first_access_url_ciphertext is null then 'PENDING'
    else 'AVAILABLE'
  end as first_access_status
from public.telemedicine_enrollments te
join public.subscription_members sm on sm.id = te.subscription_member_id
join public.people p on p.id = sm.person_id
join public.subscriptions s on s.id = sm.subscription_id
join public.households h on h.id = s.household_id;

create or replace view public.product_catalog_directory
with (security_invoker = true)
as
select
  p.organization_id,
  p.id,
  p.code,
  p.name,
  p.product_type,
  p.owner_code,
  p.provider_code,
  p.status,
  pv.id as current_version_id,
  pv.version as current_version,
  pv.name as current_version_name,
  pv.status as version_status,
  pv.effective_from,
  pv.waiting_period_days
from public.products p
left join lateral (
  select *
  from public.product_versions candidate
  where candidate.product_id = p.id
  order by candidate.version desc
  limit 1
) pv on true;

grant select on public.customer_directory to authenticated;
grant select on public.sales_directory to authenticated;
grant select on public.contract_directory to authenticated;
grant select on public.invoice_directory to authenticated;
grant select on public.commission_directory to authenticated;
grant select on public.telemedicine_directory to authenticated;
grant select on public.product_catalog_directory to authenticated;

commit;
