begin;

-- A distinct RPC name avoids PostgREST overload selection for the LID-safe
-- conversation-bound capture path.
create or replace function public.eva_voice_transcription_service_resolve_armed_authorization_for_inbound_conversation(
  p_empresa_id uuid, p_device_id uuid, p_idempotency_key_hash text,
  p_phone_hash text, p_conversation_id uuid
) returns table(authorization_id uuid, synthetic_audio_sha256 text)
language plpgsql security definer set search_path = '' as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  return query select * from private.eva_voice_transcription_resolve_armed_authorization_for_inbound(
    p_empresa_id, p_device_id, p_idempotency_key_hash, p_phone_hash, p_conversation_id
  );
end;
$$;
revoke all on function public.eva_voice_transcription_service_resolve_armed_authorization_for_inbound_conversation(uuid, uuid, text, text, uuid) from public, anon, authenticated;
grant execute on function public.eva_voice_transcription_service_resolve_armed_authorization_for_inbound_conversation(uuid, uuid, text, text, uuid) to service_role;

commit;
