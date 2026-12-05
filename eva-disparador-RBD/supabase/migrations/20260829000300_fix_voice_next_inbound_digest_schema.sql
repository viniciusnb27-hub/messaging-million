begin;

-- The authorization function runs with a sealed search_path. pgcrypto lives
-- in the extensions schema, so qualify digest explicitly rather than widening
-- that search path.
create or replace function private.eva_voice_transcription_egress_arm_next_inbound_for_actor(
 p_actor_user_id uuid, p_empresa_id uuid, p_device_id uuid, p_phone_hash text, p_ttl_seconds integer, p_reason text)
returns uuid language plpgsql security definer set search_path=pg_catalog,private,public as $$
declare
 v_id uuid;
 v_nonce text := gen_random_uuid()::text || clock_timestamp()::text;
 v_preflight_sha text;
 v_evidence_hash text;
begin
 if auth.role() <> 'service_role' or not private.eva_is_c_level_owner(p_actor_user_id) then raise exception 'eva_c_level_owner_required' using errcode='42501'; end if;
 if p_ttl_seconds not between 1 and 900 or p_phone_hash !~ '^[0-9a-f]{64}$' or char_length(btrim(p_reason)) not between 2 and 240 then raise exception 'invalid_voice_transcription_next_inbound_scope' using errcode='22023'; end if;
 if not exists(select 1 from public.device_empresa_assignments a where a.device_id=p_device_id and a.empresa_id=p_empresa_id and a.released_at is null) then raise exception 'voice_transcription_egress_device_empresa_mismatch' using errcode='42501'; end if;
 v_preflight_sha := encode(extensions.digest(v_nonce::bytea, 'sha1'), 'hex');
 v_evidence_hash := encode(sha256((p_empresa_id::text || ':' || p_device_id::text || ':' || p_phone_hash || ':' || v_nonce)::bytea), 'hex');
 insert into private.eva_voice_transcription_egress_authorizations(empresa_id,device_id,idempotency_key_hash,synthetic_audio_sha256,max_attempts,reason,created_by,phone_hash,expires_at,authorization_mode,state,transcription_egress_authorized,armed_at,armed_by,arming_preflight_sha,arming_evidence_hash)
 values(p_empresa_id,p_device_id,encode(sha256(v_nonce::bytea),'hex'),null,1,btrim(p_reason),p_actor_user_id,p_phone_hash,now()+make_interval(secs=>p_ttl_seconds),'next_inbound','armed',true,now(),p_actor_user_id,v_preflight_sha,v_evidence_hash) returning id into v_id;
 return v_id;
end; $$;

grant execute on function private.eva_voice_transcription_egress_arm_next_inbound_for_actor(uuid,uuid,uuid,text,integer,text) to service_role;
commit;
