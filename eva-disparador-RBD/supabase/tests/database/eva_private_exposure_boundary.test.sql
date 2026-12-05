begin;

create extension if not exists pgtap with schema extensions;

select plan(5);

select ok(
  not has_schema_privilege('anon', 'private', 'USAGE')
  and not has_schema_privilege('authenticated', 'private', 'USAGE'),
  '[HIGH_RISK:private_table_exposure_grants_rpc_scope_rls_proven] browser roles have no USAGE on the private schema'
);

select ok(
  not exists (
    select 1
    from pg_class relation
    join pg_namespace namespace on namespace.oid = relation.relnamespace
    where namespace.nspname = 'private'
      and relation.relkind in ('r', 'p')
      and (
        has_table_privilege('anon', relation.oid, 'select,insert,update,delete')
        or has_table_privilege('authenticated', relation.oid, 'select,insert,update,delete')
      )
  ),
  '[HIGH_RISK:private_table_exposure_grants_rpc_scope_rls_proven] no private base table grants browser data access'
);

select ok(
  not exists (
    select 1
    from pg_class relation
    join pg_namespace namespace on namespace.oid = relation.relnamespace
    where namespace.nspname = 'public'
      and relation.relkind in ('r', 'p')
      and not relation.relrowsecurity
      and (
        has_table_privilege('anon', relation.oid, 'select,insert,update,delete')
        or has_table_privilege('authenticated', relation.oid, 'select,insert,update,delete')
      )
  ),
  '[HIGH_RISK:private_table_exposure_grants_rpc_scope_rls_proven] every browser-accessible public base table has RLS enabled'
);

select ok(
  not exists (
    select 1
    from pg_class relation
    join pg_namespace namespace on namespace.oid = relation.relnamespace
    where namespace.nspname = 'public'
      and relation.relkind in ('v', 'm')
      and (
        has_table_privilege('anon', relation.oid, 'select')
        or has_table_privilege('authenticated', relation.oid, 'select')
      )
      and not coalesce(array_to_string(relation.reloptions, ','), '') like '%security_invoker=true%'
  ),
  '[HIGH_RISK:private_table_exposure_grants_rpc_scope_rls_proven] browser-accessible public views run as security invoker'
);

select ok(
  not has_table_privilege('authenticated', 'private.eva_user_capability_overrides', 'select,insert,update,delete')
  and not has_table_privilege('anon', 'private.eva_user_capability_overrides', 'select,insert,update,delete'),
  '[HIGH_RISK:private_table_exposure_grants_rpc_scope_rls_proven] capability overrides remain unavailable to browser roles'
);

select * from finish();
rollback;
