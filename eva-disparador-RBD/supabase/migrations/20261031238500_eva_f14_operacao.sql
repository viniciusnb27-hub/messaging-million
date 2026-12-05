-- Trem 47, F14 (operação): alertas críticos no WhatsApp do C-level (34), limites de gasto por
-- integração (36), pausar todos os Flows da empresa (37) e status dos robôs do agendador (38).
-- Tudo aditivo. Nada envia mensagem aqui: os ciclos só devolvem o que o edge deve enviar, e o
-- edge só envia com a flag eva.alertas_clevel_whatsapp ligada, o efeito externo whatsapp liberado,
-- número cadastrado e chip escolhido.
begin;

insert into private.eva_feature_flag_defaults (flag_key, enabled, config) values
  -- dono: Ederson (Diretoria) liga o aviso no WhatsApp dos números cadastrados do C-level
  ('eva.alertas_clevel_whatsapp', false, '{"release":"eva_trem_47_20261029"}'::jsonb),
  -- dono: Ederson (Diretoria) liga a checagem e o aviso dos limites de gasto por integração
  ('eva.limites_gasto_integracao', false, '{"release":"eva_trem_47_20261029"}'::jsonb)
on conflict (flag_key) do nothing;

-- ── 1. Alertas do C-level ─────────────────────────────────────────────────────────────────────
create table private.eva_clevel_alert_recipients (
  id uuid primary key default gen_random_uuid(),
  label text not null check (char_length(btrim(label)) between 2 and 80),
  phone text not null unique check (phone ~ '^\d{12,13}$'),
  active boolean not null default true,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create table private.eva_clevel_alert_settings (
  singleton boolean primary key default true check (singleton),
  device_id uuid references public.devices(id) on delete set null,
  window_start time not null default time '07:00',
  window_end time not null default time '22:00',
  cooldown_minutes integer not null default 60 check (cooldown_minutes between 5 and 1440),
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now(),
  check (window_start < window_end)
);
create table private.eva_clevel_alert_state (
  alert_key text primary key check (alert_key ~ '^[a-z0-9][a-z0-9_.:-]{0,159}$'),
  status text not null check (status in ('critical','ok')),
  label text not null,
  changed_at timestamptz not null default now(),
  last_notified_at timestamptz
);
-- Sinais vindos de fora (F1: cobrança travada; ciclo de limites de gasto): quem levanta resolve.
create table private.eva_clevel_alert_raised (
  alert_key text primary key check (alert_key ~ '^[a-z0-9][a-z0-9_.:-]{0,159}$'),
  label text not null check (char_length(label) between 3 and 160),
  raised_at timestamptz not null default now(),
  resolved_at timestamptz
);

-- Fila dos alertas: o worker eva-whatsapp-avisos (F7) consome pelas RPCs pegar/marcar abaixo e
-- envia pela faixa transacional (motivo sistema). Texto sem dado de cliente.
create table private.eva_sistema_alertas_whatsapp (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  device_id uuid references public.devices(id) on delete set null,
  destino text not null check (destino ~ '^\d{12,13}$'),
  texto text not null check (char_length(texto) between 3 and 1000),
  status text not null default 'pendente' check (status in ('pendente','reservado','enviado','recusado','falhou')),
  reservado_em timestamptz,
  codigo text check (codigo is null or char_length(codigo) <= 80),
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default now()
);
create index eva_sistema_alertas_whatsapp_fila_idx on private.eva_sistema_alertas_whatsapp (status, created_at);

-- ── 2. Limites de gasto por integração ────────────────────────────────────────────────────────
create table private.eva_integration_spend_limits (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  integration_key text not null check (integration_key ~ '^[a-z0-9][a-z0-9_-]{1,39}$'),
  daily_limit_cents bigint check (daily_limit_cents is null or daily_limit_cents > 0),
  monthly_limit_cents bigint check (monthly_limit_cents is null or monthly_limit_cents > 0),
  pause_on_exceed boolean not null default false,
  unit_cost_cents_per_1k_chars numeric(10,2) check (unit_cost_cents_per_1k_chars is null or unit_cost_cents_per_1k_chars >= 0),
  paused_at timestamptz,
  paused_reason text check (paused_reason is null or paused_reason in ('diario','mensal')),
  day_period date, day_level smallint not null default 0,
  month_period date, month_level smallint not null default 0,
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now(),
  primary key (empresa_id, integration_key)
);

-- ── 3. Pausa geral dos Flows ──────────────────────────────────────────────────────────────────
create table private.eva_flow_global_pauses (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  paused_by uuid references auth.users(id) on delete set null,
  paused_at timestamptz not null default now(),
  reason text check (reason is null or char_length(reason) <= 300),
  flow_ids uuid[] not null default '{}',
  flow_stamps jsonb not null default '{}'::jsonb,
  resumed_by uuid references auth.users(id) on delete set null,
  resumed_at timestamptz
);
create unique index eva_flow_global_pauses_open_idx on private.eva_flow_global_pauses (empresa_id)
  where resumed_at is null;

-- ── 4. Robôs do agendador ─────────────────────────────────────────────────────────────────────
create table private.eva_scheduler_status (
  job text primary key check (job ~ '^[a-z0-9][a-z0-9_-]{1,79}$'),
  enabled boolean not null,
  interval_ms bigint,
  last_run_at timestamptz,
  last_status text check (last_status is null or last_status in ('success','failure')),
  last_failure_kind text check (last_failure_kind is null or char_length(last_failure_kind) <= 40),
  last_failure_status integer,
  consecutive_failures integer not null default 0,
  reported_at timestamptz not null default now()
);

alter table private.eva_clevel_alert_recipients enable row level security;
revoke all on private.eva_clevel_alert_recipients from public, anon, authenticated;
create policy eva_clevel_alert_recipients_deny on private.eva_clevel_alert_recipients using (false);
alter table private.eva_clevel_alert_settings enable row level security;
revoke all on private.eva_clevel_alert_settings from public, anon, authenticated;
create policy eva_clevel_alert_settings_deny on private.eva_clevel_alert_settings using (false);
alter table private.eva_clevel_alert_state enable row level security;
revoke all on private.eva_clevel_alert_state from public, anon, authenticated;
create policy eva_clevel_alert_state_deny on private.eva_clevel_alert_state using (false);
alter table private.eva_clevel_alert_raised enable row level security;
revoke all on private.eva_clevel_alert_raised from public, anon, authenticated;
create policy eva_clevel_alert_raised_deny on private.eva_clevel_alert_raised using (false);
alter table private.eva_integration_spend_limits enable row level security;
revoke all on private.eva_integration_spend_limits from public, anon, authenticated;
create policy eva_integration_spend_limits_deny on private.eva_integration_spend_limits using (false);
alter table private.eva_flow_global_pauses enable row level security;
revoke all on private.eva_flow_global_pauses from public, anon, authenticated;
create policy eva_flow_global_pauses_deny on private.eva_flow_global_pauses using (false);
alter table private.eva_scheduler_status enable row level security;
alter table private.eva_sistema_alertas_whatsapp enable row level security;
revoke all on private.eva_sistema_alertas_whatsapp from public, anon, authenticated;
create policy eva_sistema_alertas_whatsapp_deny on private.eva_sistema_alertas_whatsapp using (false);
revoke all on private.eva_scheduler_status from public, anon, authenticated;
create policy eva_scheduler_status_deny on private.eva_scheduler_status using (false);

-- ── 5. RPCs do C-level (tela dos números) ─────────────────────────────────────────────────────
-- SECURITY DEFINER (justificativa): as tabelas ficam em private; cada função confere
-- private.eva_is_c_level_owner(auth.uid()); GRANT só para authenticated.
create function private.eva_f14_assert_owner() returns void
language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null or coalesce(auth.role(), '') = 'service_role'
     or not coalesce(private.eva_is_c_level_owner(auth.uid()), false) then
    raise exception 'eva_f14_c_level_owner_required' using errcode = '42501';
  end if;
end $$;
revoke all on function private.eva_f14_assert_owner() from public, anon, authenticated, service_role;

create function public.eva_clevel_alert_config() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare s private.eva_clevel_alert_settings;
begin
  perform private.eva_f14_assert_owner();
  select * into s from private.eva_clevel_alert_settings where singleton;
  return jsonb_build_object(
    'enabled', coalesce((select d.enabled from private.eva_feature_flag_defaults d
                          where d.flag_key = 'eva.alertas_clevel_whatsapp'), false),
    'flag', 'eva.alertas_clevel_whatsapp',
    'deviceId', s.device_id,
    'windowStart', to_char(coalesce(s.window_start, time '07:00'), 'HH24:MI'),
    'windowEnd', to_char(coalesce(s.window_end, time '22:00'), 'HH24:MI'),
    'cooldownMinutes', coalesce(s.cooldown_minutes, 60),
    'recipients', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'label', r.label,
        'phone', r.phone, 'active', r.active) order by r.created_at) from private.eva_clevel_alert_recipients r), '[]'::jsonb),
    'devices', coalesce((select jsonb_agg(jsonb_build_object('id', d.id, 'name', d.name,
        'status', d.status::text) order by d.name) from public.devices d), '[]'::jsonb));
