-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610170016_vehicle_dashboard_views.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Frente 16 (EVA Flow · Celomar): painel inicial da operação de veículos.
--
-- Somente views de leitura. Todas usam security_invoker, então as políticas
-- RLS das tabelas de origem (permissão + escopo de módulo do tenant) valem
-- para quem consulta. Cada linha traz organization_id e o "hoje" é calculado
-- no fuso da organização (organizations.timezone), não em UTC.
--
-- Regras de cálculo (espelhadas em
-- apps/web/src/components/dashboard/vehicles/vehicle-dashboard-metrics.ts):
--   * Parcela em aberto: status OPEN, PARTIALLY_PAID ou OVERDUE com saldo
--     (original_amount_cents - paid_amount_cents) > 0.
--   * Dias de atraso: hoje - vencimento, sem carência. Faixas: 1-15, 16-30,
--     31-60, 61-90 e 90+ (91 dias ou mais).
--   * Juros do parcelamento a vencer: o pagamento parcial abate primeiro os
--     juros da parcela (interest_cents); o restante do saldo é principal.
--   * Ocupação da frota: alugados / (alugados + disponíveis + reservados +
--     em manutenção), em pontos-base.

-- Compatibilidade com a frente 6 (202610170003_charge_terms_financing.sql),
-- que cria esta coluna com a mesma definição e roda antes desta migration.
-- Aqui é apenas uma garantia idempotente para o branch isolado.
alter table gestor.receivable_installments
  add column if not exists interest_cents bigint not null default 0;

create or replace function gestor_private.vehicle_dashboard_aging_bucket(days_late integer)
returns text
language sql
immutable
set search_path = pg_catalog
as $$
  select case
    when days_late is null or days_late < 1 then null
    when days_late <= 15 then '1-15'
    when days_late <= 30 then '16-30'
    when days_late <= 60 then '31-60'
    when days_late <= 90 then '61-90'
    else '90+'
  end;
$$;

comment on function gestor_private.vehicle_dashboard_aging_bucket(integer) is
  'Faixa de inadimplência do painel de veículos: 1-15, 16-30, 31-60, 61-90 ou 90+. Nulo quando não há atraso.';

revoke all on function gestor_private.vehicle_dashboard_aging_bucket(integer) from public, anon;
grant execute on function gestor_private.vehicle_dashboard_aging_bucket(integer)
  to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Base: parcelas em aberto de venda e locação de veículos.
-- Contrato, cliente e veículo entram por left join para que os totais dependam
-- só da permissão de recebíveis; os nomes aparecem para quem pode vê-los.
-- ---------------------------------------------------------------------------
create or replace view gestor.app_vehicle_dashboard_installments
with (security_invoker = true)
as
with org_today as (
  select o.id as organization_id, timezone(o.timezone, now())::date as today
  from gestor.organizations o
),
base as (
  select
    i.id,
    i.organization_id,
    rp.id as receivable_plan_id,
    rp.schedule_type,
    rp.frequency,
    rp.agreement_id,
    ag.number as agreement_number,
    rp.counterparty_id,
    ag.customer_account_id,
    cp.display_name as customer,
    ag.asset_id,
    a.name as asset,
    i.sequence,
    rp.installment_count,
    i.due_date,
    i.status,
    i.original_amount_cents,
    i.paid_amount_cents,
    greatest(i.original_amount_cents - i.paid_amount_cents, 0)::bigint as balance_cents,
    least(
      greatest(i.interest_cents - i.paid_amount_cents, 0),
      greatest(i.original_amount_cents - i.paid_amount_cents, 0)
    )::bigint as interest_balance_cents,
    (t.today - i.due_date)::integer as days_from_due,
    t.today as reference_date
  from gestor.receivable_installments i
  join gestor.receivable_plans rp
    on rp.id = i.receivable_plan_id
   and rp.organization_id = i.organization_id
  join org_today t on t.organization_id = i.organization_id
  left join gestor.asset_agreements ag
    on ag.id = rp.agreement_id
   and ag.organization_id = rp.organization_id
  left join gestor.counterparties cp
    on cp.id = rp.counterparty_id
   and cp.organization_id = rp.organization_id
  left join gestor.business_assets a
    on a.id = ag.asset_id
   and a.organization_id = ag.organization_id
  where rp.schedule_type in ('VEHICLE_SALE', 'VEHICLE_RENT')
    and i.status in ('OPEN', 'PARTIALLY_PAID', 'OVERDUE')
    and i.original_amount_cents > i.paid_amount_cents
)
select
  b.id,
  b.organization_id,
  b.receivable_plan_id,
  b.schedule_type,
  b.frequency,
  b.agreement_id,
  b.agreement_number,
  b.counterparty_id,
  b.customer_account_id,
  b.customer,
  b.asset_id,
  b.asset,
  b.sequence,
  b.installment_count,
  b.due_date,
  b.status,
  b.original_amount_cents,
  b.paid_amount_cents,
  b.balance_cents,
  (b.balance_cents - b.interest_balance_cents)::bigint as principal_balance_cents,
  b.interest_balance_cents,
  greatest(b.days_from_due, 0)::integer as days_late,
  greatest(-b.days_from_due, 0)::integer as days_until_due,
  gestor_private.vehicle_dashboard_aging_bucket(b.days_from_due) as aging_bucket,
  b.reference_date
