-- Operator-only activation of the existing receptive voice pipeline. This
-- migration enables nothing. Applying the command is a separate external GO.
begin;

insert into public.eva_reason_codes(code, domain, title, risk_class)
values ('VOICE_CONTINUOUS_ACTIVATION', 'INTEGRATIONS', 'Ativação receptiva de voz aprovada pelo C-Level', 'HIGH')
on conflict (code) do nothing;

insert into public.eva_command_catalog(
  command_type, domain, record_type, mutation_mode, required_capability,
  risk_class, requires_human_approval, external_effect
) values (
  'voice.continuous.activate', 'INTEGRATIONS', 'voice_policy', 'COMPLETE_ACTION',
  '*', 'HIGH', true, true
) on conflict (command_type) do nothing;

create or replace function private.eva_voice_continuous_activate_for_actor(
  p_actor_user_id uuid,
  p_empresa_id uuid,
  p_agent_id uuid,
  p_device_ids uuid[],
  p_expires_at timestamptz,
  p_idempotency_key text,
  p_reason text
) returns jsonb
language plpgsql security definer
set search_path = pg_catalog
as $$
declare
  v_devices uuid[];
  v_policy_devices uuid[];
  v_device uuid;
  v_command public.eva_commands;
  v_payload jsonb;
  v_result jsonb;
  v_voice private.eva_feature_flag_overrides;
  v_scope private.eva_whatsapp_agent_reply_scopes;
  v_scope_ids jsonb := '[]'::jsonb;
  v_binding_ids jsonb := '[]'::jsonb;
  v_stale_job_ids jsonb := '[]'::jsonb;
  v_device_stale_ids jsonb;
