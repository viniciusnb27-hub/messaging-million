-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/016_vehicle_dashboard_views.test.sql
-- Frente 16: views do painel de veículos (202610170016_vehicle_dashboard_views.sql).
-- Fixtures criados como postgres (sem JWT, então os guards de módulo não
-- interferem); depois as mesmas views são lidas como usuário autenticado da
-- organização A para provar o filtro por organização e por módulo.
begin;
select plan(54);

-- ---------------------------------------------------------------------------
-- Estrutura
-- ---------------------------------------------------------------------------
select has_view('gestor', 'app_vehicle_dashboard_installments', 'base installments view exists');
select has_view('gestor', 'app_vehicle_dashboard_portfolio', 'portfolio view exists');
select has_view('gestor', 'app_vehicle_dashboard_aging', 'aging view exists');
select has_view('gestor', 'app_vehicle_dashboard_sales_month', 'sales of the month view exists');
select has_view('gestor', 'app_vehicle_dashboard_fleet', 'fleet view exists');
select has_view('gestor', 'app_vehicle_dashboard_overdue_rentals', 'overdue weekly rentals view exists');
select has_view('gestor', 'app_vehicle_dashboard_upcoming', 'upcoming due view exists');
select has_view('gestor', 'app_vehicle_dashboard_overdue_customers', 'overdue customers view exists');

select is(
  (
    select count(*)::integer
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'gestor'
      and c.relkind = 'v'
      and c.relname like 'app\_vehicle\_dashboard\_%'
      and 'security_invoker=true' = any(coalesce(c.reloptions, '{}'::text[]))
  ),
  8,
  'all vehicle dashboard views use security_invoker'
);

select ok(
  not has_table_privilege('anon', 'gestor.app_vehicle_dashboard_portfolio', 'select')
  and not has_table_privilege('anon', 'gestor.app_vehicle_dashboard_overdue_customers', 'select'),
  'anon cannot read the vehicle dashboard views'
);
select ok(
  has_table_privilege('authenticated', 'gestor.app_vehicle_dashboard_portfolio', 'select'),
  'authenticated can read the vehicle dashboard views'
);

select has_function(
  'gestor_private',
  'vehicle_dashboard_aging_bucket',
  array['integer'],
  'aging bucket helper exists'
);
select is(gestor_private.vehicle_dashboard_aging_bucket(-3), null::text, 'not yet due has no bucket');
select is(gestor_private.vehicle_dashboard_aging_bucket(0), null::text, 'due today has no bucket');
select is(gestor_private.vehicle_dashboard_aging_bucket(1), '1-15', '1 day late is 1-15');
select is(gestor_private.vehicle_dashboard_aging_bucket(15), '1-15', '15 days late is 1-15');
select is(gestor_private.vehicle_dashboard_aging_bucket(16), '16-30', '16 days late is 16-30');
select is(gestor_private.vehicle_dashboard_aging_bucket(30), '16-30', '30 days late is 16-30');
select is(gestor_private.vehicle_dashboard_aging_bucket(31), '31-60', '31 days late is 31-60');
select is(gestor_private.vehicle_dashboard_aging_bucket(60), '31-60', '60 days late is 31-60');
select is(gestor_private.vehicle_dashboard_aging_bucket(61), '61-90', '61 days late is 61-90');
select is(gestor_private.vehicle_dashboard_aging_bucket(90), '61-90', '90 days late is 61-90');
select is(gestor_private.vehicle_dashboard_aging_bucket(91), '90+', '91 days late is 90+');

-- ---------------------------------------------------------------------------
-- Fixtures
-- ---------------------------------------------------------------------------
create temp table vd_ctx on commit drop as
select timezone('America/Sao_Paulo', now())::date as today;

insert into gestor.organizations (id, legal_name, trade_name, slug, timezone) values
  ('16000000-0000-4000-8000-0000000000a1', 'Revenda A Ltda', 'Revenda A', 'pgtap-vehicle-dash-a', 'America/Sao_Paulo'),
  ('16000000-0000-4000-8000-0000000000b1', 'Revenda B Ltda', 'Revenda B', 'pgtap-vehicle-dash-b', 'America/Sao_Paulo');

