-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these exact statements in
-- supabase_migrations.schema_migrations, and the four helpers carry
-- search_path = pg_catalog in the production catalog. Production already has
-- this version, so this file is never re-applied there; it exists only so a
-- replay from zero (CI db-local) matches production.
begin;
alter function private.eva_domain_required_capability(text) set search_path = pg_catalog;
alter function private.eva_workspace_required_capability(text) set search_path = pg_catalog;
alter function private.eva_workspace_domain(text) set search_path = pg_catalog;
alter function private.eva_json_hash(jsonb) set search_path = pg_catalog;
commit;