end $$;

create function public.eva_clevel_alert_recipient_save(
  p_id uuid, p_label text, p_phone text, p_active boolean default true) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare v_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g'); v_id uuid;
begin
  perform private.eva_f14_assert_owner();
  if v_phone !~ '^\d{12,13}$' then
    raise exception 'Número inválido. Use DDI+DDD+número, por exemplo 5511999998888.'
      using errcode = '22023', hint = 'numero_invalido';
  end if;
  if p_label is null or char_length(btrim(p_label)) < 2 then
    raise exception 'Informe um nome.' using errcode = '22023', hint = 'nome_obrigatorio';
  end if;
  if p_id is null then
    if (select count(*) from private.eva_clevel_alert_recipients) >= 10 then
      raise exception 'Limite de 10 números.' using errcode = '22023', hint = 'limite_numeros';
    end if;
    insert into private.eva_clevel_alert_recipients(label, phone, active, created_by)
    values (btrim(p_label), v_phone, coalesce(p_active, true), auth.uid()) returning id into v_id;
  else
    update private.eva_clevel_alert_recipients
       set label = btrim(p_label), phone = v_phone, active = coalesce(p_active, true), updated_at = now()
     where id = p_id returning id into v_id;
    if v_id is null then
      raise exception 'Número não encontrado.' using errcode = 'P0002', hint = 'numero_nao_encontrado';
    end if;
  end if;
  return jsonb_build_object('ok', true, 'id', v_id);
end $$;

create function public.eva_clevel_alert_settings_save(
  p_device_id uuid, p_window_start time, p_window_end time, p_cooldown_minutes integer) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
