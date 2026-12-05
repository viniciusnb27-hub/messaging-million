-- Governed outbound voice rendering for EVA replies.  ElevenLabs is only the
-- speech renderer: EVA remains the conversation, sales-flow and dispatch
-- authority.  The default is fail-closed and this migration performs no
-- provider call and enables no company or device.
begin;

insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values (
  'eva.voice_reply',
  false,
  jsonb_build_object(
    'mode', 'mirror_inbound',
    'provider', 'elevenlabs',
    'model_id', 'eleven_flash_v2_5',
    'output_format', 'opus_48000_64',
    'max_text_chars', 600,
    'device_ids', jsonb_build_array()
  )
)
on conflict(flag_key) do update set
  config = private.eva_feature_flag_defaults.config || excluded.config;

create or replace function public.eva_voice_reply_configure(
  p_empresa_id uuid,
  p_enabled boolean,
  p_device_ids uuid[],
  p_voice_id text,
  p_mode text default 'mirror_inbound',
  p_model_id text default 'eleven_flash_v2_5',
  p_output_format text default 'opus_48000_64',
  p_max_text_chars integer default 600,
  p_reason text default null
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
  v_role text := coalesce(auth.role(), '');
  v_previous jsonb;
  v_config jsonb;
  v_new jsonb;
begin
  if v_role <> 'service_role' and (
    v_actor is null or '*' <> all(private.eva_effective_capabilities(p_empresa_id, v_actor))
  ) then
    raise exception 'C-Level authority required for voice reply configuration' using errcode = '42501';
  end if;
  if nullif(btrim(coalesce(p_reason, '')), '') is null then
    raise exception 'Voice reply configuration reason is required' using errcode = '22023';
  end if;
  if p_mode <> 'mirror_inbound' then
    raise exception 'Unsupported voice reply mode' using errcode = '22023';
  end if;
  if p_model_id <> 'eleven_flash_v2_5' then
    raise exception 'Unsupported voice reply model' using errcode = '22023';
  end if;
  if p_output_format not in ('opus_48000_32', 'opus_48000_64') then
    raise exception 'Unsupported voice reply output format' using errcode = '22023';
  end if;
  if p_max_text_chars < 80 or p_max_text_chars > 1200 then
    raise exception 'Voice reply text limit must be between 80 and 1200 characters' using errcode = '22023';
  end if;
  if p_enabled and (
    coalesce(cardinality(p_device_ids), 0) = 0
    or nullif(btrim(coalesce(p_voice_id, '')), '') is null
  ) then
    raise exception 'Enabled voice reply requires device and voice identifiers' using errcode = '22023';
  end if;
  if p_enabled and exists (
    select 1
    from unnest(p_device_ids) requested(device_id)
    left join public.devices device on device.id = requested.device_id
    left join public.device_empresa_assignments assignment
      on assignment.device_id = requested.device_id
     and assignment.empresa_id = p_empresa_id
     and assignment.released_at is null
    where device.id is null
       or assignment.device_id is null
       or lower(coalesce(device.provider, '')) <> 'uazapi'
  ) then
    raise exception 'Voice reply device must be an active company UAZAPI assignment' using errcode = '22023';
  end if;

  select to_jsonb(override_row) into v_previous
  from private.eva_feature_flag_overrides override_row
  where override_row.empresa_id = p_empresa_id
    and override_row.flag_key = 'eva.voice_reply';

  v_config := jsonb_build_object(
    'mode', p_mode,
    'provider', 'elevenlabs',
    'voice_id', nullif(btrim(coalesce(p_voice_id, '')), ''),
    'model_id', p_model_id,
    'output_format', p_output_format,
    'max_text_chars', p_max_text_chars,
    'device_ids', to_jsonb(coalesce(p_device_ids, '{}'::uuid[]))
  );
  v_new := jsonb_build_object('enabled', p_enabled, 'config', v_config);

  insert into private.eva_feature_flag_overrides(
    empresa_id, flag_key, enabled, config, updated_by, updated_at
  ) values (
    p_empresa_id, 'eva.voice_reply', p_enabled, v_config, v_actor, now()
  )
  on conflict(empresa_id, flag_key) do update set
    enabled = excluded.enabled,
    config = excluded.config,
    updated_by = excluded.updated_by,
    updated_at = excluded.updated_at;

  insert into private.eva_feature_flag_audit(
    empresa_id, flag_key, previous_value, new_value, reason, actor_user_id, actor_role
  ) values (
    p_empresa_id, 'eva.voice_reply', v_previous, v_new, btrim(p_reason), v_actor, v_role
  );

  return v_new || jsonb_build_object('externalEffects', false);
end;
$$;

create or replace function public.eva_voice_reply_resolve(
  p_empresa_id uuid,
  p_device_id uuid
) returns jsonb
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
     or nullif(btrim(coalesce(v_config->>'voice_id', '')), '') is null
     or not (coalesce(v_config->'device_ids', '[]'::jsonb) ? p_device_id::text) then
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

revoke all on function public.eva_voice_reply_configure(
  uuid, boolean, uuid[], text, text, text, text, integer, text
) from public, anon;
grant execute on function public.eva_voice_reply_configure(
  uuid, boolean, uuid[], text, text, text, text, integer, text
) to authenticated, service_role;

revoke all on function public.eva_voice_reply_resolve(uuid, uuid)
from public, anon, authenticated;
grant execute on function public.eva_voice_reply_resolve(uuid, uuid)
to service_role;

commit;
