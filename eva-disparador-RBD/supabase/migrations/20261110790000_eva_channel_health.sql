-- Trem 5 · Alerta de canal caído (Saúde dos canais).
--
-- Uma tabela de estado por canal e empresa (private.eva_channel_health), um registro das mudanças
-- (private.eva_channel_health_events), a checagem eva_channel_health_tick (chamada pelo
-- scripts/eva-scheduler.mjs só com EVA_CHANNEL_HEALTH_ENABLED=true; sem pg_cron) e a leitura
-- eva_channel_health_status (só dono C-Level) para a tela "Saúde dos canais" e o card de Integrações.
--
-- Canais: aparelho WhatsApp (devices), e-mail (email_delivery_outbox), webhook do Asaas, canais de
-- pedidos do MobiPedidos (pedidos.channel_connections e fila de eventos), filas/workers (avisos
-- internos, supervisor) e Edge Functions com muita falha na última hora.
-- Só lê estado e contagens: nenhum telefone, texto de mensagem, token ou payload é copiado.
--
-- Flags (nascem desligadas):
--   eva.observability_channel_health         liga a checagem (padrão + override por empresa).
--   eva.observability_channel_health_notify  liga o aviso externo (WhatsApp/e-mail do dono); esta
--     migration só marca notify_requested na mudança para "caído". Nada é enviado aqui.
-- Não aplicar em produção sem o dono pedir. Rollback: forward-fix.

begin;

-- dono: Diretoria (Ederson) liga e desliga pela central de Ajustes, depois de conferir a tela.
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values
  ('eva.observability_channel_health', false,
   jsonb_build_object('status', 'proposal', 'note', 'Desligado. Checagem do estado dos canais; só leitura.')),
  ('eva.observability_channel_health_notify', false,
   jsonb_build_object('status', 'proposal', 'externalEffects', jsonb_build_array('whatsapp', 'email'),
     'note', 'Desligado. Aviso externo ao dono exige autorização e o efeito externo liberado.'))
on conflict (flag_key) do nothing;

create table private.eva_channel_health (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid references public.crm_empresas(id) on delete cascade, -- null = plataforma inteira
  channel_kind text not null check (channel_kind in ('whatsapp', 'email', 'webhook', 'pedidos', 'fila', 'edge')),
  channel_ref text not null check (length(channel_ref) between 1 and 120),
  label text not null check (length(label) between 1 and 160),
  status text not null default 'ok' check (status in ('ok', 'atencao', 'caido')),
  reason text check (reason is null or reason ~ '^[a-z0-9][a-z0-9_.:-]{0,79}$'),
  last_event_at timestamptz,
  detail jsonb not null default '{}'::jsonb,
  status_changed_at timestamptz not null default now(),
  checked_at timestamptz not null default now(),
  notify_requested boolean not null default false
);
create unique index eva_channel_health_scope_uq
  on private.eva_channel_health (channel_kind, channel_ref, coalesce(empresa_id, '00000000-0000-0000-0000-000000000000'::uuid));
create index eva_channel_health_empresa_idx on private.eva_channel_health (empresa_id);
create index eva_channel_health_status_idx on private.eva_channel_health (status, status_changed_at desc);
alter table private.eva_channel_health enable row level security;
revoke all on private.eva_channel_health from public, anon, authenticated, service_role;
-- Acesso só pelas funções abaixo (leitura filtrada pelo dono C-Level; escrita pela checagem).
create policy eva_channel_health_no_direct_access on private.eva_channel_health
  for all to authenticated, anon using (false) with check (false);

create table private.eva_channel_health_events (
  id bigint generated always as identity primary key,
  empresa_id uuid references public.crm_empresas(id) on delete cascade,
  channel_kind text not null,
  channel_ref text not null,
  from_status text,
  to_status text not null check (to_status in ('ok', 'atencao', 'caido')),
  reason text,
  created_at timestamptz not null default now()
);
create index eva_channel_health_events_created_idx on private.eva_channel_health_events (created_at desc);
alter table private.eva_channel_health_events enable row level security;
revoke all on private.eva_channel_health_events from public, anon, authenticated, service_role;
create policy eva_channel_health_events_no_direct_access on private.eva_channel_health_events
  for all to authenticated, anon using (false) with check (false);

