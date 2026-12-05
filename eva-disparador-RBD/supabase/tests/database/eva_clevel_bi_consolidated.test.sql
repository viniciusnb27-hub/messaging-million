begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- Fixtures: dono (O), financeiro da Luto (L). Empresas: plataforma EVA (P), Luto (A).
insert into auth.users(id, email) values
  ('97600000-0000-4000-8000-0000000000a1', 'bi-owner@example.invalid'),
  ('97600000-0000-4000-8000-0000000000a2', 'bi-luto@example.invalid')
on conflict (id) do nothing;
insert into public.profiles(id, active) values
  ('97600000-0000-4000-8000-0000000000a1', true), ('97600000-0000-4000-8000-0000000000a2', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values ('97600000-0000-4000-8000-0000000000a1', 'c_level')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, '97600000-0000-4000-8000-0000000000a1', 'Synthetic BI test')
on conflict (singleton) do update set user_id = excluded.user_id;
insert into public.crm_empresas(id, name, slug, active) values
  ('97600000-0000-4000-8000-0000000000e0', 'BI Plataforma', 'bi-plataforma', true),
  ('97600000-0000-4000-8000-0000000000e1', 'BI Luto', 'bi-luto', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('97600000-0000-4000-8000-0000000000e1', '97600000-0000-4000-8000-0000000000a2', 'admin', true);
insert into public.eva_finance_tenant_legal_identities(empresa_id, cnpj, legal_name) values
  ('97600000-0000-4000-8000-0000000000e0', '97600000000100', 'Plataforma Ltda'),
  ('97600000-0000-4000-8000-0000000000e1', '97600000000101', 'Luto Ltda');
insert into private.eva_billing_accounts(id, empresa_id, owner_kind, legal_document, legal_name, environment, account_ref, api_key_vault_name, status) values
  ('97600000-0000-4000-8000-0000000000b0', '97600000-0000-4000-8000-0000000000e0', 'platform', '97600000000100', 'Plataforma Ltda',
   'sandbox', 'acc-bi-platform', 'asaas/bi-platform', 'active'),
  ('97600000-0000-4000-8000-0000000000b1', '97600000-0000-4000-8000-0000000000e1', 'customer', '97600000000101', 'Luto Ltda',
   'sandbox', 'acc-bi-luto', 'asaas/bi-luto', 'active');
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name) values
  ('97600000-0000-4000-8000-0000000000f0', '97600000-0000-4000-8000-0000000000e0', 'company', 'Restaurante BI'),
  ('97600000-0000-4000-8000-0000000000f1', '97600000-0000-4000-8000-0000000000e1', 'person', 'Associado da Luto');

-- Instâncias no registro: restaurante (MobiPedidos, paga a Yatta) e Luto (GestorFlow, cobra os associados dela).
insert into private.eva_product_tenants(id, product_id, operator_empresa_id, client_empresa_id, finance_customer_id, slug, display_name)
select '97600000-0000-4000-8000-0000000000c0', id, '97600000-0000-4000-8000-0000000000e0', '97600000-0000-4000-8000-0000000000e0',
  '97600000-0000-4000-8000-0000000000f0', 'bi-restaurante', 'Restaurante BI'
from public.eva_products where code = 'MOBIPEDIDOS';
insert into private.eva_product_tenants(id, product_id, operator_empresa_id, client_empresa_id, slug, display_name, billing_account_id)
select '97600000-0000-4000-8000-0000000000c1', id, '97600000-0000-4000-8000-0000000000e0', '97600000-0000-4000-8000-0000000000e1',
  'bi-luto', 'Luto', '97600000-0000-4000-8000-0000000000b1'
from public.eva_products where code = 'GESTORFLOW';

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
-- Yatta cobra o restaurante (conta da plataforma).
insert into public.eva_finance_contracts(id, empresa_id, customer_id, contract_number, status, gross_amount_cents, activated_at,
  product_id, billing_account_id)
select '97600000-0000-4000-8000-0000000000d0', '97600000-0000-4000-8000-0000000000e0', '97600000-0000-4000-8000-0000000000f0',
  'BI-YATTA-1', 'active', 10000, now(), id, '97600000-0000-4000-8000-0000000000b0'
from public.eva_products where code = 'MOBIPEDIDOS';
-- Luto cobra o associado dela (conta da Luto).
insert into public.eva_finance_contracts(id, empresa_id, customer_id, contract_number, status, gross_amount_cents, activated_at,
  product_id, billing_account_id)
select '97600000-0000-4000-8000-0000000000d1', '97600000-0000-4000-8000-0000000000e1', '97600000-0000-4000-8000-0000000000f1',
  'BI-LUTO-1', 'active', 7000, now(), id, '97600000-0000-4000-8000-0000000000b1'
from public.eva_products where code = 'GESTORFLOW';
-- Rascunho da Yatta (proposta não aceita): não entra no BI.
insert into public.eva_finance_contracts(id, empresa_id, customer_id, contract_number, status, gross_amount_cents,
  product_id, billing_account_id, legacy_source, legacy_id)
select '97600000-0000-4000-8000-0000000000d2', '97600000-0000-4000-8000-0000000000e0', '97600000-0000-4000-8000-0000000000f0',
  'BI-YATTA-DRAFT', 'draft', 3990, id, '97600000-0000-4000-8000-0000000000b0', 'test', 'bi-contract-draft'