from base b;

comment on view gestor.app_vehicle_dashboard_installments is
  'Parcelas em aberto de venda e locação de veículos com saldo, divisão principal/juros, dias de atraso e faixa.';

-- ---------------------------------------------------------------------------
-- Carteira a receber e recebido no mês.
-- ---------------------------------------------------------------------------
create or replace view gestor.app_vehicle_dashboard_portfolio
with (security_invoker = true)
as
with org_period as (
  select
    o.id as organization_id,
    o.timezone,
    timezone(o.timezone, now())::date as reference_date,
    date_trunc('month', timezone(o.timezone, now()))::date as month_start
  from gestor.organizations o
),
open_totals as (
  select
    b.organization_id,
    count(*) filter (
      where b.schedule_type = 'VEHICLE_SALE' and b.days_late = 0
    )::integer as sale_to_mature_installments,
    coalesce(sum(b.balance_cents) filter (
      where b.schedule_type = 'VEHICLE_SALE' and b.days_late = 0
    ), 0)::bigint as sale_to_mature_balance_cents,
    coalesce(sum(b.principal_balance_cents) filter (
      where b.schedule_type = 'VEHICLE_SALE' and b.days_late = 0
    ), 0)::bigint as sale_to_mature_principal_cents,
    coalesce(sum(b.interest_balance_cents) filter (
      where b.schedule_type = 'VEHICLE_SALE' and b.days_late = 0
    ), 0)::bigint as sale_to_mature_interest_cents,
    count(distinct b.agreement_id) filter (
      where b.schedule_type = 'VEHICLE_SALE'
    )::integer as sale_open_contracts,
    coalesce(sum(b.balance_cents) filter (
      where b.schedule_type = 'VEHICLE_RENT' and b.days_late = 0
    ), 0)::bigint as rent_to_mature_balance_cents,
    count(*) filter (where b.days_late > 0)::integer as overdue_installments,
    coalesce(sum(b.balance_cents) filter (where b.days_late > 0), 0)::bigint
      as overdue_balance_cents,
    coalesce(sum(b.balance_cents), 0)::bigint as open_balance_cents
  from gestor.app_vehicle_dashboard_installments b
  group by b.organization_id
),
received as (
  -- Caixa efetivo: transações de pagamento das cobranças ligadas a parcelas
  -- de veículos (command_record_asset_payment grava aqui). Depende também
  -- da permissão finance.read em payment_transactions.
  select
    pt.organization_id,
    coalesce(sum(pt.amount_cents), 0)::bigint as received_month_cents,
    count(*)::integer as received_month_payments
  from gestor.payment_transactions pt
  join org_period p on p.organization_id = pt.organization_id
  join gestor.charges c
    on c.id = pt.charge_id
   and c.organization_id = pt.organization_id
  where pt.transaction_type = 'PAYMENT'
    and pt.amount_cents > 0
    and timezone(p.timezone, pt.occurred_at)::date >= p.month_start
    and timezone(p.timezone, pt.occurred_at)::date < (p.month_start + interval '1 month')::date
    and exists (
      select 1
      from gestor.receivable_installments ri
      join gestor.receivable_plans rp
        on rp.id = ri.receivable_plan_id
       and rp.organization_id = ri.organization_id
      where ri.organization_id = pt.organization_id
        and ri.invoice_id = c.invoice_id
        and rp.schedule_type in ('VEHICLE_SALE', 'VEHICLE_RENT')
    )
  group by pt.organization_id
)
select
  p.organization_id,
  p.reference_date,
  p.month_start,
  coalesce(t.sale_to_mature_installments, 0) as sale_to_mature_installments,
  coalesce(t.sale_to_mature_balance_cents, 0)::bigint as sale_to_mature_balance_cents,
  coalesce(t.sale_to_mature_principal_cents, 0)::bigint as sale_to_mature_principal_cents,
  coalesce(t.sale_to_mature_interest_cents, 0)::bigint as sale_to_mature_interest_cents,
  coalesce(t.sale_open_contracts, 0) as sale_open_contracts,
  coalesce(t.rent_to_mature_balance_cents, 0)::bigint as rent_to_mature_balance_cents,
  coalesce(t.overdue_installments, 0) as overdue_installments,
  coalesce(t.overdue_balance_cents, 0)::bigint as overdue_balance_cents,
  coalesce(t.open_balance_cents, 0)::bigint as open_balance_cents,
  coalesce(r.received_month_cents, 0)::bigint as received_month_cents,
  coalesce(r.received_month_payments, 0) as received_month_payments
