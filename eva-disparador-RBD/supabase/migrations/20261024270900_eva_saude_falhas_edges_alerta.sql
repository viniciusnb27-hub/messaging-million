-- Falhas das Edges, sinais de saúde das últimas 24 h e alerta ao dono (desligado).
--
-- 1. private.eva_edge_failure_events: contador por hora de (função, evento,
--    código de motivo, HTTP). Alimentado pelo _shared/failure-log.ts das Edges
--    via public.eva_edge_failure_record (service_role). Só códigos: nenhum CPF,
--    nome, telefone, token, payload ou mensagem de erro livre.
-- 2. private.eva_system_health_signals(): uma leitura agregada das últimas
--    24 h (falhas por código, filas paradas, webhook Asaas 4xx/5xx, chips
--    desconectados, sincronizações clínicas UNKNOWN) e a lista de itens
--    críticos. Lida pelo C-Level (public.eva_c_level_system_failures) e pelo
--    ciclo de alerta.
-- 3. public.eva_system_health_alert_cycle(): grava a transição de estado de
--    cada item crítico e devolve o que avisar. Só devolve avisos com a flag
--    eva.system_health_alerts ligada; ela nasce desligada. Nada aqui envia
--    mensagem: quem envia é a Edge eva-system-health-alert, que também exige
--    o efeito externo (whatsapp/email) liberado e destinatários configurados.
--
-- SECURITY DEFINER nas quatro funções: as tabelas ficam em `private`, sem
-- USAGE para authenticated/service_role (20261020100000). Todas têm
-- search_path fixo; o EXECUTE é concedido só a quem precisa.

insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values (
  'eva.system_health_alerts',
  false,
  jsonb_build_object(
    'status', 'proposal',
    'channels', jsonb_build_array('whatsapp', 'email'),
    'externalEffects', jsonb_build_array('whatsapp', 'email'),
    'cooldownMinutes', 30,
    'note', 'Desligado. Ligar exige autorização do dono e o efeito externo liberado.'
  )
)
on conflict (flag_key) do nothing;

create table if not exists private.eva_edge_failure_events (
  bucket_hour timestamptz not null,
  function_name text not null check (function_name ~ '^[a-z0-9][a-z0-9_.:-]{0,79}$'),
  event text not null check (event ~ '^[a-z0-9][a-z0-9_.:-]{0,79}$'),
  reason_code text not null check (reason_code ~ '^[a-z0-9][a-z0-9_.:-]{0,79}$'),
  http_status integer not null default 0 check (http_status between 0 and 599),
  occurrences integer not null default 1 check (occurrences > 0),
  first_seen_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now(),
  primary key (bucket_hour, function_name, event, reason_code, http_status)
);
create index if not exists eva_edge_failure_events_last_seen
  on private.eva_edge_failure_events (last_seen_at desc);
alter table private.eva_edge_failure_events enable row level security;
revoke all on private.eva_edge_failure_events from public, anon, authenticated, service_role;
-- Nenhum acesso direto: só as funções abaixo leem e escrevem.
drop policy if exists eva_edge_failure_events_no_direct_access on private.eva_edge_failure_events;
create policy eva_edge_failure_events_no_direct_access
  on private.eva_edge_failure_events for all to authenticated, anon
  using (false) with check (false);

create table if not exists private.eva_system_health_alert_state (
  alert_key text primary key check (alert_key ~ '^[a-z0-9][a-z0-9_.:-]{0,119}$'),
  status text not null check (status in ('critical', 'ok')),
  label text not null,
  detail jsonb not null default '{}'::jsonb,
  first_seen_at timestamptz not null default now(),
  changed_at timestamptz not null default now(),
  last_notified_at timestamptz
);
alter table private.eva_system_health_alert_state enable row level security;
revoke all on private.eva_system_health_alert_state from public, anon, authenticated, service_role;
drop policy if exists eva_system_health_alert_state_no_direct_access
  on private.eva_system_health_alert_state;
create policy eva_system_health_alert_state_no_direct_access
  on private.eva_system_health_alert_state for all to authenticated, anon
  using (false) with check (false);

