begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- Portfólio: os quatro produtos vendidos e o Academy (produto interno da EVA, #707).
select set_eq(
  $$select code from public.eva_products where (metadata ->> 'portfolio')::boolean$$,
  array['MOBIMEDICAL', 'MOBIPEDIDOS', 'FREEMOBI', 'CRUZEIRO_LIFE', 'ACADEMY'],
  'Portfólio = MobiMedical, MobiPedidos, FreeMobi, Cruzeiro Life e Academy'
);
select is(
  (select metadata ->> 'portfolio' from public.eva_products where code = 'GESTORFLOW'),
  'false',
  'GestorFlow (motor) fica fora do Portfólio'
);
select is(
  (select metadata ->> 'portfolio' from public.eva_products where code = 'PRECIFICA_KM'),
  'false',
  'Precifica Km fica fora do Portfólio'
);

-- Cardápio Digital é apelido do MobiPedidos.
select is(
  (select metadata ->> 'aliasOf' from public.eva_products where code = 'CARDAPIO_DIGITAL'),
  'MOBIPEDIDOS',
  'CARDAPIO_DIGITAL aponta para MOBIPEDIDOS'
);
select is(
  (select metadata ->> 'portfolio' from public.eva_products where code = 'CARDAPIO_DIGITAL'),
  'false',
  'CARDAPIO_DIGITAL não aparece como produto'
);
select is((select name from public.eva_products where code = 'FREEMOBI'), 'FreeMobi', 'nome FreeMobi');

-- Apelidos no schema private.
select is(
  (select p.code from private.eva_product_code_aliases a join public.eva_products p on p.id = a.product_id
   where a.alias = 'PRECIFICAKM'),
  'PRECIFICA_KM',
  'PRECIFICAKM aponta para PRECIFICA_KM'
);
select ok(
  not has_table_privilege('authenticated', 'private.eva_product_code_aliases', 'SELECT'),
  'authenticated continua sem ler os apelidos'
);

-- Linhas de campanha ganham o produto, sem perder a leitura que já existia.
select has_column('public', 'eva_product_catalog', 'product_id', 'catálogo de campanha tem product_id');
select ok(
  has_column_privilege('authenticated', 'public.eva_product_catalog', 'product_id', 'SELECT'),
  'authenticated lê product_id como lia o resto da linha'
);
insert into public.eva_product_catalog(product_key, name, product_id)
select 'teste_canonical_lists', 'Teste', id from public.eva_products where code = 'MOBIMEDICAL';
select is(
  (select p.code from public.eva_product_catalog c join public.eva_products p on p.id = c.product_id
   where c.product_key = 'teste_canonical_lists'),
  'MOBIMEDICAL',
  'linha de campanha aponta para o produto canônico'
);
select throws_ok(
  $$update public.eva_product_catalog set product_id = gen_random_uuid() where product_key = 'teste_canonical_lists'$$,
  '23503',
  null,
  'product_id só aceita produto existente'
);

select * from finish();
rollback;
