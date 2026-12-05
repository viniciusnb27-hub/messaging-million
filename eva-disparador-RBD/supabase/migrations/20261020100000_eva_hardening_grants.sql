-- Supabase audit 2026-10-17, item A2: the anonymous API role and the logged-in
-- role kept the platform's default "everything" grants on the public schema, so
-- RLS was the only guard, and every new table was born the same way.
--
-- Behaviour-neutral for the app:
-- * anon has no RLS policy that returns or accepts a row in public, and the
--   PostgREST pre-request hook already refuses anonymous data requests. anon
--   keeps EXECUTE only on the two functions PostgREST must run for every
--   request: the hook itself (public.eva_enforce_patient_data_api) and the
--   patient session gate it calls (public.eva_patient_auth_session_gate).
-- * authenticated keeps SELECT/INSERT/UPDATE/DELETE (RLS still decides rows) and
--   loses only TRUNCATE, TRIGGER, REFERENCES (and MAINTAIN on Postgres 17),
--   which no browser flow uses and which RLS does not filter (TRUNCATE skips it).
-- * Functions that were executable through PUBLIC are granted explicitly to
--   authenticated, service_role and supabase_auth_admin first, so only anon
--   loses them. Extension functions are left as they are.
-- Catalog-driven on purpose: production has objects that are not in this
-- repository, and both must end in the same state.
begin;

do $hardening$
declare
  v_row record;
  v_kind text;
  v_anon_allowed regprocedure[] := array_remove(array[
    to_regprocedure('public.eva_patient_auth_session_gate()'),
    to_regprocedure('public.eva_enforce_patient_data_api()')
  ], null);
  v_keep_roles text;
begin
  -- 1) anon: no table, view, sequence or column privilege in public.
  revoke all on all tables in schema public from anon;
  revoke all on all sequences in schema public from anon;
  for v_row in
    select distinct table_name, column_name
    from information_schema.column_privileges
    where grantee = 'anon' and table_schema = 'public'
  loop
    execute format('revoke all (%I) on public.%I from anon', v_row.column_name, v_row.table_name);
  end loop;

  -- 2) authenticated (and anon, for completeness): no TRUNCATE/TRIGGER/REFERENCES.
  revoke truncate, trigger, references on all tables in schema public from anon, authenticated;
  if current_setting('server_version_num')::integer >= 170000 then
    execute 'revoke maintain on all tables in schema public from anon, authenticated';
  end if;

  -- 3) Functions. The roles that may have relied on PUBLIC keep their access.
  select string_agg(quote_ident(rolname), ', ' order by rolname) into v_keep_roles
  from pg_roles
  where rolname in ('authenticated', 'service_role', 'supabase_auth_admin');

  for v_row in
    select p.oid::regprocedure as fn, p.prokind,
      p.proacl is null or exists (
        select 1 from aclexplode(p.proacl) a
        where a.grantee = 0 and a.privilege_type = 'EXECUTE'
      ) as public_can_execute
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and pg_has_role(current_user, p.proowner, 'USAGE')
      and not exists (
        select 1 from pg_depend d
        where d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e'
      )
  loop
    v_kind := case when v_row.prokind = 'p' then 'procedure' else 'function' end;
    if v_row.public_can_execute then
      execute format('grant execute on %s %s to %s', v_kind, v_row.fn, v_keep_roles);
      execute format('revoke execute on %s %s from public', v_kind, v_row.fn);
    end if;
    if v_row.fn = any(v_anon_allowed) then
      execute format('grant execute on %s %s to anon', v_kind, v_row.fn);
    else
      execute format('revoke execute on %s %s from anon', v_kind, v_row.fn);
    end if;
  end loop;

  -- 3b) Every function a public RLS policy for logged-in users calls must be
  --     executable by authenticated, or the read fails with "permission denied
  --     for function" instead of returning the rows RLS allows. Some private
  --     helpers were revoked from authenticated while a policy still used them
  --     (eva_current_client_id, eva_live_map_can_read). Private has no USAGE
  --     for authenticated, so this does not make them callable through the API.
  for v_row in
    select distinct p.oid::regprocedure as fn
    from pg_policy pol
    join pg_class cls on cls.oid = pol.polrelid
    join pg_namespace nsp on nsp.oid = cls.relnamespace
    join pg_depend dep on dep.classid = 'pg_policy'::regclass and dep.objid = pol.oid
      and dep.refclassid = 'pg_proc'::regclass
    join pg_proc p on p.oid = dep.refobjid
    where nsp.nspname = 'public'
      and (0::oid = any(pol.polroles) or 'authenticated'::regrole::oid = any(pol.polroles))
      and not has_function_privilege('authenticated', p.oid, 'EXECUTE')
      and pg_has_role(current_user, p.proowner, 'USAGE')
  loop
    execute format('grant execute on function %s to authenticated', v_row.fn);
    raise notice 'eva_hardening: authenticated may now run RLS helper %', v_row.fn;
  end loop;

  -- 4) New objects in public are no longer born open to anon, nor with
  --    TRUNCATE/TRIGGER/REFERENCES for authenticated. Postgres still gives
  --    PUBLIC execute on new functions: migrations keep the house rule
  --    "revoke all on function ... from public, anon" (pgTAP checks it).
  alter default privileges for role postgres in schema public revoke all on tables from anon;
  alter default privileges for role postgres in schema public revoke all on sequences from anon;
  alter default privileges for role postgres in schema public revoke all on functions from anon;
  alter default privileges for role postgres in schema public
    revoke truncate, trigger, references on tables from authenticated;
  if current_setting('server_version_num')::integer >= 170000 then
    execute 'alter default privileges for role postgres in schema public revoke maintain on tables from anon, authenticated';
  end if;
  if to_regrole('supabase_admin') is not null
    and pg_has_role(current_user, to_regrole('supabase_admin'), 'MEMBER') then
    alter default privileges for role supabase_admin in schema public revoke all on tables from anon;
    alter default privileges for role supabase_admin in schema public revoke all on sequences from anon;
    alter default privileges for role supabase_admin in schema public revoke all on functions from anon;
    alter default privileges for role supabase_admin in schema public
      revoke truncate, trigger, references on tables from authenticated;
    if current_setting('server_version_num')::integer >= 170000 then
      execute 'alter default privileges for role supabase_admin in schema public revoke maintain on tables from anon, authenticated';
    end if;
  else
    raise notice 'eva_hardening: not a member of supabase_admin; its default privileges are unchanged';
  end if;
end;
$hardening$;

commit;