insert into gestor.platform_tenants (id, organization_id, slug) values
  ('16000000-0000-4000-8000-0000000000a2', '16000000-0000-4000-8000-0000000000a1', 'pgtap-vehicle-dash-a'),
  ('16000000-0000-4000-8000-0000000000b2', '16000000-0000-4000-8000-0000000000b1', 'pgtap-vehicle-dash-b');

insert into gestor.tenant_module_entitlements (tenant_id, organization_id, module_code, source)
select t.id, t.organization_id, m.code, 'OVERRIDE'
from gestor.platform_tenants t
cross join (values ('vehicle_sales'), ('vehicle_rentals')) as m(code)
where t.organization_id in (
  '16000000-0000-4000-8000-0000000000a1',
  '16000000-0000-4000-8000-0000000000b1'
);

insert into gestor.counterparties (
  id, organization_id, party_type, display_name, identifier_type, identifier_hash, identifier_last4
) values
  ('16000000-0000-4000-8000-000000000c01', '16000000-0000-4000-8000-0000000000a1', 'LEGAL_ENTITY', 'Comprador Parcelado', 'CNPJ', 'pgtap-vd-c01', '0001'),
  ('16000000-0000-4000-8000-000000000c02', '16000000-0000-4000-8000-0000000000a1', 'LEGAL_ENTITY', 'Motorista Semanal', 'CNPJ', 'pgtap-vd-c02', '0002'),
  ('16000000-0000-4000-8000-000000000c03', '16000000-0000-4000-8000-0000000000a1', 'LEGAL_ENTITY', 'Comprador à Vista', 'CNPJ', 'pgtap-vd-c03', '0003'),
  ('16000000-0000-4000-8000-000000000c11', '16000000-0000-4000-8000-0000000000b1', 'LEGAL_ENTITY', 'Motorista Outra Revenda', 'CNPJ', 'pgtap-vd-c11', '0011');

insert into gestor.business_assets (id, organization_id, code, asset_type, name, status) values
  ('16000000-0000-4000-8000-000000000101', '16000000-0000-4000-8000-0000000000a1', 'VD-1', 'VEHICLE', 'Onix vendido parcelado', 'SOLD'),
  ('16000000-0000-4000-8000-000000000102', '16000000-0000-4000-8000-0000000000a1', 'VD-2', 'VEHICLE', 'Kwid alugado', 'RENTED'),
  ('16000000-0000-4000-8000-000000000103', '16000000-0000-4000-8000-0000000000a1', 'VD-3', 'VEHICLE', 'Mobi disponível', 'AVAILABLE'),
  ('16000000-0000-4000-8000-000000000104', '16000000-0000-4000-8000-0000000000a1', 'VD-4', 'VEHICLE', 'HB20 na oficina', 'MAINTENANCE'),
  ('16000000-0000-4000-8000-000000000105', '16000000-0000-4000-8000-0000000000a1', 'VD-5', 'VEHICLE', 'Estoque à venda', 'AVAILABLE'),
  ('16000000-0000-4000-8000-000000000106', '16000000-0000-4000-8000-0000000000a1', 'VD-6', 'VEHICLE', 'Gol vendido à vista', 'SOLD'),
  ('16000000-0000-4000-8000-000000000111', '16000000-0000-4000-8000-0000000000b1', 'VD-11', 'VEHICLE', 'Carro da outra revenda', 'RENTED');

