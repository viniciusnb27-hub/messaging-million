-- Saúde dos canais · Webhook Asaas conta só eventos PENDING_PROCESSING/PROCESSING (como 20261024270100).
--
-- Redefine public.eva_channel_health_tick (versão da 20261112100000) trocando só o bloco 3
-- (Webhook Asaas). Antes contava `processed_at is null`, o que inclui HELD (estado final de
-- revisão, ex.: assinatura vencida, checkout visto) e acusava "inbox_parada" falso. Agora só
-- PENDING_PROCESSING conta como fila parada. Mesma flag eva.observability_channel_health e
-- mesmo GRANT (só service_role). Nada novo no scheduler.
-- Não aplicar em produção sem o dono pedir. Rollback: forward-fix (reaplicar a função da 20261112100000).
-- SECURITY DEFINER (justificativa): lê tabelas private/pedidos; EXECUTE só para service_role (scheduler).
begin;

create or replace function public.eva_channel_health_tick(p_limit integer default 50)
returns jsonb
language plpgsql
security definer
set search_path = ''
set statement_timeout = '20s'
as $$
declare
  v_now timestamptz := now();
  v_limit integer := least(greatest(coalesce(p_limit, 50), 1), 500);
  r record;
  v_read integer := 0;
  v_status text;
  v_reason text;
  v_kinds text[] := '{}';
  v_errors jsonb := '[]'::jsonb;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'eva_channel_health_service_role_required' using errcode = '42501';
  end if;
  if not private.eva_flag_enabled_anywhere('eva.observability_channel_health') then
    return jsonb_build_object('ran', false, 'reason', 'flag_off');
  end if;

  -- 1. Aparelhos WhatsApp, por empresa (atribuição ativa).
  begin
    for r in
      select d.id, d.name, d.status::text as st, d.circuit_open_until, d.failure_streak,
             d.last_connected_at, d.last_health_check_at, a.empresa_id
        from public.devices d
        join public.device_empresa_assignments a on a.device_id = d.id and a.released_at is null
       where private.eva_channel_health_flag(a.empresa_id, 'eva.observability_channel_health')
       order by d.id
       limit v_limit
    loop
      if r.st <> 'connected' then v_status := 'caido'; v_reason := 'desconectado';
      elsif r.circuit_open_until is not null and r.circuit_open_until > v_now then v_status := 'atencao'; v_reason := 'circuito_aberto';
      elsif coalesce(r.failure_streak, 0) >= 3 then v_status := 'atencao'; v_reason := 'falhas_seguidas';
      elsif r.last_health_check_at is null or r.last_health_check_at < v_now - interval '2 hours' then v_status := 'atencao'; v_reason := 'sem_checagem';
      else v_status := 'ok'; v_reason := null; end if;
      perform private.eva_channel_health_set(r.empresa_id, 'whatsapp', r.id::text, 'Aparelho ' || left(r.name, 100),
        v_status, v_reason, coalesce(r.last_health_check_at, r.last_connected_at),
        jsonb_build_object('estado', r.st, 'falhas_seguidas', coalesce(r.failure_streak, 0)));
      v_read := v_read + 1;
    end loop;
    v_kinds := array_append(v_kinds, 'whatsapp');
  exception when others then
    v_errors := v_errors || jsonb_build_object('canal', 'whatsapp', 'sqlstate', sqlstate, 'erro', left(sqlerrm, 160));
  end;

  -- 2. E-mail (Resend): fila parada ou muitas falhas na última hora, por empresa.
  begin
    for r in
      select o.empresa_id,
             count(*) filter (where o.status in ('pending', 'sending') and coalesce(o.next_attempt_at, o.created_at) < v_now - interval '30 minutes') as parados,
             min(coalesce(o.next_attempt_at, o.created_at)) filter (where o.status in ('pending', 'sending')) as mais_antigo,
             count(*) filter (where o.status = 'failed' and o.updated_at > v_now - interval '1 hour') as falhas,
             max(o.accepted_at) as ultimo_aceite
        from public.email_delivery_outbox o
       where private.eva_channel_health_flag(o.empresa_id, 'eva.observability_channel_health')
         and o.created_at > v_now - interval '7 days'
       group by o.empresa_id
       limit v_limit
    loop
      if r.parados > 0 and coalesce(r.mais_antigo, v_now) < v_now - interval '2 hours' then v_status := 'caido'; v_reason := 'fila_parada';
      elsif r.parados > 0 then v_status := 'atencao'; v_reason := 'fila_atrasada';
      elsif r.falhas >= 10 then v_status := 'atencao'; v_reason := 'falhas_na_hora';
      else v_status := 'ok'; v_reason := null; end if;
      perform private.eva_channel_health_set(r.empresa_id, 'email', 'resend', 'E-mail (Resend)', v_status, v_reason,
        r.ultimo_aceite, jsonb_build_object('parados', r.parados, 'falhas_na_hora', r.falhas));
      v_read := v_read + 1;
    end loop;
    v_kinds := array_append(v_kinds, 'email');
  exception when others then
    v_errors := v_errors || jsonb_build_object('canal', 'email', 'sqlstate', sqlstate, 'erro', left(sqlerrm, 160));
  end;

  -- 3. Webhook do Asaas: eventos recebidos e ainda na fila (HELD é revisão, não fila parada).
  begin
    for r in
      select i.empresa_id,
             count(*) filter (where i.status in ('PENDING_PROCESSING', 'PROCESSING')) as pend,
             min(i.received_at) filter (where i.status in ('PENDING_PROCESSING', 'PROCESSING')) as velho,
             max(i.received_at) as ultimo
        from private.eva_finance_asaas_event_inbox i
       where private.eva_channel_health_flag(i.empresa_id, 'eva.observability_channel_health')
         and i.received_at > v_now - interval '30 days'
       group by i.empresa_id
       limit v_limit
    loop
      if r.pend > 0 and r.velho < v_now - interval '2 hours' then v_status := 'caido'; v_reason := 'inbox_parada';
      elsif r.pend > 0 and r.velho < v_now - interval '30 minutes' then v_status := 'atencao'; v_reason := 'inbox_atrasada';
      else v_status := 'ok'; v_reason := null; end if;
      perform private.eva_channel_health_set(r.empresa_id, 'webhook', 'asaas', 'Webhook Asaas', v_status, v_reason,
        r.ultimo, jsonb_build_object('pendentes', r.pend));
      v_read := v_read + 1;
    end loop;
    v_kinds := array_append(v_kinds, 'webhook');
  exception when others then
    v_errors := v_errors || jsonb_build_object('canal', 'webhook', 'sqlstate', sqlstate, 'erro', left(sqlerrm, 160));
  end;

  -- 4. Canais de pedidos do MobiPedidos (iFood, 99Food, Keeta, Aiqfome, Open Delivery, Foody).
  -- Une a conexão, a fila de eventos e os sinais por loja (pedidos_private.channel_od_signals):
  -- falhas seguidas, último erro (só o código MP-...) e último sinal de vida.
  begin
    for r in
      select c.channel_code,
             count(*) filter (where c.status = 'error') as com_erro,
             count(*) filter (where c.status in ('active', 'sandbox')) as ativos,
             (select count(*) from pedidos_private.channel_event_inbox e
               where e.channel_code = c.channel_code and e.status = 'dead_letter'
                 and e.received_at > v_now - interval '24 hours') as mortos,
             (select min(e.received_at) from pedidos_private.channel_event_inbox e
               where e.channel_code = c.channel_code and e.status in ('received', 'processing')) as velho,
             (select max(e.received_at) from pedidos_private.channel_event_inbox e
               where e.channel_code = c.channel_code) as ultimo,
             (select count(*) from pedidos_private.channel_od_signals s
               where s.channel_code = c.channel_code) as lojas_sinal,
             (select count(*) from pedidos_private.channel_od_signals s
               where s.channel_code = c.channel_code and s.consecutive_failures >= 3) as lojas_falhando,
             (select coalesce(max(s.consecutive_failures), 0) from pedidos_private.channel_od_signals s
               where s.channel_code = c.channel_code) as max_falhas,
             (select max(coalesce(s.last_event_at, s.last_ok_at, s.last_order_at))
                from pedidos_private.channel_od_signals s
               where s.channel_code = c.channel_code) as ultimo_sinal
        from pedidos.channel_connections c
       where c.status <> 'disabled'
       group by c.channel_code
       limit v_limit
    loop
      if r.com_erro > 0 and r.com_erro >= r.ativos then v_status := 'caido'; v_reason := 'conexao_com_erro';
      elsif r.lojas_falhando > 0 and r.lojas_falhando >= r.lojas_sinal then v_status := 'caido'; v_reason := 'falhas_seguidas';
      elsif r.com_erro > 0 then v_status := 'atencao'; v_reason := 'conexao_com_erro';
      elsif r.lojas_falhando > 0 then v_status := 'atencao'; v_reason := 'falhas_seguidas';
      elsif r.velho is not null and r.velho < v_now - interval '15 minutes' then v_status := 'atencao'; v_reason := 'eventos_parados';
      elsif r.mortos > 0 then v_status := 'atencao'; v_reason := 'eventos_descartados';
      else v_status := 'ok'; v_reason := null; end if;
      perform private.eva_channel_health_set(null, 'pedidos', r.channel_code, 'Pedidos · ' || r.channel_code, v_status, v_reason,
        greatest(r.ultimo, r.ultimo_sinal),
        jsonb_build_object('conexoes_com_erro', r.com_erro, 'eventos_descartados_24h', r.mortos,
                           'lojas_com_sinal', r.lojas_sinal, 'lojas_falhando', r.lojas_falhando, 'max_falhas_seguidas', r.max_falhas));
      v_read := v_read + 1;
    end loop;
    v_kinds := array_append(v_kinds, 'pedidos');
  exception when others then
    v_errors := v_errors || jsonb_build_object('canal', 'pedidos', 'sqlstate', sqlstate, 'erro', left(sqlerrm, 160));
  end;

  -- 5. Filas e workers: avisos internos pendentes e rodada do supervisor.
  begin
    select count(*) as pend, min(a.created_at) as velho
      into r
      from private.eva_sistema_alertas_whatsapp a where a.status = 'pendente';
    if r.pend > 0 and r.velho < v_now - interval '2 hours' then v_status := 'caido'; v_reason := 'fila_parada';
    elsif r.pend > 0 and r.velho < v_now - interval '30 minutes' then v_status := 'atencao'; v_reason := 'fila_atrasada';
    else v_status := 'ok'; v_reason := null; end if;
    perform private.eva_channel_health_set(null, 'fila', 'avisos_internos', 'Fila de avisos internos', v_status, v_reason,
      r.velho, jsonb_build_object('pendentes', r.pend));
    v_read := v_read + 1;
    v_kinds := array_append(v_kinds, 'fila');
  exception when others then
    v_errors := v_errors || jsonb_build_object('canal', 'fila_avisos', 'sqlstate', sqlstate, 'erro', left(sqlerrm, 160));
  end;

  begin
    select s.run_at into r from private.eva_supervisor_runs s order by s.run_at desc limit 1;
    if found then
      if r.run_at < v_now - interval '6 hours' then v_status := 'caido'; v_reason := 'sem_batimento';
      elsif r.run_at < v_now - interval '3 hours' then v_status := 'atencao'; v_reason := 'sem_batimento';
      else v_status := 'ok'; v_reason := null; end if;
      perform private.eva_channel_health_set(null, 'fila', 'supervisor', 'Supervisor do Flow (batimento)', v_status, v_reason,
        r.run_at, '{}'::jsonb);
      v_read := v_read + 1;
    end if;
  exception when others then
    v_errors := v_errors || jsonb_build_object('canal', 'fila_supervisor', 'sqlstate', sqlstate, 'erro', left(sqlerrm, 160));
  end;

  -- 6. Edge Functions com muita falha na última hora (por função).
  begin
    for r in
      select e.function_name, sum(e.occurrences)::integer as falhas, max(e.last_seen_at) as ultimo
        from private.eva_edge_failure_events e
       where e.last_seen_at > v_now - interval '1 hour'
       group by e.function_name
       order by sum(e.occurrences) desc
       limit v_limit
    loop
      if r.falhas >= 100 then v_status := 'caido'; v_reason := 'taxa_de_erro_alta';
      elsif r.falhas >= 20 then v_status := 'atencao'; v_reason := 'taxa_de_erro_alta';
      else v_status := 'ok'; v_reason := null; end if;
      perform private.eva_channel_health_set(null, 'edge', r.function_name, 'Edge ' || r.function_name, v_status, v_reason,
        r.ultimo, jsonb_build_object('falhas_1h', r.falhas));
      v_read := v_read + 1;
    end loop;
    -- Função que parou de falhar volta a "ok".
    update private.eva_channel_health h
       set status = 'ok', reason = null, notify_requested = false, status_changed_at = v_now, checked_at = v_now,
           detail = jsonb_build_object('falhas_1h', 0)
     where h.channel_kind = 'edge' and h.status <> 'ok' and h.checked_at < v_now
       and not exists (select 1 from private.eva_edge_failure_events e
                        where e.function_name = h.channel_ref and e.last_seen_at > v_now - interval '1 hour');
    v_kinds := array_append(v_kinds, 'edge');
  exception when others then
    v_errors := v_errors || jsonb_build_object('canal', 'edge', 'sqlstate', sqlstate, 'erro', left(sqlerrm, 160));
  end;

  -- Linhas de aparelho/pedidos que saíram do escopo (aparelho liberado, canal desligado) são apagadas.
  delete from private.eva_channel_health h
   where h.channel_kind = any (v_kinds) and h.channel_kind in ('whatsapp', 'pedidos', 'email', 'webhook')
     and h.checked_at < v_now;

  return jsonb_build_object(
    'ran', true,
    'read', v_read,
    'erros', v_errors,
    'atencao', (select count(*) from private.eva_channel_health where status = 'atencao'),
    'caido', (select count(*) from private.eva_channel_health where status = 'caido')
  );
end;
$$;
revoke all on function public.eva_channel_health_tick(integer) from public, anon, authenticated;
grant execute on function public.eva_channel_health_tick(integer) to service_role;

commit;
