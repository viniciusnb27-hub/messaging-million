begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- Fixtures: dono (O), financeiro da Luto (L), financeiro da Celomar (C).
-- Empresas: plataforma EVA (P), Luto (A), Celomar (B).
insert into auth.users(id, email) values
  ('97200000-0000-4000-8000-0000000000a1', 'billing-owner@example.invalid'),
  ('97200000-0000-4000-8000-0000000000a2', 'billing-luto@example.invalid'),
  ('97200000-0000-4000-8000-0000000000a3', 'billing-celomar@example.invalid')
on conflict (id) do nothing;
insert into public.profiles(id, active) values
  ('97200000-0000-4000-8000-0000000000a1', true), ('97200000-0000-4000-8000-0000000000a2', true),
  ('97200000-0000-4000-8000-0000000000a3', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values ('97200000-0000-4000-8000-0000000000a1', 'c_level')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, '97200000-0000-4000-8000-0000000000a1', 'Synthetic billing test')
on conflict (singleton) do update set user_id = excluded.user_id;

insert into public.crm_empresas(id, name, slug, active) values
  ('97200000-0000-4000-8000-0000000000e0', 'Billing Plataforma', 'billing-plataforma', true),
  ('97200000-0000-4000-8000-0000000000e1', 'Billing Luto', 'billing-luto', true),
  ('97200000-0000-4000-8000-0000000000e2', 'Billing Celomar', 'billing-celomar', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active, permissions) values
  ('97200000-0000-4000-8000-0000000000e1', '97200000-0000-4000-8000-0000000000a2', 'operator', true, '{"eva_finance_read":true}'),
  ('97200000-0000-4000-8000-0000000000e2', '97200000-0000-4000-8000-0000000000a3', 'operator', true, '{"eva_finance_read":true}');
insert into public.eva_finance_tenant_legal_identities(empresa_id, cnpj, legal_name) values
  ('97200000-0000-4000-8000-0000000000e0', '97200000000100', 'Plataforma Ltda'),
  ('97200000-0000-4000-8000-0000000000e1', '97200000000101', 'Luto Ltda'),
  ('97200000-0000-4000-8000-0000000000e2', '97200000000102', 'Celomar Ltda');
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name) values
  ('97200000-0000-4000-8000-0000000000f0', '97200000-0000-4000-8000-0000000000e0', 'company', 'Cliente da plataforma'),
  ('97200000-0000-4000-8000-0000000000f1', '97200000-0000-4000-8000-0000000000e1', 'person', 'Associado da Luto'),
  ('97200000-0000-4000-8000-0000000000f2', '97200000-0000-4000-8000-0000000000e2', 'person', 'Cliente da Celomar');

-- Superfície fechada.
select ok(not has_table_privilege('authenticated', 'private.eva_billing_accounts', 'SELECT'), 'authenticated não lê contas');
select ok(not has_table_privilege('anon', 'private.eva_billing_account_events', 'SELECT'), 'anon não lê histórico');
select ok(not has_function_privilege('anon', 'public.eva_billing_accounts_list(uuid)', 'EXECUTE'), 'anon não lista contas');
select ok(not has_function_privilege('authenticated', 'public.eva_billing_account_runtime_secret(uuid,text)', 'EXECUTE'), 'chave só para serviço');
select ok(not has_function_privilege('authenticated', 'public.eva_billing_account_resolve(text,text)', 'EXECUTE'), 'resolve só para serviço');
select ok(has_function_privilege('service_role', 'public.eva_billing_account_runtime_secret(uuid,text)', 'EXECUTE'), 'serviço lê a chave');
select is((select count(*)::int from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'private' and c.relname like 'eva_billing_account%' and c.relkind = 'r' and not c.relrowsecurity), 0,
  'RLS ligada nas tabelas de conta');

-- Dono cadastra as contas.
create temp table billing_ids(name text primary key, id uuid) on commit drop;
grant all on billing_ids to public;
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97200000-0000-4000-8000-0000000000a1"}', true);
set local role authenticated;

