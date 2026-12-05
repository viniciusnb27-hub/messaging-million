begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these exact statements in
-- supabase_migrations.schema_migrations, and the functions below match the
-- production catalog. Production already has this version, so this file is never
-- re-applied there; it exists only so a replay from zero (CI db-local) matches
-- production.

-- API-safe wrappers: exposed schema, but execute permission remains service_role-only.
create or replace function public.eva_voice_library_pending_for_service(p_product_id uuid)
returns table(id uuid, intent_code text, approved_text text, content_sha256 text)
language sql stable security definer set search_path = pg_catalog, public, private
as $$ select * from private.eva_voice_library_pending_for_service(p_product_id); $$;

create or replace function public.eva_voice_library_mark_failed_for_service(p_id uuid, p_failure_code text)
returns boolean language sql security definer set search_path = pg_catalog, public, private
as $$ select private.eva_voice_library_mark_failed_for_service(p_id, p_failure_code); $$;

create or replace function public.eva_voice_library_mark_ready_for_service(
 p_id uuid,p_voice_id text,p_voice_model text,p_audio_object_path text,p_audio_sha256 text,p_audio_byte_length integer,p_generated_by uuid)
returns boolean language sql security definer set search_path = pg_catalog, public, private
as $$ select private.eva_voice_library_mark_ready_for_service(p_id,p_voice_id,p_voice_model,p_audio_object_path,p_audio_sha256,p_audio_byte_length,p_generated_by); $$;

revoke all on function public.eva_voice_library_pending_for_service(uuid) from public, anon, authenticated;
revoke all on function public.eva_voice_library_mark_failed_for_service(uuid, text) from public, anon, authenticated;
revoke all on function public.eva_voice_library_mark_ready_for_service(uuid, text, text, text, text, integer, uuid) from public, anon, authenticated;
grant execute on function public.eva_voice_library_pending_for_service(uuid) to service_role;
grant execute on function public.eva_voice_library_mark_failed_for_service(uuid, text) to service_role;
grant execute on function public.eva_voice_library_mark_ready_for_service(uuid, text, text, text, text, integer, uuid) to service_role;
notify pgrst, 'reload schema';

commit;