insert into gestor.vehicles (
  asset_id, organization_id, make, model, manufacture_year, model_year, usage_type
) values
  ('16000000-0000-4000-8000-000000000101', '16000000-0000-4000-8000-0000000000a1', 'Chevrolet', 'Onix', 2022, 2022, 'PRIVATE'),
  ('16000000-0000-4000-8000-000000000102', '16000000-0000-4000-8000-0000000000a1', 'Renault', 'Kwid', 2023, 2023, 'RIDE_HAILING'),
  ('16000000-0000-4000-8000-000000000103', '16000000-0000-4000-8000-0000000000a1', 'Fiat', 'Mobi', 2023, 2023, 'RIDE_HAILING'),
  ('16000000-0000-4000-8000-000000000104', '16000000-0000-4000-8000-0000000000a1', 'Hyundai', 'HB20', 2022, 2022, 'RIDE_HAILING'),
  ('16000000-0000-4000-8000-000000000105', '16000000-0000-4000-8000-0000000000a1', 'Toyota', 'Corolla', 2021, 2021, 'STOCK'),
  ('16000000-0000-4000-8000-000000000106', '16000000-0000-4000-8000-0000000000a1', 'VW', 'Gol', 2020, 2020, 'PRIVATE'),
  ('16000000-0000-4000-8000-000000000111', '16000000-0000-4000-8000-0000000000b1', 'Fiat', 'Argo', 2023, 2023, 'RIDE_HAILING');

insert into gestor.asset_agreements (
  id, organization_id, number, agreement_type, asset_id, counterparty_id, status, starts_at
)
select v.id, v.organization_id, v.number, v.agreement_type, v.asset_id, v.counterparty_id, v.status, c.today
from vd_ctx c
cross join (values
  ('16000000-0000-4000-8000-000000000201'::uuid, '16000000-0000-4000-8000-0000000000a1'::uuid, 'VD-VDA-1', 'VEHICLE_SALE', '16000000-0000-4000-8000-000000000101'::uuid, '16000000-0000-4000-8000-000000000c01'::uuid, 'ACTIVE'),
  ('16000000-0000-4000-8000-000000000202'::uuid, '16000000-0000-4000-8000-0000000000a1'::uuid, 'VD-LOC-1', 'VEHICLE_RENTAL', '16000000-0000-4000-8000-000000000102'::uuid, '16000000-0000-4000-8000-000000000c02'::uuid, 'ACTIVE'),
  ('16000000-0000-4000-8000-000000000203'::uuid, '16000000-0000-4000-8000-0000000000a1'::uuid, 'VD-VDA-2', 'VEHICLE_SALE', '16000000-0000-4000-8000-000000000106'::uuid, '16000000-0000-4000-8000-000000000c03'::uuid, 'COMPLETED'),
  ('16000000-0000-4000-8000-000000000211'::uuid, '16000000-0000-4000-8000-0000000000b1'::uuid, 'VD-LOC-11', 'VEHICLE_RENTAL', '16000000-0000-4000-8000-000000000111'::uuid, '16000000-0000-4000-8000-000000000c11'::uuid, 'ACTIVE')
) as v(id, organization_id, number, agreement_type, asset_id, counterparty_id, status);

insert into gestor.vehicle_sales (
  agreement_id, organization_id, sale_mode, sale_price_cents, down_payment_cents,
  financed_principal_cents, installment_count, contract_interest_basis_points
) values
  ('16000000-0000-4000-8000-000000000201', '16000000-0000-4000-8000-0000000000a1', 'INSTALLMENT', 5000000, 1000000, 4000000, 4, 199),
  ('16000000-0000-4000-8000-000000000203', '16000000-0000-4000-8000-0000000000a1', 'CASH', 3000000, 0, 0, 1, 0);

insert into gestor.vehicle_rentals (
  agreement_id, organization_id, driver_counterparty_id, rental_frequency, rental_amount_cents
) values
  ('16000000-0000-4000-8000-000000000202', '16000000-0000-4000-8000-0000000000a1', '16000000-0000-4000-8000-000000000c02', 'WEEKLY', 60000),
  ('16000000-0000-4000-8000-000000000211', '16000000-0000-4000-8000-0000000000b1', '16000000-0000-4000-8000-000000000c11', 'WEEKLY', 70000);

insert into gestor.receivable_plans (
  id, organization_id, agreement_id, counterparty_id, schedule_type, frequency,
  principal_cents, installment_count, first_due_date
)
select v.id, v.organization_id, v.agreement_id, v.counterparty_id, v.schedule_type, v.frequency,
  v.principal_cents, v.installment_count, c.today - 200
