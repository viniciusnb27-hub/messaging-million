-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/001_schema.test.sql
begin;
select plan(27);

select has_table('gestor', 'people', 'people exists');
select has_table('gestor', 'products', 'products exists');
select has_table('gestor', 'contracts', 'contracts exists');
select has_table('gestor', 'subscriptions', 'subscriptions exists');
select has_table('gestor', 'invoices', 'invoices exists');
select has_table('gestor', 'charges', 'charges exists');
select has_table('gestor', 'charge_split_allocations', 'split allocations exist');
select has_table('gestor', 'commission_entries', 'commission entries exist');
select has_table('gestor', 'integration_inbox', 'inbox exists');
select has_table('gestor', 'integration_outbox', 'outbox exists');
select has_function('gestor_private', 'claim_inbox_events', 'claim inbox function exists');
select has_function('gestor_private', 'next_number', 'number generator exists');

-- Assets/receivables vertical additions. These assertions run after migrations.
select has_table('gestor', 'counterparties', 'counterparties exists');
select has_table('gestor', 'business_assets', 'business assets exist');
select has_table('gestor', 'vehicles', 'vehicles exist');
select has_table('gestor', 'properties', 'properties exist');
select has_table('gestor', 'asset_agreements', 'asset agreements exist');
select has_table('gestor', 'vehicle_sales', 'vehicle sales exist');
select has_table('gestor', 'property_leases', 'property leases exist');
select has_table('gestor', 'vehicle_rentals', 'vehicle rentals exist');
select has_table('gestor', 'receivable_plans', 'receivable plans exist');
select has_table('gestor', 'receivable_installments', 'receivable installments exist');
select has_table('gestor', 'public_payment_challenges', 'public payment challenges exist');
select has_table('gestor', 'public_payment_sessions', 'public payment sessions exist');
select has_view('gestor', 'app_counterparty_directory', 'counterparty directory exists');
select has_view('gestor', 'app_assets_dashboard_summary', 'asset dashboard exists');
select has_function('gestor_private', 'calculate_receivable_amount', 'updated amount function exists');
select * from finish();
rollback;
