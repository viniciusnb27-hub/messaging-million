begin;

do $$
begin
  if exists (
    select 1
    from pg_class c
    join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public'
      and c.relname = 'privacy_subject_requests'
  ) then
    execute 'revoke select, insert on public.privacy_subject_requests from authenticated';
  end if;

  if exists (
    select 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'request_privacy_subject_action'
      and pg_get_function_identity_arguments(p.oid) = 'text, text'
  ) then
    execute 'revoke all on function public.request_privacy_subject_action(text, text) from public, anon, authenticated, service_role';
  end if;

  if exists (
    select 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'get_privacy_subject_export'
      and pg_get_function_identity_arguments(p.oid) = 'text'
  ) then
    execute 'revoke all on function public.get_privacy_subject_export(text) from public, anon, authenticated, service_role';
  end if;

  if exists (
    select 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'set_privacy_request_legal_hold'
      and pg_get_function_identity_arguments(p.oid) = 'uuid, boolean, text'
  ) then
    execute 'revoke all on function public.set_privacy_request_legal_hold(uuid, boolean, text) from public, anon, authenticated, service_role';
  end if;

  if exists (
    select 1
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = 'run_data_retention'
      and pg_get_function_identity_arguments(p.oid) = 'integer'
  ) then
    execute 'revoke all on function public.run_data_retention(integer) from public, anon, authenticated, service_role';
  end if;
end;
$$;

do $$
declare
  policy_row record;
begin
  for policy_row in
    select schemaname, tablename, policyname, qual, with_check
    from pg_policies
    where schemaname in ('public', 'storage')
      and (
        coalesce(qual, '') like '%auth.uid()%' or
        coalesce(with_check, '') like '%auth.uid()%'
      )
  loop
    if policy_row.qual is not null then
      execute format(
        'alter policy %I on %I.%I using (%s)',
        policy_row.policyname,
        policy_row.schemaname,
        policy_row.tablename,
        replace(policy_row.qual, 'auth.uid()', '(select auth.uid())')
      );
    end if;

    if policy_row.with_check is not null then
      execute format(
        'alter policy %I on %I.%I with check (%s)',
        policy_row.policyname,
        policy_row.schemaname,
        policy_row.tablename,
        replace(policy_row.with_check, 'auth.uid()', '(select auth.uid())')
      );
    end if;
  end loop;
end;
$$;

commit;
