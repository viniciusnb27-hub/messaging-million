-- Trem 50, Frente C: o dono sabe quando a captação trava. SLA do primeiro contato do lead de anúncio,
-- lista de leads parados, alerta de passagem ao vendedor sem resposta e resumo diário às 8h.
-- Aditiva: coluna, trigger, tabela e funções novas. Nada envia aqui: o ciclo só levanta/resolve alertas
-- (eva_clevel_alert_raise/_resolve) e enfileira o resumo em private.eva_sistema_alertas_whatsapp,
-- que o worker eva-whatsapp-avisos envia pela faixa transacional, sob a flag eva.alertas_clevel_whatsapp.
-- A Eva só é devolvida à conversa quando foi ela mesma que pausou e nenhum humano assumiu
-- (mesma regra de private.eva_flow_return_to_ai).
begin;

insert into private.eva_feature_flag_defaults (flag_key, enabled, config) values
  -- dono: Ederson (Diretoria) liga os alertas de primeiro contato, pré-requisito, gasto sem lead e passagem sem resposta
  ('eva.alertas_aquisicao', false, '{"release":"eva_trem_50_20261101"}'::jsonb),
  -- dono: Ederson (Diretoria) liga o resumo diário das 8h no WhatsApp do C-level
  ('eva.resumo_diario_dono', false, '{"release":"eva_trem_50_20261101"}'::jsonb)
on conflict (flag_key) do nothing;

-- ── 1. Primeira fala da Eva no toque ──────────────────────────────────────────────────────────
alter table public.crm_lead_acquisition_touches
  add column if not exists first_touch_sent_at timestamptz;

create index if not exists crm_lead_acquisition_touches_waiting_idx
  on public.crm_lead_acquisition_touches (received_at)
  where is_first_touch and first_touch_sent_at is null;

-- SECURITY DEFINER (justificativa): grava em crm_lead_acquisition_touches, que só as RPCs de captação escrevem; fica em private, sem GRANT, só dispara pelo gatilho em messages.
create or replace function private.eva_acquisition_first_touch_mark()
returns trigger language plpgsql volatile security definer set search_path = '' as $$
begin
  if new.role::text = 'assistant' then
    update public.crm_lead_acquisition_touches t
       set first_touch_sent_at = new.created_at
     where t.conversation_id = new.conversation_id
       and t.is_first_touch
       and t.first_touch_sent_at is null
       and new.created_at >= t.received_at;
  end if;
  return new;
exception when others then
  -- Marcar o toque nunca derruba a gravação da mensagem.
  return new;
end $$;
revoke all on function private.eva_acquisition_first_touch_mark() from public, anon, authenticated, service_role;

drop trigger if exists eva_acquisition_first_touch_mark on public.messages;
create trigger eva_acquisition_first_touch_mark
  after insert on public.messages
  for each row when (new.role::text = 'assistant')
  execute function private.eva_acquisition_first_touch_mark();

-- ── 2. Leads parados (tela Aquisição → Leads parados) ─────────────────────────────────────────
-- SECURITY INVOKER: a RLS de crm_lead_acquisition_touches limita a leitura a quem lê o CRM da empresa.
create or replace function public.eva_acquisition_stalled_leads(
  p_empresa_id uuid,
  p_from timestamptz default now() - interval '7 days',
  p_to timestamptz default now()
) returns table (
  touch_id uuid,
  lead_id uuid,
  conversation_id uuid,
  channel text,
  source_key text,
  campaign text,
  received_at timestamptz,
  minutes_waiting integer,
  reason_code text,
  reason_label text
) language sql stable security invoker set search_path = '' as $$
  select t.id, t.lead_id, t.conversation_id, t.channel, t.source_key,
         coalesce(t.utm_campaign, t.meta_campaign_id) as campaign,
         t.received_at,
         greatest(0, floor(extract(epoch from (now() - t.received_at)) / 60))::integer,
         t.first_touch_status,
         case t.first_touch_status
           when 'queued' then 'Primeira mensagem na fila, ainda não enviada'
           when 'skipped_flag_off' then 'Envio automático da primeira mensagem está desligado'
           when 'skipped_no_consent' then 'Lead sem consentimento para receber mensagem'
           when 'skipped_no_approach' then 'Não foi possível abrir a conversa com o lead'
           when 'skipped_existing_conversation' then 'Já existia conversa com este contato'
           when 'skipped_opted_out' then 'Contato pediu para não receber mensagens'
           when 'skipped_duplicate' then 'Abordagem já registrada para este lead'
           when 'skipped_by_approach' then 'A campanha não liberou o envio da primeira mensagem'
           else 'Sem envio previsto para este lead'
         end
    from public.crm_lead_acquisition_touches t
   where t.empresa_id = p_empresa_id
     and t.is_first_touch
     and t.first_touch_sent_at is null
     and t.channel in ('ANUNCIO_META', 'ANUNCIO_GOOGLE', 'SITE', 'LANDING')
     and t.received_at >= p_from and t.received_at < p_to
   order by t.received_at desc
   limit 500