begin
  perform private.eva_f14_assert_owner();
  if p_window_start is null or p_window_end is null or p_window_start >= p_window_end
     or p_cooldown_minutes is null or p_cooldown_minutes not between 5 and 1440 then
    raise exception 'Horário ou intervalo inválido.' using errcode = '22023', hint = 'config_invalida';
  end if;
  if p_device_id is not null and not exists (select 1 from public.devices where id = p_device_id) then
    raise exception 'Chip não encontrado.' using errcode = 'P0002', hint = 'chip_nao_encontrado';
  end if;
  insert into private.eva_clevel_alert_settings(singleton, device_id, window_start, window_end,
    cooldown_minutes, updated_by)
  values (true, p_device_id, p_window_start, p_window_end, p_cooldown_minutes, auth.uid())
  on conflict (singleton) do update set device_id = excluded.device_id,
    window_start = excluded.window_start, window_end = excluded.window_end,
    cooldown_minutes = excluded.cooldown_minutes, updated_by = excluded.updated_by, updated_at = now();
  return jsonb_build_object('ok', true);
end $$;

revoke all on function public.eva_clevel_alert_config() from public, anon, service_role;
revoke all on function public.eva_clevel_alert_recipient_save(uuid, text, text, boolean) from public, anon, service_role;
revoke all on function public.eva_clevel_alert_settings_save(uuid, time, time, integer) from public, anon, service_role;
grant execute on function public.eva_clevel_alert_config() to authenticated;
grant execute on function public.eva_clevel_alert_recipient_save(uuid, text, text, boolean) to authenticated;
grant execute on function public.eva_clevel_alert_settings_save(uuid, time, time, integer) to authenticated;

-- ── 6. Sinais externos e ciclo de alertas (service_role) ──────────────────────────────────────
-- A F1 chama eva_clevel_alert_raise('billing:cobranca_travada', 'Cobrança travada: ...') quando
-- detecta cobrança parada e eva_clevel_alert_resolve(...) quando normaliza.
create function public.eva_clevel_alert_raise(p_key text, p_label text) returns void
language plpgsql volatile security definer set search_path = '' as $$
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  insert into private.eva_clevel_alert_raised(alert_key, label) values (p_key, left(p_label, 160))
  on conflict (alert_key) do update set label = excluded.label,
    raised_at = case when private.eva_clevel_alert_raised.resolved_at is null
                     then private.eva_clevel_alert_raised.raised_at else now() end,
    resolved_at = null;
end $$;
create function public.eva_clevel_alert_resolve(p_key text) returns void
language plpgsql volatile security definer set search_path = '' as $$
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  update private.eva_clevel_alert_raised set resolved_at = now()
   where alert_key = p_key and resolved_at is null;
end $$;

