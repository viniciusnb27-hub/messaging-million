begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these exact statements in
-- supabase_migrations.schema_migrations, and the functions below match the
-- production catalog. Production already has this version, so this file is never
-- re-applied there; it exists only so a replay from zero (CI db-local) matches
-- production.
--
-- In production private.eva_product_voice_response_library came from
-- 20260831065934; the repository carries the same SQL as 20260831173000, which
-- sorts after this file. Body validation is deferred for this transaction only,
-- so the SQL-language function can be created before the table exists in a
-- replay from zero.
set local check_function_bodies = off;

-- Keep canonical voice-library records private: Edge Functions use these
-- service_role-only RPCs instead of querying the private table via PostgREST.
create or replace function private.eva_voice_library_pending_for_service(p_product_id uuid)
returns table(id uuid, intent_code text, approved_text text, content_sha256 text)
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
  select library.id, library.intent_code, library.approved_text, library.content_sha256
  from private.eva_product_voice_response_library library
  where auth.role() = 'service_role'
    and library.product_id = p_product_id
    and library.approval_status = 'approved'
    and library.voice_status <> 'ready'
  order by library.intent_code
  limit 10;
$$;

create or replace function private.eva_voice_library_mark_failed_for_service(
  p_id uuid,
  p_failure_code text
)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if auth.role() <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  update private.eva_product_voice_response_library
     set voice_status = 'failed',
         failure_code = left(coalesce(p_failure_code, 'provider_unavailable'), 80),
         updated_at = now()
   where id = p_id
     and voice_status <> 'ready';
  return found;
end;
$$;

create or replace function private.eva_voice_library_mark_ready_for_service(
  p_id uuid,
  p_voice_id text,
  p_voice_model text,
  p_audio_object_path text,
  p_audio_sha256 text,
  p_audio_byte_length integer,
  p_generated_by uuid
)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if auth.role() <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  update private.eva_product_voice_response_library
     set voice_status = 'ready',
         voice_id = p_voice_id,
         voice_model = p_voice_model,
         audio_object_path = p_audio_object_path,
         audio_sha256 = p_audio_sha256,
         audio_byte_length = p_audio_byte_length,
         generated_at = now(),
         generated_by = p_generated_by,
         failure_code = null,
         updated_at = now()
   where id = p_id
     and approval_status = 'approved';
  return found;
end;
$$;

revoke all on function private.eva_voice_library_pending_for_service(uuid) from public, anon, authenticated;
revoke all on function private.eva_voice_library_mark_failed_for_service(uuid, text) from public, anon, authenticated;
revoke all on function private.eva_voice_library_mark_ready_for_service(uuid, text, text, text, text, integer, uuid) from public, anon, authenticated;
grant execute on function private.eva_voice_library_pending_for_service(uuid) to service_role;
grant execute on function private.eva_voice_library_mark_failed_for_service(uuid, text) to service_role;
grant execute on function private.eva_voice_library_mark_ready_for_service(uuid, text, text, text, text, integer, uuid) to service_role;

commit;
