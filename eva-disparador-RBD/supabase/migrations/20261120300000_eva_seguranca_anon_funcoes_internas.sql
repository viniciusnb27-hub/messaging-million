-- eva_seguranca_anon_funcoes_internas_20261120 (leva única, frente segurança). Auditoria
-- AUDITORIA-SEGURANCA-LGPD.md (A4, "funções poderosas") e plano V2 (V8): o anônimo não deve
-- executar nada que não precise.
--
-- Conferido em produção em 14/11/2026 (só leitura):
-- * Tabelas: o anon já não tem privilégio em nenhuma tabela de public, gestor e pedidos
--   (20261020100000 e 20261024250000). Só restam os schemas da plataforma (storage, realtime,
--   extensions, graphql), que o Supabase administra e ficam como estão.
-- * Funções de public, gestor e pedidos: o anon só executa a lista revisada (hook do PostgREST,
--   portão da sessão do paciente, vitrine, rastreio e runtime do GestorFlow). Nada muda ali.
-- * Funções dos schemas internos (private, gestor_private, pedidos_private): 53 ainda eram
--   executáveis pelo anon, quase todas pelo EXECUTE implícito do PUBLIC (funções criadas sem a
--   regra da casa "revoke all ... from public, anon"). O anon não tem USAGE nesses schemas, então
--   hoje não alcança nenhuma delas pela API; aqui sai a segunda barreira que faltava.
--
-- Neutro para o app: quem dependia do PUBLIC (authenticated, service_role, supabase_auth_admin,
-- academy_app e os papéis internos da plataforma) ganha o GRANT explícito ANTES de o PUBLIC sair,
-- então só o anon perde. Fica com o anon só pedidos_private.current_user_id(), que as policies do
-- MobiPedidos chamam. Gatilhos não dependem de EXECUTE do papel que grava. Funções de extensão e
-- de outros donos ficam como estão. Guiado pelo catálogo de propósito: produção tem objetos que
-- não estão no repositório, e os dois terminam no mesmo estado. Sem dado de cliente.
begin;

do $seguranca$
declare
  v_row record;
  v_kind text;
  v_keep_roles text;
  v_anon_allowed regprocedure[] := array_remove(array[
    to_regprocedure('pedidos_private.current_user_id()')
  ], null);
  v_closed integer := 0;
begin
  -- Papéis que podiam contar com o PUBLIC: todos, menos o anon, o authenticator (só troca de
  -- papel), os pg_* e qualquer papel do qual o anon seja membro (senão o anon herdaria de volta).
  select string_agg(quote_ident(r.rolname), ', ' order by r.rolname) into v_keep_roles
  from pg_roles r
  where r.rolname not like 'pg\_%'
    and r.rolname not in ('anon', 'authenticator', 'public')
    and not pg_has_role('anon', r.oid, 'MEMBER');
  if v_keep_roles is null then
    raise exception 'eva_seguranca: nenhum papel para manter o EXECUTE' using errcode = '55000';
  end if;

  for v_row in
    select p.oid::regprocedure as fn, p.prokind,
      p.proacl is null or exists (
        select 1 from aclexplode(p.proacl) a
        where a.grantee = 0 and a.privilege_type = 'EXECUTE'
      ) as public_can_execute
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname in ('private', 'gestor_private', 'pedidos_private')
      and p.prokind in ('f', 'p')
      and pg_has_role(current_user, p.proowner, 'USAGE')
      and has_function_privilege('anon', p.oid, 'EXECUTE')
      and not exists (
        select 1 from pg_depend d
        where d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e'
      )
  loop
    if v_row.fn = any(v_anon_allowed) then
      continue;
    end if;
    v_kind := case when v_row.prokind = 'p' then 'procedure' else 'function' end;
    if v_row.public_can_execute then
      execute format('grant execute on %s %s to %s', v_kind, v_row.fn, v_keep_roles);
      execute format('revoke execute on %s %s from public', v_kind, v_row.fn);
    end if;
    execute format('revoke execute on %s %s from anon', v_kind, v_row.fn);
    v_closed := v_closed + 1;
  end loop;

  raise notice 'eva_seguranca: anon deixou de executar % funções internas', v_closed;
end;
$seguranca$;

commit;
