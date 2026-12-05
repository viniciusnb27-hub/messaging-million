begin;
select plan(27);

select has_table('public', 'people', 'people exists');
select has_table('public', 'products', 'products exists');
select has_table('public', 'contracts', 'contracts exists');
select has_table('public', 'subscriptions', 'subscriptions exists');
select has_table('public', 'invoices', 'invoices exists');
select has_table('public', 'charges', 'charges exists');
select has_table('public', 'charge_split_allocations', 'split allocations exist');
select has_table('public', 'commission_entries', 'commission entries exist');
select has_table('public', 'integration_inbox', 'inbox exists');
select has_table('public', 'integration_outbox', 'outbox exists');
select has_function('app', 'claim_inbox_events', 'claim inbox function exists');
select has_function('app', 'next_number', 'number generator exists');

-- Assets/receivables vertical additions. These assertions run after migrations.
select has_table('public', 'counterparties', 'counterparties exists');
select has_table('public', 'business_assets', 'business assets exist');
select has_table('public', 'vehicles', 'vehicles exist');
select has_table('public', 'properties', 'properties exist');
select has_table('public', 'asset_agreements', 'asset agreements exist');
select has_table('public', 'vehicle_sales', 'vehicle sales exist');
select has_table('public', 'property_leases', 'property leases exist');
select has_table('public', 'vehicle_rentals', 'vehicle rentals exist');
select has_table('public', 'receivable_plans', 'receivable plans exist');
select has_table('public', 'receivable_installments', 'receivable installments exist');
select has_table('public', 'public_payment_challenges', 'public payment challenges exist');
select has_table('public', 'public_payment_sessions', 'public payment sessions exist');
select has_view('public', 'app_counterparty_directory', 'counterparty directory exists');
select has_view('public', 'app_assets_dashboard_summary', 'asset dashboard exists');
select has_function('app', 'calculate_receivable_amount', 'updated amount function exists');
select * from finish();
rollback;
