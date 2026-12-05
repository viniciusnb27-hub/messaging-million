-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/003_assets_security.test.sql
begin;
select plan(38);

select ok((select c.relrowsecurity from pg_class c where c.oid = 'gestor.counterparties'::regclass), 'RLS active on counterparties');
select ok((select c.relrowsecurity from pg_class c where c.oid = 'gestor.business_assets'::regclass), 'RLS active on assets');
select ok((select c.relrowsecurity from pg_class c where c.oid = 'gestor.asset_agreements'::regclass), 'RLS active on agreements');
select ok((select c.relrowsecurity from pg_class c where c.oid = 'gestor.vehicle_sales'::regclass), 'RLS active on vehicle sales');
select ok((select c.relrowsecurity from pg_class c where c.oid = 'gestor.property_leases'::regclass), 'RLS active on property leases');
select ok((select c.relrowsecurity from pg_class c where c.oid = 'gestor.vehicle_rentals'::regclass), 'RLS active on vehicle rentals');
select ok((select c.relrowsecurity from pg_class c where c.oid = 'gestor.receivable_plans'::regclass), 'RLS active on receivable plans');
select ok((select c.relrowsecurity from pg_class c where c.oid = 'gestor.receivable_installments'::regclass), 'RLS active on installments');
select ok((select c.relrowsecurity from pg_class c where c.oid = 'gestor.public_payment_challenges'::regclass), 'RLS active on public challenges');
select ok((select c.relrowsecurity from pg_class c where c.oid = 'gestor.public_payment_sessions'::regclass), 'RLS active on public sessions');
select ok((select c.relrowsecurity from pg_class c where c.oid = 'gestor.public_payment_copy_requests'::regclass), 'RLS active on public copy requests');
select ok((select c.relrowsecurity from pg_class c where c.oid = 'gestor.public_payment_access_logs'::regclass), 'RLS active on public access logs');

select is(
  (
    select count(*)::integer
    from pg_policies
    where schemaname = 'gestor'
      and tablename in (
        'public_payment_challenges',
        'public_payment_sessions',
        'public_payment_copy_requests',
        'public_payment_access_logs'
      )
      and (
        'anon' = any(roles)
        or 'public' = any(roles)
      )
  ),
  0,
  'public payment tables have no direct anon/public policy'
);

select has_function(
  'gestor',
  'command_create_vehicle_sale',
  array['jsonb'],
  'vehicle sale command exists'
);
select has_function(
  'gestor',
  'command_create_property_lease',
  array['jsonb'],
  'property lease command exists'
);
select has_function(
  'gestor',
  'command_create_vehicle_rental',
  array['jsonb'],
  'vehicle rental command exists'
);
select has_function(
  'gestor',
  'command_create_asset_charge',
  array['jsonb'],
  'asset charge command exists'
);
select has_function(
  'gestor',
  'command_record_asset_payment',
  array['jsonb'],
  'asset payment command exists'
);


select has_function(
  'gestor',
  'command_upsert_counterparty',
  array['jsonb'],
  'counterparty command exists'
);
select has_function(
  'gestor',
  'command_create_vehicle',
  array['jsonb'],
  'vehicle master command exists'
);
select has_function(
  'gestor',
  'command_create_property',
  array['jsonb'],
  'property master command exists'
);
select has_function(
  'gestor',
  'command_activate_asset_agreement',
  array['jsonb'],
  'agreement activation command exists'
);
select has_function(
  'gestor',
  'command_terminate_asset_agreement',
  array['jsonb'],
  'agreement termination command exists'
);
select has_function(
  'gestor',
  'command_update_vehicle_mileage',
  array['jsonb'],
  'mileage command exists'
);
select has_function(
  'gestor',
  'command_add_asset_expense',
  array['jsonb'],
  'asset expense command exists'
);
select has_trigger(
  'gestor',
  'business_assets',
  'business_assets_vertical_module_guard',
  'asset type writes require the matching tenant module'
);
select has_trigger(
  'gestor',
  'asset_agreements',
  'asset_agreements_vertical_module_guard',
  'agreements require the matching vertical module'
);
select has_trigger(
  'gestor',
  'asset_expenses',
  'asset_expenses_vertical_module_guard',
  'asset expenses require the expense module'
);
select has_trigger(
  'gestor',
  'vehicles',
  'vehicles_vertical_module_guard',
  'vehicle records require a vehicle module'
);
select has_trigger(
  'gestor',
  'properties',
  'properties_vertical_module_guard',
  'property records require an asset or property module'
);
select has_trigger(
  'gestor',
  'vehicle_sales',
  'vehicle_sales_vertical_module_guard',
  'vehicle sale details require the vehicle sales module'
);
select has_trigger(
  'gestor',
  'vehicle_rentals',
  'vehicle_rentals_vertical_module_guard',
  'vehicle rental details require the vehicle rentals module'
);
select has_trigger(
  'gestor',
  'property_leases',
  'property_leases_vertical_module_guard',
  'property lease details require the property module'
);
select has_trigger(
  'gestor',
  'asset_events',
  'asset_events_vertical_module_guard',
  'asset events require the module for the linked asset type'
);
select has_trigger(
  'gestor',
  'receivable_plans',
  'receivable_plans_vertical_module_guard',
  'receivable schedules require the matching product module'
);
select has_trigger(
  'gestor',
  'receivable_installments',
  'receivable_installments_vertical_module_guard',
  'installments require the matching product module'
);
select has_trigger(
  'gestor',
  'invoice_items',
  'invoice_items_vertical_module_guard',
  'vehicle and property billing items require the matching product module'
);

select is(
  (
    select count(*)::integer
    from pg_policies
    where schemaname = 'gestor'
      and permissive = 'RESTRICTIVE'
      and policyname in (
        'business_assets_vertical_module_scope',
        'vehicles_vertical_module_scope',
        'properties_vertical_module_scope',
        'asset_agreements_vertical_module_scope',
        'vehicle_sales_vertical_module_scope',
        'property_leases_vertical_module_scope',
        'vehicle_rentals_vertical_module_scope',
        'asset_expenses_vertical_module_scope',
        'asset_events_vertical_module_scope',
        'receivable_plans_vertical_module_scope',
        'receivable_installments_vertical_module_scope'
      )
  ),
  11,
  'vertical row access is limited to entitled modules'
);

select * from finish();
rollback;
