-- MobiPedidos no banco da EVA: RLS em todas as tabelas de pedidos_private.
--
-- pedidos_private não tem USAGE para anon/authenticated, então essas tabelas já eram
-- inalcançáveis pelo cliente. Regra da EVA: tabela nova nasce com RLS ligada e policy.
-- As RPCs SECURITY DEFINER (dono da tabela) e o service_role (BYPASSRLS) seguem iguais;
-- a policy abaixo só deixa explícito que o acesso é do service_role.
-- Sem FORCE: o dono das tabelas continua escrevendo pelas RPCs e triggers.

do $$
declare
  v_table text;
begin
  for v_table in
    select c.relname
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'pedidos_private'
      and c.relkind in ('r', 'p')
    order by c.relname
  loop
    execute format('alter table pedidos_private.%I enable row level security', v_table);
    if not exists (
      select 1
      from pg_policy p
      where p.polrelid = format('pedidos_private.%I', v_table)::regclass
    ) then
      execute format(
        'create policy %I on pedidos_private.%I for all to service_role using (true) with check (true)',
        v_table || '_service_role_only',
        v_table
      );
    end if;
  end loop;
end;
$$;

revoke all on schema pedidos_private from public, anon, authenticated;