-- Escrita das Edges. Entradas fora do formato viram 'unclassified' (nunca
-- texto livre). Contador por hora: um ataque repete a mesma linha, não cria
-- milhões de linhas. Retenção de 14 dias, podada de vez em quando.
create or replace function public.eva_edge_failure_record(
  p_function_name text,
  p_event text,
  p_reason_code text,
  p_http_status integer default null
)
returns void
language plpgsql
volatile
security definer
set search_path = pg_catalog, private
set statement_timeout = '2s'
as $$
declare
  v_pattern constant text := '^[a-z0-9][a-z0-9_.:-]{0,79}$';
  v_function text := lower(coalesce(p_function_name, ''));
  v_event text := lower(coalesce(p_event, ''));
  v_reason text := lower(coalesce(p_reason_code, ''));
  v_status integer := coalesce(p_http_status, 0);
begin
  if v_function !~ v_pattern then v_function := 'unknown_function'; end if;
  if v_event !~ v_pattern then v_event := 'edge_failure'; end if;
  if v_reason !~ v_pattern then v_reason := 'unclassified'; end if;
  if v_status not between 0 and 599 then v_status := 0; end if;

  insert into private.eva_edge_failure_events as e
    (bucket_hour, function_name, event, reason_code, http_status)
  values (date_trunc('hour', now()), v_function, v_event, v_reason, v_status)
  on conflict (bucket_hour, function_name, event, reason_code, http_status)
  do update set occurrences = least(e.occurrences, 2147483646) + 1, last_seen_at = now();

  if random() < 0.01 then
    delete from private.eva_edge_failure_events
    where bucket_hour < now() - interval '14 days';
  end if;
end;
$$;

revoke all on function public.eva_edge_failure_record(text, text, text, integer)
  from public, anon, authenticated;
grant execute on function public.eva_edge_failure_record(text, text, text, integer)
  to service_role;
comment on function public.eva_edge_failure_record(text, text, text, integer) is
  'Edge failure counter (function, event, reason code, HTTP status) per hour. Codes only; no PII. service_role only.';

-- Leitura agregada (sem checagem de papel: é privada e só chamada pelas duas
-- funções públicas abaixo, que fazem a checagem).
create or replace function private.eva_system_health_signals()
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_now timestamptz := now();
  v_since timestamptz := now() - interval '24 hours';
  v_failures jsonb;
  v_failure_totals jsonb;
  v_hot_functions jsonb;
  v_webhook jsonb;
  v_queues jsonb;
  v_chips jsonb;
  v_clinical jsonb;
  v_critical jsonb := '[]'::jsonb;
  v_agent_pending_age bigint;
  v_inbox_pending_age bigint;
  v_otp_pending_age bigint;
  v_webhook_5xx_hour bigint;
  v_chip_scope bigint;
  v_chip_connected bigint;
  v_lsx_escalated bigint;
