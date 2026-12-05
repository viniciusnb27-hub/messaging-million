begin;
create extension if not exists pgtap with schema extensions;
select plan(7);

-- Fixtures: dono (O), uma empresa da plataforma (P). Dois clientes do financeiro, SEM instância
-- no registro de produtos: é o caso de produção que mostrava "0 clientes e 1 contrato ativo".
insert into auth.users(id, email) values ('97700000-0000-4000-8000-0000000000a1', 'bi-clientes-owner@example.invalid')
on conflict (id) do nothing;
insert into public.profiles(id, active) values ('97700000-0000-4000-8000-0000000000a1', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values ('97700000-0000-4000-8000-0000000000a1', 'c_level')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, '97700000-0000-4000-8000-0000000000a1', 'Synthetic BI clientes test')
on conflict (singleton) do update set user_id = excluded.user_id;
insert into public.crm_empresas(id, name, slug, active)
values ('97700000-0000-4000-8000-0000000000e0', 'BI Clientes Plataforma', 'bi-clientes-plataforma', true);
insert into public.eva_finance_tenant_legal_identities(empresa_id, cnpj, legal_name)
values ('97700000-0000-4000-8000-0000000000e0', '97700000000100', 'Plataforma Clientes Ltda');
insert into private.eva_billing_accounts(id, empresa_id, owner_kind, legal_document, legal_name, environment, account_ref, api_key_vault_name, status)
values ('97700000-0000-4000-8000-0000000000b0', '97700000-0000-4000-8000-0000000000e0', 'platform', '97700000000100',
  'Plataforma Clientes Ltda', 'sandbox', 'acc-bi-clientes', 'asaas/bi-clientes', 'active');
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, legacy_source, legacy_id) values
  ('97700000-0000-4000-8000-0000000000f0', '97700000-0000-4000-8000-0000000000e0', 'company', 'Cliente BI Um', 'test', 'bicli-1'),
  ('97700000-0000-4000-8000-0000000000f1', '97700000-0000-4000-8000-0000000000e0', 'company', 'Cliente BI Dois', 'test', 'bicli-2');

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
-- Ativo, sem instância no registro.
insert into public.eva_finance_contracts(id, empresa_id, customer_id, contract_number, status, gross_amount_cents, activated_at,
  product_id, billing_account_id, legacy_source, legacy_id)
select '97700000-0000-4000-8000-0000000000d0', '97700000-0000-4000-8000-0000000000e0', '97700000-0000-4000-8000-0000000000f0',
  'BICLI-ATIVO', 'active', 3990, now(), id, '97700000-0000-4000-8000-0000000000b0', 'test', 'bicli-c1'
from public.eva_products where code = 'MOBIMEDICAL';
-- Suspenso no mês corrente: não é contrato ativo (mesma regra do Cockpit) e não é cliente ativo.
insert into public.eva_finance_contracts(id, empresa_id, customer_id, contract_number, status, gross_amount_cents, activated_at,
  product_id, billing_account_id, legacy_source, legacy_id)
select '97700000-0000-4000-8000-0000000000d1', '97700000-0000-4000-8000-0000000000e0', '97700000-0000-4000-8000-0000000000f1',
  'BICLI-SUSPENSO', 'suspended', 3990, now(), id, '97700000-0000-4000-8000-0000000000b0', 'test', 'bicli-c2'
from public.eva_products where code = 'MOBIMEDICAL';

select ok((public.eva_bi_product_monthly_refresh((now() at time zone 'America/Sao_Paulo')::date)->>'rows')::int >= 1,
  'serviço recalcula o mês');
select is((select count(*)::int from private.eva_bi_product_monthly
  where product_tenant_id is null and active_contracts > 0
    and empresa_id = '97700000-0000-4000-8000-0000000000e0'), 1,
  'o contrato sem instância no registro está no resumo');

select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97700000-0000-4000-8000-0000000000a1"}', true);
create temp table bi_p on commit drop as
select value as product from jsonb_array_elements(public.eva_clevel_bi_by_product((now() at time zone 'America/Sao_Paulo')::date)->'products');
select is((select (product->>'activeContracts')::int from bi_p where product->>'productCode' = 'MOBIMEDICAL'), 1,
  'MobiMedical: um contrato ativo (o suspenso não conta)');
select is((select (product->>'customers')::int from bi_p where product->>'productCode' = 'MOBIMEDICAL'), 1,
  'MobiMedical: contrato sem instância conta como 1 cliente (antes: 0)');
select ok((select (product->>'customers')::int >= 1 from bi_p where product->>'productCode' = 'MOBIMEDICAL'),
  'clientes nunca ficam abaixo de zero quando há contrato ativo');
select ok((select (product->>'customers')::int <= (product->>'activeContracts')::int
  from bi_p where product->>'productCode' = 'MOBIMEDICAL'), 'cliente ativo nunca passa de contrato ativo (um contrato por cliente)');

-- Quem não é o dono continua sem ver o BI consolidado.
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97700000-0000-4000-8000-0000000000ff"}', true);
set local role authenticated;
select throws_ok($$select public.eva_clevel_bi_by_product(current_date)$$, '42501', 'eva_clevel_bi_owner_required',
  'não-dono não vê o BI consolidado');

select * from finish();
rollback;
