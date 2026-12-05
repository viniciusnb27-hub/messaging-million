begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- The legacy single-argument endpoint selected the first active company and
-- did not support hybrid supervisors. Keep it only for trusted server jobs;
-- the UI uses the company-scoped, membership-checked overload.
revoke execute on function public.crm_set_seller_presence(text) from authenticated;
grant execute on function public.crm_set_seller_presence(text) to service_role;

commit;