from org_period p
left join open_totals t on t.organization_id = p.organization_id
left join received r on r.organization_id = p.organization_id;

comment on view gestor.app_vehicle_dashboard_portfolio is
  'Carteira de veículos: principal e juros a vencer das vendas, locação a vencer, vencido e recebido no mês.';

-- ---------------------------------------------------------------------------
-- Inadimplência por faixa (sempre cinco linhas por organização).
-- ---------------------------------------------------------------------------
create or replace view gestor.app_vehicle_dashboard_aging
with (security_invoker = true)
as
with buckets(bucket, sort_order, min_days, max_days, label) as (
  values
    ('1-15', 1, 1, 15, '1 a 15 dias'),
    ('16-30', 2, 16, 30, '16 a 30 dias'),
    ('31-60', 3, 31, 60, '31 a 60 dias'),
    ('61-90', 4, 61, 90, '61 a 90 dias'),
    ('90+', 5, 91, null::integer, 'Mais de 90 dias')
),
totals as (
  select
    b.organization_id,
    b.aging_bucket,
    count(*)::integer as installments,
    count(distinct b.counterparty_id)::integer as customers,
    coalesce(sum(b.balance_cents), 0)::bigint as balance_cents,
    coalesce(sum(b.balance_cents) filter (where b.schedule_type = 'VEHICLE_SALE'), 0)::bigint
      as sale_balance_cents,
    coalesce(sum(b.balance_cents) filter (where b.schedule_type = 'VEHICLE_RENT'), 0)::bigint
      as rent_balance_cents
  from gestor.app_vehicle_dashboard_installments b
  where b.aging_bucket is not null
  group by b.organization_id, b.aging_bucket
)
select
  o.id as organization_id,
  bk.bucket,
  bk.sort_order,
  bk.min_days,
  bk.max_days,
  bk.label,
  coalesce(t.installments, 0) as installments,
  coalesce(t.customers, 0) as customers,
  coalesce(t.balance_cents, 0)::bigint as balance_cents,
  coalesce(t.sale_balance_cents, 0)::bigint as sale_balance_cents,
  coalesce(t.rent_balance_cents, 0)::bigint as rent_balance_cents
from gestor.organizations o
cross join buckets bk
left join totals t
  on t.organization_id = o.id
 and t.aging_bucket = bk.bucket;

comment on view gestor.app_vehicle_dashboard_aging is
  'Inadimplência de veículos por faixa de atraso (1-15, 16-30, 31-60, 61-90, 90+) em valor e quantidade.';

