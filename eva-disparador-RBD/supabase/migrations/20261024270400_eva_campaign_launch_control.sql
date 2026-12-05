-- Aprovação e disparo de campanha pelo dono, em poucos cliques e com checagem antes de sair.
--
-- Até aqui, disparar uma campanha de WhatsApp exigia juntar quatro telas: a campanha
-- (Iniciar), os dispositivos (chip conectado?), as integrações (escopo de resposta da IA)
-- e a capacidade (quanto sai hoje). Nenhuma delas dizia, num lugar só, o que vai sair,
-- para quantos, por quais chips, em que ritmo e até quando. E nada impedia iniciar com o
-- chip fora do ar, sem ninguém para responder ou com opt-outs subindo.
--
-- Esta migration acrescenta (só aditivo):
--
--   private.eva_campaign_launches          registro de cada aprovação+disparo (quem, quando,
--                                          chips, ritmo, linha de base de opt-out, limite)
--   public.eva_campaign_launch_preview     leitura: mensagem, contatos, chips, escopo de
--                                          resposta, ritmo, previsão e checagens (bloqueios)
--   public.eva_campaign_launch             dono C-Level aprova e dispara: refaz as checagens
--                                          sob trava, bloqueia se algo falhou ou se o número
--                                          de opt-out subiu desde a revisão, e só então inicia
--   public.eva_campaign_live               painel ao vivo: enviados, respostas, opt-out,
--                                          falhas, por chip
--   trigger em crm_contact_suppressions    pausa (pause_code 'optout_spike') a campanha
--                                          disparada por este fluxo quando os opt-outs desde
--                                          o disparo chegam ao limite gravado no disparo
--
-- Nada aqui liga flag, provedor, agendador ou efeito externo. O disparo continua barrado
-- pelos controles 'whatsapp' / 'whatsapp_agent_reply' (o gatilho
-- eva_block_blast_campaign_start segue valendo) e pela allowlist; a checagem só mostra o
-- motivo antes, em português, em vez de um erro depois. Aplicar esta migration não lê nem
-- grava dados de clientes.
--
-- SECURITY DEFINER nas RPCs públicas porque leem tabelas do schema private (escopos de
-- resposta, grupo de chips, allowlist) e conferem a permissão por dentro: leitura com
-- 'integrations.read' na empresa (ou dono da campanha, membro ativo), disparo só do dono
-- C-Level com '*' (a mesma regra da tela de escopos). GRANT só para authenticated.
begin;

insert into public.eva_reason_codes(code, domain, title, risk_class)
values ('CAMPAIGN_LAUNCH_CONTROL', 'INTEGRATIONS', 'Aprovação e disparo de campanha pelo dono, com checagem pré-disparo', 'HIGH')
on conflict (code) do nothing;

-- A pausa automática por opt-out ganha um código próprio. Não entra na retomada
-- automática (eva_blast_resume_after_device_recovery só retoma 'no_healthy_device').
alter table public.blast_campaigns drop constraint if exists blast_campaigns_pause_code_check;
alter table public.blast_campaigns add constraint blast_campaigns_pause_code_check
  check (pause_code is null or pause_code in
    ('no_healthy_device', 'delivery_unknown', 'authorization', 'membership_revoked', 'manual', 'optout_spike'));

