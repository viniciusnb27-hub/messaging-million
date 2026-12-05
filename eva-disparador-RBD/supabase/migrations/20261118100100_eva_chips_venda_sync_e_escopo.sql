-- Chips compartilhados entre os agentes de venda, parte 2: duas ações do dono pela tela.
--
--   eva_sales_chip_pool_sync(empresa, chave, motivo)
--     Só C-Level (mesma checagem de eva_customer_type_agents_configure). Com a flag
--     'eva.chips_venda_compartilhados' ligada, liga os chips ativos do grupo da empresa a todos os
--     agentes de venda (type 'prospecting', ativos; com a coluna agents.role_group, só 'venda').
--     Chip ativo = atribuição ativa à empresa e etapa 'ativo' em private.eva_chip_pool_members
--     (chip sem registro conta como 'ativo', a regra do grupo de chips). Ficam de fora:
--       * chip de OTP do portal (eva_clinic_product_config.metadata.patientRegistrationDeviceId,
--         ou vínculo com o agente PATIENT_SELF_REGISTRATION_OTP_ONLY);
--       * chip de recebimento: tem receptivo ativo e nenhum agente de prospecção ativo;
--       * chip de outro produto que o do funil do agente (a reserva recusaria: device_product_mismatch).
--     Só ACRESCENTA vínculos (on conflict do nothing): não tira, não reativa vínculo em
--     'draining' e não muda daily_limit de vínculo existente. O vínculo novo herda o menor
--     daily_limit de prospecção já existente no chip (padrão 200), para não abrir cota maior.
--     Flag desligada: recusa. Idempotente por chave (eva_commands).
--
--   eva_whatsapp_campaign_reply_authorize_all_devices(empresa, campanha, validade, tentativas, chave, motivo)
--     Diretoria (private.eva_whatsapp_scope_admin_actor, C-Level com '*'). Autoriza de uma vez o
--     escopo campaign_reply da campanha em TODOS os chips dela (vínculos ativos do agente da
--     campanha, conectados, uazapi e atribuídos à empresa). Mesmas regras de
--     eva_whatsapp_campaign_reply_authorize: validade até 7 dias, 1..1000 tentativas, 1..1000
--     contatos por chip (os ainda não enviados e os enviados por aquele chip), controle
--     whatsapp_agent_reply ligado. Chip fora da regra é pulado com o motivo; nenhum chip válido =
--     recusa. Autorizar de novo substitui o escopo vivo da campanha em cada chip.
--
-- Nenhuma ação liga flag, provedor, agendador ou efeito externo.
-- SECURITY DEFINER (justificativa): as duas leem e gravam agent_devices, agentes, atribuições de
-- chip, private.eva_chip_pool_members e private.eva_whatsapp_agent_reply_scopes, que o navegador
-- não acessa; cada uma confere o dono por dentro e tem GRANT só para authenticated.
-- dono: Ederson (Diretoria) liga e desliga eva.chips_venda_compartilhados (migration 20261118100000).

begin;

insert into public.eva_reason_codes(code, domain, title, risk_class)
values ('SALES_CHIP_POOL_SYNC', 'INTEGRATIONS', 'Chips do grupo ligados a todos os agentes de venda', 'HIGH')
on conflict (code) do nothing;

insert into public.eva_command_catalog(command_type, domain, record_type, mutation_mode,
  required_capability, risk_class, requires_human_approval, external_effect)
values
  ('whatsapp.sales_chip_pool.sync', 'INTEGRATIONS', 'agent_device_pool', 'COMPLETE_ACTION',
    'integrations.salvy.manage', 'HIGH', true, false),
  ('whatsapp.campaign_reply.authorize_all_devices', 'INTEGRATIONS', 'blast_campaign', 'COMPLETE_ACTION',
    '*', 'HIGH', true, true)
on conflict (command_type) do nothing;

