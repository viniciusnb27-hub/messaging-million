-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200006_runtime_reports.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

create or replace view gestor.tenant_runtime_public
with (security_invoker = true)
as
select
  t.id as tenant_id,
  t.organization_id,
  t.slug,
  t.locale,
  t.currency,
  t.production_enabled,
  b.product_name,
  b.tenant_name,
  b.short_name,
  b.logo_url,
  b.favicon_url,
  b.primary_color,
  b.accent_color,
  b.support_email,
  b.support_phone,
  coalesce((
    select jsonb_agg(jsonb_build_object(
      'code', e.module_code,
      'enabled', e.enabled,
      'limits', e.limits,
      'configuration', e.configuration
    ) order by e.module_code)
    from gestor.tenant_module_entitlements e
    where e.tenant_id = t.id and e.enabled
  ), '[]'::jsonb) as modules,
  coalesce((
    select jsonb_object_agg(f.flag_key, f.enabled)
    from gestor.tenant_feature_flags f
    where f.tenant_id = t.id
  ), '{}'::jsonb) as feature_flags
from gestor.platform_tenants t
join gestor.tenant_branding b on b.tenant_id = t.id
where t.status in ('TRIAL','ACTIVE');

create or replace view gestor.finance_aging
with (security_invoker = true)
as
select
  i.organization_id,
  case
    when i.status = 'PAID' then 'PAID'
    when current_date <= i.due_date then 'CURRENT'
    when current_date - i.due_date between 1 and 30 then '1_30'
    when current_date - i.due_date between 31 and 60 then '31_60'
    when current_date - i.due_date between 61 and 90 then '61_90'
    else '90_PLUS'
  end as bucket,
  count(*) as invoice_count,
  sum(i.balance_cents) as balance_cents
from gestor.invoices i
where i.status not in ('CANCELLED','REFUNDED')
group by i.organization_id, bucket;

create or replace view gestor.dashboard_summary
with (security_invoker = true)
as
select
  o.id as organization_id,
  (select count(*) from gestor.households h where h.organization_id = o.id and h.status = 'ACTIVE') as active_households,
  (select count(*) from gestor.subscriptions s where s.organization_id = o.id and s.status = 'ACTIVE' and s.product_code = 'FUNERAL') as active_funeral,
  (select count(*) from gestor.subscriptions s where s.organization_id = o.id and s.status = 'ACTIVE' and s.product_code = 'TELEMEDICINE') as active_telemedicine,
  (select coalesce(sum(p.amount_cents),0) from gestor.payment_transactions p where p.organization_id = o.id and p.transaction_type = 'PAYMENT' and date_trunc('month', p.occurred_at) = date_trunc('month', timezone('utc', now()))) as received_month_cents,
  (select coalesce(sum(i.balance_cents),0) from gestor.invoices i where i.organization_id = o.id and i.status = 'OVERDUE') as overdue_cents,
  (select coalesce(sum(c.amount_cents),0) from gestor.commission_entries c where c.organization_id = o.id and c.status = 'ELIGIBLE') as eligible_commission_cents,
  (select count(*) from gestor.operational_issues oi where oi.organization_id = o.id and oi.status in ('OPEN','ACKNOWLEDGED','IN_PROGRESS')) as open_issues
from gestor.organizations o;

create or replace view gestor.seller_performance
with (security_invoker = true)
as
select
  s.organization_id,
  s.id as seller_id,
  p.full_name as seller_name,
  count(distinct o.id) filter (where o.status in ('CONFIRMED','PARTIALLY_ACTIVE','ACTIVE')) as converted_orders,
  count(distinct o.id) as total_orders,
  coalesce(sum(o.total_first_cycle_cents) filter (where o.status in ('CONFIRMED','PARTIALLY_ACTIVE','ACTIVE')),0) as sold_first_cycle_cents,
  coalesce(sum(ce.amount_cents) filter (where ce.status in ('ELIGIBLE','APPROVED','PAID')),0) as commission_cents
from gestor.sellers s
join gestor.employees e on e.id = s.employee_id
left join gestor.people p on p.id = e.person_id
left join gestor.orders o on o.seller_id = s.id
left join gestor.order_items oi on oi.order_id = o.id
left join gestor.commission_entries ce on ce.order_item_id = oi.id and ce.seller_id = s.id
group by s.organization_id, s.id, p.full_name;

create or replace view gestor.integration_health_summary
with (security_invoker = true)
as
select
  c.organization_id,
  c.provider,
  c.mode,
  c.status,
  c.last_health_check_at,
  c.last_error,
  (select count(*) from gestor.integration_inbox i
    where i.organization_id = c.organization_id
      and i.provider = c.provider
      and i.status in ('RETRY','DEAD_LETTER')) as inbound_failures,
  (select count(*) from gestor.operational_issues oi
    where oi.organization_id = c.organization_id
      and oi.status <> 'RESOLVED'
      and oi.metadata->>'provider' = c.provider) as open_issues
from gestor.integration_connections c;

grant select on gestor.tenant_runtime_public to anon, authenticated;
grant select on gestor.finance_aging to authenticated;
grant select on gestor.dashboard_summary to authenticated;
grant select on gestor.seller_performance to authenticated;
grant select on gestor.integration_health_summary to authenticated;

commit;

reset search_path;