from vd_ctx c
cross join (values
  ('16000000-0000-4000-8000-000000000301'::uuid, '16000000-0000-4000-8000-0000000000a1'::uuid, '16000000-0000-4000-8000-000000000201'::uuid, '16000000-0000-4000-8000-000000000c01'::uuid, 'VEHICLE_SALE', 'MONTHLY', 4000000::bigint, 5),
  ('16000000-0000-4000-8000-000000000302'::uuid, '16000000-0000-4000-8000-0000000000a1'::uuid, '16000000-0000-4000-8000-000000000202'::uuid, '16000000-0000-4000-8000-000000000c02'::uuid, 'VEHICLE_RENT', 'WEEKLY', 60000::bigint, null::integer),
  ('16000000-0000-4000-8000-000000000311'::uuid, '16000000-0000-4000-8000-0000000000b1'::uuid, '16000000-0000-4000-8000-000000000211'::uuid, '16000000-0000-4000-8000-000000000c11'::uuid, 'VEHICLE_RENT', 'WEEKLY', 70000::bigint, null::integer)
) as v(id, organization_id, agreement_id, counterparty_id, schedule_type, frequency, principal_cents, installment_count);

-- Venda parcelada (plano 301) e locação semanal (plano 302) da organização A;
-- uma parcela vencida da organização B (plano 311).
insert into gestor.receivable_installments (
  id, organization_id, receivable_plan_id, sequence, due_date,
  original_amount_cents, interest_cents, paid_amount_cents, status
)
select v.id, v.organization_id, v.plan_id, v.sequence, c.today + v.due_offset,
  v.original_amount_cents, v.interest_cents, v.paid_amount_cents, v.status
from vd_ctx c
cross join (values
  ('16000000-0000-4000-8000-000000000401'::uuid, '16000000-0000-4000-8000-0000000000a1'::uuid, '16000000-0000-4000-8000-000000000301'::uuid, 1, -200, 1100000::bigint, 100000::bigint, 1100000::bigint, 'PAID'),
  ('16000000-0000-4000-8000-000000000402'::uuid, '16000000-0000-4000-8000-0000000000a1'::uuid, '16000000-0000-4000-8000-000000000301'::uuid, 2, -120, 1100000::bigint, 100000::bigint, 0::bigint, 'OVERDUE'),
  ('16000000-0000-4000-8000-000000000403'::uuid, '16000000-0000-4000-8000-0000000000a1'::uuid, '16000000-0000-4000-8000-000000000301'::uuid, 3, -45, 1100000::bigint, 100000::bigint, 0::bigint, 'OVERDUE'),
  ('16000000-0000-4000-8000-000000000404'::uuid, '16000000-0000-4000-8000-0000000000a1'::uuid, '16000000-0000-4000-8000-000000000301'::uuid, 4, 3, 1100000::bigint, 100000::bigint, 150000::bigint, 'PARTIALLY_PAID'),
  ('16000000-0000-4000-8000-000000000405'::uuid, '16000000-0000-4000-8000-0000000000a1'::uuid, '16000000-0000-4000-8000-000000000301'::uuid, 5, 30, 1100000::bigint, 80000::bigint, 0::bigint, 'OPEN'),
  ('16000000-0000-4000-8000-000000000411'::uuid, '16000000-0000-4000-8000-0000000000a1'::uuid, '16000000-0000-4000-8000-000000000302'::uuid, 1, -75, 60000::bigint, 0::bigint, 20000::bigint, 'PARTIALLY_PAID'),
  ('16000000-0000-4000-8000-000000000412'::uuid, '16000000-0000-4000-8000-0000000000a1'::uuid, '16000000-0000-4000-8000-000000000302'::uuid, 2, -20, 60000::bigint, 0::bigint, 0::bigint, 'OVERDUE'),
  ('16000000-0000-4000-8000-000000000413'::uuid, '16000000-0000-4000-8000-0000000000a1'::uuid, '16000000-0000-4000-8000-000000000302'::uuid, 3, -5, 60000::bigint, 0::bigint, 0::bigint, 'OPEN'),
  ('16000000-0000-4000-8000-000000000414'::uuid, '16000000-0000-4000-8000-0000000000a1'::uuid, '16000000-0000-4000-8000-000000000302'::uuid, 4, 0, 60000::bigint, 0::bigint, 0::bigint, 'OPEN'),
  ('16000000-0000-4000-8000-000000000415'::uuid, '16000000-0000-4000-8000-0000000000a1'::uuid, '16000000-0000-4000-8000-000000000302'::uuid, 5, 7, 60000::bigint, 0::bigint, 0::bigint, 'OPEN'),
  ('16000000-0000-4000-8000-000000000421'::uuid, '16000000-0000-4000-8000-0000000000b1'::uuid, '16000000-0000-4000-8000-000000000311'::uuid, 1, -10, 999000::bigint, 0::bigint, 0::bigint, 'OVERDUE')
) as v(id, organization_id, plan_id, sequence, due_offset, original_amount_cents, interest_cents, paid_amount_cents, status);