-- ── 1. Registro de cada disparo aprovado ─────────────────────────────────────────────────
create table if not exists private.eva_campaign_launches (
  id uuid primary key default gen_random_uuid(),
  campaign_id uuid not null references public.blast_campaigns(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  actor_user_id uuid references auth.users(id) on delete set null,
  launched_at timestamptz not null default now(),
  reason text not null check (char_length(btrim(reason)) between 4 and 240),
  pending_contacts integer not null check (pending_contacts >= 0),
  sending_chips integer not null check (sending_chips >= 0),
  pace_seconds integer not null check (pace_seconds >= 5),
  optout_baseline integer not null check (optout_baseline >= 0),
  optout_limit integer not null check (optout_limit >= 1),
  chips jsonb not null default '[]'::jsonb check (jsonb_typeof(chips) = 'array'),
  checks jsonb not null default '[]'::jsonb check (jsonb_typeof(checks) = 'array'),
  paused_for_optout_at timestamptz
);
create index if not exists eva_campaign_launches_campaign_idx
  on private.eva_campaign_launches (campaign_id, launched_at desc);
alter table private.eva_campaign_launches enable row level security;
drop policy if exists eva_campaign_launches_service on private.eva_campaign_launches;
create policy eva_campaign_launches_service on private.eva_campaign_launches
  for all to service_role using (true) with check (true);
revoke all on table private.eva_campaign_launches from public, anon, authenticated;
grant select, insert, update on table private.eva_campaign_launches to service_role;

-- ── 2. Auxiliares internos (sem acesso do navegador) ─────────────────────────────────────
-- Hash do destino sem quebrar a leitura quando o número é inválido.
create or replace function private.eva_campaign_launch_hash(p_phone text)
returns text language plpgsql immutable security definer set search_path = pg_catalog, private as $$
begin
  return private.eva_whatsapp_destination_hash(p_phone);
exception when others then
  return null;
end $$;
revoke all on function private.eva_campaign_launch_hash(text) from public, anon, authenticated, service_role;

-- Opt-outs de WhatsApp ativos da empresa (o número que o dono revisa antes de disparar).
create or replace function private.eva_campaign_launch_optouts(p_empresa_id uuid)
returns integer language sql stable security definer set search_path = pg_catalog, public as $$
  select count(*)::integer from public.crm_contact_suppressions s
   where s.empresa_id = p_empresa_id and s.active and s.channel in ('all', 'whatsapp');
$$;
revoke all on function private.eva_campaign_launch_optouts(uuid) from public, anon, authenticated, service_role;

-- Contatos da campanha com opt-out ativo registrado a partir de p_since.
create or replace function private.eva_campaign_optouts_since(p_campaign_id uuid, p_since timestamptz)
returns integer language sql stable security definer set search_path = pg_catalog, public, private as $$
  select count(*)::integer
    from public.blast_contacts contact
    join public.blast_campaigns campaign on campaign.id = contact.campaign_id
   where contact.campaign_id = p_campaign_id
     and exists (
       select 1 from public.crm_contact_suppressions s
        where s.empresa_id = campaign.empresa_id and s.active and s.channel in ('all', 'whatsapp')
          and s.created_at >= coalesce(p_since, '-infinity'::timestamptz)
          and ((contact.lead_id is not null and s.lead_id = contact.lead_id)
            or (s.destination_hash is not null and s.destination_hash =
                coalesce(contact.destination_hash, private.eva_campaign_launch_hash(contact.phone)))));
$$;
revoke all on function private.eva_campaign_optouts_since(uuid, timestamptz) from public, anon, authenticated, service_role;

-- Retrato completo da campanha para aprovar: o mesmo cálculo serve a leitura e o disparo.
create or replace function private.eva_campaign_launch_state(p_campaign_id uuid)
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, public, private as $$
declare
  v_campaign public.blast_campaigns;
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
  if jsonb_array_length(v_messages) = 0 then
    v_checks := v_checks || jsonb_build_object('code', 'no_message', 'level', 'block',
      'message', 'O agente não tem mensagem de prospecção configurada.');
  end if;
  if v_sending = 0 then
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
  if v_sending > 0 and v_remaining_today = 0 then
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

-- Leitura permitida: quem lê integrações na empresa, ou o dono da campanha (membro ativo).
create or replace function private.eva_campaign_launch_reader(p_campaign_id uuid)
returns uuid language plpgsql stable security definer set search_path = pg_catalog, public, private as $$
declare v_user uuid := auth.uid(); v_empresa uuid; v_owner uuid;
begin
  select empresa_id, user_id into v_empresa, v_owner from public.blast_campaigns where id = p_campaign_id;
  if v_user is null or v_empresa is null or coalesce(auth.role(), '') = 'service_role'
     or not (private.eva_has_capability(v_empresa, 'integrations.read', v_user)
       or (v_owner = v_user and exists (select 1 from public.crm_empresa_members m
             where m.empresa_id = v_empresa and m.user_id = v_user and m.active))) then
    raise exception 'campaign_launch_access_denied' using errcode = '42501';
  end if;
  return v_empresa;
end $$;
revoke all on function private.eva_campaign_launch_reader(uuid) from public, anon, authenticated, service_role;

-- ── 3. Leitura para aprovar ──────────────────────────────────────────────────────────────
create or replace function public.eva_campaign_launch_preview(p_campaign_id uuid)
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, public, private as $$
declare v_empresa uuid; v_user uuid := auth.uid(); v_can_launch boolean;
begin
  v_empresa := private.eva_campaign_launch_reader(p_campaign_id);
  v_can_launch := coalesce(private.eva_profile_is_active(v_user), false)
    and coalesce(private.eva_is_c_level_owner(v_user), false)
    and coalesce('*' = any(private.eva_effective_capabilities(v_empresa, v_user)), false);
  return private.eva_campaign_launch_state(p_campaign_id) || jsonb_build_object('ownerCanLaunch', v_can_launch);
end $$;
revoke all on function public.eva_campaign_launch_preview(uuid) from public, anon;
grant execute on function public.eva_campaign_launch_preview(uuid) to authenticated;

-- ── 4. Aprovar e disparar ────────────────────────────────────────────────────────────────
create or replace function public.eva_campaign_launch(
  p_campaign_id uuid, p_expected_optouts integer, p_reason text
) returns jsonb language plpgsql security definer set search_path = pg_catalog, public, private as $$
declare
  v_campaign public.blast_campaigns;
  v_actor uuid;
  v_state jsonb;
  v_blocking text[];
  v_optouts integer;
  v_recent private.eva_campaign_launches;
  v_launch private.eva_campaign_launches;
  v_pace integer;
  v_limit integer;
begin
  select * into v_campaign from public.blast_campaigns where id = p_campaign_id for update;
  if v_campaign.id is null then
    raise exception 'campaign_launch_not_found' using errcode = 'P0002';
  end if;
  v_actor := private.eva_whatsapp_scope_admin_actor(v_campaign.empresa_id);
  if p_expected_optouts is null or p_expected_optouts < 0
     or char_length(btrim(coalesce(p_reason, ''))) not between 4 and 240 then
    raise exception 'campaign_launch_invalid_request' using errcode = '22023';
  end if;

  -- Duplo clique: o mesmo dono acabou de disparar esta campanha, devolve o mesmo registro.
  select * into v_recent from private.eva_campaign_launches l
   where l.campaign_id = p_campaign_id and l.actor_user_id = v_actor
     and l.launched_at > now() - interval '2 minutes'
   order by l.launched_at desc limit 1;
  if v_recent.id is not null and v_campaign.status::text = 'running' then
    return jsonb_build_object('launchId', v_recent.id, 'campaignId', p_campaign_id, 'status', 'running',
      'paceSeconds', v_recent.pace_seconds, 'sendingChips', v_recent.sending_chips,
      'optoutLimit', v_recent.optout_limit, 'replayed', true);
  end if;

  v_state := private.eva_campaign_launch_state(p_campaign_id);
  select coalesce(array_agg(distinct c->>'code' order by c->>'code'), '{}') into v_blocking
    from jsonb_array_elements(v_state->'checks') c where c->>'level' = 'block';
  v_optouts := private.eva_campaign_launch_optouts(v_campaign.empresa_id);
  if v_optouts > p_expected_optouts then
    v_blocking := v_blocking || 'optout_rising'::text;
  end if;
  if cardinality(v_blocking) > 0 then
    raise exception 'campaign_launch_blocked:%', array_to_string(v_blocking, ',')
      using errcode = '55000',
            detail = format('optouts_now=%s expected=%s', v_optouts, p_expected_optouts);
  end if;

  v_pace := (v_state->>'paceSeconds')::integer;
  v_limit := (v_state->'optOut'->>'limit')::integer;

  insert into private.eva_campaign_launches(campaign_id, empresa_id, actor_user_id, reason,
    pending_contacts, sending_chips, pace_seconds, optout_baseline, optout_limit, chips, checks)
  values (p_campaign_id, v_campaign.empresa_id, v_actor, btrim(p_reason),
    (v_state->'contacts'->>'pending')::integer, (v_state->>'sendingChips')::integer, v_pace,
    private.eva_campaign_optouts_since(p_campaign_id, null), v_limit,
    coalesce((select jsonb_agg(jsonb_build_object('deviceId', c->'deviceId', 'name', c->'name',
        'replyScope', c->'replyScope'))
      from jsonb_array_elements(v_state->'chips') c where (c->>'sends')::boolean), '[]'::jsonb),
    v_state->'checks')
  returning * into v_launch;

  -- Mesmo escalonamento de start_blast_campaign: um contato a cada (intervalo ÷ chips).
  with ordered_contacts as (
    select contact.id, row_number() over (order by contact.next_attempt_at nulls first, contact.id) - 1 as position
      from public.blast_contacts contact
     where contact.campaign_id = p_campaign_id and contact.status = 'pending'
  ) update public.blast_contacts contact
       set next_attempt_at = greatest(now(), coalesce(v_campaign.scheduled_at, now()))
             + make_interval(secs => ordered_contacts.position::integer * v_pace),
           claimed_at = null, claim_token = null, error_message = null
      from ordered_contacts where contact.id = ordered_contacts.id;

  update public.blast_campaigns
     set status = 'running', started_at = coalesce(started_at, now()), completed_at = null,
         error_message = null, pause_code = null,
         estimated_duration_seconds = greatest((v_state->'contacts'->>'pending')::integer - 1, 0) * v_pace
   where id = p_campaign_id;

  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id)
  values (v_campaign.empresa_id, 'blast_campaign', p_campaign_id, 'CAMPAIGN_LAUNCH_APPROVED',
    'CAMPAIGN_LAUNCH_CONTROL', jsonb_build_object('launchId', v_launch.id,
      'pendingContacts', v_launch.pending_contacts, 'sendingChips', v_launch.sending_chips,
      'paceSeconds', v_pace, 'optoutBaseline', v_launch.optout_baseline,
      'optoutLimit', v_limit, 'optoutsReviewed', p_expected_optouts,
      'providerNetworkAttempted', false), v_actor);

  return jsonb_build_object('launchId', v_launch.id, 'campaignId', p_campaign_id, 'status', 'running',
    'paceSeconds', v_pace, 'sendingChips', v_launch.sending_chips,
    'pendingContacts', v_launch.pending_contacts, 'optoutLimit', v_limit, 'replayed', false);