insert into billing_ids select 'luto', (public.eva_billing_account_upsert('97200000-0000-4000-8000-0000000000e1', null,
  jsonb_build_object('ownerKind', 'customer', 'legalDocument', '97.200.000/0001-01', 'legalName', 'Luto Ltda',
    'environment', 'sandbox', 'accountRef', 'acc-luto', 'apiKeyVaultName', 'eva_gateway/asaas/luto-sandbox'),
  'Conta da Luto')->>'id')::uuid;
insert into billing_ids select 'celomar', (public.eva_billing_account_upsert('97200000-0000-4000-8000-0000000000e2', null,
  jsonb_build_object('ownerKind', 'customer', 'legalDocument', '97200000000101', 'legalName', 'Celomar com CNPJ errado',
    'environment', 'sandbox', 'accountRef', 'acc-celomar', 'apiKeyVaultName', 'eva_gateway/asaas/celomar-sandbox'),
  'Conta da Celomar')->>'id')::uuid;
insert into billing_ids select 'plataforma', (public.eva_billing_account_upsert('97200000-0000-4000-8000-0000000000e0', null,
  jsonb_build_object('ownerKind', 'platform', 'legalDocument', '97200000000100', 'legalName', 'Plataforma Ltda',
    'environment', 'sandbox', 'accountRef', 'acc-plataforma', 'apiKeyVaultName', 'asaas/plataforma-sandbox'),
  'Conta da plataforma')->>'id')::uuid;
select is((select count(*)::int from billing_ids where id is not null), 3, 'dono cadastra três contas em rascunho');

select throws_ok($$select public.eva_billing_account_upsert('97200000-0000-4000-8000-0000000000e1', null,
  jsonb_build_object('ownerKind', 'customer', 'legalDocument', '97200000000101', 'legalName', 'Luto', 'environment', 'sandbox',
    'accountRef', 'acc-luto-2', 'apiKeyVaultName', 'asaas/luto-2', 'apiKey', '$aact_x'), 'Chave em claro')$$,
  '22023', 'eva_billing_account_secret_forbidden', 'chave em claro é recusada');
select throws_ok($$select public.eva_billing_account_upsert('97200000-0000-4000-8000-0000000000e1', null,
  jsonb_build_object('ownerKind', 'customer', 'legalDocument', '97200000000101', 'legalName', 'Luto', 'environment', 'sandbox',
    'accountRef', 'acc-luto-3', 'apiKeyVaultName', '$aact_prod_000'), 'Chave no nome')$$,
  '23514', null, 'chave no lugar do nome do segredo é recusada');
select throws_ok($$select public.eva_billing_account_upsert('97200000-0000-4000-8000-0000000000e2', null,
  jsonb_build_object('ownerKind', 'customer', 'legalDocument', '97200000000102', 'legalName', 'Celomar', 'environment', 'sandbox',
    'accountRef', 'acc-luto', 'apiKeyVaultName', 'asaas/celomar-2'), 'accountRef repetido')$$,
  '23505', null, 'mesma conta Asaas não entra em duas empresas');
select throws_ok($$select public.eva_billing_account_upsert('97200000-0000-4000-8000-0000000000e1', null,
  jsonb_build_object('ownerKind', 'platform', 'legalDocument', '97200000000101', 'legalName', 'Luto', 'environment', 'sandbox',
    'accountRef', 'acc-luto-platform', 'apiKeyVaultName', 'asaas/luto-platform'), 'Tipo misto')$$,
  '23514', 'eva_billing_account_owner_kind_conflict', 'empresa não tem conta de plataforma e de cliente juntas');

-- Ativação exige CNPJ da própria empresa.
select lives_ok(format($$select public.eva_billing_account_set_status(%L, 'active', 'Teste sandbox ok')$$,
  (select id from billing_ids where name = 'luto')), 'conta da Luto ativa');
select lives_ok(format($$select public.eva_billing_account_set_status(%L, 'active', 'Teste sandbox ok')$$,
  (select id from billing_ids where name = 'plataforma')), 'conta da plataforma ativa');
select throws_ok(format($$select public.eva_billing_account_set_status(%L, 'active', 'CNPJ errado')$$,
  (select id from billing_ids where name = 'celomar')),
  '23514', 'eva_billing_account_legal_identity_mismatch', 'conta com CNPJ de outra empresa não ativa');
