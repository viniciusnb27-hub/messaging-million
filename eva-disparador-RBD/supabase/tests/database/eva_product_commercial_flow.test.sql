begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
-- Produto de teste: FREEMOBI usa o fluxo genérico. MOBIPEDIDOS vende por link (20261110210100).

-- Fixtures: vendedor FREEMOBI (V), membro sem capacidade (S); operadora EVA (P), outra (Q).
insert into auth.users(id, email) values
  ('97400000-0000-4000-8000-0000000000a1', 'commercial-seller@example.invalid'),
  ('97400000-0000-4000-8000-0000000000a2', 'commercial-stranger@example.invalid')
on conflict (id) do nothing;
insert into public.profiles(id, active) values
  ('97400000-0000-4000-8000-0000000000a1', true), ('97400000-0000-4000-8000-0000000000a2', true)
on conflict (id) do update set active = true;
insert into public.crm_empresas(id, name, slug, active) values
  ('97400000-0000-4000-8000-0000000000e0', 'Commercial Operadora', 'commercial-operadora', true),
  ('97400000-0000-4000-8000-0000000000e1', 'Commercial Outra', 'commercial-outra', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('97400000-0000-4000-8000-0000000000e0', '97400000-0000-4000-8000-0000000000a1', 'operator', true),
  ('97400000-0000-4000-8000-0000000000e0', '97400000-0000-4000-8000-0000000000a2', 'operator', true);
insert into private.eva_user_capability_overrides(empresa_id, user_id, capability, effect, reason) values
  ('97400000-0000-4000-8000-0000000000e0', '97400000-0000-4000-8000-0000000000a1', 'product.freemobi.sell', 'grant', 'Synthetic commercial test');
insert into public.eva_finance_tenant_legal_identities(empresa_id, cnpj, legal_name) values
  ('97400000-0000-4000-8000-0000000000e0', '97400000000100', 'Operadora Ltda');
insert into public.eva_finance_settings(empresa_id, gateway_provider, gateway_mode, tax_rate_bps)
values ('97400000-0000-4000-8000-0000000000e0', 'asaas', 'sandbox', 0)
on conflict (empresa_id) do update set gateway_provider = 'asaas', gateway_mode = 'sandbox';
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name) values
  ('97400000-0000-4000-8000-0000000000f0', '97400000-0000-4000-8000-0000000000e0', 'company', 'Restaurante Bom'),
  ('97400000-0000-4000-8000-0000000000f1', '97400000-0000-4000-8000-0000000000e1', 'company', 'Cliente de outra empresa');
insert into private.eva_billing_accounts(id, empresa_id, owner_kind, legal_document, legal_name, environment, account_ref, api_key_vault_name, status)
values ('97400000-0000-4000-8000-0000000000b0', '97400000-0000-4000-8000-0000000000e0', 'platform', '97400000000100', 'Operadora Ltda',
  'sandbox', 'acc-commercial-platform', 'asaas/commercial-platform', 'active');

-- Catálogo genérico (kit da sessão MobiPedidos). Criado aqui só se ainda não existir.
create table if not exists public.eva_product_plans (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.eva_products(id),
  code text not null,
  name text not null,
  status text not null default 'draft',
  billing_interval text,
  price_cents bigint,
  setup_fee_cents bigint,
  fidelity_months integer,
  early_termination_fee_cents bigint,
  unique (product_id, code)
);
insert into public.eva_product_plans(id, product_id, code, name, status, billing_interval, price_cents, setup_fee_cents,
  fidelity_months, early_termination_fee_cents)
select '97400000-0000-4000-8000-0000000000c1', id, 'COMMERCIAL_TEST_MENSAL', 'Plano teste', 'approved', 'monthly', 9900, 5000, 0, null
from public.eva_products where code = 'FREEMOBI';
insert into public.eva_product_plans(id, product_id, code, name, status)
select '97400000-0000-4000-8000-0000000000c2', id, 'COMMERCIAL_TEST_RASCUNHO', 'Plano a definir', 'draft'
from public.eva_products where code = 'FREEMOBI';

-- Produto no contrato: contratos novos recebem o produto; legado sem oferta fica nulo.
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
insert into public.eva_finance_contracts(id, empresa_id, customer_id, contract_number, gross_amount_cents, commercial_snapshot,
  legacy_source, legacy_id)
select '97400000-0000-4000-8000-0000000000d1', '97400000-0000-4000-8000-0000000000e0', '97400000-0000-4000-8000-0000000000f0',
  'COMMERCIAL-SNAP-1', 1000, jsonb_build_object('offer', jsonb_build_object('sale_product_id', id)), 'test', 'commercial-snap-1'
from public.eva_products where code = 'MOBIMEDICAL';
insert into public.eva_finance_contracts(id, empresa_id, customer_id, contract_number, gross_amount_cents, legacy_source, legacy_id)
values ('97400000-0000-4000-8000-0000000000d2', '97400000-0000-4000-8000-0000000000e0', '97400000-0000-4000-8000-0000000000f0',
  'COMMERCIAL-LEGACY-1', 1000, 'test', 'commercial-legacy-1');
select is((select p.code from public.eva_finance_contracts c join public.eva_products p on p.id = c.product_id
  where c.id = '97400000-0000-4000-8000-0000000000d1'), 'MOBIMEDICAL', 'produto vem do snapshot da venda');
select is((select product_id from public.eva_finance_contracts where id = '97400000-0000-4000-8000-0000000000d2'), null,
  'contrato sem oferta nem snapshot fica sem produto');

create temp table commercial_ids(name text primary key, id uuid) on commit drop;
grant all on commercial_ids to public;

