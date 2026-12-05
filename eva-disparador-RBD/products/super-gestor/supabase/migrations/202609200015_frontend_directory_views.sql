begin;

create or replace view public.app_customer_directory
with (security_invoker = true)
as
select
  h.id,
  h.organization_id,
  h.display_name as name,
  coalesce(p.full_name, h.display_name) as holder,
  coalesce(pc.value_masked, '—') as phone,
  coalesce(max(case when s.product_code = 'FUNERAL' then s.status end), 'NOT_CONTRACTED') as funeral,
  coalesce(max(case when s.product_code = 'TELEMEDICINE' then s.status end), 'NOT_CONTRACTED') as telemedicine,
  coalesce(sp.full_name, 'Sem vendedor') as seller,
  case
    when exists (
      select 1 from public.invoices i
      where i.household_id = h.id and i.status = 'OVERDUE'
    ) then 'Vencido'
    else 'Em dia'
  end as balance
from public.households h
left join public.people p on p.id = h.primary_person_id
left join lateral (
  select c.value_masked
  from public.person_contacts c
  where c.person_id = p.id and c.kind in ('PHONE', 'WHATSAPP')
  order by c.is_primary desc, c.created_at
  limit 1
) pc on true
left join public.subscriptions s on s.household_id = h.id
left join lateral (
  select pe.full_name
  from public.orders o
  join public.sellers se on se.id = o.seller_id
  join public.employees e on e.id = se.employee_id
  join public.people pe on pe.id = e.person_id
  where o.household_id = h.id
  order by o.created_at desc
  limit 1
) sp on true
where h.status = 'ACTIVE'
group by h.id, h.organization_id, h.display_name, p.full_name, pc.value_masked, sp.full_name;

create or replace view public.app_sales_directory
with (security_invoker = true)
as
select
  o.id,
  o.organization_id,
  o.created_at,
  coalesce(p.full_name, h.display_name) as customer,
  coalesce(ofr.name, 'Oferta') as offer,
  coalesce(seller_person.full_name, 'Sem vendedor') as seller,
  o.source,
  o.status,
  o.total_first_cycle_cents,
  o.correlation_id
from public.orders o
join public.households h on h.id = o.household_id
left join public.people p on p.id = h.primary_person_id
left join public.proposals pr on pr.id = o.proposal_id
left join public.offers ofr on ofr.id = pr.offer_id
left join public.sellers se on se.id = o.seller_id
left join public.employees emp on emp.id = se.employee_id
left join public.people seller_person on seller_person.id = emp.person_id;

create or replace view public.app_contract_directory
with (security_invoker = true)
as
select
  c.id,
  c.organization_id,
  c.number,
  coalesce(p.full_name, h.display_name) as customer,
  c.contract_type as type,
  c.status,
  coalesce(c.template_snapshot->>'version', 'v1') as version,
  c.updated_at
from public.contracts c
join public.households h on h.id = c.household_id
left join public.people p on p.id = h.primary_person_id;

create or replace view public.app_invoice_directory
with (security_invoker = true)
as
select
  i.id,
  i.organization_id,
  i.number,
  coalesce(p.full_name, h.display_name) as customer,
  string_agg(distinct ii.product_code, ' + ') as products,
  i.due_date,
  i.total_cents,
  i.status,
  coalesce(c.method, '—') as method
from public.invoices i
join public.households h on h.id = i.household_id
left join public.people p on p.id = h.primary_person_id
left join public.invoice_items ii on ii.invoice_id = i.id
left join lateral (
  select ch.method
  from public.charges ch
  where ch.invoice_id = i.id
  order by ch.created_at desc
  limit 1
) c on true
group by i.id, i.organization_id, i.number, p.full_name, h.display_name, i.due_date,
         i.total_cents, i.status, c.method;

create or replace view public.app_commission_directory
with (security_invoker = true)
as
select
  ce.id,
  ce.organization_id,
  coalesce(p.full_name, 'Vendedor') as seller,
  ce.product_code as product,
  o.number as sale,
  ce.amount_cents,
  ce.status,
  ce.eligible_at
from public.commission_entries ce
join public.sellers s on s.id = ce.seller_id
join public.employees e on e.id = s.employee_id
left join public.people p on p.id = e.person_id
join public.order_items oi on oi.id = ce.order_item_id
join public.orders o on o.id = oi.order_id;

create or replace view public.app_telemedicine_directory
with (security_invoker = true)
as
select
  te.id,
  te.organization_id,
  p.full_name as person,
  h.display_name as family,
  te.external_id,
  te.status,
  case when te.first_access_url_ciphertext is null then 'Pendente' else 'Enviado' end as first_access,
  te.last_synced_at
from public.telemedicine_enrollments te
join public.subscription_members sm on sm.id = te.subscription_member_id
join public.people p on p.id = sm.person_id
join public.subscriptions s on s.id = sm.subscription_id
join public.households h on h.id = s.household_id;

create or replace view public.app_product_directory
with (security_invoker = true)
as
select
  p.id,
  p.organization_id,
  p.code,
  p.name,
  p.product_type,
  p.status,
  max(pv.version) filter (where pv.status = 'ACTIVE') as active_version
from public.products p
left join public.product_versions pv on pv.product_id = p.id
group by p.id, p.organization_id, p.code, p.name, p.product_type, p.status;

create or replace view public.app_integration_directory
with (security_invoker = true)
as
select
  id,
  organization_id,
  provider,
  mode,
  status,
  last_health_check_at,
  last_error
from public.integration_connections;

commit;
