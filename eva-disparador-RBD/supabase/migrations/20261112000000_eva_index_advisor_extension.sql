-- Habilita index_advisor (e hypopg, dependência) para sugerir índices.
-- Aditiva: só extensões, sem tabela, RPC nova, cron ou dado. Uso: ver docs/qualidade/index-advisor-relatorio.md.
create extension if not exists hypopg with schema extensions;
create extension if not exists index_advisor with schema extensions;

-- Funções das duas extensões: EXECUTE só para service_role (nunca public, anon ou authenticated).
do $$
declare
  r record;
begin
  for r in
    select p.oid::regprocedure as fn
    from pg_depend d
    join pg_extension e on e.oid = d.refobjid and e.extname in ('hypopg', 'index_advisor')
    join pg_proc p on p.oid = d.objid
    where d.classid = 'pg_proc'::regclass
      and d.refclassid = 'pg_extension'::regclass
      and d.deptype = 'e'
  loop
    execute format('revoke all on function %s from public, anon, authenticated', r.fn);
    execute format('grant execute on function %s to service_role', r.fn);
  end loop;
end
$$;

-- Views e demais relações das duas extensões (ex.: hypopg_list_indexes): leitura só para service_role.
do $$
declare
  r record;
begin
  for r in
    select c.oid::regclass as rel
    from pg_depend d
    join pg_extension e on e.oid = d.refobjid and e.extname in ('hypopg', 'index_advisor')
    join pg_class c on c.oid = d.objid
    where d.classid = 'pg_class'::regclass
      and d.refclassid = 'pg_extension'::regclass
      and d.deptype = 'e'
      and c.relkind in ('r', 'v', 'm', 'S')
  loop
    execute format('revoke all on %s from public, anon, authenticated', r.rel);
    execute format('grant select on %s to service_role', r.rel);
  end loop;
end
$$;
