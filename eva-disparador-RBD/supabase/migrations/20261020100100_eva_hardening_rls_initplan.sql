-- Supabase audit 2026-10-17, item A3 (advisor auth_rls_initplan): RLS policies
-- that call auth.uid(), auth.jwt(), auth.role(), auth.email() or read the
-- request JWT setting "loose" make Postgres recompute the caller for every row.
-- Wrapping the call in a scalar sub-select, (select auth.uid()), makes it run
-- once per statement. The value is the same within one statement, so each
-- policy keeps exactly the same meaning; only the plan gets cheaper.
--
-- Catalog-driven on purpose: production has policies that are not in this
-- repository (crm_tenant_isolation, eva_portal_session_realtime_select, ...).
-- Every expression is deparsed with search_path = pg_catalog, so every name
-- comes out schema-qualified and parses back to the same objects; only the
-- auth calls are wrapped. ALTER POLICY keeps the policy name, command, roles
-- and permissive/restrictive mode. A single failure aborts the whole file.
begin;

do $initplan$
declare
  v_row record;
  v_using text;
  v_check text;
  v_sql text;
  v_count integer := 0;
  -- A call already inside "( SELECT auth.x() AS x)" is left alone.
  c_auth constant text := '(?<!SELECT )(auth\.(uid|jwt|role|email)\(\))';
  c_setting constant text :=
    '(?<!SELECT )(current_setting\(''request\.jwt\.claim[a-z_.]*''::text(, true)?\))';
begin
  perform set_config('search_path', 'pg_catalog', true);

  for v_row in
    select pol.polname, cls.oid as rel, cls.relname,
      pg_get_expr(pol.polqual, pol.polrelid) as using_expr,
      pg_get_expr(pol.polwithcheck, pol.polrelid) as check_expr
    from pg_policy pol
    join pg_class cls on cls.oid = pol.polrelid
    join pg_namespace nsp on nsp.oid = cls.relnamespace
    where nsp.nspname = 'public'
      and pg_has_role(current_user, cls.relowner, 'USAGE')
    order by cls.relname, pol.polname
  loop
    v_using := regexp_replace(
      regexp_replace(v_row.using_expr, c_auth, '(select \1)', 'g'), c_setting, '(select \1)', 'g');
    v_check := regexp_replace(
      regexp_replace(v_row.check_expr, c_auth, '(select \1)', 'g'), c_setting, '(select \1)', 'g');

    if v_using is not distinct from v_row.using_expr
       and v_check is not distinct from v_row.check_expr then
      continue;
    end if;

    v_sql := format('alter policy %I on public.%I', v_row.polname, v_row.relname);
    if v_using is not null then
      v_sql := v_sql || format(' using (%s)', v_using);
    end if;
    if v_check is not null then
      v_sql := v_sql || format(' with check (%s)', v_check);
    end if;
    execute v_sql;
    v_count := v_count + 1;
  end loop;

  raise notice 'eva_hardening: % RLS policies now evaluate the caller once per statement', v_count;
end;
$initplan$;

commit;
