begin;
alter table private.eva_voice_transcription_egress_authorizations
  add column if not exists phone_hash text,
  add column if not exists expires_at timestamptz,
  add column if not exists authorization_mode text not null default 'synthetic';
alter table private.eva_voice_transcription_egress_authorizations
  alter column synthetic_audio_sha256 drop not null;
alter table private.eva_voice_transcription_egress_authorizations
  drop constraint if exists eva_voice_transcription_egress_authorizations_synthetic_audio_sha256_check;
alter table private.eva_voice_transcription_egress_authorizations
  add constraint eva_voice_egress_synthetic_hash_check check (synthetic_audio_sha256 is null or synthetic_audio_sha256 ~ '^[0-9a-f]{64}$');
alter table private.eva_voice_transcription_egress_authorizations
  add constraint eva_voice_egress_mode_check check (authorization_mode in ('synthetic','next_inbound'));
alter table private.eva_voice_transcription_egress_authorizations
  add constraint eva_voice_egress_next_scope_check check ((authorization_mode='synthetic' and phone_hash is null) or (authorization_mode='next_inbound' and phone_hash ~ '^[0-9a-f]{64}$' and expires_at is not null and max_attempts=1 and external_effects_enabled=false));

create or replace function private.eva_voice_transcription_resolve_armed_authorization_for_inbound(
 p_empresa_id uuid, p_device_id uuid, p_idempotency_key_hash text, p_phone_hash text)
returns table(authorization_id uuid, synthetic_audio_sha256 text)
language plpgsql security definer set search_path=pg_catalog,private,public as $$
declare
  v_next private.eva_voice_transcription_egress_authorizations%rowtype;
begin
 if auth.role() <> 'service_role' then raise exception 'service_role_required' using errcode='42501'; end if;
 return query
   select a.id, a.synthetic_audio_sha256
   from private.eva_voice_transcription_egress_authorizations a
   where a.empresa_id=p_empresa_id and a.device_id=p_device_id and a.state='armed'
     and a.transcription_egress_authorized and a.external_effects_enabled=false
     and a.used_attempts<a.max_attempts and a.authorization_mode='synthetic'
     and a.idempotency_key_hash=p_idempotency_key_hash;
 if found then return; end if;

 select * into v_next
 from private.eva_voice_transcription_egress_authorizations a
 where a.empresa_id=p_empresa_id and a.device_id=p_device_id and a.state='armed'
   and a.transcription_egress_authorized and a.external_effects_enabled=false
   and a.used_attempts<a.max_attempts and a.authorization_mode='next_inbound'
   and a.phone_hash=p_phone_hash and a.expires_at>now()
 order by a.created_at asc limit 1 for update skip locked;
 if not found then return; end if;

 update private.eva_voice_transcription_egress_authorizations
 set idempotency_key_hash=p_idempotency_key_hash
 where id=v_next.id;
 return query select v_next.id, null::text;
end; $$;
grant execute on function private.eva_voice_transcription_resolve_armed_authorization_for_inbound(uuid,uuid,text,text) to service_role;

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
 v_preflight_sha := encode(digest(v_nonce::bytea, 'sha1'), 'hex');
 v_evidence_hash := encode(sha256((p_empresa_id::text || ':' || p_device_id::text || ':' || p_phone_hash || ':' || v_nonce)::bytea), 'hex');
 insert into private.eva_voice_transcription_egress_authorizations(empresa_id,device_id,idempotency_key_hash,synthetic_audio_sha256,max_attempts,reason,created_by,phone_hash,expires_at,authorization_mode,state,transcription_egress_authorized,armed_at,armed_by,arming_preflight_sha,arming_evidence_hash)
 values(p_empresa_id,p_device_id,encode(sha256(v_nonce::bytea),'hex'),null,1,btrim(p_reason),p_actor_user_id,p_phone_hash,now()+make_interval(secs=>p_ttl_seconds),'next_inbound','armed',true,now(),p_actor_user_id,v_preflight_sha,v_evidence_hash) returning id into v_id;
 return v_id;
end; $$;
grant execute on function private.eva_voice_transcription_egress_arm_next_inbound_for_actor(uuid,uuid,uuid,text,integer,text) to service_role;
commit;