create function public.eva_clevel_alert_cycle(p_at timestamptz default now()) returns jsonb
language plpgsql volatile security definer set search_path = '' set statement_timeout = '10s' as $$
declare
  v_enabled boolean;
  s private.eva_clevel_alert_settings;
  v_signals jsonb;
  v_active jsonb := '[]'::jsonb;
  v_item jsonb;
  v_keys text[] := '{}';
  v_notify jsonb := '[]'::jsonb;
  v_state private.eva_clevel_alert_state;
  v_local time := (p_at at time zone 'America/Sao_Paulo')::time;
  v_in_window boolean;
  v_cooldown interval;
  v_recipients jsonb;
  v_can_send boolean;
  v_recon integer;
  v_stuck integer;
  v_none boolean;
  v_empresa uuid;
  v_text text;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  select coalesce(d.enabled, false) into v_enabled from private.eva_feature_flag_defaults d
   where d.flag_key = 'eva.alertas_clevel_whatsapp';
  v_enabled := coalesce(v_enabled, false);
  select * into s from private.eva_clevel_alert_settings where singleton;
  v_in_window := v_local >= coalesce(s.window_start, time '07:00') and v_local < coalesce(s.window_end, time '22:00');
  v_cooldown := make_interval(mins => coalesce(s.cooldown_minutes, 60));
  select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'phone', r.phone)), '[]'::jsonb)
    into v_recipients from private.eva_clevel_alert_recipients r where r.active;
  select a.empresa_id into v_empresa from public.device_empresa_assignments a
   where a.device_id = s.device_id and a.released_at is null order by a.assigned_at desc nulls last limit 1;
  v_can_send := v_enabled and s.device_id is not null and v_empresa is not null
    and jsonb_array_length(v_recipients) > 0;

  -- Sinais: saúde (Asaas parado, fila travada, erro em massa), chip caiu, divergência, externos.
  v_signals := private.eva_system_health_signals();
  v_none := exists (select 1 from jsonb_array_elements(coalesce(v_signals -> 'critical', '[]'::jsonb)) c
                     where c ->> 'key' = 'chips:none_connected');
  select coalesce(jsonb_agg(jsonb_build_object('key', c ->> 'key', 'label', c ->> 'label')), '[]'::jsonb)
    into v_active from jsonb_array_elements(coalesce(v_signals -> 'critical', '[]'::jsonb)) c
   where (c ->> 'key') ~ '^(queue:|asaas_webhook:|chips:|edge_5xx:)';
  if not v_none then
    v_active := v_active || coalesce((select jsonb_agg(jsonb_build_object(
        'key', 'chip:' || (d ->> 'id'), 'label', 'Chip ' || coalesce(d ->> 'name', '?') || ' caiu (desconectado)'))
      from jsonb_array_elements(coalesce(v_signals #> '{chips,devices}', '[]'::jsonb)) d
      where (d ->> 'id') ~ '^[0-9a-f-]{36}$'), '[]'::jsonb);
  end if;
  select count(*) into v_recon from public.eva_data_quality_issues q
   where q.status = 'OPEN' and q.entity_type in ('finance.daily_reconciliation', 'finance.asaas_reconciliation')
     and q.detected_at >= p_at - interval '3 days';
  if v_recon > 0 then
    v_active := v_active || jsonb_build_array(jsonb_build_object('key', 'recon:asaas_divergencia',
      'label', 'Conciliação com o Asaas com ' || v_recon || ' divergência(s) aberta(s)'));
  end if;
  -- Cobrança travada (F1 grava a issue cobranca_travada e o evento cobranca.travada).
  select count(*) into v_stuck from public.eva_data_quality_issues q
   where q.status = 'OPEN' and q.issue_code = 'cobranca_travada';
  if v_stuck > 0 then
    v_active := v_active || jsonb_build_array(jsonb_build_object('key', 'billing:cobranca_travada',
      'label', 'Cobrança travada: ' || v_stuck || ' item(ns) parado(s) na cobrança'));
  end if;
  v_active := v_active || coalesce((select jsonb_agg(jsonb_build_object('key', x.alert_key, 'label', x.label))
    from private.eva_clevel_alert_raised x where x.resolved_at is null), '[]'::jsonb);

  for v_item in select * from jsonb_array_elements(v_active) loop
    v_keys := v_keys || (v_item ->> 'key');
    select * into v_state from private.eva_clevel_alert_state where alert_key = v_item ->> 'key' for update;
    if not found then
      insert into private.eva_clevel_alert_state(alert_key, status, label, changed_at)
      values (v_item ->> 'key', 'critical', v_item ->> 'label', p_at) returning * into v_state;
    elsif v_state.status <> 'critical' then
      update private.eva_clevel_alert_state set status = 'critical', label = v_item ->> 'label',
        changed_at = p_at, last_notified_at = null where alert_key = v_state.alert_key returning * into v_state;
    else
      update private.eva_clevel_alert_state set label = v_item ->> 'label'
       where alert_key = v_state.alert_key returning * into v_state;
    end if;
    -- Fora do horário o item fica pendente e sai quando a janela abrir.
    if v_can_send and v_in_window
       and (v_state.last_notified_at is null or v_state.last_notified_at < p_at - v_cooldown) then
      update private.eva_clevel_alert_state set last_notified_at = p_at where alert_key = v_state.alert_key;
      v_notify := v_notify || jsonb_build_object('key', v_state.alert_key, 'status', 'critical',
        'label', v_state.label, 'since', v_state.changed_at);
    end if;
  end loop;

  for v_state in
    update private.eva_clevel_alert_state set status = 'ok', changed_at = p_at
     where status = 'critical' and not (alert_key = any(v_keys)) returning *
  loop
    if v_can_send and v_in_window and v_state.last_notified_at is not null
       and v_state.alert_key not like 'spend:%' then
      v_notify := v_notify || jsonb_build_object('key', v_state.alert_key, 'status', 'recovered',
        'label', v_state.label, 'since', p_at);
    end if;
  end loop;
  delete from private.eva_clevel_alert_state where status = 'ok' and changed_at < p_at - interval '30 days';
  delete from private.eva_clevel_alert_raised where resolved_at < p_at - interval '30 days';

  -- Enfileira uma mensagem por número ativo; o worker da F7 envia e marca.
  if jsonb_array_length(v_notify) > 0 then
    select 'EVA · alerta crítico' || chr(10) || string_agg(
        case n ->> 'status' when 'critical' then 'CRÍTICO: ' else 'Normalizado: ' end || (n ->> 'label'),
        chr(10)) || chr(10) || 'Painel: /sistema/saude'
      into v_text from jsonb_array_elements(v_notify) n;
    insert into private.eva_sistema_alertas_whatsapp(empresa_id, device_id, destino, texto)
    select v_empresa, s.device_id, r ->> 'phone', left(v_text, 1000)
      from jsonb_array_elements(v_recipients) r;
  end if;

  return jsonb_build_object('enabled', v_enabled, 'canSend', v_can_send, 'inWindow', v_in_window,
    'queued', case when jsonb_array_length(v_notify) > 0 then jsonb_array_length(v_recipients) else 0 end,
    'notify', v_notify, 'critical', jsonb_array_length(v_active));
end $$;

revoke all on function public.eva_clevel_alert_raise(text, text) from public, anon, authenticated;
revoke all on function public.eva_clevel_alert_resolve(text) from public, anon, authenticated;
revoke all on function public.eva_clevel_alert_cycle(timestamptz) from public, anon, authenticated;
grant execute on function public.eva_clevel_alert_raise(text, text) to service_role;
grant execute on function public.eva_clevel_alert_resolve(text) to service_role;
grant execute on function public.eva_clevel_alert_cycle(timestamptz) to service_role;

-- Fila para o worker eva-whatsapp-avisos (contrato: frentes-28-10/f47-7-motivos.md).
-- pegar reserva (sem entregar a mesma linha 2x; reentrega após 15 min sem marcar); marcar fecha.
create function public.eva_sistema_alertas_whatsapp_pegar(p_limit integer default 20)
returns table (id uuid, empresa_id uuid, destino text, texto text, device_id uuid)
language plpgsql volatile security definer set search_path = '' as $$
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  return query
  with pick as (
    select q.id from private.eva_sistema_alertas_whatsapp q
     where q.status = 'pendente' or (q.status = 'reservado' and q.reservado_em < now() - interval '15 minutes')
     order by q.created_at
     limit greatest(1, least(coalesce(p_limit, 20), 50))
     for update skip locked)
  update private.eva_sistema_alertas_whatsapp q
     set status = 'reservado', reservado_em = now(), updated_at = now()
    from pick where q.id = pick.id
  returning q.id, q.empresa_id, q.destino, q.texto, q.device_id;
end $$;

create function public.eva_sistema_alertas_whatsapp_marcar(p_id uuid, p_status text, p_codigo text default null)
returns void language plpgsql volatile security definer set search_path = '' as $$
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_status is null or p_status not in ('enviado', 'recusado', 'falhou') then
    raise exception 'status_invalido' using errcode = '22023';
  end if;
  update private.eva_sistema_alertas_whatsapp
     set status = p_status, codigo = left(p_codigo, 80), updated_at = now()
   where id = p_id and status in ('reservado', 'pendente');
end $$;
revoke all on function public.eva_sistema_alertas_whatsapp_pegar(integer) from public, anon, authenticated;
revoke all on function public.eva_sistema_alertas_whatsapp_marcar(uuid, text, text) from public, anon, authenticated;
grant execute on function public.eva_sistema_alertas_whatsapp_pegar(integer) to service_role;
grant execute on function public.eva_sistema_alertas_whatsapp_marcar(uuid, text, text) to service_role;

-- ── 7. Limites de gasto ───────────────────────────────────────────────────────────────────────
-- Gasto em centavos de real no dia/mês (America/Sao_Paulo). IA: ai_llm_usage por provedor.
-- ElevenLabs: caracteres gerados × custo por mil caracteres informado no ajuste.
create function private.eva_integration_spend_cents(
  p_empresa uuid, p_key text, p_from date, p_to date, p_unit numeric) returns bigint
language plpgsql stable security definer set search_path = '' as $$
declare v bigint; v_brl numeric;
begin
  if p_key = 'elevenlabs' then
    select ceil(coalesce(sum(u.generated_chars), 0) / 1000.0 * coalesce(p_unit, 0))::bigint into v
      from private.eva_voice_reply_usage_daily u
     where u.empresa_id = p_empresa and u.day >= p_from and u.day <= p_to;
    return coalesce(v, 0);
  end if;
  select coalesce((select c.usd_brl from public.eva_cost_settings c where c.empresa_id = p_empresa), 5.50) into v_brl;
  select round(coalesce(sum(u.estimated_cost_usd), 0) * v_brl * 100)::bigint into v
    from public.ai_llm_usage u
   where u.empresa_id = p_empresa
     and lower(u.provider) = any (case p_key when 'gemini' then array['gemini','google'] else array[p_key] end)
     and u.occurred_at >= p_from::timestamp at time zone 'America/Sao_Paulo'
     and u.occurred_at < (p_to + 1)::timestamp at time zone 'America/Sao_Paulo';
  return coalesce(v, 0);
end $$;
revoke all on function private.eva_integration_spend_cents(uuid, text, date, date, numeric)
  from public, anon, authenticated, service_role;

create function public.eva_integration_spend_status(p_empresa uuid, p_key text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare l private.eva_integration_spend_limits;
  v_today date := (now() at time zone 'America/Sao_Paulo')::date;
  v_day bigint; v_month bigint;
begin
  perform private.eva_flows_assert_diretoria(p_empresa);
  select * into l from private.eva_integration_spend_limits where empresa_id = p_empresa and integration_key = p_key;
  v_day := private.eva_integration_spend_cents(p_empresa, p_key, v_today, v_today, l.unit_cost_cents_per_1k_chars);
  v_month := private.eva_integration_spend_cents(p_empresa, p_key, date_trunc('month', v_today)::date, v_today, l.unit_cost_cents_per_1k_chars);
  return jsonb_build_object('integrationKey', p_key,
    'enabled', coalesce(private.eva_chips_flag(p_empresa, 'eva.limites_gasto_integracao'), false),
    'dailyLimitCents', l.daily_limit_cents, 'monthlyLimitCents', l.monthly_limit_cents,
    'pauseOnExceed', coalesce(l.pause_on_exceed, false),
    'unitCostCentsPer1kChars', l.unit_cost_cents_per_1k_chars,
    'spentDayCents', v_day, 'spentMonthCents', v_month,
    'pausedAt', l.paused_at, 'pausedReason', l.paused_reason);
end $$;

create function public.eva_integration_spend_limit_save(
  p_empresa uuid, p_key text, p_daily_cents bigint, p_monthly_cents bigint,
  p_pause_on_exceed boolean, p_unit_cost numeric default null) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
begin
  -- Dinheiro: só o C-level titular salva limite (ver o gasto fica com a Diretoria).
  perform private.eva_f14_assert_owner();
  if not exists (select 1 from public.crm_empresas e where e.id = p_empresa) then
    raise exception 'Empresa não encontrada.' using errcode = 'P0002', hint = 'empresa_nao_encontrada';
  end if;
  if p_key is null or p_key !~ '^[a-z0-9][a-z0-9_-]{1,39}$'
     or (p_daily_cents is not null and p_daily_cents <= 0)
     or (p_monthly_cents is not null and p_monthly_cents <= 0)
     or (p_daily_cents is not null and p_monthly_cents is not null and p_daily_cents > p_monthly_cents)
     or (p_unit_cost is not null and p_unit_cost < 0) then
    raise exception 'Limite inválido.' using errcode = '22023', hint = 'limite_invalido';
  end if;
  insert into private.eva_integration_spend_limits(empresa_id, integration_key, daily_limit_cents,
    monthly_limit_cents, pause_on_exceed, unit_cost_cents_per_1k_chars, updated_by)
  values (p_empresa, p_key, p_daily_cents, p_monthly_cents, coalesce(p_pause_on_exceed, false), p_unit_cost, auth.uid())
  on conflict (empresa_id, integration_key) do update set daily_limit_cents = excluded.daily_limit_cents,
    monthly_limit_cents = excluded.monthly_limit_cents, pause_on_exceed = excluded.pause_on_exceed,
    unit_cost_cents_per_1k_chars = excluded.unit_cost_cents_per_1k_chars,
    updated_by = excluded.updated_by, updated_at = now();
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, payload, actor_user_id)
  values (p_empresa, 'integration_spend_limit', p_empresa, 'integration.spend_limit.saved',
    jsonb_build_object('integration', p_key, 'daily_cents', p_daily_cents, 'monthly_cents', p_monthly_cents,
      'pause_on_exceed', coalesce(p_pause_on_exceed, false), 'external_effects', false), auth.uid());
  return jsonb_build_object('ok', true);
end $$;

create function public.eva_integration_spend_resume(p_empresa uuid, p_key text) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
begin
  perform private.eva_f14_assert_owner();
  update private.eva_integration_spend_limits set paused_at = null, paused_reason = null, updated_by = auth.uid(),
    updated_at = now() where empresa_id = p_empresa and integration_key = p_key;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, payload, actor_user_id)
  values (p_empresa, 'integration_spend_limit', p_empresa, 'integration.spend_limit.resumed',
    jsonb_build_object('integration', p_key, 'external_effects', false), auth.uid());
  return jsonb_build_object('ok', true);
end $$;

-- Consulta dos chamadores (edge/worker) antes de gastar: false = integração pausada por limite.
create function public.eva_integration_spend_gate(p_empresa uuid, p_key text) returns boolean
language plpgsql stable security definer set search_path = '' as $$
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  return not exists (select 1 from private.eva_integration_spend_limits l
    where l.empresa_id = p_empresa and l.integration_key = p_key and l.paused_at is not null);
end $$;

create function public.eva_integration_spend_cycle(p_at timestamptz default now()) returns jsonb
language plpgsql volatile security definer set search_path = '' set statement_timeout = '20s' as $$
declare
  l private.eva_integration_spend_limits;
  v_today date := (p_at at time zone 'America/Sao_Paulo')::date;
  v_mstart date := date_trunc('month', (p_at at time zone 'America/Sao_Paulo'))::date;
  v_spent bigint; v_level smallint; v_scope text; v_limit bigint; v_prev smallint; v_period date;
  v_raised integer := 0; v_paused integer := 0;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  for l in select * from private.eva_integration_spend_limits
            where (daily_limit_cents is not null or monthly_limit_cents is not null)
              and private.eva_chips_flag(empresa_id, 'eva.limites_gasto_integracao') loop
    foreach v_scope in array array['diario', 'mensal'] loop
      v_limit := case v_scope when 'diario' then l.daily_limit_cents else l.monthly_limit_cents end;
      v_period := case v_scope when 'diario' then v_today else v_mstart end;
      v_prev := case v_scope when 'diario' then l.day_level else l.month_level end;
      if (case v_scope when 'diario' then l.day_period else l.month_period end) is distinct from v_period then
        v_prev := 0; -- período novo: zera e, se a pausa era deste limite, libera
        if l.paused_reason = v_scope then l.paused_at := null; l.paused_reason := null; end if;
      end if;
      v_level := 0;
      if v_limit is not null then
        v_spent := private.eva_integration_spend_cents(l.empresa_id, l.integration_key,
          case v_scope when 'diario' then v_today else v_mstart end, v_today, l.unit_cost_cents_per_1k_chars);
        v_level := case when v_spent >= v_limit then 100 when v_spent * 100 >= v_limit * 80 then 80 else 0 end;
        if v_level > v_prev then
          insert into private.eva_clevel_alert_raised(alert_key, label)
          values (left('spend:' || l.empresa_id || ':' || l.integration_key || ':' || v_scope || ':' || v_level || ':' || v_period, 160),
            'Gasto de ' || l.integration_key || ' chegou a ' || v_level || '% do limite ' || v_scope)
          on conflict (alert_key) do nothing;
          v_raised := v_raised + 1;
          if v_level = 100 and l.pause_on_exceed and l.paused_at is null then
            l.paused_at := p_at; l.paused_reason := v_scope; v_paused := v_paused + 1;
          end if;
        end if;
      end if;
      if v_scope = 'diario' then l.day_level := greatest(v_level, v_prev); l.day_period := v_period;
      else l.month_level := greatest(v_level, v_prev); l.month_period := v_period; end if;
    end loop;
    update private.eva_integration_spend_limits set paused_at = l.paused_at, paused_reason = l.paused_reason,
      day_period = l.day_period, day_level = l.day_level, month_period = l.month_period, month_level = l.month_level
     where empresa_id = l.empresa_id and integration_key = l.integration_key;
  end loop;
  -- Avisos de gasto expiram em 2 dias (o estado do alerta já tem cooldown próprio).
  update private.eva_clevel_alert_raised set resolved_at = p_at
   where alert_key like 'spend:%' and resolved_at is null and raised_at < p_at - interval '2 days';
  return jsonb_build_object('raised', v_raised, 'paused', v_paused, 'externalEffects', false);
end $$;

revoke all on function public.eva_integration_spend_status(uuid, text) from public, anon, service_role;
revoke all on function public.eva_integration_spend_limit_save(uuid, text, bigint, bigint, boolean, numeric) from public, anon, service_role;
revoke all on function public.eva_integration_spend_resume(uuid, text) from public, anon, service_role;
revoke all on function public.eva_integration_spend_gate(uuid, text) from public, anon, authenticated;
revoke all on function public.eva_integration_spend_cycle(timestamptz) from public, anon, authenticated;
grant execute on function public.eva_integration_spend_status(uuid, text) to authenticated;
grant execute on function public.eva_integration_spend_limit_save(uuid, text, bigint, bigint, boolean, numeric) to authenticated;
grant execute on function public.eva_integration_spend_resume(uuid, text) to authenticated;
grant execute on function public.eva_integration_spend_gate(uuid, text) to service_role;
grant execute on function public.eva_integration_spend_cycle(timestamptz) to service_role;

-- ── 8. Pausar / retomar todos os Flows da empresa ─────────────────────────────────────────────
-- Usa o mesmo mecanismo do pause por Flow: o executor só avança fluxos PUBLICADO. Nada é apagado.
create function public.eva_flow_pause_all(p_empresa uuid, p_reason text default null) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare v_ids uuid[]; v_stamps jsonb; v_pause uuid;
begin
  perform private.eva_flows_assert_diretoria(p_empresa);
  with u as (
    update public.eva_flows set status = 'PAUSADO', updated_at = clock_timestamp()
     where empresa_id = p_empresa and status = 'PUBLICADO' returning id, updated_at)
  select coalesce(array_agg(u.id), '{}'), coalesce(jsonb_object_agg(u.id::text, u.updated_at), '{}'::jsonb)
    into v_ids, v_stamps from u;
  insert into private.eva_flow_global_pauses(empresa_id, paused_by, reason, flow_ids, flow_stamps)
  values (p_empresa, auth.uid(), left(p_reason, 300), v_ids, v_stamps)
  on conflict (empresa_id) where resumed_at is null do update
    set flow_ids = private.eva_flow_global_pauses.flow_ids || excluded.flow_ids,
        flow_stamps = private.eva_flow_global_pauses.flow_stamps || excluded.flow_stamps
  returning id into v_pause;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, payload, actor_user_id)
  values (p_empresa, 'flow_pause', v_pause, 'flow.paused_all',
    jsonb_build_object('flows', cardinality(v_ids), 'reason', left(p_reason, 300), 'external_effects', false), auth.uid());
  return jsonb_build_object('ok', true, 'pauseId', v_pause, 'pausedFlows', cardinality(v_ids));