select throws_ok(format($$select public.eva_billing_account_upsert('97200000-0000-4000-8000-0000000000e1', %L,
  jsonb_build_object('accountRef', 'acc-luto-trocada'), 'Trocar conta ativa')$$, (select id from billing_ids where name = 'luto')),
  '55000', 'eva_billing_account_identity_immutable', 'conta ativa não troca de conta Asaas');

-- Quem não é dono não cadastra nem vê de outra empresa.
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97200000-0000-4000-8000-0000000000a3"}', true);
select throws_ok($$select public.eva_billing_account_upsert('97200000-0000-4000-8000-0000000000e2', null,
  jsonb_build_object('ownerKind', 'customer', 'legalDocument', '97200000000102', 'legalName', 'Celomar', 'environment', 'sandbox',
    'accountRef', 'acc-celomar-x', 'apiKeyVaultName', 'asaas/celomar-x'), 'Sem ser dono')$$,
  '42501', 'eva_billing_account_owner_required', 'financeiro do cliente não cadastra conta');
select throws_ok($$select public.eva_billing_accounts_list('97200000-0000-4000-8000-0000000000e1')$$,
  '42501', 'eva_billing_account_access_denied', 'Celomar não lista contas da Luto');
select throws_ok($$select public.eva_billing_accounts_list(null)$$,
  '42501', 'eva_billing_account_access_denied', 'só o dono lista todas');
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97200000-0000-4000-8000-0000000000a2"}', true);
select is(jsonb_array_length(public.eva_billing_accounts_list('97200000-0000-4000-8000-0000000000e1')), 1, 'Luto vê a própria conta');
select ok(not (public.eva_billing_accounts_list('97200000-0000-4000-8000-0000000000e1')->0 ? 'apiKeyVaultName'),
  'membro não vê nome do segredo');
select ok(not (public.eva_billing_accounts_list('97200000-0000-4000-8000-0000000000e1')->0 ? 'accountRef'),
  'membro não vê accountRef');

reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);

-- Carteiras não se misturam: contratos.
select throws_ok(format($$insert into public.eva_finance_contracts(empresa_id, customer_id, contract_number, gross_amount_cents, billing_account_id)
  values ('97200000-0000-4000-8000-0000000000e2', '97200000-0000-4000-8000-0000000000f2', 'BILL-MIX-1', 1000, %L)$$,
  (select id from billing_ids where name = 'luto')),
  '42501', 'EVA_BILLING_ACCOUNT_TENANT_MISMATCH', 'contrato da Celomar não usa conta da Luto');
select throws_ok($$insert into public.eva_finance_contracts(empresa_id, customer_id, contract_number, gross_amount_cents)
  values ('97200000-0000-4000-8000-0000000000e1', '97200000-0000-4000-8000-0000000000f1', 'BILL-NULL-1', 1000)$$,
  '23514', 'EVA_BILLING_ACCOUNT_REQUIRED', 'Luto com conta própria não cai na conta legada da EVA');
select lives_ok(format($$insert into public.eva_finance_contracts(id, empresa_id, customer_id, contract_number, gross_amount_cents, billing_account_id)
  values ('97200000-0000-4000-8000-0000000000c1', '97200000-0000-4000-8000-0000000000e1', '97200000-0000-4000-8000-0000000000f1', 'BILL-LUTO-1', 1000, %L)$$,
  (select id from billing_ids where name = 'luto')), 'contrato da Luto na conta da Luto');
select throws_ok(format($$update public.eva_finance_contracts set billing_account_id = %L where id = '97200000-0000-4000-8000-0000000000c1'$$,
  (select id from billing_ids where name = 'plataforma')),
  '55000', 'EVA_BILLING_ACCOUNT_IMMUTABLE', 'contrato não muda de carteira');
select throws_ok(format($$insert into public.eva_finance_contracts(empresa_id, customer_id, contract_number, gross_amount_cents, billing_account_id)
  values ('97200000-0000-4000-8000-0000000000e2', '97200000-0000-4000-8000-0000000000f2', 'BILL-DRAFT-1', 1000, %L)$$,
  (select id from billing_ids where name = 'celomar')),
  '55000', 'EVA_BILLING_ACCOUNT_NOT_ACTIVE', 'conta em rascunho não cobra');
