begin;

create or replace function private.eva_voice_transcription_egress_arm_next_inbound_conversation_for_actor(
  p_actor_user_id uuid, p_empresa_id uuid, p_device_id uuid, p_conversation_id uuid,
  p_ttl_seconds integer, p_reason text
) returns uuid
language plpgsql security definer set search_path = pg_catalog, private, public as $$
declare v_id uuid; v_nonce text := gen_random_uuid()::text || clock_timestamp()::text;
begin
  if auth.role() <> 'service_role' or p_actor_user_id is null or not private.eva_is_c_level_owner(p_actor_user_id) then raise exception 'eva_c_level_owner_required' using errcode = '42501'; end if;
  if p_empresa_id is null or p_device_id is null or p_conversation_id is null or p_ttl_seconds not between 60 and 900 or char_length(btrim(coalesce(p_reason,''))) not between 8 and 240 then raise exception 'invalid_voice_transcription_next_inbound_conversation_scope' using errcode = '22023'; end if;
  if not exists (select 1 from public.device_empresa_assignments a where a.device_id=p_device_id and a.empresa_id=p_empresa_id and a.released_at is null) or not exists (select 1 from public.conversations c where c.id=p_conversation_id and c.device_id=p_device_id and c.status='active') then raise exception 'voice_transcription_egress_conversation_device_empresa_mismatch' using errcode = '42501'; end if;
  if exists (select 1 from private.eva_voice_transcription_egress_authorizations a where a.empresa_id=p_empresa_id and a.device_id=p_device_id and a.conversation_id=p_conversation_id and a.authorization_mode='next_inbound_conversation' and a.state='armed' and a.used_attempts<a.max_attempts and a.expires_at>now()) then raise exception 'voice_transcription_egress_conversation_already_armed' using errcode='55000'; end if;
  insert into private.eva_voice_transcription_egress_authorizations (empresa_id,device_id,conversation_id,idempotency_key_hash,synthetic_audio_sha256,max_attempts,reason,created_by,phone_hash,expires_at,authorization_mode,state,transcription_egress_authorized,armed_at,armed_by,arming_preflight_sha,arming_evidence_hash)
  values (p_empresa_id,p_device_id,p_conversation_id,encode(sha256(v_nonce::bytea),'hex'),null,1,btrim(p_reason),p_actor_user_id,null,now()+make_interval(secs=>p_ttl_seconds),'next_inbound_conversation','armed',true,now(),p_actor_user_id,encode(extensions.digest(v_nonce::bytea,'sha1'),'hex'),encode(sha256((p_empresa_id::text||':'||p_device_id::text||':'||p_conversation_id::text||':'||v_nonce)::bytea),'hex')) returning id into v_id;
  return v_id;
end;
$$;

commit;