end $$;

create function public.eva_flow_resume_all(p_empresa uuid) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare p private.eva_flow_global_pauses; v_n integer;
begin
  perform private.eva_flows_assert_diretoria(p_empresa);
  select * into p from private.eva_flow_global_pauses where empresa_id = p_empresa and resumed_at is null for update;
  if p.id is null then return jsonb_build_object('ok', true, 'resumedFlows', 0, 'replayed', true); end if;
  -- Só volta o Flow que ninguém mexeu depois da pausa geral (o carimbo guarda o updated_at dela).
  update public.eva_flows f set status = 'PUBLICADO', updated_at = now()
   where f.id = any (p.flow_ids) and f.status = 'PAUSADO' and f.current_version_id is not null
     and f.updated_at = (p.flow_stamps ->> f.id::text)::timestamptz;
  get diagnostics v_n = row_count;
  update private.eva_flow_global_pauses set resumed_by = auth.uid(), resumed_at = now() where id = p.id;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, payload, actor_user_id)
  values (p_empresa, 'flow_pause', p.id, 'flow.resumed_all',
    jsonb_build_object('flows', v_n, 'external_effects', false), auth.uid());
  return jsonb_build_object('ok', true, 'resumedFlows', v_n, 'replayed', false);
end $$;

create function public.eva_flow_pause_status(p_empresa uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare p private.eva_flow_global_pauses;
begin
  perform private.eva_flows_assert_diretoria(p_empresa);
  select * into p from private.eva_flow_global_pauses where empresa_id = p_empresa and resumed_at is null;
  return jsonb_build_object('paused', p.id is not null, 'pausedAt', p.paused_at, 'reason', p.reason,
    'flows', coalesce(cardinality(p.flow_ids), 0),
    'pausedBy', (select pr.name from public.profiles pr where pr.id = p.paused_by),
    'publishedFlows', (select count(*) from public.eva_flows f where f.empresa_id = p_empresa and f.status = 'PUBLICADO'));
end $$;
revoke all on function public.eva_flow_pause_all(uuid, text) from public, anon, service_role;
revoke all on function public.eva_flow_resume_all(uuid) from public, anon, service_role;
revoke all on function public.eva_flow_pause_status(uuid) from public, anon, service_role;
grant execute on function public.eva_flow_pause_all(uuid, text) to authenticated;
grant execute on function public.eva_flow_resume_all(uuid) to authenticated;
grant execute on function public.eva_flow_pause_status(uuid) to authenticated;

-- ── 9. Status dos robôs ───────────────────────────────────────────────────────────────────────
create function public.eva_scheduler_status_report(p_jobs jsonb) returns integer
language plpgsql volatile security definer set search_path = '' as $$
declare j jsonb; v_n integer := 0;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_jobs is null or jsonb_typeof(p_jobs) <> 'array' or jsonb_array_length(p_jobs) > 200 then
    raise exception 'scheduler_status_invalid' using errcode = '22023';
  end if;
  for j in select * from jsonb_array_elements(p_jobs) loop
    continue when (j ->> 'job') is null or (j ->> 'job') !~ '^[a-z0-9][a-z0-9_-]{1,79}$';
    insert into private.eva_scheduler_status(job, enabled, interval_ms, last_run_at, last_status,
      last_failure_kind, last_failure_status, consecutive_failures, reported_at)
    values (j ->> 'job', coalesce((j ->> 'enabled')::boolean, false), (j ->> 'intervalMs')::bigint,
      (j ->> 'lastRunAt')::timestamptz, nullif(j ->> 'lastStatus', ''), left(j ->> 'failureKind', 40),
      (j ->> 'failureStatus')::integer, coalesce((j ->> 'consecutiveFailures')::integer, 0), now())
    on conflict (job) do update set enabled = excluded.enabled, interval_ms = excluded.interval_ms,
      last_run_at = excluded.last_run_at, last_status = excluded.last_status,
      last_failure_kind = excluded.last_failure_kind, last_failure_status = excluded.last_failure_status,
      consecutive_failures = excluded.consecutive_failures, reported_at = now();
    v_n := v_n + 1;
  end loop;
  return v_n;
end $$;

create function public.eva_c_level_scheduler_robots() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.eva_f14_assert_owner();
  return jsonb_build_object('generatedAt', now(), 'robots', coalesce((select jsonb_agg(jsonb_build_object(
    'job', s.job, 'enabled', s.enabled, 'intervalMs', s.interval_ms, 'lastRunAt', s.last_run_at,
    'lastStatus', s.last_status, 'failureKind', s.last_failure_kind, 'failureStatus', s.last_failure_status,
    'consecutiveFailures', s.consecutive_failures, 'reportedAt', s.reported_at) order by s.job)
    from private.eva_scheduler_status s), '[]'::jsonb));
end $$;
revoke all on function public.eva_scheduler_status_report(jsonb) from public, anon, authenticated;
revoke all on function public.eva_c_level_scheduler_robots() from public, anon, service_role;
grant execute on function public.eva_scheduler_status_report(jsonb) to service_role;
grant execute on function public.eva_c_level_scheduler_robots() to authenticated;

-- ── 10. Fila de disparos: ATIVA / PAUSADA (C-level) ───────────────────────────────────────────
-- Liga/desliga a política global que já existe (private.eva_whatsapp_global_dispatch_policy). Sem
-- ela, o guarda de destino só deixa passar o receptivo (resposta) e a faixa transacional (cliente
-- que já tem vínculo: cobrança, lembrete, troca de número, avisos internos); campanha, follow-up
-- ativo e primeiro contato com lead novo ficam parados. Padrão PAUSADA (a política nasce false).
-- Não mexe no efeito externo whatsapp: rampa, chips, horário, opt-out e WhatsApp validado seguem.
create table private.eva_dispatch_queue_log (
  id uuid primary key default gen_random_uuid(),
  occurred_at timestamptz not null default clock_timestamp(),
  previous_active boolean not null,
  new_active boolean not null,
  reason text check (reason is null or char_length(reason) <= 300),
  actor_user_id uuid references auth.users(id) on delete set null
);
alter table private.eva_dispatch_queue_log enable row level security;
revoke all on private.eva_dispatch_queue_log from public, anon, authenticated;
create policy eva_dispatch_queue_log_deny on private.eva_dispatch_queue_log using (false);

create function public.eva_clevel_dispatch_queue_status() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_active boolean; l private.eva_dispatch_queue_log; c private.eva_external_effect_controls;
begin
  perform private.eva_f14_assert_owner();
  select coalesce((select p.enabled from private.eva_whatsapp_global_dispatch_policy p where p.singleton), false) into v_active;
  select * into l from private.eva_dispatch_queue_log order by occurred_at desc limit 1;
  select * into c from private.eva_external_effect_controls where effect = 'whatsapp';
  return jsonb_build_object('active', v_active,
    'effectMode', c.mode, 'effectGlobalAllowed', coalesce(c.global_allowed, false),
    'effective', v_active and c.mode = 'enabled' and coalesce(c.global_allowed, false),
    'changedAt', l.occurred_at, 'reason', l.reason,
    'changedBy', (select pr.name from public.profiles pr where pr.id = l.actor_user_id));
end $$;

create function public.eva_clevel_dispatch_queue_set(
  p_active boolean, p_empresa uuid, p_reason text default null) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare v_prev boolean; v_empresa uuid := p_empresa;
begin
  perform private.eva_f14_assert_owner();
  if p_empresa is null or not exists (select 1 from public.crm_empresas e where e.id = p_empresa) then
    raise exception 'Escolha a empresa.' using errcode = '22023', hint = 'empresa_invalida';
  end if;
  if p_active is null then
    raise exception 'Informe ATIVA ou PAUSADA.' using errcode = '22023', hint = 'estado_invalido';
  end if;
  select coalesce((select p.enabled from private.eva_whatsapp_global_dispatch_policy p where p.singleton), false) into v_prev;
  if v_prev is distinct from p_active then
    insert into private.eva_whatsapp_global_dispatch_policy(singleton, enabled) values (true, p_active)
    on conflict (singleton) do update set enabled = excluded.enabled;
    insert into private.eva_dispatch_queue_log(previous_active, new_active, reason, actor_user_id)
    values (v_prev, p_active, left(p_reason, 300), auth.uid());
    insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, payload, actor_user_id)
    values (v_empresa, 'dispatch_queue', v_empresa, case when p_active then 'dispatch_queue.activated' else 'dispatch_queue.paused' end,
      jsonb_build_object('previous_active', v_prev, 'reason', left(p_reason, 300), 'scope', 'global', 'external_effects', false), auth.uid());
  end if;
  return jsonb_build_object('ok', true, 'active', p_active, 'changed', v_prev is distinct from p_active);
end $$;
revoke all on function public.eva_clevel_dispatch_queue_status() from public, anon, service_role;
revoke all on function public.eva_clevel_dispatch_queue_set(boolean, uuid, text) from public, anon, service_role;
grant execute on function public.eva_clevel_dispatch_queue_status() to authenticated;
grant execute on function public.eva_clevel_dispatch_queue_set(boolean, uuid, text) to authenticated;

commit;
