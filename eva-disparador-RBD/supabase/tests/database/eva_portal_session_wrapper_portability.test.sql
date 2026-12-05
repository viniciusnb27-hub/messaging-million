begin;

select plan(8);

select ok(
  to_regprocedure('public.eva_assert_portal_session_if_enforced()') is not null,
  'portal-session assertion wrapper is installed on a clean migration replay'
);

select ok(
  (select prosecdef from pg_proc where oid = 'public.eva_assert_portal_session_if_enforced()'::regprocedure),
  'portal-session assertion wrapper remains security definer'
);

select ok(
  not has_schema_privilege('authenticated', 'private', 'USAGE'),
  'authenticated callers do not receive private schema usage'
);

select is(
  public.eva_assert_portal_session_if_enforced(),
  true,
  'clean local replay permits the compatibility path when Portal enforcement is absent'
);

create or replace function private.eva_portal_enforcement_enabled()
returns boolean
language sql
stable
as $$ select true; $$;

select is(
  public.eva_assert_portal_session_if_enforced(),
  false,
  'enabled Portal enforcement without its verifier fails closed'
);

create or replace function private.eva_is_portal_session(p_user_id uuid, p_session_id text)
returns boolean
language sql
stable
as $$ select false; $$;

select is(
  public.eva_assert_portal_session_if_enforced(),
  false,
  'enabled Portal enforcement rejects an invalid session'
);

create or replace function private.eva_is_portal_session(p_user_id uuid, p_session_id text)
returns boolean
language sql
stable
as $$ select true; $$;

select is(
  public.eva_assert_portal_session_if_enforced(),
  true,
  'enabled Portal enforcement accepts only a verified session'
);

create or replace function private.eva_portal_enforcement_enabled()
returns boolean
language sql
stable
as $$ select null::boolean; $$;

select is(
  public.eva_assert_portal_session_if_enforced(),
  false,
  'indeterminate Portal enforcement fails closed'
);

select * from finish();

rollback;