-- Pagamento parcial da parcela 404: um neste mês e um 40 dias atrás (sempre
-- mês anterior). Organização B recebe um pagamento que não pode vazar para A.
insert into gestor.invoices (
  id, organization_id, counterparty_id, number, status, issue_date, due_date,
  subtotal_cents, total_cents, paid_cents
)
select v.id, v.organization_id, v.counterparty_id, v.number, 'PARTIALLY_PAID', c.today, c.today + 3,
  v.total_cents, v.total_cents, v.paid_cents
from vd_ctx c
cross join (values
  ('16000000-0000-4000-8000-000000000501'::uuid, '16000000-0000-4000-8000-0000000000a1'::uuid, '16000000-0000-4000-8000-000000000c01'::uuid, 'VD-FAT-1', 1100000::bigint, 150000::bigint),
  ('16000000-0000-4000-8000-000000000511'::uuid, '16000000-0000-4000-8000-0000000000b1'::uuid, '16000000-0000-4000-8000-000000000c11'::uuid, 'VD-FAT-11', 999000::bigint, 1000::bigint)
) as v(id, organization_id, counterparty_id, number, total_cents, paid_cents);

update gestor.receivable_installments
set invoice_id = '16000000-0000-4000-8000-000000000501'
where id = '16000000-0000-4000-8000-000000000404';
update gestor.receivable_installments
set invoice_id = '16000000-0000-4000-8000-000000000511'
where id = '16000000-0000-4000-8000-000000000421';

insert into gestor.charges (
  id, organization_id, invoice_id, provider, idempotency_key, method, status, amount_cents, due_date
)
select v.id, v.organization_id, v.invoice_id, 'MANUAL', v.idempotency_key, 'PIX', 'PENDING', v.amount_cents, c.today + 3
from vd_ctx c
cross join (values
  ('16000000-0000-4000-8000-000000000601'::uuid, '16000000-0000-4000-8000-0000000000a1'::uuid, '16000000-0000-4000-8000-000000000501'::uuid, 'pgtap-vd-charge-1', 1100000::bigint),
  ('16000000-0000-4000-8000-000000000611'::uuid, '16000000-0000-4000-8000-0000000000b1'::uuid, '16000000-0000-4000-8000-000000000511'::uuid, 'pgtap-vd-charge-11', 999000::bigint)
) as v(id, organization_id, invoice_id, idempotency_key, amount_cents);

insert into gestor.payment_transactions (
  organization_id, charge_id, provider_event_id, transaction_type, amount_cents, occurred_at
) values
  ('16000000-0000-4000-8000-0000000000a1', '16000000-0000-4000-8000-000000000601', 'pgtap-vd-pay-1', 'PAYMENT', 100000, now()),
  ('16000000-0000-4000-8000-0000000000a1', '16000000-0000-4000-8000-000000000601', 'pgtap-vd-pay-2', 'PAYMENT', 50000, now() - interval '40 days'),
  ('16000000-0000-4000-8000-0000000000b1', '16000000-0000-4000-8000-000000000611', 'pgtap-vd-pay-11', 'PAYMENT', 1000, now());

