-- MobiPedidos no banco da EVA: trava de catálogo para RLS, GRANTs e SECURITY DEFINER.
-- Falha se uma migration futura criar tabela sem RLS/policy, abrir pedidos_private ao cliente,
-- criar função DEFINER sem search_path ou liberar RPC para anon fora da loja pública.

begin;
create extension if not exists pgtap with schema extensions;
select plan(6);

select is_empty(
  $$
    select n.nspname || '.' || c.relname
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname in ('pedidos', 'pedidos_private')
      and c.relkind in ('r', 'p')
      and not c.relrowsecurity
  $$,
  'every pedidos and pedidos_private table has RLS enabled'
);

select is_empty(
  $$
    select n.nspname || '.' || c.relname
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname in ('pedidos', 'pedidos_private')
      and c.relkind in ('r', 'p')
      and not exists (select 1 from pg_policy p where p.polrelid = c.oid)
  $$,
  'every pedidos and pedidos_private table has at least one policy'
);

select ok(
  not has_schema_privilege('anon', 'pedidos_private', 'USAGE')
  and not has_schema_privilege('authenticated', 'pedidos_private', 'USAGE'),
  'pedidos_private stays closed to anon and authenticated'
);

select is_empty(
  $$
    select p.oid::regprocedure::text
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname in ('pedidos', 'pedidos_private')
      and p.prosecdef
      and not exists (
        select 1 from unnest(coalesce(p.proconfig, '{}'::text[])) cfg where cfg like 'search_path=%'
      )
  $$,
  'every SECURITY DEFINER function in pedidos pins search_path'
);

select is_empty(
  $$
    select p.oid::regprocedure::text
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname in ('pedidos', 'pedidos_private')
      and exists (
        select 1
        from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
        where a.grantee = 0 and a.privilege_type = 'EXECUTE'
      )
  $$,
  'no pedidos function is executable by PUBLIC'
);

select set_eq(
  $$
    select p.oid::regprocedure::text
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'pedidos'
      and has_function_privilege('anon', p.oid, 'EXECUTE')
  $$,
  array[
    'pedidos.mobipedidos_public_storefront(text)',
    'pedidos.mobipedidos_track_order(text)'
  ],
  'anon executes only the public storefront and tracking RPCs'
);

select * from finish();
rollback;
