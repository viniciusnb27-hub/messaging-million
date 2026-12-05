begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

drop policy if exists crm_global_contact_blocks_service_only on private.crm_global_contact_blocks;
create policy crm_global_contact_blocks_service_only on private.crm_global_contact_blocks for all to service_role using (true) with check (true);

commit;