-- Usuário da organização A com leitura de recebíveis, contratos, clientes,
-- ativos e financeiro.
insert into auth.users (id, email, raw_user_meta_data)
values ('16000000-0000-4000-8000-000000000901', 'pgtap-vehicle-dash@example.test', '{}'::jsonb);

insert into gestor.profiles (id, full_name, status)
values ('16000000-0000-4000-8000-000000000901', 'Gestor Revenda A', 'ACTIVE')
on conflict (id) do nothing;

insert into gestor.organization_memberships (id, organization_id, profile_id, status)
values ('16000000-0000-4000-8000-000000000902', '16000000-0000-4000-8000-0000000000a1', '16000000-0000-4000-8000-000000000901', 'ACTIVE');

insert into gestor.roles (id, organization_id, code, name)
values ('16000000-0000-4000-8000-000000000903', '16000000-0000-4000-8000-0000000000a1', 'PGTAP_VEHICLE_DASH', 'Gestor do painel');

insert into gestor.role_permissions (role_id, permission_id)
select '16000000-0000-4000-8000-000000000903', p.id
from gestor.permissions p
where p.code in (
  'receivables.read', 'contracts.read', 'vehicle_sales.read', 'leases.read',
  'customers.read', 'assets.read', 'finance.read'
);

insert into gestor.membership_roles (membership_id, role_id)
values ('16000000-0000-4000-8000-000000000902', '16000000-0000-4000-8000-000000000903');

-- ---------------------------------------------------------------------------
-- Valores (como postgres, organização A)
-- ---------------------------------------------------------------------------
select results_eq(
  $$
    select sale_to_mature_installments, sale_to_mature_balance_cents,
      sale_to_mature_principal_cents, sale_to_mature_interest_cents, sale_open_contracts
    from gestor.app_vehicle_dashboard_portfolio
    where organization_id = '16000000-0000-4000-8000-0000000000a1'
  $$,
  $$ values (2, 2050000::bigint, 1970000::bigint, 80000::bigint, 1) $$,
  'portfolio splits sale balance to mature into principal and interest (partial payment pays interest first)'
);

select results_eq(
  $$
    select rent_to_mature_balance_cents, overdue_installments, overdue_balance_cents,
      open_balance_cents, received_month_cents, received_month_payments
    from gestor.app_vehicle_dashboard_portfolio
    where organization_id = '16000000-0000-4000-8000-0000000000a1'
  $$,
  $$ values (120000::bigint, 5, 2360000::bigint, 4530000::bigint, 100000::bigint, 1) $$,
  'portfolio has rental to mature, overdue, open balance and only this month payments'
);

select is(
  (
    select received_month_cents
    from gestor.app_vehicle_dashboard_portfolio
    where organization_id = '16000000-0000-4000-8000-0000000000b1'
  ),
  1000::bigint,
  'received this month is computed per organization'
);

select is(
  (
    select count(*)::integer
    from gestor.app_vehicle_dashboard_installments
    where organization_id = '16000000-0000-4000-8000-0000000000a1'
  ),
  9,
  'base view excludes paid installments'
);

select results_eq(
  $$
    select bucket, installments, balance_cents, sale_balance_cents, rent_balance_cents, customers
    from gestor.app_vehicle_dashboard_aging
    where organization_id = '16000000-0000-4000-8000-0000000000a1'
    order by sort_order
  $$,
  $$
    values
      ('1-15'::text, 1, 60000::bigint, 0::bigint, 60000::bigint, 1),
      ('16-30'::text, 1, 60000::bigint, 0::bigint, 60000::bigint, 1),
      ('31-60'::text, 1, 1100000::bigint, 1100000::bigint, 0::bigint, 1),
      ('61-90'::text, 1, 40000::bigint, 0::bigint, 40000::bigint, 1),
      ('90+'::text, 1, 1100000::bigint, 1100000::bigint, 0::bigint, 1)
  $$,
  'aging buckets count overdue installments by days late, including OPEN past due'
);