-- ---------------------------------------------------------------------------
-- Vendas do mês: à vista, parceladas, ticket médio e taxa média.
-- ---------------------------------------------------------------------------
create or replace view gestor.app_vehicle_dashboard_sales_month
with (security_invoker = true)
as
with org_period as (
  select
    o.id as organization_id,
    o.timezone,
    date_trunc('month', timezone(o.timezone, now()))::date as month_start
  from gestor.organizations o
),
month_sales as (
  select
    ag.organization_id,
    vs.sale_mode,
    vs.sale_price_cents,
    vs.down_payment_cents,
    vs.financed_principal_cents,
    vs.contract_interest_basis_points
  from gestor.asset_agreements ag
  join gestor.vehicle_sales vs
    on vs.agreement_id = ag.id
   and vs.organization_id = ag.organization_id
  join org_period p on p.organization_id = ag.organization_id
  where ag.agreement_type = 'VEHICLE_SALE'
    and ag.status in ('ACTIVE', 'OVERDUE', 'SUSPENDED', 'COMPLETED')
    and coalesce(
      ag.starts_at,
      timezone(p.timezone, ag.activated_at)::date,
      timezone(p.timezone, ag.created_at)::date
    ) >= p.month_start
    and coalesce(
      ag.starts_at,
      timezone(p.timezone, ag.activated_at)::date,
      timezone(p.timezone, ag.created_at)::date
    ) < (p.month_start + interval '1 month')::date
),
totals as (
  select
    s.organization_id,
    count(*)::integer as sales_count,
    coalesce(sum(s.sale_price_cents), 0)::bigint as sales_total_cents,
    count(*) filter (where s.sale_mode = 'CASH')::integer as cash_sales_count,
    coalesce(sum(s.sale_price_cents) filter (where s.sale_mode = 'CASH'), 0)::bigint
      as cash_sales_total_cents,
    count(*) filter (where s.sale_mode = 'INSTALLMENT')::integer as installment_sales_count,
    coalesce(sum(s.sale_price_cents) filter (where s.sale_mode = 'INSTALLMENT'), 0)::bigint
      as installment_sales_total_cents,
    coalesce(sum(s.down_payment_cents) filter (where s.sale_mode = 'INSTALLMENT'), 0)::bigint
      as down_payment_cents,
    coalesce(sum(s.financed_principal_cents) filter (where s.sale_mode = 'INSTALLMENT'), 0)::bigint
      as financed_principal_cents,
    round(avg(s.contract_interest_basis_points) filter (where s.sale_mode = 'INSTALLMENT'), 2)
      as average_monthly_rate_basis_points,
    round(
      sum(s.contract_interest_basis_points::numeric * s.financed_principal_cents)
        filter (where s.sale_mode = 'INSTALLMENT')
      / nullif(sum(s.financed_principal_cents) filter (where s.sale_mode = 'INSTALLMENT'), 0),
      2
    ) as weighted_monthly_rate_basis_points
  from month_sales s
  group by s.organization_id
)
select
  p.organization_id,
  p.month_start,
  coalesce(t.sales_count, 0) as sales_count,
  coalesce(t.sales_total_cents, 0)::bigint as sales_total_cents,
  coalesce(t.cash_sales_count, 0) as cash_sales_count,
  coalesce(t.cash_sales_total_cents, 0)::bigint as cash_sales_total_cents,
  coalesce(t.installment_sales_count, 0) as installment_sales_count,
  coalesce(t.installment_sales_total_cents, 0)::bigint as installment_sales_total_cents,
  coalesce(t.down_payment_cents, 0)::bigint as down_payment_cents,
  coalesce(t.financed_principal_cents, 0)::bigint as financed_principal_cents,
  case
    when coalesce(t.sales_count, 0) = 0 then 0
    else round(t.sales_total_cents::numeric / t.sales_count)
  end::bigint as average_ticket_cents,
  t.average_monthly_rate_basis_points,
  t.weighted_monthly_rate_basis_points
from org_period p
left join totals t on t.organization_id = p.organization_id;

comment on view gestor.app_vehicle_dashboard_sales_month is
  'Vendas de veículos do mês corrente (fuso da organização): à vista, parceladas, ticket médio e taxa média ao mês.';