-- Flag por empresa (override vence o padrão); empresa nula usa "ligada em algum lugar".
-- SECURITY DEFINER (justificativa): lê as flags no schema private; sem GRANT para a API.
create or replace function private.eva_channel_health_flag(p_empresa uuid, p_flag text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when p_empresa is null then private.eva_flag_enabled_anywhere(p_flag)
    else coalesce(
      (select coalesce(o.enabled, d.enabled, false)
         from private.eva_feature_flag_defaults d
         left join private.eva_feature_flag_overrides o
           on o.flag_key = d.flag_key and o.empresa_id = p_empresa
        where d.flag_key = p_flag),
      false)
  end;
$$;
revoke all on function private.eva_channel_health_flag(uuid, text) from public, anon, authenticated, service_role;

-- Grava a leitura de um canal; registra mudança de estado e marca o aviso só na ida para "caído".
-- SECURITY DEFINER (justificativa): escreve nas tabelas private; sem GRANT, só a checagem chama.
create or replace function private.eva_channel_health_set(
  p_empresa uuid, p_kind text, p_ref text, p_label text,
  p_status text, p_reason text, p_last_event timestamptz, p_detail jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old text;
begin
  select h.status into v_old
    from private.eva_channel_health h
   where h.channel_kind = p_kind and h.channel_ref = p_ref
     and h.empresa_id is not distinct from p_empresa;

  insert into private.eva_channel_health as h
    (empresa_id, channel_kind, channel_ref, label, status, reason, last_event_at, detail,
     status_changed_at, checked_at, notify_requested)
  values (p_empresa, p_kind, p_ref, p_label, p_status, p_reason, p_last_event,
          coalesce(p_detail, '{}'::jsonb), now(), now(),
          p_status = 'caido' and private.eva_channel_health_flag(p_empresa, 'eva.observability_channel_health_notify'))
  on conflict (channel_kind, channel_ref, coalesce(empresa_id, '00000000-0000-0000-0000-000000000000'::uuid))
  do update set
    label = excluded.label,
    reason = excluded.reason,
    last_event_at = excluded.last_event_at,
    detail = excluded.detail,
    checked_at = now(),
    status_changed_at = case when h.status = excluded.status then h.status_changed_at else now() end,
    notify_requested = case
      when excluded.status <> 'caido' then false
      when h.status <> 'caido' then excluded.notify_requested
      else h.notify_requested end,
    status = excluded.status;

  if v_old is distinct from p_status then
    insert into private.eva_channel_health_events (empresa_id, channel_kind, channel_ref, from_status, to_status, reason)
    values (p_empresa, p_kind, p_ref, v_old, p_status, p_reason);
  end if;
end;
$$;
revoke all on function private.eva_channel_health_set(uuid, text, text, text, text, text, timestamptz, jsonb)
  from public, anon, authenticated, service_role;

-- Checagem. Cada bloco roda em subtransação própria: tabela ausente ou coluna diferente pula o canal
-- sem derrubar a rodada. Devolve quantos canais leu e quantos estão em atenção/caídos.
-- SECURITY DEFINER (justificativa): lê tabelas private/pedidos; EXECUTE só para service_role (scheduler).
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

  -- 3. Webhook do Asaas: eventos recebidos e não processados.
  begin
    for r in
      select i.empresa_id,
             count(*) filter (where i.processed_at is null) as pend,
             min(i.received_at) filter (where i.processed_at is null) as velho,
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
               where e.channel_code = c.channel_code) as ultimo
        from pedidos.channel_connections c
       where c.status <> 'disabled'
       group by c.channel_code
       limit v_limit
    loop
      if r.com_erro > 0 and r.com_erro >= r.ativos then v_status := 'caido'; v_reason := 'conexao_com_erro';
      elsif r.com_erro > 0 then v_status := 'atencao'; v_reason := 'conexao_com_erro';
      elsif r.velho is not null and r.velho < v_now - interval '15 minutes' then v_status := 'atencao'; v_reason := 'eventos_parados';
      elsif r.mortos > 0 then v_status := 'atencao'; v_reason := 'eventos_descartados';
      else v_status := 'ok'; v_reason := null; end if;
      perform private.eva_channel_health_set(null, 'pedidos', r.channel_code, 'Pedidos · ' || r.channel_code, v_status, v_reason,
        r.ultimo, jsonb_build_object('conexoes_com_erro', r.com_erro, 'eventos_descartados_24h', r.mortos));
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

-- Leitura para a tela "Saúde dos canais" e o card de Integrações. Só o dono C-Level ativo.
-- SECURITY DEFINER (justificativa): lê tabelas private; a guarda eva_is_c_level_owner restringe ao dono.
create or replace function public.eva_channel_health_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
set statement_timeout = '5s'
as $$
declare
  v_user uuid := auth.uid();
begin
  if v_user is null
     or coalesce(auth.role(), '') = 'service_role'
     or not coalesce(private.eva_is_c_level_owner(v_user), false) then
    raise exception 'eva_channel_health_c_level_owner_required' using errcode = '42501';
  end if;

  return jsonb_build_object(
    'generated_at', now(),
    'flag_ligada', private.eva_flag_enabled_anywhere('eva.observability_channel_health'),
    'aviso_externo_ligado', private.eva_flag_enabled_anywhere('eva.observability_channel_health_notify'),
    'resumo', jsonb_build_object(
      'ok', (select count(*) from private.eva_channel_health where status = 'ok'),
      'atencao', (select count(*) from private.eva_channel_health where status = 'atencao'),
      'caido', (select count(*) from private.eva_channel_health where status = 'caido')
    ),
    'canais', coalesce((
      select jsonb_agg(jsonb_build_object(
        'kind', t.channel_kind, 'ref', t.channel_ref, 'label', t.label,
        'empresa_id', t.empresa_id, 'empresa', t.empresa_nome,
        'status', t.status, 'motivo', t.reason, 'ultimo_evento', t.last_event_at,
        'desde', t.status_changed_at, 'checado_em', t.checked_at, 'detalhe', t.detail
      ) order by case t.status when 'caido' then 0 when 'atencao' then 1 else 2 end, t.status_changed_at desc)
      from (
        select h.*, e.name as empresa_nome
          from private.eva_channel_health h
          left join public.crm_empresas e on e.id = h.empresa_id
         order by case h.status when 'caido' then 0 when 'atencao' then 1 else 2 end, h.status_changed_at desc
         limit 300
      ) t
    ), '[]'::jsonb)
  );
end;
$$;
revoke all on function public.eva_channel_health_status() from public, anon, service_role;
grant execute on function public.eva_channel_health_status() to authenticated;

comment on function public.eva_channel_health_status() is
  'Saúde dos canais: último estado ok/atenção/caído de cada canal. Somente leitura, só dono C-Level.';
comment on function public.eva_channel_health_tick(integer) is
  'Checagem do estado dos canais, chamada pelo scheduler (service_role) atrás de eva.observability_channel_health.';

commit;
