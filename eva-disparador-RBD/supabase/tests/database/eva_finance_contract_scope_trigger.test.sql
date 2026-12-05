-- Synthetic, rollback-only: the shared scope trigger accepts contract items and sales
-- allocations and keeps each table's rule (20261023142200). No provider call, no production data.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

insert into auth.users(id,aud,role,created_at,updated_at) values
 ('a0d10000-0000-4000-8000-000000000001','authenticated','authenticated',now(),now()),
 ('a0d10000-0000-4000-8000-000000000002','authenticated','authenticated',now(),now());
insert into public.profiles(id,name,active) values
 ('a0d10000-0000-4000-8000-000000000001','Synthetic scope seller',true),
 ('a0d10000-0000-4000-8000-000000000002','Synthetic outsider',true)
 on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active) values
 ('a0d20000-0000-4000-8000-000000000001','Scope test','scope-test',true),
 ('a0d20000-0000-4000-8000-000000000002','Scope other','scope-other',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
 ('a0d20000-0000-4000-8000-000000000001','a0d10000-0000-4000-8000-000000000001','seller',true);
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active';
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,document,legacy_source,legacy_id) values
 ('a0d30000-0000-4000-8000-000000000001','a0d20000-0000-4000-8000-000000000001','company','Synthetic Scope Ltda','11222333000181','scope-fixture','company');
select set_config('request.jwt.claim.role','service_role',true);
insert into public.eva_product_catalog(product_key,name) values('mobimedical','MobiMedical') on conflict do nothing;
insert into public.eva_finance_offers(id,empresa_id,product_key,name,billing_interval,amount_cents,active,legacy_source,legacy_id,sale_product_id) values
 ('a0d40000-0000-4000-8000-000000000001','a0d20000-0000-4000-8000-000000000001','mobimedical','Synthetic monthly','monthly',10000,true,
  'scope-fixture','monthly',(select id from public.eva_products where code='MOBIMEDICAL')),
 ('a0d40000-0000-4000-8000-000000000002','a0d20000-0000-4000-8000-000000000002','mobimedical','Other monthly','monthly',10000,true,
  'scope-fixture','other-monthly',(select id from public.eva_products where code='MOBIMEDICAL'));
select set_config('request.jwt.claim.role','',true);
insert into public.eva_finance_contracts(id,empresa_id,customer_id,offer_id,contract_number,status,gross_amount_cents,seller_user_id,legacy_source,legacy_id)
 values('a0d50000-0000-4000-8000-000000000001','a0d20000-0000-4000-8000-000000000001','a0d30000-0000-4000-8000-000000000001',
  'a0d40000-0000-4000-8000-000000000001','scope-fixture-1','active',10000,'a0d10000-0000-4000-8000-000000000001','scope-fixture','contract:1');

-- Contract items: the trigger must not read allocation-only fields.
select lives_ok($$
  insert into public.eva_finance_contract_items(id,empresa_id,contract_id,offer_id,description,quantity,unit_amount_cents,total_amount_cents)
  values('a0d60000-0000-4000-8000-000000000001','a0d20000-0000-4000-8000-000000000001','a0d50000-0000-4000-8000-000000000001',
    'a0d40000-0000-4000-8000-000000000001','Synthetic item',1,10000,10000)
$$,'a contract item with an offer of the same company is inserted');
select lives_ok($$
  update public.eva_finance_contract_items set quantity=2,total_amount_cents=20000
  where id='a0d60000-0000-4000-8000-000000000001'
$$,'a contract item is updated');
select lives_ok($$
  insert into public.eva_finance_contract_items(empresa_id,contract_id,description,quantity,unit_amount_cents,total_amount_cents)
  values('a0d20000-0000-4000-8000-000000000001','a0d50000-0000-4000-8000-000000000001','Item without offer',1,500,500)
$$,'a contract item without offer is inserted');
select throws_ok($$
  insert into public.eva_finance_contract_items(empresa_id,contract_id,offer_id,description,quantity,unit_amount_cents,total_amount_cents)
  values('a0d20000-0000-4000-8000-000000000001','a0d50000-0000-4000-8000-000000000001',
    'a0d40000-0000-4000-8000-000000000002','Foreign offer',1,10000,10000)
$$,'P0001','Oferta deve pertencer à mesma empresa','a contract item with an offer of another company is refused');
select throws_ok($$
  insert into public.eva_finance_contract_items(empresa_id,contract_id,description,quantity,unit_amount_cents,total_amount_cents)
  values('a0d20000-0000-4000-8000-000000000002','a0d50000-0000-4000-8000-000000000001','Foreign contract',1,100,100)
$$,'P0001','Contrato deve pertencer à mesma empresa','a contract item of another company is refused');

-- Sales allocations: the membership rule still holds.
select lives_ok($$
  insert into public.eva_finance_sales_allocations(empresa_id,contract_id,beneficiary_user_id,beneficiary_role,calculation_basis,
    rate_bps,payout_installments,total_entitlement_cents)
  values('a0d20000-0000-4000-8000-000000000001','a0d50000-0000-4000-8000-000000000001','a0d10000-0000-4000-8000-000000000001',
    'seller','gross_receivable',1000,1,1000)
$$,'an allocation for an active member is inserted');
select throws_ok($$
  insert into public.eva_finance_sales_allocations(empresa_id,contract_id,beneficiary_user_id,beneficiary_role,calculation_basis,
    rate_bps,payout_installments,total_entitlement_cents)
  values('a0d20000-0000-4000-8000-000000000001','a0d50000-0000-4000-8000-000000000001','a0d10000-0000-4000-8000-000000000002',
    'supervisor','gross_receivable',500,1,500)
$$,'P0001','Beneficiário não possui acesso ativo à empresa','an allocation for a non-member is refused');

select ok(not has_function_privilege('authenticated','private.eva_finance_validate_contract_scope()','execute'),
  'the scope trigger function has no authenticated grant');

select * from finish();
rollback;
