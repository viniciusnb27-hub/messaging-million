-- Recuperação do disparo oficial: recibos independentes do envio, registro atômico do aceite
-- e prévia de campanha compatível com números da Cloud API.
-- Esta migration não liga flag, não publica Edge e não acessa nenhum provedor.
begin;

alter table public.blast_contacts
  add column if not exists official_checked_at timestamptz;
create index if not exists blast_contacts_official_reconcile_due_idx
  on public.blast_contacts (official_checked_at nulls first, id)
  where official_message_id is not null
    and official_status in ('queued', 'accepted', 'sent', 'unknown');

-- SECURITY DEFINER (justificativa): só service_role confirma um aceite já obtido do MM.
-- A linha do contato é travada antes de gravar recibo e consumo do teto na mesma transação.
-- Repetir o mesmo messageId não duplica o log nem regride um status recebido por webhook.
create or replace function public.eva_blast_official_record_queued(
  p_contact_id uuid, p_claim_token uuid, p_message_id uuid, p_device_id uuid,
  p_would_block boolean default false)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_contact public.blast_contacts;
  v_empresa uuid;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_message_id is null or p_device_id is null or p_claim_token is null then
    raise exception 'official_receipt_required' using errcode = '22023';
  end if;

  select * into v_contact from public.blast_contacts where id = p_contact_id for update;
  if v_contact.id is null then return false; end if;
  if v_contact.official_message_id = p_message_id and v_contact.sent_device_id = p_device_id then
    return true;
  end if;
  if v_contact.official_message_id is not null then
    raise exception 'official_receipt_conflict' using errcode = '22023';
  end if;
  if v_contact.status <> 'processing' or v_contact.claim_token is distinct from p_claim_token then
    return false;
  end if;

  select empresa_id into v_empresa from public.blast_campaigns where id = v_contact.campaign_id;
  if not exists (
    select 1 from private.eva_whatsapp_official_numbers
     where device_id = p_device_id and empresa_id = v_empresa) then
    raise exception 'official_number_empresa_mismatch' using errcode = '42501';
  end if;

  if not public.eva_contact_proactive_record(v_empresa, 'whatsapp', v_contact.phone,
      'blast', coalesce(p_would_block, false)) then
    raise exception 'official_frequency_record_failed' using errcode = '55000';
  end if;

  update public.blast_contacts
     set status = 'sent', sent_at = now(), sent_device_id = p_device_id,
         provider_message_id = p_message_id::text, official_message_id = p_message_id,
         official_status = 'queued', official_status_at = now(), official_checked_at = now(),
         official_error = null, error_message = null,
         claimed_at = null, claim_token = null, next_attempt_at = null
   where id = p_contact_id;
  return true;
end;
$$;
revoke all on function public.eva_blast_official_record_queued(uuid, uuid, uuid, uuid, boolean)
  from public, anon, authenticated;
grant execute on function public.eva_blast_official_record_queued(uuid, uuid, uuid, uuid, boolean)
  to service_role;

-- SECURITY DEFINER (justificativa): helper privado usado pelas RPCs de prévia/disparo que
-- já validam identidade, empresa e dono. O GRANT permanece fechado a todos os papéis de API.
-- Corpo completo: evita patch de SQL por expressão regular e mantém os locks na RPC de launch.
create or replace function private.eva_campaign_launch_state(p_campaign_id uuid)
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, public, private as $$
declare
  v_campaign public.blast_campaigns;
  v_official boolean;
  v_template private.eva_whatsapp_official_templates;
  v_number record;
  v_agent record;
  v_messages jsonb;
  v_pool_on boolean;
  v_day date := (now() at time zone 'America/Sao_Paulo')::date;
  v_chips jsonb := '[]'::jsonb;
  v_chip record;
  v_capacity jsonb;
  v_stage text;
  v_connected boolean;
  v_sends boolean;
  v_remaining integer;
  v_scope jsonb;
  v_sending integer := 0;
  v_remaining_today integer := 0;
  v_daily_capacity integer := 0;
  v_checks jsonb := '[]'::jsonb;
  v_counts record;
  v_pace integer;
  v_whatsapp_allowed boolean;
  v_reply_allowed boolean;
  v_mode text;
  v_not_allowlisted integer := 0;
  v_optouts integer;
  v_optouts_24h integer;
  v_optouts_prev integer;
  v_last_launch private.eva_campaign_launches;
  v_window_open boolean;