begin
  -- Falhas por código (top 25) nas últimas 24 h.
  select coalesce(jsonb_agg(row_to_json(t)::jsonb order by t.occurrences desc), '[]'::jsonb)
  into v_failures
  from (
    select
      e.function_name as "function",
      e.event,
      e.reason_code as "reasonCode",
      nullif(e.http_status, 0) as "httpStatus",
      sum(e.occurrences)::bigint as occurrences,
      max(e.last_seen_at) as "lastSeenAt"
    from private.eva_edge_failure_events e
    where e.bucket_hour >= date_trunc('hour', v_since)
    group by e.function_name, e.event, e.reason_code, e.http_status
    order by sum(e.occurrences) desc
    limit 25
  ) t;

  select jsonb_build_object(
      'total', coalesce(sum(e.occurrences), 0),
      'serverErrors', coalesce(sum(e.occurrences) filter (where e.http_status >= 500), 0),
      'distinctReasons', count(distinct (e.function_name, e.event, e.reason_code))
    )
  into v_failure_totals
  from private.eva_edge_failure_events e
  where e.bucket_hour >= date_trunc('hour', v_since);

  -- Funções com 10+ respostas 5xx na última hora.
  select coalesce(jsonb_agg(jsonb_build_object('function', h.function_name, 'serverErrors', h.total)
      order by h.total desc), '[]'::jsonb)
  into v_hot_functions
  from (
    select e.function_name, sum(e.occurrences)::bigint as total
    from private.eva_edge_failure_events e
    where e.bucket_hour >= date_trunc('hour', v_now - interval '1 hour')
      and e.last_seen_at >= v_now - interval '1 hour'
      and e.http_status >= 500
    group by e.function_name
    having sum(e.occurrences) >= 10
  ) h;

  -- Webhook do Asaas: respostas 4xx/5xx em 24 h (o Asaas pausa a fila após 15 seguidas).
  select jsonb_build_object(
      'clientErrors24h', coalesce(sum(e.occurrences) filter (where e.http_status between 400 and 499), 0),
      'serverErrors24h', coalesce(sum(e.occurrences) filter (where e.http_status >= 500), 0),
      'serverErrorsLastHour', coalesce(sum(e.occurrences) filter (
        where e.http_status >= 500 and e.last_seen_at >= v_now - interval '1 hour'), 0),
      'byReason', coalesce((
        select jsonb_agg(jsonb_build_object('reasonCode', r.reason_code, 'httpStatus', r.http_status,
          'occurrences', r.total) order by r.total desc)
        from (
          select x.reason_code, x.http_status, sum(x.occurrences)::bigint as total
          from private.eva_edge_failure_events x
          where x.function_name = 'asaas-webhook' and x.http_status >= 400
            and x.bucket_hour >= date_trunc('hour', v_since)
          group by x.reason_code, x.http_status
        ) r
      ), '[]'::jsonb)
    ),
    coalesce(sum(e.occurrences) filter (
      where e.http_status >= 500 and e.last_seen_at >= v_now - interval '1 hour'), 0)
  into v_webhook, v_webhook_5xx_hour
  from private.eva_edge_failure_events e
  where e.function_name = 'asaas-webhook'
    and e.http_status >= 400
    and e.bucket_hour >= date_trunc('hour', v_since);

  -- Filas paradas: idade do item pendente mais antigo.
  select extract(epoch from v_now - min(j.created_at))::bigint
  into v_agent_pending_age
  from public.agent_message_jobs j
  where j.status = 'pending';

  select extract(epoch from v_now - min(i.received_at))::bigint
  into v_inbox_pending_age
  from private.eva_finance_asaas_event_inbox i
  where i.status = 'PENDING_PROCESSING';

  select extract(epoch from v_now - min(o.created_at))::bigint
  into v_otp_pending_age
  from (
    select c.created_at
    from private.eva_patient_self_registration_challenges c
    where c.status = 'PENDING_DELIVERY' and c.expires_at > v_now
    union all
    select c.created_at
    from private.eva_patient_first_access_otp_challenges c
    where c.status = 'ISSUED' and c.delivery_outbox_id is null and c.expires_at > v_now
    union all
    select c.created_at
    from private.eva_patient_password_recovery_challenges c
    where c.status = 'ISSUED' and c.delivery_outbox_id is null and c.expires_at > v_now
  ) o;

  v_queues := jsonb_build_array(
    jsonb_build_object('key', 'agent_message_jobs', 'label', 'Respostas do WhatsApp na fila',
      'oldestPendingSeconds', v_agent_pending_age, 'criticalAfterSeconds', 1800,
      'stalled', coalesce(v_agent_pending_age, 0) > 1800),
    jsonb_build_object('key', 'asaas_event_inbox', 'label', 'Eventos do Asaas a processar',
      'oldestPendingSeconds', v_inbox_pending_age, 'criticalAfterSeconds', 1800,
      'stalled', coalesce(v_inbox_pending_age, 0) > 1800),
    jsonb_build_object('key', 'patient_otp_delivery', 'label', 'Códigos de acesso do paciente',
      'oldestPendingSeconds', v_otp_pending_age, 'criticalAfterSeconds', 600,
      'stalled', coalesce(v_otp_pending_age, 0) > 600)
  );

  -- Chips ligados a algum agente: só nome e estado (nunca o número).
  with scope as (
    select distinct d.id, d.name, d.status::text as status
    from public.devices d
    join public.agent_devices ad on ad.device_id = d.id
  )
  select
    count(*),
    count(*) filter (where s.status = 'connected'),
    jsonb_build_object(
      'inScope', count(*),
      'connected', count(*) filter (where s.status = 'connected'),
      'disconnected', count(*) filter (where s.status <> 'connected'),
      'devices', coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'status', s.status)
        order by s.name) filter (where s.status <> 'connected'), '[]'::jsonb)
    )
  into v_chip_scope, v_chip_connected, v_chips
  from scope s;

  -- Sincronizações clínicas (LSX) UNKNOWN.
  select
    jsonb_build_object(
      'unknown', count(*),
      'unknownChanged24h', count(*) filter (where r.updated_at >= v_since),
      'escalated', count(*) filter (where r.attempts >= 6),
      'oldestUnknownSeconds', extract(epoch from v_now - min(r.updated_at))::bigint
    ),
    count(*) filter (where r.attempts >= 6)
  into v_clinical, v_lsx_escalated
  from private.eva_clinic_financial_reconciliations r
  where r.status = 'UNKNOWN';

  -- Itens críticos (os que o alerta avisa).
  if coalesce(v_agent_pending_age, 0) > 1800 then
    v_critical := v_critical || jsonb_build_object('key', 'queue:agent_message_jobs',
      'label', 'Respostas do WhatsApp paradas há mais de 30 min',
      'detail', jsonb_build_object('oldestPendingSeconds', v_agent_pending_age));
  end if;
  if coalesce(v_inbox_pending_age, 0) > 1800 then
    v_critical := v_critical || jsonb_build_object('key', 'queue:asaas_event_inbox',
      'label', 'Pagamentos do Asaas sem processar há mais de 30 min',
      'detail', jsonb_build_object('oldestPendingSeconds', v_inbox_pending_age));
  end if;
  if coalesce(v_otp_pending_age, 0) > 600 then
    v_critical := v_critical || jsonb_build_object('key', 'queue:patient_otp_delivery',
      'label', 'Códigos de acesso do paciente sem envio há mais de 10 min',
      'detail', jsonb_build_object('oldestPendingSeconds', v_otp_pending_age));
  end if;
  if v_webhook_5xx_hour >= 3 then
    v_critical := v_critical || jsonb_build_object('key', 'asaas_webhook:5xx',
      'label', 'Webhook do Asaas respondendo erro (5xx) na última hora',
      'detail', jsonb_build_object('serverErrorsLastHour', v_webhook_5xx_hour));
  end if;
  if v_chip_scope > 0 and v_chip_connected = 0 then
    v_critical := v_critical || jsonb_build_object('key', 'chips:none_connected',
      'label', 'Nenhum chip de agente conectado',
      'detail', jsonb_build_object('inScope', v_chip_scope));
  end if;
  if v_lsx_escalated > 0 then
    v_critical := v_critical || jsonb_build_object('key', 'lsx:unknown_escalated',
      'label', 'Sincronização com a clínica (LSX) UNKNOWN após 6 tentativas',
      'detail', jsonb_build_object('escalated', v_lsx_escalated));
  end if;
  select v_critical || coalesce(jsonb_agg(jsonb_build_object(
      'key', 'edge_5xx:' || (h ->> 'function'),
      'label', 'Edge ' || (h ->> 'function') || ' com 10+ erros 5xx na última hora',
      'detail', jsonb_build_object('serverErrors', (h ->> 'serverErrors')::bigint)
    )), '[]'::jsonb)
  into v_critical
  from jsonb_array_elements(v_hot_functions) h;

  return jsonb_build_object(
    'generatedAt', v_now,
    'windowHours', 24,
    'failures', jsonb_build_object('totals', v_failure_totals, 'top', v_failures,
      'hotFunctions', v_hot_functions),
    'asaasWebhook', v_webhook,
    'queues', v_queues,
    'chips', v_chips,
    'clinicalSync', v_clinical,
    'critical', v_critical
  );
