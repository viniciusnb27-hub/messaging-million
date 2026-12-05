begin;

create or replace view public.v_household_summary
with (security_invoker = true)
as
select
  h.id,
  h.organization_id,
  h.display_name,
  p.full_name as holder_name,
  p.cpf_last4,
  funeral.status as funeral_status,
  telemedicine.status as telemedicine_status,
  case
    when exists (
      select 1 from public.invoices i
      where i.household_id = h.id
        and i.status in ('OVERDUE', 'PARTIALLY_PAID')
    ) then 'VENCIDO'
    else 'EM_DIA'
  end as financial_status,
  seller_person.full_name as seller_name,
  h.created_at,
  h.updated_at
from public.households h
left join public.people p on p.id = h.primary_person_id
left join lateral (
  select s.status
  from public.subscriptions s
  where s.household_id = h.id and s.product_code = 'FUNERAL'
  order by s.created_at desc
  limit 1
) funeral on true
left join lateral (
  select s.status
  from public.subscriptions s
  where s.household_id = h.id and s.product_code = 'TELEMEDICINE'
  order by s.created_at desc
  limit 1
) telemedicine on true
left join lateral (
  select o.seller_id
  from public.orders o
  where o.household_id = h.id and o.seller_id is not null
  order by o.created_at desc
  limit 1
) latest_order on true
left join public.sellers seller on seller.id = latest_order.seller_id
left join public.employees employee on employee.id = seller.employee_id
left join public.people seller_person on seller_person.id = employee.person_id;

create or replace view public.v_order_summary
with (security_invoker = true)
as
select
  o.id,
  o.organization_id,
  o.number,
  o.status,
  o.source,
  o.total_first_cycle_cents,
  o.recurring_total_cents,
  o.created_at,
  h.display_name as household_name,
  holder.full_name as customer_name,
  offer.name as offer_name,
  seller_person.full_name as seller_name,
  si.external_eva_campaign_id,
  si.external_eva_lead_id
from public.orders o
join public.households h on h.id = o.household_id
left join public.people holder on holder.id = h.primary_person_id
join public.offers offer on offer.id = o.offer_id
left join public.sellers seller on seller.id = o.seller_id
left join public.employees employee on employee.id = seller.employee_id
left join public.people seller_person on seller_person.id = employee.person_id
left join public.sales_intents si on si.id = o.sales_intent_id;

create or replace view public.v_contract_summary
with (security_invoker = true)
as
select
  c.id,
  c.organization_id,
  c.number,
  c.contract_type,
  c.status,
  c.signed_at,
  c.active_at,
  c.created_at,
  h.display_name as household_name,
  holder.full_name as customer_name,
  o.number as order_number
from public.contracts c
join public.households h on h.id = c.household_id
left join public.people holder on holder.id = h.primary_person_id
join public.orders o on o.id = c.order_id;

create or replace view public.v_invoice_summary
with (security_invoker = true)
as
select
  i.id,
  i.organization_id,
  i.number,
  i.status,
  i.issue_date,
  i.due_date,
  i.total_cents,
  i.paid_cents,
  i.created_at,
  h.display_name as household_name,
  holder.full_name as customer_name,
  string_agg(distinct ii.product_code, ' + ' order by ii.product_code) as products,
  latest_charge.method as payment_method,
  latest_charge.external_id as external_charge_id
from public.invoices i
join public.households h on h.id = i.household_id
left join public.people holder on holder.id = h.primary_person_id
left join public.invoice_items ii on ii.invoice_id = i.id
left join lateral (
  select c.method, c.external_id
  from public.charges c
  where c.invoice_id = i.id
  order by c.created_at desc
  limit 1
) latest_charge on true
group by
  i.id,
  h.display_name,
  holder.full_name,
  latest_charge.method,
  latest_charge.external_id;

create or replace view public.v_commission_summary
with (security_invoker = true)
as
select
  ce.id,
  ce.organization_id,
  ce.status,
  ce.product_code,
  ce.amount_cents,
  ce.eligible_at,
  ce.created_at,
  seller_person.full_name as seller_name,
  o.number as order_number
from public.commission_entries ce
join public.sellers seller on seller.id = ce.seller_id
join public.employees employee on employee.id = seller.employee_id
join public.people seller_person on seller_person.id = employee.person_id
join public.order_items oi on oi.id = ce.order_item_id
join public.orders o on o.id = oi.order_id;

create or replace view public.v_telemedicine_summary
with (security_invoker = true)
as
select
  te.id,
  te.organization_id,
  te.external_id,
  te.status,
  te.provisioned_at,
  te.last_synced_at,
  te.error_code,
  te.error_message,
  p.full_name as beneficiary_name,
  h.display_name as household_name,
  sm.id as subscription_member_id,
  s.id as subscription_id
from public.telemedicine_enrollments te
join public.subscription_members sm on sm.id = te.subscription_member_id
join public.people p on p.id = sm.person_id
join public.subscriptions s on s.id = sm.subscription_id
join public.households h on h.id = s.household_id;

create or replace view public.v_team_summary
with (security_invoker = true)
as
select
  seller.id,
  seller.organization_id,
  p.full_name,
  employee.employee_number as employee_number,
  seller.referral_code as referral_code,
  seller.external_eva_seller_id as external_eva_seller_id,
  seller.status as status,
  team.name as team_name,
  count(distinct o.id) filter (
    where o.created_at >= date_trunc('month', timezone('utc', now()))
  ) as sales_this_month
from public.sellers seller
join public.employees employee on employee.id = seller.employee_id
join public.people p on p.id = employee.person_id
left join public.seller_teams team on false
left join public.orders o on o.seller_id = seller.id
group by seller.id, p.full_name, employee.employee_number, seller.referral_code, seller.external_eva_seller_id, seller.status, team.name;

create or replace view public.v_integration_summary
with (security_invoker = true)
as
select
  connection.id,
  connection.organization_id,
  connection.provider,
  connection.mode,
  connection.status,
  connection.last_health_check_at,
  connection.last_error,
  (
    select max(inbox.received_at)
    from public.integration_inbox inbox
    where inbox.organization_id = connection.organization_id
      and inbox.provider = connection.provider
  ) as last_event_at,
  (
    select count(*)
    from public.integration_inbox inbox
    where inbox.organization_id = connection.organization_id
      and inbox.provider = connection.provider
      and inbox.status in ('RETRY', 'DEAD_LETTER')
  ) as failed_event_count
from public.integration_connections connection;

grant select on public.v_household_summary to authenticated, service_role;
grant select on public.v_order_summary to authenticated, service_role;
grant select on public.v_contract_summary to authenticated, service_role;
grant select on public.v_invoice_summary to authenticated, service_role;
grant select on public.v_commission_summary to authenticated, service_role;
grant select on public.v_telemedicine_summary to authenticated, service_role;
grant select on public.v_team_summary to authenticated, service_role;
grant select on public.v_integration_summary to authenticated, service_role;

commit;