end $$;
revoke all on function public.eva_campaign_launch(uuid, integer, text) from public, anon;
grant execute on function public.eva_campaign_launch(uuid, integer, text) to authenticated;

-- ── 5. Painel ao vivo ────────────────────────────────────────────────────────────────────
create or replace function public.eva_campaign_live(p_campaign_id uuid)
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, public, private as $$
declare
  v_campaign public.blast_campaigns;
  v_launch private.eva_campaign_launches;
  v_since timestamptz;
  v_totals jsonb;
  v_chips jsonb;
  v_day date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  perform private.eva_campaign_launch_reader(p_campaign_id);
  select * into v_campaign from public.blast_campaigns where id = p_campaign_id;
  select * into v_launch from private.eva_campaign_launches l
   where l.campaign_id = p_campaign_id order by l.launched_at desc limit 1;
  v_since := coalesce(v_launch.launched_at, v_campaign.started_at);

  with contact_rows as (
    select contact.status::text as status, contact.sent_device_id, contact.sent_at,
      exists (
        select 1 from public.crm_contact_suppressions s
         where s.empresa_id = v_campaign.empresa_id and s.active and s.channel in ('all', 'whatsapp')
           and s.created_at >= coalesce(v_since, '-infinity'::timestamptz)
           and ((contact.lead_id is not null and s.lead_id = contact.lead_id)
             or (s.destination_hash is not null and s.destination_hash =
                 coalesce(contact.destination_hash, private.eva_campaign_launch_hash(contact.phone))))
      ) as opted_out
      from public.blast_contacts contact where contact.campaign_id = p_campaign_id
  ),
  totals as (
    select jsonb_build_object(
      'total', count(*),
      'pending', count(*) filter (where status = 'pending'),
      'processing', count(*) filter (where status = 'processing'),
      'sent', count(*) filter (where status in ('sent', 'replied')),
      'replied', count(*) filter (where status = 'replied'),
      'failed', count(*) filter (where status = 'error'),
      'unknown', count(*) filter (where status = 'delivery_unknown'),
      'cancelled', count(*) filter (where status = 'cancelled'),
      'optOut', count(*) filter (where opted_out),
      'lastSentAt', max(sent_at)) as item
    from contact_rows
  ),
  per_chip as (
    select r.sent_device_id,
      count(*) filter (where r.status in ('sent', 'replied')) as sent,
      count(*) filter (where r.status = 'replied') as replied,
      count(*) filter (where r.status in ('error', 'delivery_unknown')) as failed,
      count(*) filter (where r.opted_out) as opted_out,
      max(r.sent_at) as last_sent_at
    from contact_rows r where r.sent_device_id is not null group by r.sent_device_id
  ),
  chip_ids as (
    select b.device_id from public.agent_devices b
     where b.agent_id = v_campaign.agent_id and b.lifecycle = 'active'
    union
    select sent_device_id from per_chip
  )
  select (select item from totals),
    coalesce((select jsonb_agg(jsonb_build_object(
        'deviceId', d.id, 'name', d.name, 'phoneNumber', d.phone_number, 'status', d.status,
        'connected', d.status = 'connected' and (d.circuit_open_until is null or d.circuit_open_until <= now()),
        'sent', coalesce(p.sent, 0), 'replied', coalesce(p.replied, 0),
        'failed', coalesce(p.failed, 0), 'optOut', coalesce(p.opted_out, 0),
        'lastSentAt', p.last_sent_at,
        'sentToday', coalesce((select u.sent_count from public.device_daily_usage u
                                where u.device_id = d.id and u.day = v_day), 0))
        order by d.name, d.id)
      from chip_ids c join public.devices d on d.id = c.device_id
      left join per_chip p on p.sent_device_id = d.id), '[]'::jsonb)
    into v_totals, v_chips;

  return jsonb_build_object(
    'campaignId', v_campaign.id, 'name', v_campaign.name, 'status', v_campaign.status,
    'pauseCode', v_campaign.pause_code, 'errorMessage', v_campaign.error_message,
    'startedAt', v_campaign.started_at, 'completedAt', v_campaign.completed_at,
    'intervalSeconds', greatest(v_campaign.interval_seconds, 5),
    'paceSeconds', coalesce(v_launch.pace_seconds,
      greatest(5, ceil(greatest(v_campaign.interval_seconds, 5)::numeric
        / greatest(coalesce(private.eva_campaign_connected_chips(v_campaign.id), 0), 1))::integer)),
    'connectedChips', coalesce(private.eva_campaign_connected_chips(v_campaign.id), 0),
    'window', jsonb_build_object('start', to_char(coalesce(v_campaign.send_window_start, time '09:00'), 'HH24:MI'),
      'end', to_char(coalesce(v_campaign.send_window_end, time '18:00'), 'HH24:MI'),
      'weekdays', to_jsonb(coalesce(v_campaign.send_weekdays, array[1,2,3,4,5]::smallint[]))),
    'totals', v_totals,
    'chips', v_chips,
    'launch', case when v_launch.id is null then null else jsonb_build_object(
      'launchId', v_launch.id, 'launchedAt', v_launch.launched_at,
      'optoutLimit', v_launch.optout_limit,
      'pausedForOptoutAt', v_launch.paused_for_optout_at) end,
    'generatedAt', now());
