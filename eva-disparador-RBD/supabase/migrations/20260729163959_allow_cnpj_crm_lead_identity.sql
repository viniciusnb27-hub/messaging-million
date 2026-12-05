begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

alter table public.crm_lead_identities drop constraint if exists crm_lead_identities_kind_check;
alter table public.crm_lead_identities add constraint crm_lead_identities_kind_check check (kind in ('phone','email','external','cnpj'));

commit;
