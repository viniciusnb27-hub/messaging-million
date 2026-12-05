-- PR156 final security reconciliation.
-- The existing portal Data API enforcer is SECURITY DEFINER and is only
-- meaningful in an authenticated portal session. Production advisor observed
-- anon EXECUTE on the already-applied historical function; revoke it additively
-- in a new migration so remote environments receive the hardening.
-- Clean/local replay may not contain that historical production-only function,
-- so the hardening must be conditional on the function existing.

begin;

do $$
begin
  if to_regprocedure('public.eva_enforce_portal_data_api()') is not null then
    execute 'revoke execute on function public.eva_enforce_portal_data_api() from anon';

    if has_function_privilege('anon', 'public.eva_enforce_portal_data_api()', 'EXECUTE') then
      raise exception 'anon must not execute eva_enforce_portal_data_api' using errcode='42501';
    end if;
  end if;
end $$;

-- Keep the existing authenticated/service behavior unchanged. This migration
-- intentionally does not redefine the function or alter Supabase Auth/SSO.

commit;