-- ---------------------------------------------------------------------------
-- Frota de locação: alugados, disponíveis, em manutenção e ocupação.
-- Frota = veículos não vendidos/inativos com uso RIDE_HAILING, status RENTED
-- ou com contrato de locação (fora rascunho/cancelado).
-- ---------------------------------------------------------------------------
create or replace view gestor.app_vehicle_dashboard_fleet
with (security_invoker = true)
as
with fleet as (
  select a.organization_id, a.id, a.status
  from gestor.business_assets a
  left join gestor.vehicles v
    on v.asset_id = a.id
   and v.organization_id = a.organization_id
  where a.asset_type = 'VEHICLE'
    and a.status not in ('SOLD', 'INACTIVE')
    and (
      v.usage_type = 'RIDE_HAILING'
      or a.status = 'RENTED'
      or exists (
        select 1
        from gestor.asset_agreements ag
        where ag.asset_id = a.id
          and ag.organization_id = a.organization_id
          and ag.agreement_type = 'VEHICLE_RENTAL'
          and ag.status not in ('DRAFT', 'CANCELLED')
      )
    )
),
fleet_totals as (
  select
    f.organization_id,
    count(*) filter (where f.status = 'RENTED')::integer as rented,
    count(*) filter (where f.status = 'AVAILABLE')::integer as available,
    count(*) filter (where f.status = 'RESERVED')::integer as reserved,
    count(*) filter (where f.status = 'MAINTENANCE')::integer as maintenance,
    count(*) filter (
      where f.status in ('RENTED', 'AVAILABLE', 'RESERVED', 'MAINTENANCE')
    )::integer as fleet_total
  from fleet f
  group by f.organization_id
),
rental_totals as (
  select
    ag.organization_id,
    count(*)::integer as active_rentals,
    count(*) filter (where vr.rental_frequency = 'WEEKLY')::integer as active_weekly_rentals,
    coalesce(sum(vr.rental_amount_cents) filter (where vr.rental_frequency = 'WEEKLY'), 0)::bigint
      as weekly_contracted_cents
  from gestor.asset_agreements ag
  join gestor.vehicle_rentals vr
    on vr.agreement_id = ag.id
   and vr.organization_id = ag.organization_id
  where ag.agreement_type = 'VEHICLE_RENTAL'
    and ag.status in ('ACTIVE', 'OVERDUE', 'SUSPENDED')
  group by ag.organization_id
)
select
  o.id as organization_id,
  coalesce(f.fleet_total, 0) as fleet_total,
  coalesce(f.rented, 0) as rented,
  coalesce(f.available, 0) as available,
  coalesce(f.reserved, 0) as reserved,
  coalesce(f.maintenance, 0) as maintenance,
  case
    when coalesce(f.fleet_total, 0) = 0 then 0
    else round(f.rented::numeric * 10000 / f.fleet_total)
  end::integer as occupancy_basis_points,
  coalesce(r.active_rentals, 0) as active_rentals,
  coalesce(r.active_weekly_rentals, 0) as active_weekly_rentals,
  coalesce(r.weekly_contracted_cents, 0)::bigint as weekly_contracted_cents
from gestor.organizations o
left join fleet_totals f on f.organization_id = o.id
left join rental_totals r on r.organization_id = o.id;

comment on view gestor.app_vehicle_dashboard_fleet is
  'Frota de locação: alugados, disponíveis, reservados, em manutenção e ocupação em pontos-base.';

-- ---------------------------------------------------------------------------
-- Aluguéis semanais em atraso (resumo por organização).
-- ---------------------------------------------------------------------------
create or replace view gestor.app_vehicle_dashboard_overdue_rentals
with (security_invoker = true)
as
with overdue as (
  select
    b.organization_id,
    count(distinct b.agreement_id)::integer as overdue_contracts,
    count(distinct b.counterparty_id)::integer as overdue_drivers,
    count(*)::integer as overdue_installments,
    coalesce(sum(b.balance_cents), 0)::bigint as overdue_balance_cents,
    max(b.days_late)::integer as max_days_late
  from gestor.app_vehicle_dashboard_installments b
  where b.schedule_type = 'VEHICLE_RENT'
    and b.frequency = 'WEEKLY'
    and b.days_late > 0
  group by b.organization_id
)
select
  o.id as organization_id,
  coalesce(v.overdue_contracts, 0) as overdue_contracts,
  coalesce(v.overdue_drivers, 0) as overdue_drivers,
  coalesce(v.overdue_installments, 0) as overdue_installments,
  coalesce(v.overdue_balance_cents, 0)::bigint as overdue_balance_cents,
  coalesce(v.max_days_late, 0) as max_days_late