end $$;
revoke all on function public.eva_campaign_live(uuid) from public, anon;
grant execute on function public.eva_campaign_live(uuid) to authenticated;

-- ── 6. Pausa automática quando os opt-outs sobem durante o envio ─────────────────────────
-- Vale só para campanhas disparadas por este fluxo (têm linha de base e limite gravados).
-- Nunca quebra o registro do opt-out: qualquer erro aqui vira aviso e o opt-out fica.
create or replace function private.eva_campaign_optout_guard()
returns trigger language plpgsql security definer set search_path = pg_catalog, public, private as $$
declare
  v_row record;
  v_count integer;
begin
  if not new.active or new.channel not in ('all', 'whatsapp') then return new; end if;
  if tg_op = 'UPDATE' and old.active then return new; end if;
  begin
    for v_row in
      select distinct on (campaign.id) campaign.id as campaign_id, launch.id as launch_id,
             launch.launched_at, launch.optout_limit
        from public.blast_campaigns campaign
        join private.eva_campaign_launches launch on launch.campaign_id = campaign.id
       where campaign.empresa_id = new.empresa_id and campaign.status = 'running'
         and exists (
           select 1 from public.blast_contacts contact
            where contact.campaign_id = campaign.id
              and ((new.lead_id is not null and contact.lead_id = new.lead_id)
                or (new.destination_hash is not null and new.destination_hash =
                    coalesce(contact.destination_hash, private.eva_campaign_launch_hash(contact.phone)))))
       order by campaign.id, launch.launched_at desc
    loop
      v_count := private.eva_campaign_optouts_since(v_row.campaign_id, v_row.launched_at);
      if v_count >= v_row.optout_limit then
        update public.blast_campaigns
           set status = 'paused', pause_code = 'optout_spike',
               error_message = format('Pausada automaticamente: %s opt-out(s) desde o disparo (limite %s). Revise antes de continuar.',
                 v_count, v_row.optout_limit)
         where id = v_row.campaign_id and status = 'running';
        update private.eva_campaign_launches set paused_for_optout_at = now() where id = v_row.launch_id;
        insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type,
          reason_code, payload, actor_user_id)
        values (new.empresa_id, 'blast_campaign', v_row.campaign_id, 'CAMPAIGN_PAUSED_FOR_OPTOUT',
          'CAMPAIGN_LAUNCH_CONTROL', jsonb_build_object('launchId', v_row.launch_id,
            'optoutsSinceLaunch', v_count, 'optoutLimit', v_row.optout_limit), auth.uid());
      end if;
    end loop;
  exception when others then
    raise warning 'eva_campaign_optout_guard skipped: %', sqlerrm;
  end;
  return new;
end $$;
revoke all on function private.eva_campaign_optout_guard() from public, anon, authenticated, service_role;

drop trigger if exists eva_campaign_optout_guard on public.crm_contact_suppressions;
create trigger eva_campaign_optout_guard
  after insert or update of active on public.crm_contact_suppressions
  for each row execute function private.eva_campaign_optout_guard();

commit;