begin
  -- Service authentication is necessary but does not substitute for the
  -- explicitly identified human owner and current company capabilities.
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_actor_user_id is null
     or not coalesce(private.eva_is_c_level_owner(p_actor_user_id), false)
     or not coalesce('*' = any(private.eva_effective_capabilities(p_empresa_id, p_actor_user_id)), false) then
    raise exception 'voice_activation_c_level_required' using errcode = '42501';
  end if;
  if p_empresa_id is null or p_agent_id is null
     or coalesce(cardinality(p_device_ids), 0) not between 1 and 20
     or array_position(p_device_ids, null) is not null
     or char_length(btrim(coalesce(p_idempotency_key, ''))) not between 16 and 200
     or char_length(btrim(coalesce(p_reason, ''))) not between 8 and 240
     or p_expires_at is null then
    raise exception 'voice_activation_invalid_request' using errcode = '22023';
  end if;
  select array_agg(distinct device_id order by device_id) into v_devices
    from unnest(p_device_ids) as requested(device_id);
  if cardinality(v_devices) <> cardinality(p_device_ids) then
    raise exception 'voice_activation_duplicate_device' using errcode = '22023';
  end if;
  v_payload := jsonb_build_object('agentId', p_agent_id, 'deviceIds', to_jsonb(v_devices),
    'expiresAt', p_expires_at, 'reason', btrim(p_reason), 'actorUserId', p_actor_user_id,
    'mode', 'mirror_inbound', 'modelId', 'eleven_flash_v2_5', 'maxTextChars', 600);

  -- Serialize activation per company; idempotency never refreshes budgets.
  perform pg_advisory_xact_lock(hashtextextended('voice.continuous:' || p_empresa_id::text, 0));
  select * into v_command from public.eva_commands
   where empresa_id = p_empresa_id and command_type = 'voice.continuous.activate'
     and idempotency_key = btrim(p_idempotency_key) for update;
  if found then
    if v_command.payload is distinct from v_payload or v_command.status <> 'EXECUTED' then
      raise exception 'voice_activation_idempotency_conflict' using errcode = '22023';
    end if;
    return v_command.result || jsonb_build_object('replayed', true);
  end if;
  if p_expires_at <= now() or p_expires_at > now() + interval '366 days' then
    raise exception 'voice_activation_invalid_expiration' using errcode = '22023';
  end if;
  perform 1 from public.crm_empresas where id = p_empresa_id and active for share;
  if not found then
    raise exception 'voice_activation_company_inactive' using errcode = '42501';
  end if;
  perform 1 from public.agents
   where id = p_agent_id and empresa_id = p_empresa_id
     and type = 'receptive' and status = 'active' for share;
  if not found then
    raise exception 'voice_activation_active_receptive_agent_required' using errcode = '42501';
  end if;
  if not coalesce(private.eva_external_effect_allowed_internal('whatsapp_agent_reply', p_empresa_id), false) then
    raise exception 'voice_activation_reply_effect_disabled' using errcode = '55000';
  end if;
  -- Reuse approved transcription and platform voice; never invent a new voice
  -- or silently enable a previously unapproved tenant/provider gate.
  if not exists (select 1 from private.eva_feature_flag_overrides
    where empresa_id = p_empresa_id and flag_key = 'eva.voice_transcription' and enabled) then
    raise exception 'voice_activation_transcription_not_approved' using errcode = '55000';
  end if;
  select * into v_voice from private.eva_feature_flag_overrides
   where empresa_id = p_empresa_id and flag_key = 'eva.voice_reply' and enabled for update;
  if not found or nullif(btrim(v_voice.config->>'voice_id'), '') is null then
    raise exception 'voice_activation_platform_voice_not_approved' using errcode = '55000';
  end if;
  perform 1 from public.devices where id = any(v_devices) order by id for update;
  if exists (select 1 from unnest(v_devices) requested(device_id)
    left join public.devices device on device.id = requested.device_id
    where device.id is null or device.status <> 'connected'
      or lower(coalesce(device.provider, '')) <> 'uazapi'
      or not exists (select 1 from public.device_empresa_assignments assignment
        where assignment.device_id = device.id and assignment.empresa_id = p_empresa_id
          and assignment.released_at is null)) then
    raise exception 'voice_activation_device_not_eligible' using errcode = '42501';
  end if;
  perform 1 from public.device_empresa_assignments
   where device_id = any(v_devices) and empresa_id = p_empresa_id and released_at is null
   order by device_id for share;
  if exists (select 1 from public.agent_devices binding
    join public.agents agent on agent.id = binding.agent_id
    where binding.device_id = any(v_devices) and binding.lifecycle = 'active'
      and (agent.empresa_id is distinct from p_empresa_id
        or (agent.type = 'receptive' and agent.id <> p_agent_id))) then
    raise exception 'voice_activation_binding_conflict' using errcode = '55000';
  end if;

  foreach v_device in array v_devices loop
    -- Preserve prospecting, draining history, weights and all existing limits.
    perform 1 from public.agent_devices
      where agent_id = p_agent_id and device_id = v_device for update;
    if found then
      update public.agent_devices set lifecycle = 'active', updated_at = now()
        where agent_id = p_agent_id and device_id = v_device and lifecycle <> 'active';
      if found then v_binding_ids := v_binding_ids || to_jsonb(v_device); end if;
    else
      insert into public.agent_devices(agent_id, device_id, weight, daily_limit, lifecycle, updated_at)
      values (p_agent_id, v_device, 1, 200, 'active', now());
      v_binding_ids := v_binding_ids || to_jsonb(v_device);
    end if;

    select * into v_scope from private.eva_whatsapp_agent_reply_scopes
     where empresa_id = p_empresa_id and device_id = v_device and agent_id = p_agent_id
       and route_kind = 'spontaneous_inbound' and active for update;
    if found then
      if v_scope.expires_at <= now() or v_scope.starts_at > now()
         or v_scope.used_attempts >= v_scope.max_attempts
         or v_scope.conversation_id is not null then
        raise exception 'voice_activation_existing_scope_requires_review' using errcode = '55000';
      end if;
    else
      -- Starting a new scope is not permission to send days-old backlog.
      -- Keep its history and terminalize only stale, unclaimed receptive jobs
      -- for the exact selected agent/device, never campaign or human messages.
      with terminalized as (
        update public.agent_message_jobs set status = 'cancelled',
          error_category = 'voice_activation_stale_inbound',
          safe_error = 'Ativação de voz preservou o histórico e aguarda nova mensagem recebida.',
          updated_at = now()
        where device_id = v_device and agent_id = p_agent_id
          and route_kind = 'spontaneous_inbound' and status in ('pending', 'failed')
          and claimed_at is null and claim_token is null
          and created_at < now() - interval '24 hours'
        returning id
      ) select coalesce(jsonb_agg(id), '[]'::jsonb) into v_device_stale_ids from terminalized;
      v_stale_job_ids := v_stale_job_ids || v_device_stale_ids;
      insert into private.eva_whatsapp_agent_reply_scopes(
        empresa_id, device_id, agent_id, route_kind, campaign_id, conversation_id,
        active, starts_at, expires_at, max_attempts, used_attempts, reason
      ) values (p_empresa_id, v_device, p_agent_id, 'spontaneous_inbound', null, null,
        true, now(), p_expires_at, 1000, 0, btrim(p_reason)) returning * into v_scope;
    end if;
    v_scope_ids := v_scope_ids || jsonb_build_object('deviceId', v_device,
      'scopeId', v_scope.id, 'expiresAt', v_scope.expires_at,
      'maxAttempts', v_scope.max_attempts, 'usedAttempts', v_scope.used_attempts);
  end loop;

  if exists (select 1 from jsonb_array_elements_text(coalesce(v_voice.config->'device_ids', '[]'::jsonb)) existing_device(device_id)
    where not (existing_device.device_id::uuid = any(v_devices))) then
    raise exception 'voice_activation_existing_device_scope_requires_review' using errcode = '55000';
  end if;
  select array_agg(distinct device_id order by device_id) into v_policy_devices
    from (select unnest(v_devices) as device_id union all
      select value::uuid from jsonb_array_elements_text(coalesce(v_voice.config->'device_ids', '[]'::jsonb))) devices;
  perform public.eva_voice_reply_configure(p_empresa_id, true, v_policy_devices,
    v_voice.config->>'voice_id', 'mirror_inbound', 'eleven_flash_v2_5', 'opus_48000_64', 600, p_reason);

  insert into public.eva_commands(empresa_id, command_type, aggregate_type, aggregate_id,
    idempotency_key, payload, status, required_capability, risk_class, external_effect,
    dry_run, reason_code, actor_user_id, approved_by, approved_at)
  values (p_empresa_id, 'voice.continuous.activate', 'voice_policy', p_empresa_id,
    btrim(p_idempotency_key), v_payload, 'EXECUTED', '*', 'HIGH', true, false,
    'VOICE_CONTINUOUS_ACTIVATION', p_actor_user_id, p_actor_user_id, now()) returning * into v_command;
  v_result := jsonb_build_object('commandId', v_command.id, 'status', 'EXECUTED',
    'deviceIds', to_jsonb(v_devices), 'bindingsActivated', v_binding_ids, 'scopes', v_scope_ids,
    'staleInboundJobsCancelled', v_stale_job_ids,
    'mode', 'mirror_inbound', 'modelId', 'eleven_flash_v2_5', 'maxTextChars', 600,
    'campaignsChanged', false, 'conversationsChanged', false, 'providerNetworkAttempted', false,
    'replayed', false);
  update public.eva_commands set result = v_result, updated_at = now() where id = v_command.id;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id)
  values (p_empresa_id, 'voice_policy', v_command.id, 'VOICE_CONTINUOUS_ACTIVATED',
    'VOICE_CONTINUOUS_ACTIVATION', v_result, p_actor_user_id);
  return v_result;
end;
$$;

revoke all on function private.eva_voice_continuous_activate_for_actor(uuid,uuid,uuid,uuid[],timestamptz,text,text)
  from public, anon, authenticated;
grant execute on function private.eva_voice_continuous_activate_for_actor(uuid,uuid,uuid,uuid[],timestamptz,text,text)
  to service_role;

create or replace function public.eva_voice_continuous_activate_for_actor(
  p_actor_user_id uuid, p_empresa_id uuid, p_agent_id uuid, p_device_ids uuid[],
  p_expires_at timestamptz, p_idempotency_key text, p_reason text
) returns jsonb language sql security definer set search_path = pg_catalog
as $$ select private.eva_voice_continuous_activate_for_actor(
  p_actor_user_id, p_empresa_id, p_agent_id, p_device_ids, p_expires_at, p_idempotency_key, p_reason
); $$;
revoke all on function public.eva_voice_continuous_activate_for_actor(uuid,uuid,uuid,uuid[],timestamptz,text,text)
  from public, anon, authenticated;
grant execute on function public.eva_voice_continuous_activate_for_actor(uuid,uuid,uuid,uuid[],timestamptz,text,text)
  to service_role;
commit;
