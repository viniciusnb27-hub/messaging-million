begin;

create extension if not exists pgtap with schema extensions;

select plan(22);

-- Estrutura e permissões ----------------------------------------------------
select has_table('public', 'eva_product_plans', 'o kit de produto tem um catálogo de planos');
select ok(
  (select relrowsecurity from pg_class where oid = 'public.eva_product_plans'::regclass),
  'RLS ligada no catálogo de planos'
);
select ok(
  exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'eva_product_plans'),
  'o catálogo de planos tem policy explícita'
);
select ok(
  has_table_privilege('authenticated', 'public.eva_product_plans', 'SELECT')
  and not has_table_privilege('authenticated', 'public.eva_product_plans', 'INSERT')
  and not has_table_privilege('authenticated', 'public.eva_product_plans', 'UPDATE')
  and not has_table_privilege('authenticated', 'public.eva_product_plans', 'DELETE'),
  'o navegador só lê planos; não cria nem altera'
);
select ok(
  not has_table_privilege('anon', 'public.eva_product_plans', 'SELECT'),
  'visitante sem login não lê planos'
);
select ok(
  not (select prosecdef from pg_proc where oid = 'public.eva_product_catalog(text)'::regprocedure),
  'a leitura do catálogo é SECURITY INVOKER'
);
select ok(
  has_function_privilege('authenticated', 'public.eva_product_catalog(text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_product_catalog(text)', 'EXECUTE'),
  'só usuário logado chama a leitura do catálogo'
);

-- MOBIPEDIDOS cadastrado e bloqueado --------------------------------------
select is(
  (select status from public.eva_products where code = 'MOBIPEDIDOS'),
  'planned',
  'MobiPedidos nasce em preparação'
);
select ok(
  (select not sales_enabled and not billing_enabled and not commission_enabled
   from public.eva_products where code = 'MOBIPEDIDOS'),
  'MobiPedidos nasce com venda, cobrança e comissão desligadas'
);
select is(
  (select status from public.eva_products where code = 'MOBIMEDICAL'),
  'active',
  'a MobiMedical continua ativa (não muda com o kit)'
);

-- Planos definidos pelo dono, aprovados (20261023152100) -----------------
select is(
  (select string_agg(pl.code || ':' || pl.price_cents, ',' order by pl.sort_order)
   from public.eva_product_plans pl join public.eva_products p on p.id = pl.product_id
   where p.code = 'MOBIPEDIDOS' and coalesce(pl.metadata ->> 'kind', 'plan') <> 'module'),
  'FREE:0,COMPLETO:9990,IA:19900',
  'MobiPedidos tem Free (R$ 0), Completo (R$ 99,90) e IA (R$ 199,00)'
);
select ok(
  -- O IA foi para rascunho em 20261110500500 (a IA virou módulo); as condições seguem definidas.
  (select bool_and((pl.status = 'approved') = (pl.code <> 'IA') and pl.billing_interval = 'monthly'
                   and pl.fidelity_months = 0 and pl.setup_fee_cents = 0
                   and pl.early_termination_fee_cents is null)
   from public.eva_product_plans pl join public.eva_products p on p.id = pl.product_id
   where p.code = 'MOBIPEDIDOS' and coalesce(pl.metadata ->> 'kind', 'plan') <> 'module'),
  'Free e Completo aprovados, IA em rascunho; mensais, sem fidelidade, sem multa e sem adesão'
);
select is(
  (select pl.metadata #>> '{limits,orders_per_month}'
   from public.eva_product_plans pl join public.eva_products p on p.id = pl.product_id
   where p.code = 'MOBIPEDIDOS' and pl.code = 'FREE'),
  '50',
  'o Free tem limite de 50 pedidos por mês'
);
select ok(
  (select (pl.metadata #>> '{featureFlags,whatsapp_ai_orders}')::boolean = false
     and pl.metadata -> 'features' ? 'whatsapp_ai_orders'
   from public.eva_product_plans pl join public.eva_products p on p.id = pl.product_id
   where p.code = 'MOBIPEDIDOS' and pl.code = 'IA'),
  'o plano IA inclui o atendimento por WhatsApp, ainda desligado'
);

-- Regra do preço não definido ---------------------------------------------
insert into public.eva_product_plans(product_id, code, name)
select id, 'ESSENCIAL', 'Essencial' from public.eva_products where code = 'MOBIPEDIDOS';

select throws_ok(
  $$update public.eva_product_plans set status = 'approved' where code = 'ESSENCIAL'$$,
  '23514',
  null,
  'plano sem preço definido não pode ser aprovado'
);
select throws_ok(
  $$update public.eva_product_plans
    set status = 'approved', billing_interval = 'monthly', price_cents = 9900,
        setup_fee_cents = 0, fidelity_months = 12
    where code = 'ESSENCIAL'$$,
  '23514',
  null,
  'fidelidade sem multa definida não pode ser aprovada'
);

select set_config('request.jwt.claims', '{"role":"authenticated","sub":"97000000-0000-4000-8000-000000000001"}', true);
set local role authenticated;

select is(
  jsonb_array_length(public.eva_product_catalog('MOBIPEDIDOS') -> 0 -> 'plans'),
  6,
  'o catálogo mostra os três planos, os dois módulos de IA e o rascunho novo'
);
select ok(
  (public.eva_product_catalog('MOBIPEDIDOS') -> 0 -> 'plans' -> 3 -> 'undefinedTerms') ? 'price'
  and jsonb_array_length(public.eva_product_catalog('MOBIPEDIDOS') -> 0 -> 'plans' -> 0 -> 'undefinedTerms') = 0,
  'o catálogo diz o que falta definir no plano novo; os do dono estão completos'
);
select ok(
  not ((public.eva_product_catalog('MOBIPEDIDOS') -> 0 -> 'saleBlockers') ? 'no_approved_plan')
  and (public.eva_product_catalog('MOBIPEDIDOS') -> 0 -> 'saleBlockers') ? 'sales_disabled'
  and (public.eva_product_catalog('MOBIPEDIDOS') -> 0 -> 'saleBlockers') ? 'product_not_active',
  'com planos aprovados a venda segue bloqueada por produto em preparação e venda desligada'
);
select is(
  public.eva_product_catalog('cardapio_digital') -> 0 ->> 'code',
  'MOBIPEDIDOS',
  'o código legado CARDAPIO_DIGITAL encontra o MobiPedidos'
);
select throws_ok(
  $$insert into public.eva_product_plans(product_id, code, name)
    select id, 'HACK', 'Hack' from public.eva_products where code = 'MOBIPEDIDOS'$$,
  '42501',
  null,
  'o navegador não cria plano'
);
reset role;

-- Valores definidos aprovam ------------------------------------------------
update public.eva_product_plans
set status = 'approved', billing_interval = 'monthly', price_cents = 9900,
    setup_fee_cents = 0, fidelity_months = 12, early_termination_fee_cents = 29700
where code = 'ESSENCIAL';
select is(
  (select status from public.eva_product_plans where code = 'ESSENCIAL'),
  'approved',
  'com todas as condições definidas o plano pode ser aprovado'
);

select * from finish();
rollback;
