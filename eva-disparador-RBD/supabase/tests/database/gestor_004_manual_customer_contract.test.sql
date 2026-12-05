-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/004_manual_customer_contract.test.sql
begin;
select plan(21);

select has_column('gestor', 'customer_accounts', 'customer_origin', 'customer origin is persisted');
select has_column('gestor', 'customer_accounts', 'owner_seller_id', 'responsible seller is persisted');
select has_column('gestor', 'customer_accounts', 'registration_status', 'registration lifecycle is persisted');
select has_column('gestor', 'customer_accounts', 'contract_status', 'contract lifecycle is persisted');
select has_column('gestor', 'customer_accounts', 'access_status', 'access lifecycle is persisted');
select has_column('gestor', 'customer_accounts', 'benefit_status', 'benefit lifecycle is persisted');
select has_view('gestor', 'app_customer_360_directory', 'Customer 360 directory exists');
select has_column('gestor', 'app_customer_360_directory', 'customer_origin', 'directory exposes customer origin');
select has_column('gestor', 'app_customer_360_directory', 'responsible_seller', 'directory exposes responsible seller');
select has_column('gestor', 'app_customer_360_directory', 'registration_status', 'directory exposes registration lifecycle');
select has_column('gestor', 'app_customer_360_directory', 'contract_status', 'directory exposes contract lifecycle');
select has_column('gestor', 'app_customer_360_directory', 'access_status', 'directory exposes access lifecycle');
select has_column('gestor', 'app_customer_360_directory', 'benefit_status', 'directory exposes benefit lifecycle');
select col_not_null('gestor', 'customer_accounts', 'customer_origin', 'customer origin is required');
select col_not_null('gestor', 'customer_accounts', 'registration_status', 'registration status is required');
select col_not_null('gestor', 'customer_accounts', 'contract_status', 'contract status is required');
select col_not_null('gestor', 'customer_accounts', 'access_status', 'access status is required');
select col_not_null('gestor', 'customer_accounts', 'benefit_status', 'benefit status is required');
select ok(exists (
  select 1 from pg_constraint where conname = 'customer_accounts_owner_seller_organization_fkey' and contype = 'f'
), 'seller assignment is constrained to the account organization');
select has_function('gestor', 'create_manual_customer_family', array['jsonb'], 'manual customer RPC exists');
select ok((select c.relrowsecurity from pg_class c where c.oid = 'gestor.customer_accounts'::regclass), 'Customer 360 RLS remains active');

select * from finish();
rollback;
