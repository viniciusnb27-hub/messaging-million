begin;

-- PostgREST exposes the public API schema, not the sealed private schema.
-- This adapter is intentionally narrower than the private implementation:
-- only the Edge Function's service role can call it, and the private function
-- still proves the named actor is an EVA C-Level owner before creating the
-- one-message, time-bounded authorization. It neither enables a provider nor
-- stores or returns a credential, media locator, audio, or transcript.
create or replace function public.eva_voice_transcription_arm_next_inbound_for_actor(
  p_actor_user_id uuid,
  p_empresa_id uuid,
  p_device_id uuid,
  p_phone_hash text,
  p_ttl_seconds integer,
  p_reason text
)
returns uuid
language sql
security definer
set search_path = ''
as $$
  select private.eva_voice_transcription_egress_arm_next_inbound_for_actor(
    p_actor_user_id,
    p_empresa_id,
    p_device_id,
    p_phone_hash,
    p_ttl_seconds,
    p_reason
  )
$$;

revoke all on function public.eva_voice_transcription_arm_next_inbound_for_actor(
  uuid, uuid, uuid, text, integer, text
) from public, anon, authenticated;
grant execute on function public.eva_voice_transcription_arm_next_inbound_for_actor(
  uuid, uuid, uuid, text, integer, text
) to service_role;

commit;