-- ── 1. Sincronizar os chips do grupo com os agentes de venda ─────────────────────────────
create or replace function public.eva_sales_chip_pool_sync(
  p_empresa_id uuid,
  p_idempotency_key text,
  p_reason text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid;
  v_command public.eva_commands;
  v_payload jsonb;
  v_result jsonb;
  v_added jsonb;
  v_added_count integer;
  v_agents jsonb;
  v_chips jsonb;
  v_skipped jsonb;
begin
  v_actor := private.eva_chip_pipeline_require_owner(p_empresa_id);
  if char_length(btrim(coalesce(p_idempotency_key, ''))) not between 16 and 200
    or char_length(btrim(coalesce(p_reason, ''))) not between 8 and 240 then
    raise exception 'sales_chip_pool_sync_invalid_request' using errcode = '22023';
  end if;
  if not private.eva_chips_flag(p_empresa_id, 'eva.chips_venda_compartilhados') then
    raise exception 'sales_chip_pool_sync_disabled' using errcode = '55000';
  end if;

  v_payload := jsonb_build_object('empresaId', p_empresa_id, 'reason', btrim(p_reason),
    'actorUserId', v_actor);
  perform pg_advisory_xact_lock(hashtextextended('sales.chip_pool.sync:' || p_empresa_id::text, 0));
  select * into v_command from public.eva_commands
   where empresa_id = p_empresa_id and command_type = 'whatsapp.sales_chip_pool.sync'
     and idempotency_key = btrim(p_idempotency_key) for update;
  if found then
    if v_command.payload is distinct from v_payload or v_command.status <> 'EXECUTED' then
      raise exception 'sales_chip_pool_sync_idempotency_conflict' using errcode = '22023';
    end if;
    return v_command.result || jsonb_build_object('replayed', true);
  end if;

  -- Agentes de venda: prospecção ativa da empresa; role_group (frente de públicos) quando existir.
  select coalesce(jsonb_agg(jsonb_build_object('agent_id', agent.id, 'product_key', pipeline.product_key)
           order by agent.id), '[]'::jsonb)
    into v_agents
    from public.agents agent
    left join public.pipelines pipeline
      on pipeline.id = agent.crm_pipeline_id and pipeline.empresa_id = agent.empresa_id
     and pipeline.archived_at is null
   where agent.empresa_id = p_empresa_id
     and agent.status = 'active'
     and agent.type = 'prospecting'
     and coalesce(to_jsonb(agent)->>'role_group', 'venda') = 'venda'
     and coalesce(agent.restrictions, '') <> 'PATIENT_SELF_REGISTRATION_OTP_ONLY';

  -- Chips ativos do grupo, o teto que o vínculo novo herda e o motivo de ficar de fora.
  select coalesce(jsonb_agg(jsonb_build_object('device_id', chip.device_id,
           'product_key', chip.product_key, 'daily_limit', chip.daily_limit,
           'skip_reason', chip.skip_reason) order by chip.device_id), '[]'::jsonb)
    into v_chips
    from (
      select device.id as device_id, assignment.product_key,
        coalesce((select min(b.daily_limit) from public.agent_devices b
                    join public.agents a on a.id = b.agent_id
                   where b.device_id = device.id and b.lifecycle = 'active' and b.daily_limit >= 1
                     and a.status = 'active' and a.type = 'prospecting'
                     and a.empresa_id = p_empresa_id), 200) as daily_limit,
        case
          when exists (select 1 from public.eva_clinic_product_config config
                        where config.empresa_id = p_empresa_id
                          and config.metadata->>'patientRegistrationDeviceId' = device.id::text)
            or exists (select 1 from public.agent_devices b join public.agents a on a.id = b.agent_id
                        where b.device_id = device.id and b.lifecycle = 'active'
                          and a.restrictions = 'PATIENT_SELF_REGISTRATION_OTP_ONLY')
            then 'otp'
          when exists (select 1 from public.agent_devices b join public.agents a on a.id = b.agent_id
                        where b.device_id = device.id and b.lifecycle = 'active' and a.status = 'active'
                          and a.type = 'receptive' and a.empresa_id = p_empresa_id)
            and not exists (select 1 from public.agent_devices b join public.agents a on a.id = b.agent_id
                        where b.device_id = device.id and b.lifecycle = 'active' and a.status = 'active'
                          and a.type = 'prospecting' and a.empresa_id = p_empresa_id)
            then 'receptive_only'
          else null
        end as skip_reason
        from public.device_empresa_assignments assignment
        join public.devices device on device.id = assignment.device_id
        left join private.eva_chip_pool_members member
          on member.device_id = device.id and member.empresa_id = p_empresa_id
       where assignment.empresa_id = p_empresa_id
         and assignment.released_at is null
         and coalesce(member.stage, 'ativo') = 'ativo'
    ) chip;

  -- Serializa com o trigger e com save_agent_device_pool (mesma trava por chip).
  perform device.id from public.devices device
    join jsonb_to_recordset(v_chips) as chip(device_id uuid, skip_reason text)
      on chip.device_id = device.id and chip.skip_reason is null
   order by device.id for update of device;

  with inserted as (
    insert into public.agent_devices(agent_id, device_id, weight, daily_limit, lifecycle, updated_at)
    select agent.agent_id, chip.device_id, 1, chip.daily_limit, 'active', now()
      from jsonb_to_recordset(v_agents) as agent(agent_id uuid, product_key text)
      join jsonb_to_recordset(v_chips)
        as chip(device_id uuid, product_key text, daily_limit integer, skip_reason text)
        on chip.skip_reason is null
       and agent.product_key is not null
       and chip.product_key is not distinct from agent.product_key
    on conflict (agent_id, device_id) do nothing
    returning agent_id, device_id
  )
  select coalesce(jsonb_agg(jsonb_build_object('agentId', agent_id, 'deviceId', device_id)
           order by agent_id, device_id), '[]'::jsonb), count(*)::integer
    into v_added, v_added_count
    from inserted;

  select coalesce(jsonb_agg(jsonb_build_object('deviceId', chip.device_id, 'reason', chip.skip_reason)
           order by chip.device_id), '[]'::jsonb)
    into v_skipped
    from jsonb_to_recordset(v_chips) as chip(device_id uuid, skip_reason text)
   where chip.skip_reason is not null;
  select coalesce(jsonb_agg(agent.agent_id order by agent.agent_id), '[]'::jsonb) into v_agents
    from jsonb_to_recordset(v_agents) as agent(agent_id uuid);
  select coalesce(jsonb_agg(chip.device_id order by chip.device_id), '[]'::jsonb) into v_chips
    from jsonb_to_recordset(v_chips) as chip(device_id uuid, skip_reason text)
   where chip.skip_reason is null;

  insert into public.eva_commands(empresa_id, command_type, aggregate_type, aggregate_id,
    idempotency_key, payload, status, required_capability, risk_class, external_effect,
    dry_run, reason_code, actor_user_id, approved_by, approved_at)
  values (p_empresa_id, 'whatsapp.sales_chip_pool.sync', 'crm_empresa', p_empresa_id,
    btrim(p_idempotency_key), v_payload, 'EXECUTED', 'integrations.salvy.manage', 'HIGH', false, false,
    'SALES_CHIP_POOL_SYNC', v_actor, v_actor, now()) returning * into v_command;
  v_result := jsonb_build_object('commandId', v_command.id, 'status', 'EXECUTED',
    'agents', v_agents, 'chips', v_chips, 'skippedChips', v_skipped,
    'added', v_added, 'addedCount', v_added_count,
    'providerNetworkAttempted', false, 'replayed', false);
  update public.eva_commands set result = v_result, updated_at = now() where id = v_command.id;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id)
  values (p_empresa_id, 'crm_empresa', p_empresa_id, 'SALES_CHIP_POOL_SYNCED',
    'SALES_CHIP_POOL_SYNC', v_result, v_actor);
  return v_result;