from public.eva_products where code = 'MOBIPEDIDOS';
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents, status, legacy_source, legacy_id) values
  ('97600000-0000-4000-8000-000000000104', '97600000-0000-4000-8000-0000000000e0', '97600000-0000-4000-8000-0000000000d2', 1,
   (now() at time zone 'America/Sao_Paulo')::date, 3990, 'pending', 'test', 'bi-installment-draft-3990'),
  ('97600000-0000-4000-8000-000000000101', '97600000-0000-4000-8000-0000000000e0', '97600000-0000-4000-8000-0000000000d0', 1,
   (now() at time zone 'America/Sao_Paulo')::date, 10000, 'paid', 'test', 'bi-installment-10000'),
  ('97600000-0000-4000-8000-000000000102', '97600000-0000-4000-8000-0000000000e1', '97600000-0000-4000-8000-0000000000d1', 1,
   (now() at time zone 'America/Sao_Paulo')::date, 2000, 'paid', 'test', 'bi-installment-2000'),
  ('97600000-0000-4000-8000-000000000103', '97600000-0000-4000-8000-0000000000e1', '97600000-0000-4000-8000-0000000000d1', 2,
   (now() at time zone 'America/Sao_Paulo')::date, 5000, 'pending', 'test', 'bi-installment-5000');
insert into public.eva_finance_payments(empresa_id, installment_id, provider, provider_payment_id, status, amount_cents, paid_at) values
  ('97600000-0000-4000-8000-0000000000e0', '97600000-0000-4000-8000-000000000101', 'asaas', 'bi-pay-yatta', 'confirmed', 10000, now()),
  ('97600000-0000-4000-8000-0000000000e1', '97600000-0000-4000-8000-000000000102', 'asaas', 'bi-pay-luto', 'confirmed', 2000, now());

-- Superfície.
select ok(not has_table_privilege('authenticated', 'private.eva_bi_product_monthly', 'SELECT'), 'authenticated não lê o resumo');
select ok(not has_function_privilege('anon', 'public.eva_clevel_bi_by_product(date,date)', 'EXECUTE'), 'anon não lê o BI');

select ok((public.eva_bi_product_monthly_refresh((now() at time zone 'America/Sao_Paulo')::date)->>'rows')::int >= 2, 'serviço recalcula o mês');
select throws_ok($$select public.eva_bi_product_monthly_refresh((now() at time zone 'America/Sao_Paulo')::date + 40)$$,
  '22023', 'eva_bi_month_invalid', 'mês futuro é recusado');

-- C-Level de cliente não vê o BI da plataforma.
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97600000-0000-4000-8000-0000000000a2"}', true);
set local role authenticated;
select throws_ok($$select public.eva_clevel_bi_by_product(current_date)$$, '42501', 'eva_clevel_bi_owner_required', 'cliente não vê BI consolidado');
select throws_ok($$select public.eva_clevel_bi_by_customer(current_date)$$, '42501', 'eva_clevel_bi_owner_required', 'cliente não vê BI por cliente');
select throws_ok($$select public.eva_bi_product_monthly_refresh(current_date)$$, '42501', 'eva_billing_account_owner_required', 'cliente não recalcula');

reset role;
-- Dono: receita da Yatta e volume do cliente nunca se somam.
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97600000-0000-4000-8000-0000000000a1"}', true);
create temp table bi_product on commit drop as
select value as product from jsonb_array_elements(public.eva_clevel_bi_by_product((now() at time zone 'America/Sao_Paulo')::date)->'products');
select is((select (product#>>'{yattaRevenue,receivedCents}')::bigint from bi_product where product->>'productCode' = 'MOBIPEDIDOS'),
  10000::bigint, 'MobiPedidos: recebido é receita da Yatta');
select is((select (product#>>'{customerVolume,receivedCents}')::bigint from bi_product where product->>'productCode' = 'MOBIPEDIDOS'),
  0::bigint, 'MobiPedidos: nada no volume de cliente');
select is((select (product#>>'{yattaRevenue,openCents}')::bigint from bi_product where product->>'productCode' = 'MOBIPEDIDOS'),
  0::bigint, 'MobiPedidos: parcela de contrato em rascunho não fica em aberto');
select is((select (product#>>'{customerVolume,receivedCents}')::bigint from bi_product where product->>'productCode' = 'GESTORFLOW'),
  2000::bigint, 'Luto: recebido na conta da Luto é volume do cliente');
select is((select (product#>>'{yattaRevenue,receivedCents}')::bigint from bi_product where product->>'productCode' = 'GESTORFLOW'),
  0::bigint, 'Luto: mensalidade da Luto não é receita da Yatta');
select is((select (product#>>'{customerVolume,openCents}')::bigint from bi_product where product->>'productCode' = 'GESTORFLOW'),
  5000::bigint, 'Luto: em aberto no volume de cliente');
select is((select (product->>'activeContracts')::int from bi_product where product->>'productCode' = 'MOBIPEDIDOS'), 1, 'contrato ativo contado');

create temp table bi_customer on commit drop as
select value as customer from jsonb_array_elements(public.eva_clevel_bi_by_customer((now() at time zone 'America/Sao_Paulo')::date, null, 'GESTORFLOW')->'customers');
select is((select count(*)::int from bi_customer), 1, 'filtro por produto');
select is((select customer->>'displayName' from bi_customer), 'Luto', 'cliente pela instância do registro');
select is((select customer->>'productTenantId' from bi_customer), '97600000-0000-4000-8000-0000000000c1', 'contrato da Luto ligado à instância da Luto');

select * from finish();
rollback;