begin
  select * into v_campaign from public.blast_campaigns where id = p_campaign_id;
  if v_campaign.id is null then
    raise exception 'campaign_launch_not_found' using errcode = 'P0002';
  end if;

  v_official := v_campaign.dispatch_channel = 'meta_official';

  select a.id, a.name, a.status, a.type,
         c.first_prospecting_message, c.prospecting_messages, c.agent_persona_name, c.company_name
    into v_agent
    from public.agents a
    left join public.agent_config c on c.agent_id = a.id
   where a.id = v_campaign.agent_id;

  -- As mesmas variações que o blast-processor usa (prospecting_messages, senão a primeira).
  v_messages := case
    when jsonb_typeof(v_agent.prospecting_messages) = 'array' and exists (
      select 1 from jsonb_array_elements(v_agent.prospecting_messages) m
       where jsonb_typeof(m) = 'string' and btrim(m #>> '{}') <> '')
    then (select jsonb_agg(m) from jsonb_array_elements(v_agent.prospecting_messages) m
           where jsonb_typeof(m) = 'string' and btrim(m #>> '{}') <> '')
    when nullif(btrim(coalesce(v_agent.first_prospecting_message, '')), '') is not null
    then jsonb_build_array(v_agent.first_prospecting_message)
    else '[]'::jsonb end;

  v_pool_on := private.eva_chips_flag(v_campaign.empresa_id, 'eva.chips_pool');

  -- O ramo legado mantém suas verificações de conexão, grupo e escopo de resposta.
  if not v_official then
  -- Chips: os vínculos ativos do agente da campanha (o mesmo grupo do blast-processor).
  for v_chip in
    select d.id, d.name, d.phone_number, d.status::text as status, d.provider, d.circuit_open_until,
           b.daily_limit,
           exists (select 1 from public.device_empresa_assignments x
                    where x.device_id = d.id and x.empresa_id = v_campaign.empresa_id
                      and x.released_at is null) as assigned,
           coalesce((select u.sent_count from public.device_daily_usage u
                      where u.device_id = d.id and u.day = v_day), 0) as sent_today
      from public.agent_devices b
      join public.devices d on d.id = b.device_id
     where b.agent_id = v_campaign.agent_id and b.lifecycle = 'active'
     order by d.name, d.id
  loop
    v_connected := v_chip.status = 'connected'
      and (v_chip.circuit_open_until is null or v_chip.circuit_open_until <= now());
    v_stage := null;
    v_remaining := greatest(coalesce(v_chip.daily_limit, 200) - v_chip.sent_today, 0);
    if v_pool_on and v_chip.assigned then
      v_capacity := private.eva_chip_pool_capacity(v_chip.id);
      v_stage := v_capacity->>'stage';
      v_remaining := least(v_remaining, coalesce((v_capacity->'remaining'->>'blast')::integer, 0));
    end if;
    v_sends := v_connected and v_chip.assigned
      and (v_stage is null or v_stage in ('rampa', 'ativo'));

    -- Quem responde neste chip: escopo receptivo contínuo vivo (agente receptivo ativo no
    -- chip) ou escopo de resposta desta campanha neste chip, dentro do prazo e com tentativas.
    select jsonb_build_object('kind', case s.route_kind when 'campaign_reply' then 'campaign' else 'receptive' end,
             'scopeId', s.id, 'expiresAt', s.expires_at)
      into v_scope
      from private.eva_whatsapp_agent_reply_scopes s
      join public.agents ag on ag.id = s.agent_id and ag.status = 'active'
      join public.agent_devices bind on bind.agent_id = s.agent_id and bind.device_id = s.device_id
        and bind.lifecycle = 'active'
     where s.empresa_id = v_campaign.empresa_id and s.device_id = v_chip.id and s.active
       and s.starts_at <= now() and s.expires_at > now()
       and ((s.route_kind = 'spontaneous_inbound' and ag.type = 'receptive')
         or (s.route_kind = 'campaign_reply' and s.campaign_id = v_campaign.id
             and s.used_attempts < s.max_attempts))
     order by (s.route_kind = 'campaign_reply') desc, s.expires_at desc
     limit 1;

    if v_sends then
      v_sending := v_sending + 1;
      v_remaining_today := v_remaining_today + v_remaining;
      v_daily_capacity := v_daily_capacity + coalesce(v_chip.daily_limit, 200);
    end if;

    v_chips := v_chips || jsonb_build_object(
      'deviceId', v_chip.id, 'name', v_chip.name, 'phoneNumber', v_chip.phone_number,
      'status', v_chip.status, 'provider', v_chip.provider, 'connected', v_connected,
      'assigned', v_chip.assigned, 'stage', v_stage, 'sends', v_sends,
      'dailyLimit', coalesce(v_chip.daily_limit, 200), 'sentToday', v_chip.sent_today,
      'remainingToday', case when v_sends then v_remaining else 0 end,
      'replyScope', v_scope);

    if not v_connected then
      v_checks := v_checks || jsonb_build_object('code', 'chip_offline', 'level', 'warning',
        'deviceId', v_chip.id,
        'message', format('Chip %s está fora do ar e não entra no envio. Reconecte pelo QR.', coalesce(v_chip.name, 'sem nome')));
    elsif not v_chip.assigned then
      v_checks := v_checks || jsonb_build_object('code', 'chip_not_assigned', 'level', 'warning',
        'deviceId', v_chip.id,
        'message', format('Chip %s não está ligado a esta empresa e não entra no envio.', coalesce(v_chip.name, 'sem nome')));
    elsif not v_sends then
      v_checks := v_checks || jsonb_build_object('code', 'chip_stage_blocked', 'level', 'warning',
        'deviceId', v_chip.id,
        'message', format('Chip %s está na etapa %s do grupo de chips e não dispara.', coalesce(v_chip.name, 'sem nome'), v_stage));
    elsif v_scope is null then
      v_checks := v_checks || jsonb_build_object('code', 'reply_scope_missing', 'level', 'block',
        'deviceId', v_chip.id,
        'message', format('Chip %s não tem escopo de resposta ativo: quem responder fica sem a IA. Autorize em Integrações.', coalesce(v_chip.name, 'sem nome')));
    end if;
    v_scope := null;
  end loop;

  else
    -- O número oficial não tem sessão por QR nem cota de chip. O MM valida token, limite
    -- por BM e velocidade antes do envio; aqui validamos somente a configuração da empresa.
    select * into v_template from private.eva_whatsapp_official_templates
     where id = v_campaign.official_template_id and empresa_id = v_campaign.empresa_id;
    v_messages := case when v_template.id is not null
      then jsonb_build_array(coalesce(v_template.body_preview, v_template.name))
      else '[]'::jsonb end;

    if not private.eva_chips_flag(v_campaign.empresa_id, 'eva.disparo_oficial')
       or not private.eva_chips_flag(v_campaign.empresa_id, 'eva.whatsapp_cloud') then
      v_checks := v_checks || jsonb_build_object('code', 'official_disabled', 'level', 'block',
        'message', 'O disparo pelo WhatsApp oficial está desligado para esta empresa.');
    end if;
    if v_template.id is null or v_template.status <> 'APPROVED' then
      v_checks := v_checks || jsonb_build_object('code', 'official_template_invalid', 'level', 'block',
        'message', 'Escolha um template aprovado da empresa para iniciar a campanha.');
    elsif not private.eva_blast_official_variables_valid(v_campaign.official_variables)
       or jsonb_array_length(v_campaign.official_variables) <> v_template.variables_count then
      v_checks := v_checks || jsonb_build_object('code', 'official_variables_invalid', 'level', 'block',
        'message', 'Preencha as variáveis do template antes de iniciar a campanha.');
    end if;
    if v_campaign.official_device_ids is not null and exists (
      select 1 from unnest(v_campaign.official_device_ids) chosen(device_id)
       where not exists (
         select 1 from private.eva_whatsapp_official_numbers n
          where n.device_id = chosen.device_id and n.empresa_id = v_campaign.empresa_id
            and n.waba_id = v_template.waba_id and n.bm_key is not null
            and 'disparo' = any(n.purposes))) then
      v_checks := v_checks || jsonb_build_object('code', 'official_numbers_invalid', 'level', 'block',
        'message', 'Algum número escolhido não pertence à conta do template ou não está liberado.');
    end if;

    for v_number in
      select n.device_id, n.display_phone_number, d.name
        from private.eva_whatsapp_official_numbers n
        join public.devices d on d.id = n.device_id
       where n.empresa_id = v_campaign.empresa_id and n.waba_id = v_template.waba_id
         and 'disparo' = any(n.purposes) and n.bm_key is not null
         and (v_campaign.official_device_ids is null
              or n.device_id = any(v_campaign.official_device_ids))
       order by n.created_at, n.device_id
    loop
      select jsonb_build_object('kind', case s.route_kind when 'campaign_reply' then 'campaign' else 'receptive' end,
               'scopeId', s.id, 'expiresAt', s.expires_at)
        into v_scope
        from private.eva_whatsapp_agent_reply_scopes s
        join public.agents ag on ag.id = s.agent_id and ag.status = 'active'
        join public.agent_devices bind on bind.agent_id = s.agent_id and bind.device_id = s.device_id
          and bind.lifecycle = 'active'
       where s.empresa_id = v_campaign.empresa_id and s.device_id = v_number.device_id and s.active
         and s.starts_at <= now() and s.expires_at > now()
         and ((s.route_kind = 'spontaneous_inbound' and ag.type = 'receptive')
           or (s.route_kind = 'campaign_reply' and s.campaign_id = v_campaign.id
               and s.used_attempts < s.max_attempts))
       order by (s.route_kind = 'campaign_reply') desc, s.expires_at desc
       limit 1;

      v_sending := v_sending + 1;
      -- O contrato da prévia conserva chips/sendingChips para a tela existente. "configured"
      -- não é uma checagem ao provedor, e não inventamos saldo de BM nem previsão de término.
      v_chips := v_chips || jsonb_build_object(
        'deviceId', v_number.device_id, 'name', v_number.name,
        'phoneNumber', v_number.display_phone_number, 'status', 'configured',
        'provider', 'meta_cloud', 'connected', true, 'assigned', true, 'stage', null,
        'sends', true, 'dailyLimit', 0, 'sentToday', 0, 'remainingToday', 0,
        'replyScope', v_scope);
      if v_scope is null then
        v_checks := v_checks || jsonb_build_object('code', 'reply_scope_missing', 'level', 'block',
          'deviceId', v_number.device_id,
          'message', format('O número oficial %s não tem escopo de resposta ativo. Autorize em Integrações.',
            coalesce(v_number.name, 'sem nome')));
      end if;
      v_scope := null;
    end loop;
    if v_sending = 0 then
      v_checks := v_checks || jsonb_build_object('code', 'official_numbers_missing', 'level', 'block',
        'message', 'Nenhum número oficial com BM está disponível para este template.');
    end if;
  end if;

  select count(*) filter (where status = 'pending')::integer as pending,
         count(*) filter (where status = 'processing')::integer as processing,
         count(*) filter (where status in ('sent', 'replied'))::integer as sent,
         count(*) filter (where status = 'delivery_unknown')::integer as unknown,
         count(*)::integer as total
    into v_counts
    from public.blast_contacts where campaign_id = v_campaign.id;

  v_pace := greatest(5, ceil(greatest(v_campaign.interval_seconds, 5)::numeric / greatest(v_sending, 1))::integer);
  v_whatsapp_allowed := private.eva_whatsapp_scope_effect_allowed('whatsapp', v_campaign.empresa_id);
  v_reply_allowed := private.eva_whatsapp_scope_effect_allowed('whatsapp_agent_reply', v_campaign.empresa_id);
  select mode into v_mode from private.eva_external_effect_controls where effect = 'whatsapp';
  if v_mode = 'allowlist' and v_whatsapp_allowed then
    select count(*)::integer into v_not_allowlisted from public.blast_contacts contact
     where contact.campaign_id = v_campaign.id and contact.status = 'pending'
       and not private.eva_whatsapp_destination_allowed_internal(v_campaign.empresa_id, v_campaign.id, contact.phone);
  end if;
  v_optouts := private.eva_campaign_launch_optouts(v_campaign.empresa_id);
  select count(*) filter (where s.created_at >= now() - interval '24 hours')::integer,
         count(*) filter (where s.created_at >= now() - interval '48 hours'
                            and s.created_at < now() - interval '24 hours')::integer
    into v_optouts_24h, v_optouts_prev
    from public.crm_contact_suppressions s
   where s.empresa_id = v_campaign.empresa_id and s.active and s.channel in ('all', 'whatsapp');
  select * into v_last_launch from private.eva_campaign_launches l
   where l.campaign_id = v_campaign.id order by l.launched_at desc limit 1;
  v_window_open := public.blast_send_window_open(v_campaign.send_timezone, v_campaign.send_window_start,
    v_campaign.send_window_end, v_campaign.send_weekdays, now());

  -- Checagens da campanha (as dos chips já entraram acima).
  if v_campaign.status::text not in ('pending', 'paused') then
    v_checks := v_checks || jsonb_build_object('code', 'campaign_status_invalid', 'level', 'block',
      'message', case v_campaign.status::text
        when 'running' then 'A campanha já está em execução.'
        when 'completed' then 'A campanha já terminou.'
        else 'A campanha não está pronta para disparar (status ' || v_campaign.status::text || ').' end);
  end if;
  if coalesce(v_campaign.error_message, '') like 'Cancelamento em andamento%' then
    v_checks := v_checks || jsonb_build_object('code', 'campaign_cancelling', 'level', 'block',
      'message', 'O cancelamento desta campanha ainda está em andamento.');
  end if;
  if coalesce(v_campaign.approval_status, '') in ('rejected', 'revoked') then
    v_checks := v_checks || jsonb_build_object('code', 'campaign_rejected', 'level', 'block',
      'message', 'A campanha foi recusada ou teve a aprovação revogada.');
  end if;
  if v_counts.unknown > 0 then
    v_checks := v_checks || jsonb_build_object('code', 'delivery_unknown_pending', 'level', 'block',
      'message', format('%s envio(s) sem confirmação: confirme ou libere antes de continuar.', v_counts.unknown));
  end if;
  if v_counts.pending = 0 then
    v_checks := v_checks || jsonb_build_object('code', 'no_pending_contacts', 'level', 'block',
      'message', 'Não há contatos pendentes para enviar.');
  end if;
  if v_agent.id is null or v_agent.status is distinct from 'active' then
    v_checks := v_checks || jsonb_build_object('code', 'agent_inactive', 'level', 'block',
      'message', 'O agente da campanha não está ativo.');
  end if;
  if not v_official and jsonb_array_length(v_messages) = 0 then
    v_checks := v_checks || jsonb_build_object('code', 'no_message', 'level', 'block',
      'message', 'O agente não tem mensagem de prospecção configurada.');
  end if;
  if not v_official and v_sending = 0 then
    v_checks := v_checks || jsonb_build_object('code', 'no_connected_chip', 'level', 'block',
      'message', 'Nenhum chip conectado e liberado para disparo nesta campanha.');
  end if;
  if not v_whatsapp_allowed then
    v_checks := v_checks || jsonb_build_object('code', 'whatsapp_effect_disabled', 'level', 'block',
      'message', 'O envio de WhatsApp está desligado para esta empresa (controle whatsapp). Só o dono liga.');
  end if;
  if not v_reply_allowed then
    v_checks := v_checks || jsonb_build_object('code', 'reply_effect_disabled', 'level', 'block',
      'message', 'A resposta da IA no WhatsApp está desligada (controle whatsapp_agent_reply): ninguém responderia.');
  end if;
  if v_not_allowlisted > 0 then
    v_checks := v_checks || jsonb_build_object('code', 'allowlist_incomplete', 'level', 'block',
      'message', format('%s número(s) ainda não autorizados na allowlist desta campanha.', v_not_allowlisted));
  end if;
  if not v_official and v_sending > 0 and v_remaining_today = 0 then
    v_checks := v_checks || jsonb_build_object('code', 'daily_capacity_exhausted', 'level', 'warning',
      'message', 'Os chips já usaram a cota de disparo de hoje: o envio começa amanhã.');
  end if;
  if v_campaign.warmup_enabled then
    v_checks := v_checks || jsonb_build_object('code', 'warmup_enabled', 'level', 'warning',
      'message', 'Aquecimento ligado: cada contato só sai depois de 24 h na fila.');
  end if;
  if not v_window_open then
    v_checks := v_checks || jsonb_build_object('code', 'outside_send_window', 'level', 'info',
      'message', format('Fora da janela de envio agora; começa às %s (horário de Brasília).',
        to_char(v_campaign.send_window_start, 'HH24:MI')));
  end if;
  if v_optouts_24h > v_optouts_prev and v_optouts_24h > 0 then
    v_checks := v_checks || jsonb_build_object('code', 'optout_trend_up', 'level', 'warning',
      'message', format('Opt-outs subindo: %s nas últimas 24 h contra %s nas 24 h anteriores.', v_optouts_24h, v_optouts_prev));
  end if;
  if v_campaign.pause_code = 'optout_spike' then
    v_checks := v_checks || jsonb_build_object('code', 'paused_for_optout', 'level', 'warning',
      'message', 'A campanha foi pausada porque os opt-outs chegaram ao limite. Disparar de novo zera a contagem.');
  end if;

  return jsonb_build_object(
    'campaignId', v_campaign.id,
    'dispatchChannel', v_campaign.dispatch_channel,
    'empresaId', v_campaign.empresa_id,
    'name', v_campaign.name,
    'status', v_campaign.status,
    'approvalStatus', v_campaign.approval_status,
    'pauseCode', v_campaign.pause_code,
    'agent', jsonb_build_object('id', v_agent.id, 'name', v_agent.name, 'status', v_agent.status,
      'personaName', v_agent.agent_persona_name, 'companyName', v_agent.company_name),
    'messages', v_messages,
    'contacts', jsonb_build_object('total', v_counts.total, 'pending', v_counts.pending,
      'processing', v_counts.processing, 'sent', v_counts.sent, 'unknown', v_counts.unknown),
    'chips', v_chips,
    'sendingChips', v_sending,
    'intervalSeconds', greatest(v_campaign.interval_seconds, 5),
    'paceSeconds', v_pace,
    'dailyCapacity', v_daily_capacity,
    'remainingToday', v_remaining_today,
    'window', jsonb_build_object('timezone', coalesce(nullif(v_campaign.send_timezone, ''), 'America/Sao_Paulo'),
      'start', to_char(coalesce(v_campaign.send_window_start, time '09:00'), 'HH24:MI'),
      'end', to_char(coalesce(v_campaign.send_window_end, time '18:00'), 'HH24:MI'),
      'weekdays', to_jsonb(coalesce(v_campaign.send_weekdays, array[1,2,3,4,5]::smallint[])),
      'openNow', v_window_open),
    'scheduledAt', v_campaign.scheduled_at,
    'optOut', jsonb_build_object('total', v_optouts, 'last24h', v_optouts_24h, 'previous24h', v_optouts_prev,
      'limit', greatest(2, ceil(v_counts.pending * 0.03)::integer)),
    'effects', jsonb_build_object('whatsappAllowed', v_whatsapp_allowed, 'replyAllowed', v_reply_allowed,
      'whatsappMode', coalesce(v_mode, 'missing')),
    'lastLaunch', case when v_last_launch.id is null then null else jsonb_build_object(
      'launchedAt', v_last_launch.launched_at, 'actorUserId', v_last_launch.actor_user_id,
      'optoutLimit', v_last_launch.optout_limit, 'pausedForOptoutAt', v_last_launch.paused_for_optout_at) end,
    'checks', v_checks,
    'blocked', exists (select 1 from jsonb_array_elements(v_checks) c where c->>'level' = 'block'),
    'generatedAt', now());
end $$;
revoke all on function private.eva_campaign_launch_state(uuid) from public, anon, authenticated, service_role;


commit;
