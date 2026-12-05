-- Trem Vendas MVP · F2: quatro ticks que fecham pontas soltas da venda pelo WhatsApp.
--   1. eva_agent_job_exhausted_tick: job do agente que esgotou as 5 tentativas (claim_agent_message_jobs
--      só pega attempt_count < 5) fica 'failed' para sempre. Passa a conversa para humano e avisa o C-level.
--   2. eva_conversation_auto_return_tick: conversa pausada por humano sem resposta humana há N horas
--      volta para a IA, com recibo AI e ledger (mesmo caminho de eva_conversation_return_to_ai).
--   3. eva_channel_health_notify_tick: consome notify_requested do channel health (sem consumidor até aqui).
--   4. eva_ai_cost_cap_tick: chama eva_ai_cost_cap_check por empresa e avisa o C-level 1x/dia. Só alerta, não corta.
-- Tudo nasce desligado: flags OFF e jobs do scheduler por env. O aviso só entra na fila
-- private.eva_sistema_alertas_whatsapp (worker eva-whatsapp-avisos) e só com eva.alertas_clevel_whatsapp ligada.
-- Aditiva. Não aplicar em produção sem o dono pedir. Rollback: forward-fix.
begin;

-- dono: Ederson liga e desliga pela central de Ajustes (eva.agente_job_esgotado_handoff).
-- dono: Ederson liga e desliga pela central de Ajustes (eva.conversa_volta_ia; config.horas, padrão 4).
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values
  ('eva.agente_job_esgotado_handoff', false,
   jsonb_build_object('note', 'Desligado. Job do agente com 5 tentativas esgotadas vira passagem para humano e aviso ao C-level.')),
  ('eva.conversa_volta_ia', false,
   jsonb_build_object('horas', 4, 'note', 'Desligado. Conversa pausada por humano volta para a IA após N horas sem resposta humana.'))
on conflict (flag_key) do nothing;

