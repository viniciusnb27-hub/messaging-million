-- Reconcile the governed phone-scoped inbound voice armament bridge. The
-- original reviewed migration is present in migration history, but production
-- evidence showed that its public Data API function was absent. This migration
-- is idempotent, performs no provider call, and opens no external effect.
begin;

create or replace function private.eva_voice_transcription_arm_next_inbound_conversation_for_actor_by_phone(
  p_actor_user_id uuid,
  p_empresa_id uuid,
  p_device_id uuid,
  p_phone_hash text,
  p_ttl_seconds integer,
  p_reason text
)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog, private, public
as $$
declare
  v_conversation_id uuid;
  v_count integer;
begin
  if auth.role() <> 'service_role'
     or p_actor_user_id is null
     or not private.eva_is_c_level_owner(p_actor_user_id) then
    raise exception 'eva_c_level_owner_required' using errcode = '42501';
  end if;
  if p_phone_hash !~ '^[0-9a-f]{64}$' then
    raise exception 'invalid_voice_transcription_next_inbound_conversation_scope'
      using errcode = '22023';
  end if;

  select count(*), (array_agg(conversation.id order by conversation.id))[1]
    into v_count, v_conversation_id
  from public.conversations as conversation
  where conversation.device_id = p_device_id
    and conversation.status = 'active'
    and conversation.campaign_id is null
    and conversation.blast_contact_id is null
    and encode(
      extensions.digest(
        private.eva_canonical_blast_contact_phone_strict(conversation.contact_number),
        'sha256'
      ),
      'hex'
    ) = p_phone_hash;

  if v_count <> 1 then
    raise exception 'voice_transcription_egress_conversation_ambiguous'
      using errcode = '55000';
  end if;

  return private.eva_voice_transcription_egress_arm_next_inbound_conversation_for_actor(
    p_actor_user_id,
    p_empresa_id,
    p_device_id,
    v_conversation_id,
    p_ttl_seconds,
    p_reason
  );
end;
$$;

revoke all on function private.eva_voice_transcription_arm_next_inbound_conversation_for_actor_by_phone(
  uuid, uuid, uuid, text, integer, text
) from public, anon, authenticated;
grant execute on function private.eva_voice_transcription_arm_next_inbound_conversation_for_actor_by_phone(
  uuid, uuid, uuid, text, integer, text
) to service_role;

create or replace function public.eva_voice_transcription_arm_next_inbound_conversation_for_actor_by_phone(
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
  select private.eva_voice_transcription_arm_next_inbound_conversation_for_actor_by_phone(
    p_actor_user_id,
    p_empresa_id,
    p_device_id,
    p_phone_hash,
    p_ttl_seconds,
    p_reason
  )
$$;

revoke all on function public.eva_voice_transcription_arm_next_inbound_conversation_for_actor_by_phone(
  uuid, uuid, uuid, text, integer, text
) from public, anon, authenticated;
grant execute on function public.eva_voice_transcription_arm_next_inbound_conversation_for_actor_by_phone(
  uuid, uuid, uuid, text, integer, text
) to service_role;

notify pgrst, 'reload schema';

commit;