select is(
  (
    select count(*)::integer
    from gestor.app_vehicle_dashboard_aging
    where organization_id = '16000000-0000-4000-8000-0000000000b1'
  ),
  5,
  'aging always returns five buckets per organization'
);

select results_eq(
  $$
    select sales_count, sales_total_cents, cash_sales_count, cash_sales_total_cents,
      installment_sales_count, installment_sales_total_cents, down_payment_cents,
      financed_principal_cents, average_ticket_cents
    from gestor.app_vehicle_dashboard_sales_month
    where organization_id = '16000000-0000-4000-8000-0000000000a1'
  $$,
  $$ values (2, 8000000::bigint, 1, 3000000::bigint, 1, 5000000::bigint, 1000000::bigint, 4000000::bigint, 4000000::bigint) $$,
  'sales of the month split cash and installment sales with average ticket'
);

select results_eq(
  $$
    select average_monthly_rate_basis_points, weighted_monthly_rate_basis_points
    from gestor.app_vehicle_dashboard_sales_month
    where organization_id = '16000000-0000-4000-8000-0000000000a1'
  $$,
  $$ values (199.00::numeric, 199.00::numeric) $$,
  'average rate only considers installment sales'
);

select is(
  (
    select sales_count
    from gestor.app_vehicle_dashboard_sales_month
    where organization_id = '16000000-0000-4000-8000-0000000000b1'
  ),
  0,
  'organization without sales this month has zero sales'
);

select results_eq(
  $$
    select fleet_total, rented, available, reserved, maintenance, occupancy_basis_points,
      active_rentals, active_weekly_rentals, weekly_contracted_cents
    from gestor.app_vehicle_dashboard_fleet
    where organization_id = '16000000-0000-4000-8000-0000000000a1'
  $$,
  $$ values (3, 1, 1, 0, 1, 3333, 1, 1, 60000::bigint) $$,
  'fleet ignores sold and stock vehicles and computes occupancy'
);

select results_eq(
  $$
    select overdue_contracts, overdue_drivers, overdue_installments, overdue_balance_cents, max_days_late
    from gestor.app_vehicle_dashboard_overdue_rentals
    where organization_id = '16000000-0000-4000-8000-0000000000a1'
  $$,
  $$ values (1, 1, 3, 160000::bigint, 75) $$,
  'weekly rentals overdue summary'
);

select results_eq(
  $$
    select id, days_until_due, balance_cents
    from gestor.app_vehicle_dashboard_upcoming
    where organization_id = '16000000-0000-4000-8000-0000000000a1'
    order by due_date
  $$,
  $$
    values
      ('16000000-0000-4000-8000-000000000414'::uuid, 0, 60000::bigint),
      ('16000000-0000-4000-8000-000000000404'::uuid, 3, 950000::bigint)
  $$,
  'upcoming lists today through the next six days only'
);

select results_eq(
  $$
    select counterparty_id, overdue_installments, overdue_balance_cents, max_days_late, aging_bucket,
      sale_overdue_balance_cents, rent_overdue_balance_cents
    from gestor.app_vehicle_dashboard_overdue_customers
    where organization_id = '16000000-0000-4000-8000-0000000000a1'
    order by max_days_late desc
  $$,
  $$
    values
      ('16000000-0000-4000-8000-000000000c01'::uuid, 2, 2200000::bigint, 120, '90+'::text, 2200000::bigint, 0::bigint),
      ('16000000-0000-4000-8000-000000000c02'::uuid, 3, 160000::bigint, 75, '61-90'::text, 0::bigint, 160000::bigint)
  $$,
  'overdue customers are ranked by the longest delay'
);

select ok(
  (
    select bool_and(updated_amount_cents >= overdue_balance_cents)
    from gestor.app_vehicle_dashboard_overdue_customers
    where organization_id = '16000000-0000-4000-8000-0000000000a1'
  ),
  'updated amount never falls below the overdue balance'
);

