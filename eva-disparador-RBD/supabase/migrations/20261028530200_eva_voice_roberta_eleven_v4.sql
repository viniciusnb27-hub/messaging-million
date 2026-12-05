-- Voz da MobiMedical (28/10): Roberta (ElevenLabs) com o modelo Eleven v4, que cobre português.
-- O dono escolheu a voz; continua trocável no cartão ElevenLabs em Integrações.
--   * eva_voice_reply_configure passa a aceitar eleven_v4 além de eleven_flash_v2_5 (mesmo corpo, só
--     a lista de modelos muda; as permissões da função são mantidas);
--   * o padrão da flag eva.voice_reply e as configurações já existentes ganham a voz e o modelo;
--   * a voz conta como escolhida, liberando "Gerar biblioteca" (a geração roda só depois do deploy).
-- Não liga nem desliga nada: o estado da flag fica como está.
-- SECURITY DEFINER (justificativa): as funções leem e gravam tabelas de private (sem acesso do navegador); as do serviço
-- só rodam para o service_role e as do painel recusam (42501) quem não é o C-Level dono; search_path fixo.
-- dono: C-Level (dono da Eva) liga e desliga a resposta em voz pelo cartão ElevenLabs em Integrações.
begin;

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
  if p_model_id not in ('eleven_flash_v2_5', 'eleven_v4') then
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

revoke all on function public.eva_voice_reply_configure(
  uuid, boolean, uuid[], text, text, text, text, integer, text
) from public, anon;
grant execute on function public.eva_voice_reply_configure(
  uuid, boolean, uuid[], text, text, text, text, integer, text
) to authenticated, service_role;

update private.eva_feature_flag_defaults
   set config = config || jsonb_build_object(
         'voice_id', 'RGymW84CSmfVugnA5tvA', 'model_id', 'eleven_v4')
 where flag_key = 'eva.voice_reply';

update private.eva_feature_flag_overrides
   set config = config || jsonb_build_object(
         'voice_id', 'RGymW84CSmfVugnA5tvA', 'model_id', 'eleven_v4'),
       updated_at = now()
 where flag_key = 'eva.voice_reply';

insert into private.eva_voice_economy_settings(empresa_id, voice_chosen_at)
select o.empresa_id, now()
  from private.eva_feature_flag_overrides o
 where o.flag_key = 'eva.voice_reply'
on conflict (empresa_id) do update set voice_chosen_at = coalesce(
  private.eva_voice_economy_settings.voice_chosen_at, excluded.voice_chosen_at);

commit;