-- Superfície.
select ok(not has_table_privilege('authenticated', 'private.eva_product_proposals', 'SELECT'), 'authenticated não lê propostas');
select ok(not has_function_privilege('anon', 'public.eva_product_proposal_accept(uuid,jsonb)', 'EXECUTE'), 'anon não aceita');

-- Produto planejado: venda bloqueada no banco.
update public.eva_products set status = 'planned', sales_enabled = false, billing_enabled = false where code = 'FREEMOBI';
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97400000-0000-4000-8000-0000000000a1"}', true);
set local role authenticated;
select ok(public.eva_product_sale_check('97400000-0000-4000-8000-0000000000e0', 'FREEMOBI', '97400000-0000-4000-8000-0000000000c1')->'saleBlockers'
  @> '["product_not_active","sales_disabled","billing_disabled"]'::jsonb, 'produto planejado não vende');
select ok(public.eva_product_sale_check('97400000-0000-4000-8000-0000000000e0', 'FREEMOBI', '97400000-0000-4000-8000-0000000000c2')->'saleBlockers'
  @> '["plan_not_approved"]'::jsonb, 'plano a definir não vende');
select throws_ok($$select public.eva_product_proposal_save('97400000-0000-4000-8000-0000000000e0', null,
  jsonb_build_object('productCode', 'MOBIMEDICAL', 'planId', '97400000-0000-4000-8000-0000000000c1', 'customerId', '97400000-0000-4000-8000-0000000000f0'))$$,
  '42501', 'eva_product_sale_access_denied', 'vendedor do FREEMOBI não vende MobiMedical');

reset role;
update public.eva_products set status = 'active', sales_enabled = true, billing_enabled = true where code = 'FREEMOBI';
set local role authenticated;
select is(jsonb_array_length(public.eva_product_sale_check('97400000-0000-4000-8000-0000000000e0', 'FREEMOBI',
  '97400000-0000-4000-8000-0000000000c1')->'saleBlockers'), 0, 'produto ativo, plano aprovado e conta ativa: pode vender');

-- Cliente de outra empresa não entra na proposta.
select throws_ok($$select public.eva_product_proposal_save('97400000-0000-4000-8000-0000000000e0', null,
  jsonb_build_object('productCode', 'FREEMOBI', 'planId', '97400000-0000-4000-8000-0000000000c1', 'customerId', '97400000-0000-4000-8000-0000000000f1'))$$,
  '42501', 'eva_product_proposal_customer_scope', 'cliente de outra empresa é recusado');

insert into commercial_ids select 'proposal', (public.eva_product_proposal_save('97400000-0000-4000-8000-0000000000e0', null,
  jsonb_build_object('productCode', 'FREEMOBI', 'planId', '97400000-0000-4000-8000-0000000000c1',
    'customerId', '97400000-0000-4000-8000-0000000000f0', 'quantity', 2))->>'id')::uuid;
select is(public.eva_product_proposal_send((select id from commercial_ids where name = 'proposal'))->>'monthlyAmountCents',
  '19800', 'mensalidade = preço do plano × quantidade');
select throws_ok(format($$select public.eva_product_proposal_accept(%L, '{}'::jsonb)$$, (select id from commercial_ids where name = 'proposal')),
  '22023', 'eva_product_proposal_evidence_required', 'aceite sem evidência é recusado');
select is(public.eva_product_proposal_accept((select id from commercial_ids where name = 'proposal'),
  jsonb_build_object('channel', 'whatsapp', 'acceptedByName', 'Dono do Restaurante'))->>'status', 'ACCEPTED', 'aceite gera contrato');
reset role;

select is((select p.code from private.eva_product_proposals pp join public.eva_finance_contracts c on c.id = pp.contract_id
  join public.eva_products p on p.id = c.product_id where pp.id = (select id from commercial_ids where name = 'proposal')),
  'FREEMOBI', 'contrato com o produto');
select is((select c.billing_account_id from private.eva_product_proposals pp join public.eva_finance_contracts c on c.id = pp.contract_id
  where pp.id = (select id from commercial_ids where name = 'proposal')), '97400000-0000-4000-8000-0000000000b0'::uuid,
  'contrato na conta de cobrança da empresa que vende');
select is((select c.status from private.eva_product_proposals pp join public.eva_finance_contracts c on c.id = pp.contract_id
  where pp.id = (select id from commercial_ids where name = 'proposal')), 'draft', 'contrato nasce em rascunho');
select is((select i.amount_cents from private.eva_product_proposals pp join public.eva_finance_installments i on i.contract_id = pp.contract_id
  where pp.id = (select id from commercial_ids where name = 'proposal') and i.installment_number = 1), 24800::bigint,
  'parcela 1 = adesão + 1ª mensalidade');
select throws_ok(format($$update private.eva_product_proposals set quantity = 9 where id = %L$$, (select id from commercial_ids where name = 'proposal')),
  '55000', 'eva_product_proposal_closed', 'proposta aceita não muda');

-- Quem não tem capacidade não vê nem vende.
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97400000-0000-4000-8000-0000000000a2"}', true);
set local role authenticated;
select is(jsonb_array_length(public.eva_product_proposals_list('97400000-0000-4000-8000-0000000000e0', 'FREEMOBI')), 0,
  'sem capacidade não lista propostas');
select throws_ok($$select public.eva_product_sale_check('97400000-0000-4000-8000-0000000000e0', 'FREEMOBI', null)$$,
  '42501', 'eva_product_sale_access_denied', 'sem capacidade não consulta venda');
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97400000-0000-4000-8000-0000000000a1"}', true);
select is(jsonb_array_length(public.eva_product_proposals_list('97400000-0000-4000-8000-0000000000e0', 'FREEMOBI')), 1,
  'vendedor lista a proposta');
reset role;

select * from finish();
rollback;
