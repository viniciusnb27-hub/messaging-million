-- Resposta em voz para qualquer chip conectado da empresa (pedido do dono em 09/11), sem canário fixo no Chip06.
-- O runtime já vale por empresa desde 20261107135000 (eva_voice_reply_resolve); sobrava o acoplamento ao Chip06
-- nas telas de teste e no render da biblioteca. Esta migration só adiciona:
--   * a flag eva.voz_todos_chips, DESLIGADA por padrão (o dono liga depois, por empresa ou global);
--   * public.eva_voice_test_device_resolve: escolhe o chip do teste/render pela EVA (chip pedido, chip da
--     conversa de teste pelo hash do telefone, ou o único chip conectado), recusando chip fora da empresa,
--     que não seja UAZAPI ou que não esteja conectado.
-- Não liga flag, não envia nada, não altera tetos de gasto, opt-out nem a regra "só responde a quem mandou áudio".
-- dono: C-Level (dono da Eva) liga e desliga a flag eva.voz_todos_chips.
-- SECURITY DEFINER (justificativa): lê flags e conversas em private/RLS; só roda para o service_role
-- (recusa com 42501); search_path fixo; GRANT somente ao service_role.
begin;

insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.voz_todos_chips', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

create or replace function public.eva_voice_test_device_resolve(
  p_empresa_id uuid,
  p_phone_hash text default null,
  p_device_id uuid default null
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_enabled boolean := false;
  v_ids uuid[];
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_empresa_id is null
     or (p_phone_hash is not null and p_phone_hash !~ '^[0-9a-f]{64}$') then
    raise exception 'invalid_voice_test_device_scope' using errcode = '22023';
  end if;

  select coalesce(override_row.enabled, default_row.enabled, false)
    into v_enabled
  from private.eva_feature_flag_defaults default_row
  left join private.eva_feature_flag_overrides override_row
    on override_row.flag_key = default_row.flag_key
   and override_row.empresa_id = p_empresa_id
  where default_row.flag_key = 'eva.voz_todos_chips';
  if not coalesce(v_enabled, false) then
    return jsonb_build_object('ok', false, 'reason', 'flag_off');
  end if;

  -- Chips elegíveis: UAZAPI, atribuídos à empresa agora e conectados.
  select coalesce(array_agg(device.id order by device.id), '{}')
    into v_ids
  from public.devices device
  join public.device_empresa_assignments assignment
    on assignment.device_id = device.id
   and assignment.empresa_id = p_empresa_id
   and assignment.released_at is null
  where lower(coalesce(device.provider, '')) = 'uazapi'
    and device.status = 'connected';

  if p_device_id is not null then
    if p_device_id = any (v_ids) then
      return jsonb_build_object('ok', true, 'device_id', p_device_id, 'source', 'requested');
    end if;
    return jsonb_build_object('ok', false, 'reason', 'device_not_eligible');
  end if;

  if cardinality(v_ids) = 0 then
    return jsonb_build_object('ok', false, 'reason', 'no_connected_device');
  end if;

  if p_phone_hash is not null then
    select coalesce(array_agg(distinct conversation.device_id), '{}')
      into v_ids
    from public.conversations conversation
    where conversation.empresa_id = p_empresa_id
      and conversation.device_id = any (v_ids)
      and conversation.status = 'active'
      and encode(
        extensions.digest(
          private.eva_canonical_blast_contact_phone_strict(conversation.contact_number),
          'sha256'
        ),
        'hex'
      ) = p_phone_hash;
    if cardinality(v_ids) = 1 then
      return jsonb_build_object('ok', true, 'device_id', v_ids[1], 'source', 'conversation');
    end if;
    return jsonb_build_object(
      'ok', false,
      'reason', case when cardinality(v_ids) = 0 then 'conversation_not_found' else 'device_ambiguous' end
    );
  end if;

  if cardinality(v_ids) = 1 then
    return jsonb_build_object('ok', true, 'device_id', v_ids[1], 'source', 'only_connected');
  end if;
  return jsonb_build_object('ok', false, 'reason', 'device_ambiguous');
end;
$$;

revoke all on function public.eva_voice_test_device_resolve(uuid, text, uuid) from public, anon, authenticated;
grant execute on function public.eva_voice_test_device_resolve(uuid, text, uuid) to service_role;

commit;
