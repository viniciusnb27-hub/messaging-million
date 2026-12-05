begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded in
-- supabase_migrations.schema_migrations (name
-- 20260717165010_88ae6d09-0a63-4077-adb0-09c30b0c3876) with the statement below.
-- Production already has this version, so this file is never re-applied there;
-- it exists only so a replay from zero (CI db-local) matches production.
-- No DML was removed: the original statement is grants only.

GRANT SELECT, INSERT, UPDATE, DELETE ON public.chip_warmups TO authenticated; GRANT ALL ON public.chip_warmups TO service_role;

commit;