from gestor.organizations o
left join overdue v on v.organization_id = o.id;

comment on view gestor.app_vehicle_dashboard_overdue_rentals is
  'Aluguéis semanais de veículos com parcela vencida: contratos, motoristas, parcelas e saldo.';

-- ---------------------------------------------------------------------------
-- Próximos 7 dias de vencimentos (hoje + 6 dias).
-- ---------------------------------------------------------------------------
create or replace view gestor.app_vehicle_dashboard_upcoming
with (security_invoker = true)
as
select
  b.id,
  b.organization_id,
  b.schedule_type,
  b.frequency,
  b.agreement_id,
  b.agreement_number,
  b.counterparty_id,
  b.customer_account_id,
  b.customer,
  b.asset,
  b.sequence,
  b.installment_count,
  b.due_date,
  b.days_until_due,
  b.status,
  b.balance_cents,
  b.principal_balance_cents,
  b.interest_balance_cents
from gestor.app_vehicle_dashboard_installments b
where b.due_date >= b.reference_date
  and b.due_date <= b.reference_date + 6;

comment on view gestor.app_vehicle_dashboard_upcoming is
  'Parcelas de veículos que vencem de hoje até os próximos 6 dias (7 dias corridos).';

-- ---------------------------------------------------------------------------
-- Maiores atrasos por cliente, com valor atualizado (multa e mora).
-- ---------------------------------------------------------------------------
create or replace view gestor.app_vehicle_dashboard_overdue_customers
with (security_invoker = true)
as
select
  b.organization_id,
  b.counterparty_id,
  (array_agg(b.customer_account_id) filter (where b.customer_account_id is not null))[1]
    as customer_account_id,
  max(b.customer) as customer,
  string_agg(distinct b.agreement_number, ', ') as agreement_numbers,
  count(*)::integer as overdue_installments,
  coalesce(sum(b.balance_cents), 0)::bigint as overdue_balance_cents,
  coalesce(sum(coalesce(calc.updated_amount_cents, b.balance_cents)), 0)::bigint
    as updated_amount_cents,
  coalesce(sum(b.balance_cents) filter (where b.schedule_type = 'VEHICLE_SALE'), 0)::bigint
    as sale_overdue_balance_cents,
  coalesce(sum(b.balance_cents) filter (where b.schedule_type = 'VEHICLE_RENT'), 0)::bigint
    as rent_overdue_balance_cents,
  max(b.days_late)::integer as max_days_late,
  gestor_private.vehicle_dashboard_aging_bucket(max(b.days_late)) as aging_bucket,
  min(b.due_date) as oldest_due_date
from gestor.app_vehicle_dashboard_installments b
left join lateral gestor_private.calculate_receivable_amount(b.id, b.reference_date) calc on true
where b.days_late > 0
group by b.organization_id, b.counterparty_id;

comment on view gestor.app_vehicle_dashboard_overdue_customers is
  'Clientes de veículos em atraso: parcelas, saldo, valor atualizado, maior atraso e faixa.';

-- Leitura apenas para usuários autenticados (RLS das tabelas de origem decide
-- as linhas) e para o service_role.
do $$
declare
  view_name text;
begin
  foreach view_name in array array[
    'app_vehicle_dashboard_installments',
    'app_vehicle_dashboard_portfolio',
    'app_vehicle_dashboard_aging',
    'app_vehicle_dashboard_sales_month',
    'app_vehicle_dashboard_fleet',
    'app_vehicle_dashboard_overdue_rentals',
    'app_vehicle_dashboard_upcoming',
    'app_vehicle_dashboard_overdue_customers'
  ]
  loop
    execute format('revoke all on gestor.%I from public, anon', view_name);
    execute format('grant select on gestor.%I to authenticated, service_role', view_name);
  end loop;
end;
$$;

commit;

reset search_path;
