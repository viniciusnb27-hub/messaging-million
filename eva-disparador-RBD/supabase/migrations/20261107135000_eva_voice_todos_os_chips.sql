-- Voz por empresa, não por chip (pedido do dono em 06/11): todo chip UAZAPI ligado à empresa no CRM
-- passa a entender e responder áudio, sem lista de chips para manter.
--   * eva_voice_reply_resolve deixa de olhar config.device_ids; continua exigindo flag ligada,
--     modo mirror_inbound, voz escolhida e chip atribuído à empresa;
--   * a autorização de transcrição deixa de exigir uma linha em eva_whatsapp_agent_reply_scopes
--     (por chip, com validade); continua exigindo conversa ativa, sem pausa humana, fora de campanha,
--     agente receptivo ativo e o efeito externo whatsapp_agent_reply permitido.
-- Não liga flag, não mexe em eva_whatsapp_agent_reply_scopes e não cria agente em chip nenhum.
-- SECURITY DEFINER (justificativa): as duas funções leem tabelas de private (sem acesso do navegador)
-- e só rodam para o service_role (recusam com 42501); search_path fixo.
-- dono: C-Level (dono da Eva) liga e desliga a resposta em voz pelo cartão ElevenLabs em Integrações.
begin;

create or replace function public.eva_voice_reply_resolve(p_empresa_id uuid, p_device_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_enabled boolean := false;
  v_config jsonb := '{}'::jsonb;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if not exists (
    select 1
    from public.device_empresa_assignments assignment
    join public.devices device on device.id = assignment.device_id
    where assignment.empresa_id = p_empresa_id
      and assignment.device_id = p_device_id
      and assignment.released_at is null
      and lower(coalesce(device.provider, '')) = 'uazapi'
  ) then
    return jsonb_build_object('enabled', false, 'reason', 'device_not_eligible');
  end if;

  select coalesce(override_row.enabled, default_row.enabled),
         coalesce(override_row.config, default_row.config)
    into v_enabled, v_config
  from private.eva_feature_flag_defaults default_row
  left join private.eva_feature_flag_overrides override_row
    on override_row.flag_key = default_row.flag_key
   and override_row.empresa_id = p_empresa_id
  where default_row.flag_key = 'eva.voice_reply';

  if not coalesce(v_enabled, false)
     or coalesce(v_config->>'mode', '') <> 'mirror_inbound'
     or nullif(btrim(coalesce(v_config->>'voice_id', '')), '') is null then
    return jsonb_build_object('enabled', false, 'reason', 'policy_disabled');
  end if;

  return jsonb_build_object(
    'enabled', true,
    'mode', 'mirror_inbound',
    'provider', 'elevenlabs',
    'voiceId', v_config->>'voice_id',
    'modelId', v_config->>'model_id',
    'outputFormat', v_config->>'output_format',
    'maxTextChars', greatest(80, least(1200, coalesce((v_config->>'max_text_chars')::integer, 600)))
  );
end;
$$;

create or replace function private.eva_voice_resolve_receptive_inbound_authorization(
  p_empresa_id uuid,
  p_device_id uuid,
  p_idempotency_key_hash text,
  p_conversation_id uuid
) returns table(authorization_id uuid, synthetic_audio_sha256 text)
language plpgsql
security definer
set search_path = pg_catalog, private, public
as $$
declare
  v_eligible_conversation uuid;
  v_authorization_id uuid;
  v_seed text;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_empresa_id is null or p_device_id is null or p_conversation_id is null
    or p_idempotency_key_hash !~ '^[0-9a-f]{64}$' then
    return;
  end if;

  select conversation.id into v_eligible_conversation
  from public.conversations conversation
  join public.device_empresa_assignments assignment
    on assignment.device_id = conversation.device_id
   and assignment.empresa_id = conversation.empresa_id
   and assignment.released_at is null
  join public.agents agent
    on agent.id = conversation.agent_id
   and agent.empresa_id = conversation.empresa_id
  where conversation.id = p_conversation_id
    and conversation.empresa_id = p_empresa_id
    and conversation.device_id = p_device_id
    and conversation.status = 'active'
    and conversation.agent_paused = false
    and conversation.campaign_id is null
    and conversation.blast_contact_id is null
    and agent.type = 'receptive'
    and agent.status = 'active'
    and private.eva_external_effect_allowed_internal(
      'whatsapp_agent_reply', p_empresa_id
    )
  limit 1;
  if v_eligible_conversation is null then return; end if;

  v_seed := p_device_id::text || ':' || p_conversation_id::text || ':' ||
    p_idempotency_key_hash;
  insert into private.eva_voice_transcription_egress_authorizations (
    empresa_id, device_id, conversation_id, idempotency_key_hash,
    synthetic_audio_sha256, max_attempts, used_attempts, state,
    transcription_egress_authorized, external_effects_enabled, reason,
    created_by, armed_at, armed_by, arming_preflight_sha,
    arming_evidence_hash, expires_at, authorization_mode
  ) values (
    p_empresa_id, p_device_id, p_conversation_id, p_idempotency_key_hash,
    null, 1, 0, 'armed', true, false,
    'Áudio inbound em chip da empresa',
    null, now(), null,
    encode(extensions.digest(v_seed::bytea, 'sha1'), 'hex'),
    encode(extensions.digest(('receptive-inbound:' || v_seed)::bytea, 'sha256'), 'hex'),
    now() + interval '15 minutes', 'receptive_inbound'
  )
  on conflict (empresa_id, device_id, idempotency_key_hash) do nothing
  returning id into v_authorization_id;

  if v_authorization_id is null then
    select authorization_row.id into v_authorization_id
    from private.eva_voice_transcription_egress_authorizations authorization_row
    where authorization_row.empresa_id = p_empresa_id
      and authorization_row.device_id = p_device_id
      and authorization_row.conversation_id = p_conversation_id
      and authorization_row.idempotency_key_hash = p_idempotency_key_hash
      and authorization_row.authorization_mode = 'receptive_inbound'
      and authorization_row.state = 'armed'
      and authorization_row.transcription_egress_authorized
      and authorization_row.external_effects_enabled = false
    limit 1;
  end if;
  if v_authorization_id is null then return; end if;
  return query select v_authorization_id, null::text;
end;
$$;

revoke all on function public.eva_voice_reply_resolve(uuid, uuid) from public, anon, authenticated;
grant execute on function public.eva_voice_reply_resolve(uuid, uuid) to service_role;
revoke all on function private.eva_voice_resolve_receptive_inbound_authorization(uuid, uuid, text, uuid)
  from public, anon, authenticated;
grant execute on function private.eva_voice_resolve_receptive_inbound_authorization(uuid, uuid, text, uuid)
  to service_role;

commit;
