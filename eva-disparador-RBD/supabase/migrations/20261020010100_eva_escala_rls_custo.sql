-- Scale readiness for 60k customers (escala 60 mil): RLS cost, same access.
-- Measured on a local Postgres 17 seeded with 100k conversations and 500k
-- messages, with the prod policies and helper functions: an admin listing
-- 200 conversations took 528 ms and counting the messages of 200
-- conversations took 9.2 s (a seller passed the 8 s statement timeout).
-- Postgres evaluates a function call in a policy once per row unless it is a
-- scalar subquery (an "initplan"). The hot policies called, per row:
--   * eva_patient_auth_session_gate() (plpgsql, several lookups),
--   * eva_profile_is_active(auth.uid()), has_role(auth.uid(), role),
--   * eva_portal_enforcement_enabled() / eva_is_portal_session(auth.uid(), jwt),
--   * crm_has_empresa_access(empresa_id) (plpgsql, ~6 lookups).
-- None of the first four reads the row, so each is wrapped in (select ...) and
-- runs once per statement. crm_has_empresa_access(empresa_id) is replaced by
-- empresa_id = any(<the actor's accessible empresas>), computed once per
-- statement by private.crm_accessible_empresa_ids(), which returns exactly
-- {e in crm_empresas : crm_has_empresa_access(e)}; this is applied only where
-- empresa_id is NOT NULL with a foreign key to crm_empresas, so every row's
-- empresa is in that set's domain. Result locally: 528 -> 7 ms, 9.2 s -> 38 ms.
-- Who can read or write what does not change: only the evaluation strategy.
-- Each policy is rewritten in place (ALTER POLICY keeps name, command, roles
-- and permissive/restrictive), only on the exact deparsed fragments below.
begin;

set local search_path = public, extensions;

-- The accessible-empresa set must stay the set form of crm_has_empresa_access;
-- refuse to run against a different body than the one this was derived from.
do $$
declare
  v_def text := pg_catalog.pg_get_functiondef('private.crm_has_empresa_access(uuid)'::regprocedure);
begin
  if position('v_user_id uuid := private.eva_resolve_profile_user_id(auth.uid());' in v_def) = 0
    or position('private.has_role(v_user_id, ''admin''::public.app_role)' in v_def) = 0
    or position('membership.empresa_id = p_empresa_id' in v_def) = 0
    or position('private.eva_is_active_single_owner(v_user_id)' in v_def) = 0
    or position('empresa.id = p_empresa_id and empresa.active' in v_def) = 0 then
    raise exception 'crm_has_empresa_access changed; re-derive private.crm_accessible_empresa_ids';
  end if;
end $$;

-- Set form of private.crm_has_empresa_access(p_empresa_id). Keep both in sync.
create function private.crm_accessible_empresa_ids()
returns uuid[]
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := private.eva_resolve_profile_user_id(auth.uid());
  v_single_owner boolean;
begin
  if v_user_id is null or not private.eva_profile_is_active(v_user_id) then
    return '{}'::uuid[];
  end if;
  if private.has_role(v_user_id, 'admin'::public.app_role) then
    return array(select empresa.id from public.crm_empresas empresa);
  end if;
  v_single_owner := private.eva_is_active_single_owner(v_user_id);
  return array(
    select empresa.id from public.crm_empresas empresa
    where exists (
        select 1 from public.crm_empresa_members membership
        where membership.empresa_id = empresa.id
          and membership.user_id = v_user_id
          and membership.active)
      or (v_single_owner and empresa.active));
end;
$$;
revoke all on function private.crm_accessible_empresa_ids() from public, anon;
grant execute on function private.crm_accessible_empresa_ids() to authenticated, service_role;

create function private.eva_escala_rls_rewrite(p_expr text, p_table regclass)
returns text
language plpgsql
set search_path = public, extensions
as $$
declare
  v text := p_expr;
  v_empresa_fk boolean;
begin
  if v is null then
    return null;
  end if;
  -- Row-independent calls become initplans (skipped when already wrapped).
  v := regexp_replace(v, '(?<!SELECT )eva_patient_auth_session_gate\(\)',
    '( SELECT eva_patient_auth_session_gate() AS eva_patient_auth_session_gate)', 'g');
  v := regexp_replace(v, '(?<!SELECT )private\.eva_profile_is_active\(\( SELECT auth\.uid\(\) AS uid\)\)',
    '( SELECT private.eva_profile_is_active(( SELECT auth.uid() AS uid)) AS eva_profile_is_active)', 'g');
  v := regexp_replace(v, '\(NOT private\.eva_portal_enforcement_enabled\(\)\)',
    '(NOT ( SELECT private.eva_portal_enforcement_enabled() AS eva_portal_enforcement_enabled))', 'g');
  v := regexp_replace(v, '(?<!SELECT )private\.eva_is_portal_session\(auth\.uid\(\), \(auth\.jwt\(\) ->> ''session_id''::text\)\)',
    '( SELECT private.eva_is_portal_session(( SELECT auth.uid() AS uid), (( SELECT auth.jwt() AS jwt) ->> ''session_id''::text)) AS eva_is_portal_session)', 'g');
  v := regexp_replace(v, '(?<!SELECT )private\.has_role\(\( SELECT \( SELECT \( SELECT auth\.uid\(\) AS uid\) AS uid\) AS uid\), (''[a-z_]+''::app_role)\)',
    '( SELECT private.has_role(( SELECT auth.uid() AS uid), \1) AS has_role)', 'g');
  v := regexp_replace(v, '(?<!SELECT )private\.has_role\(\( SELECT auth\.uid\(\) AS uid\), (''[a-z_]+''::app_role)\)',
    '( SELECT private.has_role(( SELECT auth.uid() AS uid), \1) AS has_role)', 'g');
  -- Tenant isolation by the actor's accessible empresa set, only where every
  -- row has an empresa that exists in crm_empresas.
  select exists (
    select 1
    from pg_catalog.pg_constraint fk
    join pg_catalog.pg_attribute a on a.attrelid = fk.conrelid and a.attnum = fk.conkey[1]
    where fk.contype = 'f' and fk.conrelid = p_table
      and fk.confrelid = 'public.crm_empresas'::regclass
      and array_length(fk.conkey, 1) = 1 and a.attname = 'empresa_id' and a.attnotnull
  ) into v_empresa_fk;
  if v_empresa_fk then
    v := replace(v, 'private.crm_has_empresa_access(empresa_id)',
      '(empresa_id = ANY (((SELECT private.crm_accessible_empresa_ids() AS crm_accessible_empresa_ids))::uuid[]))');
  end if;
  if p_table = 'public.messages'::regclass then
    -- messages has no empresa_id; its policies reach it through the
    -- conversation (conversations.empresa_id is NOT NULL with that foreign key).
    v := replace(v, 'FROM conversations conversation
  WHERE ((conversation.id = messages.conversation_id) AND private.crm_has_empresa_access(conversation.empresa_id))',
      'FROM conversations conversation
  WHERE ((conversation.id = messages.conversation_id) AND (conversation.empresa_id = ANY (((SELECT private.crm_accessible_empresa_ids() AS crm_accessible_empresa_ids))::uuid[])))');
  end if;
  return v;
end;
$$;

do $$
declare
  p record;
  v_qual text;
  v_check text;
  v_new_qual text;
  v_new_check text;
  v_changed integer := 0;
  v_before integer;
begin
  select count(*) into v_before from pg_catalog.pg_policy;
  for p in
    select pol.polname, pol.polrelid, pol.polcmd,
      pg_catalog.pg_get_expr(pol.polqual, pol.polrelid) as qual,
      pg_catalog.pg_get_expr(pol.polwithcheck, pol.polrelid) as with_check
    from pg_catalog.pg_policy pol
    join pg_catalog.pg_class c on c.oid = pol.polrelid
    where c.relnamespace in ('public'::regnamespace, 'private'::regnamespace)
  loop
    v_new_qual := private.eva_escala_rls_rewrite(p.qual, p.polrelid);
    v_new_check := private.eva_escala_rls_rewrite(p.with_check, p.polrelid);
    if v_new_qual is distinct from p.qual and v_new_check is distinct from p.with_check then
      execute format('alter policy %I on %s using (%s) with check (%s)', p.polname, p.polrelid::regclass, v_new_qual, v_new_check);
    elsif v_new_qual is distinct from p.qual then
      execute format('alter policy %I on %s using (%s)', p.polname, p.polrelid::regclass, v_new_qual);
    elsif v_new_check is distinct from p.with_check then
      execute format('alter policy %I on %s with check (%s)', p.polname, p.polrelid::regclass, v_new_check);
    else
      continue;
    end if;
    v_changed := v_changed + 1;
  end loop;
  if (select count(*) from pg_catalog.pg_policy) <> v_before then
    raise exception 'policy count changed during the RLS cost rewrite';
  end if;
  raise notice 'escala RLS: % policies rewritten', v_changed;
end $$;

drop function private.eva_escala_rls_rewrite(text, regclass);

commit;