end;
$$;

revoke all on function private.eva_system_health_signals() from public, anon, authenticated, service_role;

-- Painel C-Level: mesmo dono ativo que o Live Map.
create or replace function public.eva_c_level_system_failures()
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
set statement_timeout = '5s'
as $$
declare
  v_user uuid := auth.uid();
begin
  if v_user is null
     or coalesce(auth.role(), '') = 'service_role'
     or not coalesce(private.eva_is_c_level_owner(v_user), false) then
    raise exception 'eva_system_health_c_level_owner_required' using errcode = '42501';
  end if;
  return private.eva_system_health_signals() || jsonb_build_object(
    'alerts', jsonb_build_object(
      'flag', 'eva.system_health_alerts',
      'enabled', coalesce((select d.enabled from private.eva_feature_flag_defaults d
        where d.flag_key = 'eva.system_health_alerts'), false),
      'open', coalesce((select jsonb_agg(jsonb_build_object('key', s.alert_key, 'label', s.label,
          'since', s.changed_at, 'lastNotifiedAt', s.last_notified_at) order by s.changed_at)
        from private.eva_system_health_alert_state s where s.status = 'critical'), '[]'::jsonb)
    )
  );
end;
$$;

revoke all on function public.eva_c_level_system_failures() from public, anon, service_role;
grant execute on function public.eva_c_level_system_failures() to authenticated;
comment on function public.eva_c_level_system_failures() is
  'Last-24h failure signals (edge failures by code, stalled queues, Asaas webhook 4xx/5xx, chips, LSX UNKNOWN) for the active C-Level owner. Codes and counts only.';