-- Fluxo legado (como a MobiMedical hoje): empresa sem conta própria segue sem conta.
select lives_ok($$insert into public.eva_finance_contracts(id, empresa_id, customer_id, contract_number, gross_amount_cents)
  values ('97200000-0000-4000-8000-0000000000c0', '97200000-0000-4000-8000-0000000000e0', '97200000-0000-4000-8000-0000000000f0', 'BILL-LEGACY-1', 1000)$$,
  'empresa sem conta própria continua no fluxo legado');
select lives_ok($$insert into public.eva_finance_contracts(empresa_id, customer_id, contract_number, gross_amount_cents)
  values ('97200000-0000-4000-8000-0000000000e2', '97200000-0000-4000-8000-0000000000f2', 'BILL-LEGACY-2', 1000)$$,
  'conta de cliente em rascunho não muda o fluxo legado');

-- Carteiras não se misturam: eventos e cobranças com account_ref.
select throws_ok($$insert into private.eva_finance_asaas_event_inbox(empresa_id, account_ref, event_id, normalized_event)
  values ('97200000-0000-4000-8000-0000000000e0', 'acc-luto', 'evt-mix-1', '{}'::jsonb)$$,
  '42501', 'EVA_BILLING_ACCOUNT_TENANT_MISMATCH', 'evento da conta da Luto não entra como da plataforma');
select lives_ok($$insert into private.eva_finance_asaas_event_inbox(empresa_id, account_ref, event_id, normalized_event)
  values ('97200000-0000-4000-8000-0000000000e1', 'acc-luto', 'evt-ok-1', '{}'::jsonb)$$,
  'evento da conta da Luto entra como da Luto');
select lives_ok($$insert into private.eva_finance_asaas_event_inbox(empresa_id, account_ref, event_id, normalized_event)
  values ('97200000-0000-4000-8000-0000000000e0', 'acc-legado-nao-registrado', 'evt-legacy-1', '{}'::jsonb)$$,
  'conta legada não registrada continua aceita');
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents)
values ('97200000-0000-4000-8000-0000000000d1', '97200000-0000-4000-8000-0000000000e1', '97200000-0000-4000-8000-0000000000c1', 1, current_date + 5, 1000);
select throws_ok($$insert into private.eva_finance_contract_provider_charges(empresa_id, contract_id, installment_id, kind, account_ref,
    external_reference, amount_cents, due_date)
  values ('97200000-0000-4000-8000-0000000000e1', '97200000-0000-4000-8000-0000000000c1', '97200000-0000-4000-8000-0000000000d1',
    'CONTRACT_FINE', 'acc-legado-nao-registrado', 'eva-contract-charge:97200000-0000-4000-8000-0000000000d1', 1000, current_date + 5)$$,
  '42501', 'EVA_BILLING_ACCOUNT_CONTRACT_MISMATCH', 'cobrança de contrato da Luto não sai por outra conta');
select lives_ok($$insert into private.eva_finance_contract_provider_charges(empresa_id, contract_id, installment_id, kind, account_ref,
    external_reference, amount_cents, due_date)
  values ('97200000-0000-4000-8000-0000000000e1', '97200000-0000-4000-8000-0000000000c1', '97200000-0000-4000-8000-0000000000d1',
    'CONTRACT_FINE', 'acc-luto', 'eva-contract-charge:97200000-0000-4000-8000-0000000000d1', 1000, current_date + 5)$$,
  'cobrança de contrato da Luto sai pela conta da Luto');

-- Conta não muda de dono nem é apagada.
select throws_ok(format($$update private.eva_billing_accounts set empresa_id = '97200000-0000-4000-8000-0000000000e2' where id = %L$$,
  (select id from billing_ids where name = 'luto')),
  '55000', 'eva_billing_account_identity_immutable', 'conta não troca de empresa');
select throws_ok(format($$delete from private.eva_billing_accounts where id = %L$$, (select id from billing_ids where name = 'luto')),
  '55000', 'eva_billing_account_delete_forbidden', 'conta não é apagada');
select throws_ok($$update private.eva_billing_account_events set reason = 'apagar rastro'$$,
  '55000', 'eva_billing_account_events_append_only', 'histórico não é alterado');
