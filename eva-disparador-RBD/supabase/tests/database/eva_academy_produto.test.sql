begin;
create extension if not exists pgtap with schema extensions;
select plan(8);

select is(
  (select count(*)::integer from public.eva_products where code = 'ACADEMY'),
  1, 'ACADEMY existe uma vez em eva_products');
select is(
  (select status from public.eva_products where code = 'ACADEMY'),
  'active', 'ACADEMY ativo');
select is(
  (select launch_mode || ' ' || launch_path from public.eva_products where code = 'ACADEMY'),
  'internal /academy', 'ACADEMY abre dentro da EVA');
select ok(
  (select not sales_enabled and not billing_enabled and not commission_enabled
    from public.eva_products where code = 'ACADEMY'),
  'venda, cobranca e comissao do ACADEMY desligadas');
select is(
  (select metadata->'tenancy'->>'tenant' from public.eva_products where code = 'ACADEMY'),
  'crm_empresas', 'tenant do ACADEMY e a empresa cliente');
select is(
  (select (metadata->'externalEffects'->>'leadReleaseGate')::boolean from public.eva_products where code = 'ACADEMY'),
  false, 'trava de leads segue desligada');
select is(
  private.eva_product_capability((select id from public.eva_products where code = 'ACADEMY'), 'open'),
  'product.academy.open', 'capacidade product.academy.open vem do registro central');
select is(
  (select count(*)::integer from academy.eva_lead_release_policies),
  0, 'nenhuma politica de liberacao de leads criada');

select * from finish();
rollback;