-- Ciclo do alerta (Edge eva-system-health-alert, service_role). Grava a
-- transição de estado sempre; só devolve avisos com a flag ligada. Um aviso
-- por item ao ficar crítico, repetido no máximo a cada cooldown, e um aviso de
-- "voltou ao normal".
create or replace function public.eva_system_health_alert_cycle()
returns jsonb
language plpgsql
volatile
security definer
set search_path = pg_catalog, public, private
set statement_timeout = '10s'
as $$
declare
  v_now timestamptz := now();
  v_signals jsonb := private.eva_system_health_signals();
  v_enabled boolean;
  v_config jsonb;
  v_cooldown interval;
  v_notify jsonb := '[]'::jsonb;
  v_item jsonb;
  v_state private.eva_system_health_alert_state%rowtype;
  v_keys text[] := '{}';
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'eva_system_health_alert_service_role_required' using errcode = '42501';
  end if;

  select coalesce(d.enabled, false), coalesce(d.config, '{}'::jsonb)
  into v_enabled, v_config
  from private.eva_feature_flag_defaults d
  where d.flag_key = 'eva.system_health_alerts';
  v_enabled := coalesce(v_enabled, false);
  v_cooldown := make_interval(mins => greatest(5, least(1440,
    coalesce((v_config ->> 'cooldownMinutes')::integer, 30))));

  for v_item in select * from jsonb_array_elements(coalesce(v_signals -> 'critical', '[]'::jsonb))
  loop
    v_keys := v_keys || (v_item ->> 'key');
    select * into v_state from private.eva_system_health_alert_state
    where alert_key = v_item ->> 'key' for update;
    if not found then
      insert into private.eva_system_health_alert_state (alert_key, status, label, detail)
      values (v_item ->> 'key', 'critical', v_item ->> 'label', coalesce(v_item -> 'detail', '{}'::jsonb))
      returning * into v_state;
    elsif v_state.status <> 'critical' then
      update private.eva_system_health_alert_state
      set status = 'critical', label = v_item ->> 'label',
          detail = coalesce(v_item -> 'detail', '{}'::jsonb), changed_at = v_now,
          last_notified_at = null
      where alert_key = v_state.alert_key
      returning * into v_state;
    else
      update private.eva_system_health_alert_state
      set label = v_item ->> 'label', detail = coalesce(v_item -> 'detail', '{}'::jsonb)
      where alert_key = v_state.alert_key
      returning * into v_state;
    end if;
    if v_enabled and (v_state.last_notified_at is null or v_state.last_notified_at < v_now - v_cooldown) then
      update private.eva_system_health_alert_state set last_notified_at = v_now
      where alert_key = v_state.alert_key;
      v_notify := v_notify || jsonb_build_object('key', v_state.alert_key, 'status', 'critical',
        'label', v_state.label, 'detail', v_state.detail, 'since', v_state.changed_at);
    end if;
  end loop;

  -- Recuperação: crítico antes, ausente agora.
  for v_state in
    update private.eva_system_health_alert_state
    set status = 'ok', changed_at = v_now
    where status = 'critical' and not (alert_key = any(v_keys))
    returning *
  loop
    if v_enabled and v_state.last_notified_at is not null then
      v_notify := v_notify || jsonb_build_object('key', v_state.alert_key, 'status', 'recovered',
        'label', v_state.label, 'detail', '{}'::jsonb, 'since', v_state.changed_at);
    end if;
  end loop;

  delete from private.eva_system_health_alert_state
  where status = 'ok' and changed_at < v_now - interval '30 days';

  return jsonb_build_object(
    'generatedAt', v_now,
    'enabled', v_enabled,
    'channels', coalesce(v_config -> 'channels', '[]'::jsonb),
    'critical', coalesce(v_signals -> 'critical', '[]'::jsonb),
    'notify', v_notify
  );
end;
$$;

revoke all on function public.eva_system_health_alert_cycle() from public, anon, authenticated;
grant execute on function public.eva_system_health_alert_cycle() to service_role;
comment on function public.eva_system_health_alert_cycle() is
  'Records critical health transitions; returns notifications only when eva.system_health_alerts is enabled (created disabled). Sends nothing.';
