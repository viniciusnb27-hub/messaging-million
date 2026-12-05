begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

alter table public.blast_campaigns drop constraint if exists blast_campaigns_source_type_check;
alter table public.blast_campaigns add constraint blast_campaigns_source_type_check check (source_type in ('upload', 'eva_leads_ifood', 'eva_leads_receita', 'eva_master_leads'));

commit;