-- Job já tratado: garante que cada job esgotado vira passagem e aviso uma única vez.
create table private.eva_agent_job_exhausted_handled (
  job_id uuid primary key references public.agent_message_jobs(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  handled_at timestamptz not null default now()
);
create index eva_agent_job_exhausted_handled_empresa_idx
  on private.eva_agent_job_exhausted_handled (empresa_id, handled_at desc);
alter table private.eva_agent_job_exhausted_handled enable row level security;
revoke all on private.eva_agent_job_exhausted_handled from public, anon, authenticated, service_role;
create policy eva_agent_job_exhausted_handled_deny on private.eva_agent_job_exhausted_handled
  for all to authenticated, anon using (false) with check (false);

-- Aviso do teto de IA: um por empresa por dia.
create table private.eva_ai_cost_cap_alerted (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  day date not null,
  alerted_at timestamptz not null default now(),
  primary key (empresa_id, day)
);
alter table private.eva_ai_cost_cap_alerted enable row level security;
revoke all on private.eva_ai_cost_cap_alerted from public, anon, authenticated, service_role;
create policy eva_ai_cost_cap_alerted_deny on private.eva_ai_cost_cap_alerted
  for all to authenticated, anon using (false) with check (false);

-- Última checagem do teto por empresa: a rodada começa pela empresa checada há mais tempo,
-- então nenhuma fica de fora quando há mais empresas que o limite.
create table private.eva_ai_cost_cap_checked (
  empresa_id uuid primary key references public.crm_empresas(id) on delete cascade,
  checked_at timestamptz not null default now()
);
alter table private.eva_ai_cost_cap_checked enable row level security;
revoke all on private.eva_ai_cost_cap_checked from public, anon, authenticated, service_role;
create policy eva_ai_cost_cap_checked_deny on private.eva_ai_cost_cap_checked
  for all to authenticated, anon using (false) with check (false);

-- Enfileira um aviso por destinatário C-level da empresa. Devolve quantos entraram na fila.
-- Respeita eva.alertas_clevel_whatsapp (desligada = 0). Texto sem dado de cliente.
-- SECURITY INVOKER: só roda dentro das RPCs abaixo (dono das tabelas private); sem GRANT para a API.
create function private.eva_vendas_mvp_alert_enqueue(p_empresa uuid, p_text text)
returns integer
language plpgsql
volatile
security invoker
set search_path = ''
as $$
declare
  v_enabled boolean;
  v_empresa uuid := p_empresa;
  v_n integer;
begin
  select coalesce(d.enabled, false) into v_enabled from private.eva_feature_flag_defaults d
   where d.flag_key = 'eva.alertas_clevel_whatsapp';
  if not coalesce(v_enabled, false) then return 0; end if;
  if v_empresa is null then v_empresa := private.eva_clevel_alert_empresa(); end if;
  if v_empresa is null then return 0; end if;
  insert into private.eva_sistema_alertas_whatsapp (empresa_id, device_id, destino, texto)
  select v_empresa, null::uuid, r.phone, left(p_text, 1000)
    from private.eva_clevel_alert_recipient_phones(v_empresa) r;
  get diagnostics v_n = row_count;
  return v_n;
end;
$$;
revoke all on function private.eva_vendas_mvp_alert_enqueue(uuid, text) from public, anon, authenticated, service_role;

-- 1. Job do agente esgotado.
-- SECURITY DEFINER (justificativa): lê jobs/conversas de todas as empresas, pausa a conversa e grava
-- ledger e fila private, que o agendador (service_role) não grava direto. Exige service_role por dentro;
-- search_path vazio; EXECUTE só service_role.
create function public.eva_agent_job_exhausted_tick(p_limit integer default 50)
returns jsonb
language plpgsql
security definer
set search_path = ''
set statement_timeout = '20s'
as $$
declare
  v_limit integer := least(greatest(coalesce(p_limit, 50), 1), 500);
  r record;
  v_handled integer := 0;
  v_paused integer := 0;
  v_alerts integer := 0;
  v_count integer;
  v_per jsonb := '{}'::jsonb;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'eva_agent_job_exhausted_service_role_required' using errcode = '42501';
  end if;
  if not exists (select 1 from private.eva_feature_flag_defaults d where d.flag_key = 'eva.agente_job_esgotado_handoff' and d.enabled)
     and not exists (select 1 from private.eva_feature_flag_overrides o where o.flag_key = 'eva.agente_job_esgotado_handoff' and o.enabled) then
    return jsonb_build_object('ran', false, 'reason', 'flag_off');
  end if;

  for r in
    select j.id as job_id, j.conversation_id, c.empresa_id, c.agent_paused
      from public.agent_message_jobs j
      join public.conversations c on c.id = j.conversation_id
     where j.status = 'failed' and j.attempt_count >= 5
       -- Só falha recente (a flag ligada não pode varrer o histórico) e conversa que não seguiu adiante:
       -- um job mais novo da mesma conversa que não falhou (pendente, em curso ou concluído) a descarta.
       and j.updated_at > now() - interval '24 hours'
       and not exists (select 1 from public.agent_message_jobs n
                        where n.conversation_id = j.conversation_id and n.id <> j.id
                          and n.created_at > j.created_at and n.status in ('pending', 'processing', 'succeeded'))
       and c.empresa_id is not null
       and private.eva_patient_plan_flag(c.empresa_id, 'eva.agente_job_esgotado_handoff')
       and not exists (select 1 from private.eva_agent_job_exhausted_handled h where h.job_id = j.id)
     order by j.updated_at
     limit v_limit
       for update of j skip locked
  loop
    insert into private.eva_agent_job_exhausted_handled (job_id, empresa_id, conversation_id)
    values (r.job_id, r.empresa_id, r.conversation_id)
    on conflict (job_id) do nothing;
    get diagnostics v_count = row_count;
    if v_count = 0 then continue; end if;
    v_handled := v_handled + 1;
    v_per := jsonb_set(v_per, array[r.empresa_id::text], to_jsonb(coalesce((v_per->>r.empresa_id::text)::integer, 0) + 1));

    -- Passagem para humano: pausa a IA na conversa (paused_by 'ai' = pausa do sistema, sem dono humano ainda).
    -- Conversa já pausada por humano continua como está.
    if not coalesce(r.agent_paused, false) then
      perform set_config('app.eva_conversation_control_write', 'on', true);
      update public.conversations
         set agent_paused = true, paused_by = 'ai'
       where id = r.conversation_id and not coalesce(agent_paused, false);
      v_paused := v_paused + 1;
    end if;
    insert into public.eva_event_ledger (empresa_id, aggregate_type, aggregate_id, event_type, payload)
    values (r.empresa_id, 'conversation', r.conversation_id, 'conversation.agent_job_exhausted_handoff',
      jsonb_build_object('job_id', r.job_id, 'attempts', 5, 'external_effects', false));
  end loop;

  -- Um aviso por empresa e rodada, com a contagem.
  for r in select k.key::uuid as empresa_id, k.value::integer as n from jsonb_each_text(v_per) k loop
    v_alerts := v_alerts + private.eva_vendas_mvp_alert_enqueue(r.empresa_id,
      'EVA · alerta crítico' || chr(10) || 'A IA falhou 5 vezes em ' || r.n
      || ' conversa(s); passadas para atendimento humano.' || chr(10) || 'Painel: /sistema/saude');
  end loop;

  return jsonb_build_object('ran', true, 'handled', v_handled, 'paused', v_paused, 'alertsQueued', v_alerts);
end;
$$;
revoke all on function public.eva_agent_job_exhausted_tick(integer) from public, anon, authenticated;
grant execute on function public.eva_agent_job_exhausted_tick(integer) to service_role;

-- Saúde: jobs esgotados nas últimas 24h viram item crítico no painel (o ciclo do C-level lê "critical").
-- create or replace (sem renomear a função em uso): a base é a função anterior à revisão de 25/10, e os
-- itens da revisão 20261025 (cortesia e upgrade) ficam IGUAIS à versão atual, mais o item novo.
-- SECURITY DEFINER (justificativa): lê public.eva_data_quality_issues e jobs do agente de todas as empresas
-- para o painel do C-Level, como a versão anterior; search_path vazio com nomes qualificados; sem EXECUTE para nenhum papel da API.
create or replace function private.eva_system_health_signals()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_signals jsonb := private.eva_system_health_signals_before_revisao_20261025();
  v_extra jsonb := '[]'::jsonb;
  v_courtesy bigint;
  v_upgrade bigint;
  v_exhausted bigint;
  v_by_empresa jsonb;
begin
  select
    count(*) filter (where i.issue_code = 'clinic_courtesy_ending_soon'),
    count(*) filter (where i.issue_code in ('patient_plan_upgrade_subscription_sync_delayed',
      'patient_plan_upgrade_subscription_value_review'))
  into v_courtesy, v_upgrade
  from public.eva_data_quality_issues i
  where i.status = 'OPEN'
    and i.issue_code in ('clinic_courtesy_ending_soon','patient_plan_upgrade_subscription_sync_delayed',
      'patient_plan_upgrade_subscription_value_review');

  if v_courtesy > 0 then
    v_extra := v_extra || jsonb_build_object('key', 'courtesy:ending_soon',
      'label', 'Cortesia vence em até 7 dias: decidir na ficha (estender, encerrar, cobrar ou paga por fora)',
      'detail', jsonb_build_object('open', v_courtesy));
  end if;
  if v_upgrade > 0 then
    v_extra := v_extra || jsonb_build_object('key', 'finance:upgrade_sync_delayed',
      'label', 'Assinatura do Asaas ainda no valor antigo depois do upgrade (conferir no Asaas)',
      'detail', jsonb_build_object('open', v_upgrade));
  end if;

  -- Contagem por empresa (conversa do job); o total é a soma.
  select coalesce(sum(t.n), 0), coalesce(jsonb_object_agg(t.empresa_id::text, t.n), '{}'::jsonb)
    into v_exhausted, v_by_empresa
    from (select c.empresa_id, count(*) as n
            from public.agent_message_jobs j
            join public.conversations c on c.id = j.conversation_id
           where j.status = 'failed' and j.attempt_count >= 5
             and j.updated_at > now() - interval '24 hours' and c.empresa_id is not null
           group by c.empresa_id) t;
  -- O item só aparece com o handoff de job esgotado ligado (flag OFF não muda o painel).
  if v_exhausted > 0 and private.eva_flag_enabled_anywhere('eva.agente_job_esgotado_handoff') then
    v_extra := v_extra || jsonb_build_object('key', 'agent:job_exhausted',
      'label', 'IA esgotou as 5 tentativas em ' || v_exhausted || ' mensagem(ns) nas últimas 24h',
      'detail', jsonb_build_object('count', v_exhausted, 'byEmpresa', v_by_empresa));
  end if;

  return v_signals
    || jsonb_build_object('critical', coalesce(v_signals->'critical','[]'::jsonb) || v_extra)
    || jsonb_build_object('revisao20261025', jsonb_build_object(
      'courtesyEndingSoon', v_courtesy, 'upgradeSyncDelayed', v_upgrade))
    || jsonb_build_object('agentJobExhausted', v_exhausted);
end;
$$;
revoke all on function private.eva_system_health_signals() from public, anon, authenticated, service_role;

-- 2. Volta à IA depois de N horas sem resposta humana. Conversa sem recibo HUMAN (sem dono para registrar)
-- fica como está: o humano resolve.
-- SECURITY DEFINER (justificativa): lê conversas e recibos de todas as empresas e grava recibo, ledger e
-- estado da conversa (o trigger eva_guard_conversation_control_write exige o marcador). Exige service_role
-- por dentro; search_path vazio; EXECUTE só service_role.
create function public.eva_conversation_auto_return_tick(p_limit integer default 50)
returns jsonb
language plpgsql
security definer
set search_path = ''
set statement_timeout = '20s'
as $$
declare
  v_limit integer := least(greatest(coalesce(p_limit, 50), 1), 500);
  r record;
  v_hours numeric;
  v_receipt uuid;
  v_returned integer := 0;
  v_skipped integer := 0;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'eva_conversation_auto_return_service_role_required' using errcode = '42501';
  end if;
  if not exists (select 1 from private.eva_feature_flag_defaults d where d.flag_key = 'eva.conversa_volta_ia' and d.enabled)
     and not exists (select 1 from private.eva_feature_flag_overrides o where o.flag_key = 'eva.conversa_volta_ia' and o.enabled) then
    return jsonb_build_object('ran', false, 'reason', 'flag_off');
  end if;

  for r in
    select cv.id, cv.empresa_id, cv.status, h.human_owner_id as last_human_owner, h.id as last_human_receipt,
           cfg.horas as horas,
           -- devoluções à IA já feitas depois deste recibo HUMAN: uma pausa nova gera chave nova
           (select count(*) from public.eva_conversation_control_receipts a
             where a.conversation_id = cv.id and a.empresa_id = cv.empresa_id and a.control_mode = 'AI'
               and a.created_at >= h.created_at) as n_returns
      from public.conversations cv
      join lateral (
        select x.id, x.human_owner_id, x.created_at
          from public.eva_conversation_control_receipts x
         where x.conversation_id = cv.id and x.empresa_id = cv.empresa_id and x.control_mode = 'HUMAN'
         order by x.created_at desc limit 1) h on true
      cross join lateral (
        select case when n >= 1 then n else 4 end as horas
          from (select coalesce(nullif(coalesce(
                  (select o.config->>'horas' from private.eva_feature_flag_overrides o
                    where o.empresa_id = cv.empresa_id and o.flag_key = 'eva.conversa_volta_ia'),
                  (select d.config->>'horas' from private.eva_feature_flag_defaults d
                    where d.flag_key = 'eva.conversa_volta_ia')), '')::numeric, 4) as n) q) cfg
     where cv.paused_by::text = 'human' and cv.agent_paused is true
       and cv.empresa_id is not null
       -- Conversa estacionada de propósito não volta: arquivada, encerrada ou retida pelo aquecimento.
       and cv.archived_at is null and cv.status::text <> 'closed'
       and not exists (select 1 from private.eva_warmup_observed_messages w
                        where w.conversation_id = cv.id and w.hold_paused_at is not null)
       and private.eva_patient_plan_flag(cv.empresa_id, 'eva.conversa_volta_ia')
       -- Última resposta humana de saída: só mensagem cuja entrega foi manual (outbox source 'manual',
       -- a mesma do send-message do atendente); resposta da IA não conta. Na falta dela vale a própria assunção.
       -- O relógio conta da pausa atual: se já houve devolução à IA depois do recibo HUMAN, vale a devolução.
       and greatest(coalesce((select max(a.created_at) from public.eva_conversation_control_receipts a
                               where a.conversation_id = cv.id and a.empresa_id = cv.empresa_id
                                 and a.control_mode = 'AI' and a.created_at >= h.created_at), h.created_at),
             coalesce((select max(m.created_at) from public.messages m
             join public.message_delivery_outbox o on o.id = m.delivery_outbox_id
             where m.conversation_id = cv.id and m.role::text = 'assistant' and o.source::text = 'manual'), h.created_at))
           <= now() - make_interval(secs => (cfg.horas * 3600)::integer)
     order by cv.id
     limit v_limit
  loop
    v_hours := r.horas;
    v_receipt := null;
    -- Trava a conversa e reconfere (a pessoa pode ter respondido ou devolvido entre as leituras).
    perform 1 from public.conversations cv
     where cv.id = r.id and cv.paused_by::text = 'human' and cv.agent_paused is true for update skip locked;
    if not found then continue; end if;

    insert into public.eva_conversation_control_receipts
      (empresa_id, conversation_id, human_owner_id, control_mode, reason_code, summary, outcome_code, next_action, idempotency_key)
    values (r.empresa_id, r.id, r.last_human_owner, 'AI', 'CONVERSATION_RETURN_TO_AI',
      'Devolvida à IA automaticamente: sem resposta humana há ' || v_hours::text || ' h.',
      'AUTO_RETURN_TIMEOUT', 'IA retoma o atendimento', 'auto-return:' || r.last_human_receipt::text || ':' || r.n_returns::text)
    on conflict (empresa_id, conversation_id, idempotency_key) do nothing
    returning id into v_receipt;
    if v_receipt is null then v_skipped := v_skipped + 1; continue; end if;

    perform set_config('app.eva_conversation_control_write', 'on', true);
    update public.conversations
       set agent_paused = false, paused_by = 'none',
           status = case when status::text in ('transferred', 'paused') then 'active' else status end
     where id = r.id;
    insert into public.eva_event_ledger (empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload)
    values (r.empresa_id, 'conversation', r.id, 'conversation.returned_to_ai', 'CONVERSATION_RETURN_TO_AI',
      jsonb_build_object('receipt_id', v_receipt, 'source', 'auto_return', 'hours', v_hours,
        'previous_status', r.status, 'external_effects', false));
    v_returned := v_returned + 1;
  end loop;

  return jsonb_build_object('ran', true, 'returned', v_returned, 'skipped', v_skipped);
end;
$$;
revoke all on function public.eva_conversation_auto_return_tick(integer) from public, anon, authenticated;
grant execute on function public.eva_conversation_auto_return_tick(integer) to service_role;

-- 3. Aviso de canal caído.
-- SECURITY DEFINER (justificativa): lê e zera notify_requested em private.eva_channel_health e grava a
-- fila private de avisos. Exige service_role por dentro; search_path vazio; EXECUTE só service_role.
create function public.eva_channel_health_notify_tick(p_limit integer default 50)
returns jsonb
language plpgsql
security definer
set search_path = ''
set statement_timeout = '20s'
as $$
declare
  v_limit integer := least(greatest(coalesce(p_limit, 50), 1), 500);
  r record;
  v_n integer;
  v_cleared integer := 0;
  v_queued integer := 0;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'eva_channel_health_notify_service_role_required' using errcode = '42501';
  end if;
  if not private.eva_flag_enabled_anywhere('eva.observability_channel_health_notify') then
    return jsonb_build_object('ran', false, 'reason', 'flag_off');
  end if;

  for r in
    select h.id, h.empresa_id, h.label, h.reason
      from private.eva_channel_health h
     where h.notify_requested and h.status = 'caido'
       and private.eva_channel_health_flag(h.empresa_id, 'eva.observability_channel_health_notify')
     order by h.status_changed_at
     limit v_limit
       for update of h skip locked
  loop
    v_n := private.eva_vendas_mvp_alert_enqueue(r.empresa_id,
      'EVA · canal caído' || chr(10) || left(r.label, 160)
      || coalesce(' (' || r.reason || ')', '') || chr(10) || 'Painel: /sistema/saude');
    -- Sem destinatário ou alerta desligado: mantém o pedido para a próxima rodada.
    if v_n > 0 then
      update private.eva_channel_health set notify_requested = false where id = r.id;
      v_cleared := v_cleared + 1;
      v_queued := v_queued + v_n;
    end if;
  end loop;

  -- Pedido de canal que já voltou ao normal não vale mais.
  -- Só nas empresas com a flag ligada: onde está desligada o pedido fica como estava.
  update private.eva_channel_health h set notify_requested = false
   where h.notify_requested and h.status <> 'caido'
     and private.eva_channel_health_flag(h.empresa_id, 'eva.observability_channel_health_notify');

  return jsonb_build_object('ran', true, 'notified', v_cleared, 'alertsQueued', v_queued);
end;
$$;
revoke all on function public.eva_channel_health_notify_tick(integer) from public, anon, authenticated;
grant execute on function public.eva_channel_health_notify_tick(integer) to service_role;

-- 4. Teto de IA: só alerta.
-- SECURITY DEFINER (justificativa): itera empresas, chama eva_ai_cost_cap_check (exige service_role) e
-- grava o controle diário e a fila private. Exige service_role por dentro; search_path vazio; EXECUTE só service_role.
create function public.eva_ai_cost_cap_tick(p_limit integer default 100)
returns jsonb
language plpgsql
security definer
set search_path = ''
set statement_timeout = '30s'
as $$
declare
  v_limit integer := least(greatest(coalesce(p_limit, 100), 1), 500);
  v_today date := (now() at time zone 'America/Sao_Paulo')::date;
  r record;
  v_check jsonb;
  v_checked integer := 0;
  v_over integer := 0;
  v_queued integer := 0;
  v_errors integer := 0;
  v_new integer;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'eva_ai_cost_cap_service_role_required' using errcode = '42501';
  end if;
  if not exists (select 1 from private.eva_feature_flag_defaults d where d.flag_key = 'eva.llm_teto_custo' and d.enabled)
     and not exists (select 1 from private.eva_feature_flag_overrides o where o.flag_key = 'eva.llm_teto_custo' and o.enabled) then
    return jsonb_build_object('ran', false, 'reason', 'flag_off');
  end if;

  for r in
    select e.id from public.crm_empresas e
      left join private.eva_ai_cost_cap_checked k on k.empresa_id = e.id
     where private.eva_patient_plan_flag(e.id, 'eva.llm_teto_custo')
     order by k.checked_at asc nulls first, e.id limit v_limit
  loop
    -- Erro numa empresa não trava a rodada nem prende o cursor nela: avança e segue para a próxima.
    begin
      v_check := public.eva_ai_cost_cap_check(r.id);
    exception when others then
      v_check := jsonb_build_object('status', 'erro');
      v_errors := v_errors + 1;
    end;
    v_checked := v_checked + 1;
    insert into private.eva_ai_cost_cap_checked (empresa_id, checked_at) values (r.id, now())
    on conflict (empresa_id) do update set checked_at = excluded.checked_at;
    if coalesce(v_check->>'status', 'ok') = 'estourado' then
      v_over := v_over + 1;
      if not exists (select 1 from private.eva_ai_cost_cap_alerted a where a.empresa_id = r.id and a.day = v_today) then
        v_new := private.eva_vendas_mvp_alert_enqueue(r.id,
          'EVA · alerta crítico' || chr(10) || 'Teto diário de custo da IA estourado hoje. A IA segue funcionando (só aviso).'
          || chr(10) || 'Painel: /sistema/saude');
        -- Só marca o dia se o aviso entrou na fila (alerta desligado ou sem destinatário tenta de novo).
        if v_new > 0 then
          insert into private.eva_ai_cost_cap_alerted (empresa_id, day) values (r.id, v_today) on conflict do nothing;
          v_queued := v_queued + v_new;
        end if;
      end if;
    end if;
  end loop;

  return jsonb_build_object('ran', true, 'checked', v_checked, 'overCap', v_over, 'errors', v_errors, 'alertsQueued', v_queued);
end;
$$;
revoke all on function public.eva_ai_cost_cap_tick(integer) from public, anon, authenticated;
grant execute on function public.eva_ai_cost_cap_tick(integer) to service_role;

notify pgrst, 'reload schema';
commit;