select is(
  (
    select customer
    from gestor.app_vehicle_dashboard_overdue_customers
    where counterparty_id = '16000000-0000-4000-8000-000000000c01'
  ),
  'Comprador Parcelado',
  'overdue customer exposes the display name for the link'
);

-- ---------------------------------------------------------------------------
-- Como usuário autenticado da organização A
-- ---------------------------------------------------------------------------
select set_config(
  'request.jwt.claims',
  '{"sub":"16000000-0000-4000-8000-000000000901","role":"authenticated"}',
  true
);
set local role authenticated;

select is(
  (select count(*)::integer from gestor.app_vehicle_dashboard_portfolio),
  1,
  'member sees only the portfolio row of their organization'
);
select is(
  (select organization_id from gestor.app_vehicle_dashboard_portfolio),
  '16000000-0000-4000-8000-0000000000a1'::uuid,
  'portfolio row belongs to organization A'
);
select results_eq(
  $$
    select sale_to_mature_principal_cents, sale_to_mature_interest_cents, overdue_balance_cents,
      open_balance_cents, received_month_cents
    from gestor.app_vehicle_dashboard_portfolio
  $$,
  $$ values (1970000::bigint, 80000::bigint, 2360000::bigint, 4530000::bigint, 100000::bigint) $$,
  'member sees the same portfolio totals through RLS'
);
select is(
  (select count(*)::integer from gestor.app_vehicle_dashboard_installments),
  9,
  'member sees only organization A installments'
);
select is(
  (
    select count(*)::integer
    from gestor.app_vehicle_dashboard_installments
    where organization_id = '16000000-0000-4000-8000-0000000000b1'
  ),
  0,
  'member cannot see organization B installments'
);
select is(
  (select count(*)::integer from gestor.app_vehicle_dashboard_aging),
  5,
  'member sees five aging rows of organization A'
);
select is(
  (select coalesce(sum(balance_cents), 0)::bigint from gestor.app_vehicle_dashboard_aging),
  2360000::bigint,
  'aging total for the member matches the overdue balance'
);
select is(
  (select count(*)::integer from gestor.app_vehicle_dashboard_overdue_customers),
  2,
  'member sees only organization A overdue customers'
);
select is(
  (select count(*)::integer from gestor.app_vehicle_dashboard_upcoming),
  2,
  'member sees only organization A upcoming installments'
);
select is(
  (select occupancy_basis_points from gestor.app_vehicle_dashboard_fleet),
  3333,
  'member sees organization A fleet occupancy'
);
select is(
  (select sales_count from gestor.app_vehicle_dashboard_sales_month),
  2,
  'member sees organization A sales of the month'
);
select is(
  (select overdue_installments from gestor.app_vehicle_dashboard_overdue_rentals),
  3,
  'member sees organization A overdue weekly rentals'
);

-- Sem o módulo de locação, as parcelas de aluguel somem do painel (escopo de
-- módulo das políticas restritivas).
reset role;
update gestor.tenant_module_entitlements
set enabled = false
where organization_id = '16000000-0000-4000-8000-0000000000a1'
  and module_code = 'vehicle_rentals';
set local role authenticated;

select results_eq(
  $$ select overdue_balance_cents, rent_to_mature_balance_cents from gestor.app_vehicle_dashboard_portfolio $$,
  $$ values (2200000::bigint, 0::bigint) $$,
  'disabling vehicle_rentals removes rental receivables from the member view'
);
select is(
  (select overdue_installments from gestor.app_vehicle_dashboard_overdue_rentals),
  0,
  'disabling vehicle_rentals clears overdue weekly rentals'
);

-- Sem vínculo com a organização, nada aparece.
reset role;
select set_config(
  'request.jwt.claims',
  '{"sub":"16000000-0000-4000-8000-000000000999","role":"authenticated"}',
  true
);
set local role authenticated;

select is(
  (select count(*)::integer from gestor.app_vehicle_dashboard_portfolio),
  0,
  'non-member sees no portfolio rows'
);
select is(
  (select count(*)::integer from gestor.app_vehicle_dashboard_installments),
  0,
  'non-member sees no installments'
);

reset role;

select * from finish();
rollback;
