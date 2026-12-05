-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200012_ui_views.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

create or replace view gestor.customer_directory
with (security_invoker = true)
as
select
  h.organization_id,
  h.id,
  h.display_name,
  p.full_name as holder_name,
  coalesce((
    select pc.value_masked
    from gestor.person_contacts pc
    where pc.person_id = h.primary_person_id
      and pc.kind in ('WHATSAPP','PHONE')
    order by pc.is_primary desc, pc.created_at
    limit 1
  ), '—') as phone_masked,
  coalesce((
    select s.status
    from gestor.subscriptions s
    where s.household_id = h.id and s.product_code = 'FUNERAL'
    order by s.created_at desc
    limit 1
  ), 'NOT_CONTRACTED') as funeral_status,
  coalesce((
    select s.status
    from gestor.subscriptions s
    where s.household_id = h.id and s.product_code = 'TELEMEDICINE'
    order by s.created_at desc
    limit 1
  ), 'NOT_CONTRACTED') as telemedicine_status,
  coalesce((
    select pp.full_name
    from gestor.orders o
    join gestor.sellers seller on seller.id = o.seller_id
    join gestor.employees employee on employee.id = seller.employee_id
    join gestor.people pp on pp.id = employee.person_id
    where o.household_id = h.id
    order by o.created_at desc
    limit 1
  ), 'Sem vendedor') as seller_name,
  case
    when exists (
      select 1 from gestor.invoices i
      where i.household_id = h.id
        and i.status = 'OVERDUE'
        and i.balance_cents > 0
    ) then 'OVERDUE'
    else 'CURRENT'
  end as financial_status,
  h.created_at,
  h.updated_at
from gestor.households h
left join gestor.people p on p.id = h.primary_person_id
where h.status = 'ACTIVE';

create or replace view gestor.sales_directory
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
from gestor.orders o
join gestor.households h on h.id = o.household_id
left join gestor.people p on p.id = h.primary_person_id
left join gestor.proposals proposal on proposal.id = o.proposal_id
left join gestor.offers offer on offer.id = proposal.offer_id
left join gestor.sellers seller on seller.id = o.seller_id
left join gestor.employees employee on employee.id = seller.employee_id
left join gestor.people sp on sp.id = employee.person_id;

create or replace view gestor.contract_directory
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
    from gestor.contract_documents cd
    where cd.contract_id = c.id
  ), 1) as document_version
from gestor.contracts c
join gestor.households h on h.id = c.household_id
left join gestor.people p on p.id = h.primary_person_id;

create or replace view gestor.invoice_directory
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
    from gestor.invoice_items ii
    where ii.invoice_id = i.id
  ), '—') as products,
  coalesce((
    select c.method
    from gestor.charges c
    where c.invoice_id = i.id
    order by c.created_at desc
    limit 1
  ), 'PENDING') as payment_method
from gestor.invoices i
join gestor.households h on h.id = i.household_id
left join gestor.people p on p.id = h.primary_person_id;

create or replace view gestor.commission_directory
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
from gestor.commission_entries ce
join gestor.sellers s on s.id = ce.seller_id
join gestor.employees e on e.id = s.employee_id
left join gestor.people p on p.id = e.person_id
join gestor.order_items oi on oi.id = ce.order_item_id
join gestor.orders o on o.id = oi.order_id;

create or replace view gestor.telemedicine_directory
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
from gestor.telemedicine_enrollments te
join gestor.subscription_members sm on sm.id = te.subscription_member_id
join gestor.people p on p.id = sm.person_id
join gestor.subscriptions s on s.id = sm.subscription_id
join gestor.households h on h.id = s.household_id;

create or replace view gestor.product_catalog_directory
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
from gestor.products p
left join lateral (
  select *
  from gestor.product_versions candidate
  where candidate.product_id = p.id
  order by candidate.version desc
  limit 1
) pv on true;

grant select on gestor.customer_directory to authenticated;
grant select on gestor.sales_directory to authenticated;
grant select on gestor.contract_directory to authenticated;
grant select on gestor.invoice_directory to authenticated;
grant select on gestor.commission_directory to authenticated;
grant select on gestor.telemedicine_directory to authenticated;
grant select on gestor.product_catalog_directory to authenticated;

commit;

reset search_path;