select is((select count(*)::int from private.eva_billing_account_events
  where billing_account_id = (select id from billing_ids where name = 'luto')), 2, 'cadastro e ativação ficam no histórico');

-- Registro central: a conta da instância é a do CNPJ do cliente.
insert into private.eva_product_tenants(id, product_id, operator_empresa_id, client_empresa_id, slug, display_name)
select '97200000-0000-4000-8000-0000000000b1', id, '97200000-0000-4000-8000-0000000000e0', '97200000-0000-4000-8000-0000000000e2',
  'billing-celomar', 'Celomar'
from public.eva_products where code = 'GESTORFLOW';
select throws_ok(format($$update private.eva_product_tenants set billing_account_id = %L where id = '97200000-0000-4000-8000-0000000000b1'$$,
  (select id from billing_ids where name = 'luto')),
  '42501', 'EVA_BILLING_ACCOUNT_TENANT_MISMATCH', 'instância da Celomar não usa conta da Luto');
select throws_ok(format($$update private.eva_product_tenants set billing_account_id = %L where id = '97200000-0000-4000-8000-0000000000b1'$$,
  (select id from billing_ids where name = 'plataforma')),
  '42501', 'EVA_BILLING_ACCOUNT_TENANT_MISMATCH', 'instância não usa a conta da plataforma como conta do cliente');
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97200000-0000-4000-8000-0000000000a3"}', true);
select throws_ok(format($$select public.eva_product_tenant_set_billing_account('97200000-0000-4000-8000-0000000000b1', %L, 'Sem gerir o produto')$$,
  (select id from billing_ids where name = 'celomar')),
  '42501', 'eva_product_registry_access_denied', 'cliente não liga conta na instância sozinho');
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97200000-0000-4000-8000-0000000000a1"}', true);
select lives_ok(format($$select public.eva_product_tenant_set_billing_account('97200000-0000-4000-8000-0000000000b1', %L, 'Conta própria da Celomar')$$,
  (select id from billing_ids where name = 'celomar')), 'instância da Celomar usa a conta da Celomar');
select is((select count(*)::int from private.eva_product_tenant_events where tenant_id = '97200000-0000-4000-8000-0000000000b1'
  and event_type = 'tenant.billing_account_set'), 1, 'ligação da conta fica no histórico da instância');
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select is((select billing_account_id from private.eva_product_tenants where id = '97200000-0000-4000-8000-0000000000b1'),
  (select id from billing_ids where name = 'celomar'), 'instância aponta para a conta da Celomar');

-- Serviço: resolve e chave.
select is(public.eva_billing_account_resolve('acc-luto')->>'empresaId', '97200000-0000-4000-8000-0000000000e1', 'serviço resolve a empresa da conta');
select is(public.eva_billing_account_resolve('acc-desconhecida')->>'registered', 'false', 'conta legada não registrada');
select is(public.eva_billing_account_resolve('acc-luto', 'outro_provedor')->>'registered', 'false', 'conta é por provedor');
select is((select string_agg(code, ',' order by code) from private.eva_billing_providers where enabled), 'asaas', 'só o Asaas está ligado');
insert into private.eva_billing_providers(code, name) values ('provedor_teste', 'Provedor de teste');
select throws_ok($$insert into private.eva_billing_accounts(empresa_id, owner_kind, legal_document, legal_name, gateway, environment,
    account_ref, api_key_vault_name, status)
  values ('97200000-0000-4000-8000-0000000000e2', 'customer', '97200000000102', 'Celomar', 'provedor_teste', 'sandbox',
    'acc-celomar-outro', 'outro/celomar', 'active')$$,
  '55000', 'eva_billing_account_provider_disabled', 'provedor desligado não ativa conta');
select throws_ok(format($$select public.eva_billing_account_runtime_secret(%L, 'production')$$, (select id from billing_ids where name = 'luto')),
  '42501', 'eva_billing_account_environment_mismatch', 'chave de sandbox não serve em produção');
select throws_ok(format($$select public.eva_billing_account_runtime_secret(%L, 'sandbox')$$, (select id from billing_ids where name = 'celomar')),
  '55000', 'eva_billing_account_not_active', 'conta em rascunho não entrega chave');

select * from finish();
rollback;