$$;
revoke all on function public.eva_acquisition_stalled_leads(uuid, timestamptz, timestamptz) from public, anon;
grant execute on function public.eva_acquisition_stalled_leads(uuid, timestamptz, timestamptz) to authenticated, service_role;

-- ── 3. Resumo diário: um por empresa por dia ──────────────────────────────────────────────────
create table if not exists private.eva_resumo_diario_dono (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  dia date not null,
  enviado_em timestamptz not null default now(),
  primary key (empresa_id, dia)
);
alter table private.eva_resumo_diario_dono enable row level security;
revoke all on private.eva_resumo_diario_dono from public, anon, authenticated;
drop policy if exists eva_resumo_diario_dono_deny on private.eva_resumo_diario_dono;
create policy eva_resumo_diario_dono_deny on private.eva_resumo_diario_dono using (false);

-- ── 4. Ciclo de alertas de aquisição (chamado por eva-system-health-alert) ────────────────────
-- SECURITY DEFINER (justificativa): lê captação, conversas, gasto e destinatários (tabelas private) e levanta alertas; recusa tudo que não for service_role; EXECUTE só service_role.
create or replace function public.eva_aquisicao_alert_cycle(p_at timestamptz default now())
returns jsonb language plpgsql volatile security definer set search_path = '' set statement_timeout = '20s' as $$
declare
  v_alerts boolean;
  v_summary boolean;
  v_hour integer := extract(hour from (p_at at time zone 'America/Sao_Paulo'))::integer;
  v_today date := (p_at at time zone 'America/Sao_Paulo')::date;
  v_late integer;
  v_gap integer;
  v_stalled integer;
  v_returned integer := 0;
  v_missing integer := 0;
  v_missing_json jsonb;
  v_empresa uuid;
  v_phones jsonb;
  v_conv record;
  v_run public.eva_flow_runs;
  v_spend bigint;
  v_leads integer;
  v_sales integer;
  v_parados integer;
  v_auto text := '—';
  v_report jsonb;
  v_fn regprocedure;
  v_text text;
  v_queued integer := 0;
  v_day_start timestamptz := ((v_today - 1)::timestamp at time zone 'America/Sao_Paulo');
  v_day_end timestamptz := (v_today::timestamp at time zone 'America/Sao_Paulo');
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  select coalesce((select d.enabled from private.eva_feature_flag_defaults d where d.flag_key = 'eva.alertas_aquisicao'), false)
    into v_alerts;
  select coalesce((select d.enabled from private.eva_feature_flag_defaults d where d.flag_key = 'eva.resumo_diario_dono'), false)
    into v_summary;

  if v_alerts then
    -- a) Primeiro contato atrasado (> 5 min, das 8h às 20h; só o que a Eva deveria ter enviado).
    select count(*) into v_late from public.crm_lead_acquisition_touches t
     where t.is_first_touch and t.first_touch_sent_at is null
       and t.channel in ('ANUNCIO_META', 'ANUNCIO_GOOGLE', 'SITE', 'LANDING')
       and t.first_touch_status in ('queued', 'skipped_no_approach', 'skipped_by_approach')
       and t.received_at < p_at - interval '5 minutes'
       and t.received_at > p_at - interval '24 hours';
    if v_late > 0 and v_hour >= 8 and v_hour < 20 then
      perform public.eva_clevel_alert_raise('ads:primeiro_contato_atrasado',
        'Primeiro contato atrasado: ' || v_late || ' contato(s) de anúncio ou site sem a primeira mensagem há mais de 5 minutos');
    elsif v_late = 0 then
      perform public.eva_clevel_alert_resolve('ads:primeiro_contato_atrasado');
    end if;

    -- b) Pré-requisito faltando (Frente B). Sem a função, ignora.
    v_fn := to_regprocedure('public.eva_acquisition_prerequisites_missing(uuid)');
    if v_fn is not null then
      begin
        -- Empresas com a captação ou a abordagem ligada (override ou default), tenham fonte ou não:
        -- a empresa sem nenhuma fonte é justamente o caso sem_fonte.
        for v_empresa in
          select e.id from public.crm_empresas e
           where private.eva_chips_flag(e.id, 'eva.lead_capture_ads')
              or private.eva_chips_flag(e.id, 'eva.ad_lead_approach')
        loop
          execute 'select to_jsonb(public.eva_acquisition_prerequisites_missing($1))' into v_missing_json using v_empresa;
          v_missing := v_missing + case when jsonb_typeof(v_missing_json) = 'array' then jsonb_array_length(v_missing_json)
                                        else 0 end;
        end loop;
        if v_missing > 0 then
          perform public.eva_clevel_alert_raise('ads:prerequisito_faltando',
            'Captação de anúncios com ' || v_missing || ' pré-requisito(s) faltando');
        else
          perform public.eva_clevel_alert_resolve('ads:prerequisito_faltando');
        end if;
      exception when others then
        null; -- contrato da Frente B diferente do esperado: não derruba o ciclo.
      end;
    end if;

    -- c) Campanha com gasto hoje e nenhum contato há 6 horas (gasto lançado há mais de 6 horas).
    select count(*) into v_gap from (
      select s.empresa_id, s.campaign_key
        from public.eva_ads_spend_daily s
       where s.spend_date = v_today and s.campaign_key <> '' and s.amount_cents > 0
       group by s.empresa_id, s.campaign_key
      having min(s.created_at) < p_at - interval '6 hours'
         and not exists (
           select 1 from public.crm_lead_acquisition_touches t
            where t.empresa_id = s.empresa_id
              and s.campaign_key in (coalesce(t.utm_campaign, ''), coalesce(t.meta_campaign_id, ''), coalesce(t.meta_ad_id, ''))
              and t.received_at >= p_at - interval '6 hours')
    ) x;
    if v_gap > 0 then
      perform public.eva_clevel_alert_raise('ads:gasto_sem_lead',
        'Anúncios gastando sem contato: ' || v_gap || ' campanha(s) com gasto hoje e nenhum contato há 6 horas');
    else
      perform public.eva_clevel_alert_resolve('ads:gasto_sem_lead');
    end if;

    -- d) Passagem ao vendedor sem resposta há 15 minutos. conversations não guarda a hora da
    -- passagem: o relógio é a última mensagem da conversa. Fala do cliente não conta como resposta
    -- (cliente esperando = última mensagem com role 'user'); com a Eva pausada por ela mesma,
    -- também alerta quando ninguém assumiu depois da última mensagem.
    for v_conv in
      select c.id, c.empresa_id, c.paused_by::text as paused_by, lm.created_at as desde
        from public.conversations c
        join lateral (select m.role::text as role, m.created_at from public.messages m
                       where m.conversation_id = c.id order by m.created_at desc limit 1) lm on true
       where c.status::text = 'transferred' and c.empresa_id is not null
         and lm.created_at < p_at - interval '15 minutes'
         and lm.created_at > p_at - interval '24 hours'
         and not exists (select 1 from public.eva_conversation_control_receipts x
                          where x.conversation_id = c.id and x.control_mode = 'HUMAN' and x.created_at > lm.created_at)
         and (lm.role = 'user' or c.paused_by::text = 'ai')
    loop
      if v_conv.paused_by = 'ai' then
        -- Só devolve quando o Flow está em andamento esperando o vendedor; passagem direta do
        -- process-message (sem run nessa espera) só alerta.
        v_run := null;
        select * into v_run from public.eva_flow_runs r
         where r.conversation_id = v_conv.id
           and r.status in ('ATIVO', 'ESPERANDO')
           and nullif(r.context ->> 'vendedor_desde', '') is not null
         order by r.started_at desc limit 1;
        if v_run.id is not null and private.eva_flow_return_to_ai(v_run, v_conv.id) then
          v_returned := v_returned + 1;
          continue;
        end if;
      end if;
      v_stalled := coalesce(v_stalled, 0) + 1;
    end loop;
    v_stalled := coalesce(v_stalled, 0);
    if v_stalled > 0 then
      perform public.eva_clevel_alert_raise('vendas:passagem_sem_resposta',
        'Passagem sem resposta: ' || v_stalled || ' conversa(s) passada(s) ao vendedor sem retorno há 15 minutos');
    else
      perform public.eva_clevel_alert_resolve('vendas:passagem_sem_resposta');
    end if;
  end if;

  -- Resumo diário das 8h (uma vez por empresa por dia), sem dado de cliente.
  if v_summary and v_hour >= 8 and v_hour < 20 then
    v_empresa := private.eva_clevel_alert_empresa();
    select coalesce(jsonb_agg(jsonb_build_object('phone', x.phone)), '[]'::jsonb)
      into v_phones from private.eva_clevel_alert_recipient_phones(v_empresa) x;
    if v_empresa is not null and jsonb_array_length(v_phones) > 0
       and not exists (select 1 from private.eva_resumo_diario_dono r where r.empresa_id = v_empresa and r.dia = v_today) then
      select coalesce(sum(s.amount_cents), 0) into v_spend from public.eva_ads_spend_daily s
       where s.empresa_id = v_empresa and s.spend_date = v_today - 1;
      select count(*) into v_leads from public.crm_lead_acquisition_touches t
       where t.empresa_id = v_empresa and t.is_first_touch and t.received_at >= v_day_start and t.received_at < v_day_end;
      select count(*) into v_parados from public.crm_lead_acquisition_touches t
       where t.empresa_id = v_empresa and t.is_first_touch and t.first_touch_sent_at is null
         and t.channel in ('ANUNCIO_META', 'ANUNCIO_GOOGLE', 'SITE', 'LANDING')
         and t.received_at >= v_day_start and t.received_at < v_day_end;
      select count(distinct coalesce(e.aggregate_id::text, e.id::text)) into v_sales from public.eva_event_ledger e
       where e.empresa_id = v_empresa and e.event_type in ('payment.received', 'finance.asaas_payment.received')
         and e.occurred_at >= v_day_start and e.occurred_at < v_day_end;
      -- Vendas sozinhas × passadas: vem da Frente D, se a função existir.
      -- Contrato da D: eva_sales_autonomy_report(uuid, date, date), dias de São Paulo inclusivos.
      v_fn := to_regprocedure('public.eva_sales_autonomy_report(uuid,date,date)');
      if v_fn is not null then
        begin
          execute 'select to_jsonb(public.eva_sales_autonomy_report($1,$2,$3))' into v_report using v_empresa, v_today - 1, v_today - 1;
          if v_report ? 'alone' and v_report ? 'handed' then
            v_auto := (v_report ->> 'alone') || ' sozinhas × ' || (v_report ->> 'handed') || ' passadas';
          end if;
        exception when others then
          v_auto := '—';
        end;
      end if;
      v_text := 'EVA · resumo de ontem' || chr(10)
        || 'Gasto em anúncios: R$ ' || regexp_replace((v_spend / 100)::text, '(\d)(?=(\d{3})+$)', '\1.', 'g')
        || ',' || lpad((v_spend % 100)::text, 2, '0') || chr(10)
        || 'Contatos: ' || v_leads || chr(10)
        || 'Vendas: ' || v_sales || chr(10)
        || 'Vendas sozinhas × passadas: ' || v_auto || chr(10)
        || 'Contatos parados: ' || v_parados || chr(10)
        || 'Painel: /aquisicao';
      insert into private.eva_resumo_diario_dono(empresa_id, dia) values (v_empresa, v_today) on conflict do nothing;
      if found then
        insert into private.eva_sistema_alertas_whatsapp(empresa_id, device_id, destino, texto)
        select v_empresa, null::uuid, p ->> 'phone', left(v_text, 1000) from jsonb_array_elements(v_phones) p;
        get diagnostics v_queued = row_count;
      end if;
    end if;
  end if;

  delete from private.eva_resumo_diario_dono where dia < v_today - 30;
  return jsonb_build_object('alerts', v_alerts, 'summary', v_summary, 'lateFirstTouch', coalesce(v_late, 0),
    'spendWithoutLead', coalesce(v_gap, 0), 'handoffWithoutReply', coalesce(v_stalled, 0),
    'returnedToEva', v_returned, 'prerequisitesMissing', v_missing, 'summaryQueued', v_queued);
end $$;
revoke all on function public.eva_aquisicao_alert_cycle(timestamptz) from public, anon, authenticated;
grant execute on function public.eva_aquisicao_alert_cycle(timestamptz) to service_role;

commit;
