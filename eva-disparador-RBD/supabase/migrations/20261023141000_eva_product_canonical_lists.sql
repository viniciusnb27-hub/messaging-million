-- eva_product_canonical_lists_20261022: um produto, um código, também nas listas soltas.
--
-- O C-Level mostra um produto de cada: MobiMedical, MobiPedidos, FreeMobi e Cruzeiro Life.
-- Esta migration só acrescenta e marca; não apaga linha, não muda status, venda, cobrança,
-- broker nem GRANT.
--
-- 1. public.eva_product_catalog (linhas de campanha do CRM) ganha product_id. As duas linhas
--    de telemedicina (empresarial e pessoal) são da MobiMedical, não produtos à parte.
--    Corrige também o nome gravado com codificação quebrada ("Â·" no lugar de "·").
-- 2. public.eva_products.metadata.portfolio diz quem aparece no Portfólio: true para os
--    quatro produtos vendidos, false para o resto (GESTORFLOW é o motor do Cruzeiro Life e
--    do Celomar; PRECIFICA_KM aguarda decisão do dono; CARDAPIO_DIGITAL é apelido).
-- 3. A linha legada CARDAPIO_DIGITAL ganha metadata.aliasOf = MOBIPEDIDOS (o authenticated
--    não lê o schema private, onde fica o apelido).
-- 4. Nome "FreeMobi" (a linha antiga dizia "Freemobi").
-- 5. Apelido PRECIFICAKM (funis e dispositivos, 20260909) -> PRECIFICA_KM.

begin;

alter table public.eva_product_catalog
  add column if not exists product_id uuid references public.eva_products(id) on delete restrict;

create index if not exists eva_product_catalog_product_id_idx
  on public.eva_product_catalog(product_id);

comment on column public.eva_product_catalog.product_id is
  'Produto canônico (public.eva_products) desta linha de campanha. Nulo = ainda sem produto.';

update public.eva_product_catalog catalog
set product_id = product.id
from public.eva_products product
where product.code = 'MOBIMEDICAL'
  and catalog.product_id is null
  and catalog.product_key in ('mobi_telemedicina_empresarial', 'mobi_telemedicina_pessoal');

-- chr(194) || chr(183) = "Â·" (UTF-8 de "·" lido como Latin-1).
update public.eva_product_catalog
set name = replace(name, chr(194) || chr(183), chr(183))
where position(chr(194) || chr(183) in name) > 0;

update public.eva_products
set metadata = metadata || jsonb_build_object(
      'portfolio', code in ('MOBIMEDICAL', 'MOBIPEDIDOS', 'FREEMOBI', 'CRUZEIRO_LIFE')
    ),
    updated_at = now()
where not (metadata ? 'portfolio');

update public.eva_products legacy
set metadata = legacy.metadata || jsonb_build_object('aliasOf', 'MOBIPEDIDOS'),
    updated_at = now()
where legacy.code = 'CARDAPIO_DIGITAL'
  and not (legacy.metadata ? 'aliasOf')
  and exists (select 1 from public.eva_products canonical where canonical.code = 'MOBIPEDIDOS');

update public.eva_products
set name = 'FreeMobi', updated_at = now()
where code = 'FREEMOBI' and name = 'Freemobi';

-- A tabela de apelidos nasce em 20261021001000 (registro de produtos), que pode ir para
-- prod depois desta; sem ela, o apelido fica para quando ela existir.
do $$
begin
  if to_regclass('private.eva_product_code_aliases') is not null then
    insert into private.eva_product_code_aliases(alias, product_id, reason)
    select 'PRECIFICAKM', product.id, 'Código dos funis e dispositivos (20260909) para o Precifica Km.'
    from public.eva_products product
    where product.code = 'PRECIFICA_KM'
    on conflict (alias) do nothing;
  end if;
end;
$$;

commit;