end $$;
revoke all on function public.eva_sales_chip_pool_sync(uuid, text, text) from public, anon, service_role;
grant execute on function public.eva_sales_chip_pool_sync(uuid, text, text) to authenticated;

-- ── 2. Escopo campaign_reply da campanha em todos os chips dela ──────────────────────────
create or replace function public.eva_whatsapp_campaign_reply_authorize_all_devices(
  p_empresa_id uuid, p_campaign_id uuid, p_expires_at timestamptz, p_max_attempts integer,
  p_idempotency_key text, p_reason text
) returns jsonb language plpgsql security definer set search_path = pg_catalog, private, public as $$
declare
  v_actor uuid; v_command public.eva_commands; v_campaign public.blast_campaigns;
  v_payload jsonb; v_result jsonb; v_device uuid; v_scope_id uuid; v_replaced uuid;
  v_contact_count integer; v_contact_uuids uuid[]; v_destination_hashes jsonb;
  v_scopes jsonb := '[]'::jsonb; v_skipped jsonb := '[]'::jsonb;
begin
  v_actor := private.eva_whatsapp_scope_admin_actor(p_empresa_id);
  if p_campaign_id is null or p_expires_at is null
    or p_max_attempts is null or p_max_attempts not between 1 and 1000
    or char_length(btrim(coalesce(p_idempotency_key, ''))) not between 16 and 200
    or char_length(btrim(coalesce(p_reason, ''))) not between 8 and 240 then
    raise exception 'whatsapp_campaign_reply_invalid_request' using errcode = '22023';
  end if;
  v_payload := jsonb_build_object('campaignId', p_campaign_id, 'expiresAt', p_expires_at,
    'maxAttempts', p_max_attempts, 'reason', btrim(p_reason), 'actorUserId', v_actor,
    'routeKind', 'campaign_reply', 'allDevices', true);
  perform pg_advisory_xact_lock(hashtextextended('campaign.reply:' || p_empresa_id::text, 0));
  select * into v_command from public.eva_commands
   where empresa_id = p_empresa_id and command_type = 'whatsapp.campaign_reply.authorize_all_devices'
     and idempotency_key = btrim(p_idempotency_key) for update;
  if found then
    if v_command.payload is distinct from v_payload or v_command.status <> 'EXECUTED' then
      raise exception 'whatsapp_campaign_reply_idempotency_conflict' using errcode = '22023';
    end if;
    return v_command.result || jsonb_build_object('replayed', true);
  end if;
  if p_expires_at <= now() or p_expires_at > now() + interval '7 days' then
    raise exception 'whatsapp_campaign_reply_invalid_expiration' using errcode = '22023';
  end if;

  select * into v_campaign from public.blast_campaigns
   where id = p_campaign_id and empresa_id = p_empresa_id and channel = 'whatsapp'
     and status::text in ('pending', 'running', 'paused', 'completed') for update;
  if not found then raise exception 'whatsapp_campaign_reply_campaign_not_eligible' using errcode = '42501'; end if;
  perform 1 from public.agents where id = v_campaign.agent_id and empresa_id = p_empresa_id
    and type = 'prospecting' and status = 'active' for share;
  if not found then raise exception 'whatsapp_campaign_reply_agent_not_eligible' using errcode = '42501'; end if;
  if not private.eva_whatsapp_scope_effect_allowed('whatsapp_agent_reply', p_empresa_id) then
    raise exception 'whatsapp_campaign_reply_effect_disabled' using errcode = '55000';
  end if;

  perform 1 from public.blast_contacts where campaign_id = p_campaign_id order by id for share;

  -- Chips da campanha: vínculos ativos do agente da campanha (e o chip fixo da campanha, se houver).
  for v_device in
    select distinct candidate.device_id
      from (
        select binding.device_id from public.agent_devices binding
         where binding.agent_id = v_campaign.agent_id and binding.lifecycle = 'active'
        union
        select v_campaign.device_id where v_campaign.device_id is not null
      ) candidate
     order by candidate.device_id
  loop
    perform 1 from public.devices where id = v_device and status = 'connected'
      and lower(coalesce(provider, '')) = 'uazapi' for share;
    if not found then
      v_skipped := v_skipped || jsonb_build_object('deviceId', v_device, 'reason', 'device_not_eligible');
      continue;
    end if;
    perform 1 from public.device_empresa_assignments where device_id = v_device
      and empresa_id = p_empresa_id and released_at is null for share;
    if not found then
      v_skipped := v_skipped || jsonb_build_object('deviceId', v_device, 'reason', 'assignment_missing');
      continue;
    end if;

    select count(*), array_agg(c.id order by c.id), jsonb_object_agg(c.id::text, c.hash)
      into v_contact_count, v_contact_uuids, v_destination_hashes
      from (select id, private.eva_whatsapp_scope_blast_hash(phone) as hash
              from public.blast_contacts
             where campaign_id = p_campaign_id
               and (sent_device_id is null or sent_device_id = v_device)) c
     where c.hash is not null;
    if v_contact_count not between 1 and 1000 then
      v_skipped := v_skipped || jsonb_build_object('deviceId', v_device,
        'reason', 'contact_count_out_of_range', 'contacts', v_contact_count);
      continue;
    end if;

    v_replaced := null;
    update private.eva_whatsapp_agent_reply_scopes set active = false
     where empresa_id = p_empresa_id and campaign_id = p_campaign_id
       and device_id = v_device and agent_id = v_campaign.agent_id
       and route_kind = 'campaign_reply' and active
    returning id into v_replaced;

    insert into private.eva_whatsapp_agent_reply_scopes(empresa_id, device_id, agent_id,
      route_kind, campaign_id, conversation_id, active, starts_at, expires_at,
      max_attempts, used_attempts, reason, approved_contact_ids, approved_destination_hashes)
    values (p_empresa_id, v_device, v_campaign.agent_id, 'campaign_reply', p_campaign_id, null,
      true, now(), p_expires_at, p_max_attempts, 0, btrim(p_reason), v_contact_uuids, v_destination_hashes)
    returning id into v_scope_id;
    v_scopes := v_scopes || jsonb_build_object('deviceId', v_device, 'scopeId', v_scope_id,
      'replacedScopeId', v_replaced, 'approvedContacts', v_contact_count);
  end loop;

  if jsonb_array_length(v_scopes) = 0 then
    raise exception 'whatsapp_campaign_reply_no_eligible_device' using errcode = '55000';
  end if;

  insert into public.eva_commands(empresa_id, command_type, aggregate_type, aggregate_id,
    idempotency_key, payload, status, required_capability, risk_class, external_effect,
    dry_run, reason_code, actor_user_id, approved_by, approved_at)
  values (p_empresa_id, 'whatsapp.campaign_reply.authorize_all_devices', 'blast_campaign', p_campaign_id,
    btrim(p_idempotency_key), v_payload, 'EXECUTED', '*', 'HIGH', true, false,
    'WHATSAPP_REPLY_SCOPE_ADMIN', v_actor, v_actor, now()) returning * into v_command;
  v_result := jsonb_build_object('commandId', v_command.id, 'status', 'EXECUTED',
    'campaignId', p_campaign_id, 'agentId', v_campaign.agent_id,
    'scopes', v_scopes, 'skippedDevices', v_skipped,
    'expiresAt', p_expires_at, 'maxAttempts', p_max_attempts,
    'providerNetworkAttempted', false, 'replayed', false);
  update public.eva_commands set result = v_result, updated_at = now() where id = v_command.id;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id)
  values (p_empresa_id, 'blast_campaign', p_campaign_id, 'WHATSAPP_CAMPAIGN_REPLY_AUTHORIZED_ALL_DEVICES',
    'WHATSAPP_REPLY_SCOPE_ADMIN', v_result, v_actor);
  return v_result;
end $$;
revoke all on function public.eva_whatsapp_campaign_reply_authorize_all_devices(uuid, uuid, timestamptz, integer, text, text)
  from public, anon, service_role;
grant execute on function public.eva_whatsapp_campaign_reply_authorize_all_devices(uuid, uuid, timestamptz, integer, text, text)
  to authenticated;

notify pgrst, 'reload schema';
commit;
