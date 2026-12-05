begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these exact statements in
-- supabase_migrations.schema_migrations, and the functions below match the
-- production catalog. Production already has this version, so this file is never
-- re-applied there; it exists only so a replay from zero (CI db-local) matches
-- production.
--
-- The library table sorts later in the repository (20260831173000, the same SQL
-- production recorded as 20260831065934), so body validation is deferred for
-- this transaction only.
set local check_function_bodies = off;

create or replace function public.eva_voice_library_ready_test_for_service()
returns table(audio_object_path text, approved_text text, content_sha256 text)
language sql stable security definer set search_path = pg_catalog, public, private
as $$
  select audio_object_path, approved_text, content_sha256
  from private.eva_product_voice_response_library
  where auth.role() = 'service_role' and approval_status = 'approved' and voice_status = 'ready'
  order by intent_code limit 10;
$$;
revoke all on function public.eva_voice_library_ready_test_for_service() from public, anon, authenticated;
grant execute on function public.eva_voice_library_ready_test_for_service() to service_role;

create or replace function public.eva_is_c_level_owner_for_service(p_user_id uuid)
returns boolean language sql stable security definer set search_path = pg_catalog, public, private
as $$ select auth.role() = 'service_role' and private.eva_is_c_level_owner(p_user_id); $$;
revoke all on function public.eva_is_c_level_owner_for_service(uuid) from public, anon, authenticated;
grant execute on function public.eva_is_c_level_owner_for_service(uuid) to service_role;
notify pgrst, 'reload schema';

commit;
