begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- Private helpers must never inherit executable access from PUBLIC. Public
-- wrappers enforce authorization and run these helpers under a fixed owner.
-- The two RLS helpers retain the minimal authenticated execution required for
-- policy evaluation; all operational, privacy and support helpers are
-- service-only or reached through their protected wrapper/trigger.

revoke all on function private.assign_crm_lead_round_robin() from public, anon, authenticated;
revoke all on function private.assign_privacy_subject_hash() from public, anon, authenticated;
revoke all on function private.audit_privacy_legal_holds() from public, anon, authenticated;
revoke all on function private.audit_privacy_requests() from public, anon, authenticated;
revoke all on function private.audit_retention_candidates() from public, anon, authenticated;
revoke all on function private.crm_account_access_conversations(uuid) from public, anon, authenticated;
revoke all on function private.crm_account_access_messages(uuid, uuid) from public, anon, authenticated;
revoke all on function private.crm_assign_online_seller_on_insert() from public, anon, authenticated;
revoke all on function private.crm_start_account_access(uuid, uuid) from public, anon, authenticated;
revoke all on function private.hash_privacy_subject(text) from public, anon, authenticated;
revoke all on function private.normalize_privacy_subject(text) from public, anon, authenticated;
revoke all on function private.user_can_access_lead(uuid, uuid) from public, anon;
revoke all on function private.user_owns_agent(uuid, uuid) from public, anon;

grant execute on function private.assign_crm_lead_round_robin() to service_role;
grant execute on function private.assign_privacy_subject_hash() to service_role;
grant execute on function private.audit_privacy_legal_holds() to service_role;
grant execute on function private.audit_privacy_requests() to service_role;
grant execute on function private.audit_retention_candidates() to service_role;
grant execute on function private.crm_assign_online_seller_on_insert() to service_role;
grant execute on function private.hash_privacy_subject(text) to service_role;
grant execute on function private.normalize_privacy_subject(text) to service_role;
grant execute on function private.user_can_access_lead(uuid, uuid) to authenticated, service_role;
grant execute on function private.user_owns_agent(uuid, uuid) to authenticated, service_role;

commit;
