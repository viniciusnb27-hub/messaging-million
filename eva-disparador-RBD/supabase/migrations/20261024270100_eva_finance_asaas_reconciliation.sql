-- Conciliação periódica Asaas × EVA (cobrança sem buraco).
--
-- O webhook asaas-webhook continua sendo o caminho rápido (24/10: baixa em
-- 25 s). Em 23/10 ele respondeu 503 por 3 h e o Asaas pausa a fila da conta
-- depois de 15 falhas seguidas: pagamentos recebidos nesse intervalo só
-- entrariam quando alguém reativasse a fila no painel. Esta rede de segurança:
--
--   * guarda o que o Asaas diz que foi RECEBIDO nas últimas 48 h
--     (private.eva_finance_asaas_provider_payments, lido pelo worker via
--     GET /v3/payments — leitura, nenhuma escrita no Asaas);
--   * em modo "repair", põe na inbox canônica, pela mesma
--     public.eva_finance_asaas_event_receive do webhook, o PAYMENT_RECEIVED de
--     um pagamento que ficou sem nenhum evento na inbox depois da carência.
--     O worker existente baixa exatamente como baixaria o webhook. Quando a
--     fila do Asaas volta e reentrega o evento original, ele é aceito (200) e
--     fica HELD payment_already_processed: nunca há segunda baixa;
--   * registra o estado do webhook (fila interrompida/desativada) e abre
--     alertas em public.eva_data_quality_issues só quando o worker liga a
--     flag de alertas (EVA_ASAAS_RECONCILIATION_ALERTS, desligada);
--   * monta o relatório diário: pago no Asaas × baixado na EVA.
--
-- Nada aqui é chamado sem EVA_ASAAS_RECONCILIATION_MODE no worker (padrão
-- off). Migration só aditiva: tabelas novas, um índice e funções novas.
--
-- SECURITY DEFINER: as funções leem/escrevem o schema private (sem grant para
-- nenhum papel, como a inbox) e o GRANT fica só em service_role, igual a
-- eva_finance_asaas_event_receive e eva_finance_asaas_payment_inbox_process.
begin;

create table private.eva_finance_asaas_reconciliation_runs (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  account_ref text not null check (account_ref ~ '^[^[:space:][:cntrl:]]{1,255}$'),
  mode text not null check (mode in ('observe','repair')),
  status text not null default 'RUNNING' check (status in ('RUNNING','DONE','FAILED')),
  window_from date not null,
  window_to date not null check (window_to >= window_from),
  started_at timestamptz not null default now(),
  finished_at timestamptz,
  fetched integer not null default 0 check (fetched >= 0),
  present integer not null default 0 check (present >= 0),
  injected integer not null default 0 check (injected >= 0),
  missing integer not null default 0 check (missing >= 0),
  pending_grace integer not null default 0 check (pending_grace >= 0),
  invalid integer not null default 0 check (invalid >= 0),
  truncated boolean not null default false,
  webhook jsonb,
  error_code text check (error_code is null or error_code ~ '^[a-z0-9_]{1,80}$')
);
create index eva_finance_asaas_reconciliation_runs_recent_idx
  on private.eva_finance_asaas_reconciliation_runs(empresa_id, account_ref, started_at desc);
alter table private.eva_finance_asaas_reconciliation_runs enable row level security;
revoke all on private.eva_finance_asaas_reconciliation_runs from public, anon, authenticated, service_role;

-- O que o Asaas informou como recebido. first_seen_at conta a carência: o
-- webhook tem esse tempo para chegar antes de a conciliação agir.
create table private.eva_finance_asaas_provider_payments (
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  account_ref text not null check (account_ref ~ '^[^[:space:][:cntrl:]]{1,255}$'),
  provider_payment_id text not null check (provider_payment_id ~ '^[^[:space:][:cntrl:]]{1,255}$'),
  provider_status text not null check (provider_status ~ '^[A-Z][A-Z0-9_]{0,99}$'),
  gross_amount_cents bigint not null check (gross_amount_cents >= 0),
  net_amount_cents bigint check (net_amount_cents is null or net_amount_cents >= 0),
  payment_date date,
  subscription_id text,
  external_reference text,
  first_seen_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now(),
  last_run_id uuid references private.eva_finance_asaas_reconciliation_runs(id) on delete set null,
  injected_inbox_id uuid references private.eva_finance_asaas_event_inbox(id) on delete restrict,
  injected_at timestamptz,
  primary key (empresa_id, account_ref, provider_payment_id)
);
create index eva_finance_asaas_provider_payments_day_idx
  on private.eva_finance_asaas_provider_payments(empresa_id, account_ref, payment_date);
alter table private.eva_finance_asaas_provider_payments enable row level security;
revoke all on private.eva_finance_asaas_provider_payments from public, anon, authenticated, service_role;

create table private.eva_finance_asaas_reconciliation_daily (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  account_ref text not null check (account_ref ~ '^[^[:space:][:cntrl:]]{1,255}$'),
  report_date date not null,
  final boolean not null default false,
  summary jsonb not null default '{}'::jsonb,
  divergences jsonb not null default '[]'::jsonb,
  generated_at timestamptz not null default now(),
  unique (empresa_id, account_ref, report_date)
);
alter table private.eva_finance_asaas_reconciliation_daily enable row level security;
revoke all on private.eva_finance_asaas_reconciliation_daily from public, anon, authenticated, service_role;

-- "Já existe evento para este pagamento?" é perguntado para cada pagamento
-- de cada execução.
create index if not exists eva_finance_asaas_inbox_account_payment_idx
  on private.eva_finance_asaas_event_inbox(account_ref, (normalized_event->>'paymentId'));

create function public.eva_finance_asaas_reconciliation_begin(
  p_empresa_id uuid, p_account_ref text, p_mode text, p_min_interval_seconds integer
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_last private.eva_finance_asaas_reconciliation_runs;
  v_today date := (pg_catalog.now() at time zone 'America/Sao_Paulo')::date;
  v_id uuid;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  if p_empresa_id is null or coalesce(p_account_ref,'') !~ '^[^[:space:][:cntrl:]]{1,255}$'
     or p_mode is null or p_mode not in ('observe','repair')
     or p_min_interval_seconds is null or p_min_interval_seconds not between 60 and 86400 then
    raise exception 'asaas_reconciliation_invalid_input' using errcode='22023';
  end if;
  if not pg_catalog.pg_try_advisory_xact_lock(
    pg_catalog.hashtextextended('finance:asaas_reconciliation:'||p_account_ref,0)) then
    return jsonb_build_object('started',false,'reason','locked','externalEffects',false);
  end if;
  -- Uma execução que nunca terminou (timeout da Edge) não trava as próximas.
  update private.eva_finance_asaas_reconciliation_runs
     set status='FAILED', finished_at=pg_catalog.now(), error_code='run_abandoned'
   where empresa_id=p_empresa_id and account_ref=p_account_ref and status='RUNNING'
     and started_at < pg_catalog.now() - interval '30 minutes';
  select * into v_last from private.eva_finance_asaas_reconciliation_runs
   where empresa_id=p_empresa_id and account_ref=p_account_ref
   order by started_at desc limit 1;
  if v_last.id is not null and (v_last.status='RUNNING'
     or v_last.started_at > pg_catalog.now() - pg_catalog.make_interval(secs => p_min_interval_seconds)) then
    return jsonb_build_object('started',false,'reason','not_due',
      'lastRunAt',v_last.started_at,'externalEffects',false);
  end if;
  -- 48 h em dias de São Paulo: anteontem, ontem e hoje (paymentDate é data).
  insert into private.eva_finance_asaas_reconciliation_runs(empresa_id,account_ref,mode,window_from,window_to)
    values (p_empresa_id,p_account_ref,p_mode,v_today-2,v_today)
    returning id into v_id;
  return jsonb_build_object('started',true,'runId',v_id,
    'windowFrom',pg_catalog.to_char(v_today-2,'YYYY-MM-DD'),
    'windowTo',pg_catalog.to_char(v_today,'YYYY-MM-DD'),'externalEffects',false);
end; $$;
revoke all on function public.eva_finance_asaas_reconciliation_begin(uuid,text,text,integer) from public, anon, authenticated;
grant execute on function public.eva_finance_asaas_reconciliation_begin(uuid,text,text,integer) to service_role;

-- p_events: eventos já normalizados pelo mesmo normalizador do webhook, com
-- eventId determinístico "eva_reconcile_<paymentId>" (uma injeção por
-- pagamento, mesmo que duas execuções concorram).
create function public.eva_finance_asaas_reconciliation_ingest(
  p_run_id uuid, p_events jsonb, p_grace_seconds integer
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
  r private.eva_finance_asaas_reconciliation_runs;
  e jsonb;
  v_payment_id text;
  v_seen private.eva_finance_asaas_provider_payments;
  v_receipt jsonb;
  v_present integer := 0; v_injected integer := 0; v_missing integer := 0;
  v_grace integer := 0; v_invalid integer := 0;
  v_missing_ids text[] := array[]::text[];
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  if p_run_id is null or jsonb_typeof(p_events) is distinct from 'array'
     or jsonb_array_length(p_events) > 500
     or p_grace_seconds is null or p_grace_seconds not between 0 and 86400 then
    raise exception 'asaas_reconciliation_invalid_input' using errcode='22023';
  end if;
  select * into r from private.eva_finance_asaas_reconciliation_runs where id=p_run_id for update;
  if r.id is null or r.status is distinct from 'RUNNING' then
    raise exception 'asaas_reconciliation_run_not_running' using errcode='22023';
  end if;

  for e in select value from jsonb_array_elements(p_events) loop
    begin
      if jsonb_typeof(e) is distinct from 'object'
         or e->>'eventType' is distinct from 'PAYMENT_RECEIVED'
         or e->>'paymentStatus' is distinct from 'RECEIVED'
         or e->>'category' is distinct from 'RECEIVED'
         or coalesce(e->>'paymentId','') !~ '^[^[:space:][:cntrl:]]{1,241}$'
         or e->>'eventId' is distinct from 'eva_reconcile_'||(e->>'paymentId')
         or jsonb_typeof(e->'grossAmountCents') is distinct from 'number'
         or (e->>'grossAmountCents') !~ '^(0|[1-9][0-9]{0,15})$'
         or (e->'netAmountCents' <> 'null'::jsonb and (e->>'netAmountCents') !~ '^(0|[1-9][0-9]{0,15})$')
         or (e->'paymentDate' <> 'null'::jsonb and (e->>'paymentDate') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$') then
        v_invalid := v_invalid + 1;
        continue;
      end if;
      v_payment_id := e->>'paymentId';
      -- Serializa com outra execução para o mesmo pagamento.
      perform pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended('asaas-reconcile:'||r.account_ref||':'||v_payment_id,0));
      insert into private.eva_finance_asaas_provider_payments(
        empresa_id,account_ref,provider_payment_id,provider_status,gross_amount_cents,net_amount_cents,
        payment_date,subscription_id,external_reference,last_run_id)
      values (r.empresa_id,r.account_ref,v_payment_id,'RECEIVED',(e->>'grossAmountCents')::bigint,
        (e->>'netAmountCents')::bigint,(e->>'paymentDate')::date,e->>'subscriptionId',
        e->>'externalReference',r.id)
      on conflict (empresa_id,account_ref,provider_payment_id) do update set
        provider_status=excluded.provider_status,
        gross_amount_cents=excluded.gross_amount_cents,
        net_amount_cents=excluded.net_amount_cents,
        payment_date=excluded.payment_date,
        subscription_id=excluded.subscription_id,
        external_reference=excluded.external_reference,
        last_seen_at=pg_catalog.now(),
        last_run_id=excluded.last_run_id
      returning * into v_seen;

      if exists (
        select 1 from private.eva_finance_asaas_event_inbox inbox
         where inbox.account_ref=r.account_ref and inbox.empresa_id=r.empresa_id
           and inbox.normalized_event->>'paymentId'=v_payment_id
           and inbox.normalized_event->>'eventType'='PAYMENT_RECEIVED'
      ) then
        v_present := v_present + 1;
      elsif v_seen.first_seen_at > pg_catalog.now() - pg_catalog.make_interval(secs => p_grace_seconds) then
        -- O webhook ainda pode chegar (normalmente em segundos).
        v_grace := v_grace + 1;
      elsif r.mode = 'repair' then
        v_receipt := public.eva_finance_asaas_event_receive(r.empresa_id, r.account_ref, e);
        update private.eva_finance_asaas_provider_payments
           set injected_inbox_id=(v_receipt->>'id')::uuid, injected_at=pg_catalog.now()
         where empresa_id=r.empresa_id and account_ref=r.account_ref and provider_payment_id=v_payment_id;
        v_injected := v_injected + 1;
        if cardinality(v_missing_ids) < 50 then v_missing_ids := v_missing_ids || v_payment_id; end if;
      else
        v_missing := v_missing + 1;
        if cardinality(v_missing_ids) < 50 then v_missing_ids := v_missing_ids || v_payment_id; end if;
      end if;
    exception
      when invalid_parameter_value or unique_violation or check_violation
        or invalid_text_representation or numeric_value_out_of_range
        or invalid_datetime_format or datetime_field_overflow then
      -- Um pagamento que não cabe no contrato da inbox não derruba o lote.
      v_invalid := v_invalid + 1;
    end;
  end loop;

  update private.eva_finance_asaas_reconciliation_runs set
    fetched=fetched+jsonb_array_length(p_events),
    present=present+v_present, injected=injected+v_injected, missing=missing+v_missing,
    pending_grace=pending_grace+v_grace, invalid=invalid+v_invalid
  where id=r.id;
  return jsonb_build_object('present',v_present,'injected',v_injected,'missing',v_missing,
    'pendingGrace',v_grace,'invalid',v_invalid,'paymentIds',to_jsonb(v_missing_ids),
    'externalEffects',false);
end; $$;
revoke all on function public.eva_finance_asaas_reconciliation_ingest(uuid,jsonb,integer) from public, anon, authenticated;
grant execute on function public.eva_finance_asaas_reconciliation_ingest(uuid,jsonb,integer) to service_role;

-- Relatório de um dia: cada pagamento RECEBIDO no Asaas (paymentDate) com o
-- seu estado na EVA, e cada baixa da EVA naquele dia que o Asaas não mostrou
-- como recebida. Só identificadores e valores; nenhum dado pessoal.
create function private.eva_finance_asaas_reconciliation_daily_build(
  p_empresa_id uuid, p_account_ref text, p_date date, p_final boolean
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_was_final boolean;
  v_summary jsonb;
  v_divergences jsonb;
  v_row private.eva_finance_asaas_reconciliation_daily;
begin
  select final into v_was_final from private.eva_finance_asaas_reconciliation_daily
   where empresa_id=p_empresa_id and account_ref=p_account_ref and report_date=p_date;
  with asaas as (
    select p.provider_payment_id, p.gross_amount_cents
      from private.eva_finance_asaas_provider_payments p
     where p.empresa_id=p_empresa_id and p.account_ref=p_account_ref
       and p.payment_date=p_date and p.provider_status='RECEIVED'
  ), classified as (
    select a.provider_payment_id, a.gross_amount_cents, ib.status as inbox_status, ib.hold_reason,
      case
        when pay.id is not null or ib.status='PROCESSED' then 'POSTED'
        when ib.status is null then 'MISSING'
        when ib.status in ('PENDING_PROCESSING','PROCESSING') then
          case when ib.received_at < pg_catalog.now() - interval '1 hour' then 'PENDING_STALE' else 'PENDING' end
        when ib.hold_reason='canonical_correlation_missing_or_mismatched' and not exists (
          select 1 from private.eva_finance_asaas_payment_correlations c
           where c.empresa_id=p_empresa_id and c.account_ref=p_account_ref
             and c.provider_payment_id=a.provider_payment_id) then 'NOT_EVA_CHARGE'
        else 'HELD'
      end as category
    from asaas a
    left join lateral (
      select pay.id from public.eva_finance_payments pay
       where pay.empresa_id=p_empresa_id and pay.provider='asaas'
         and pay.provider_payment_id=a.provider_payment_id and pay.status='confirmed'
       limit 1
    ) pay on true
    left join lateral (
      select i.status, i.hold_reason, i.received_at from private.eva_finance_asaas_event_inbox i
       where i.empresa_id=p_empresa_id and i.account_ref=p_account_ref
         and i.normalized_event->>'paymentId'=a.provider_payment_id
         and i.normalized_event->>'eventType'='PAYMENT_RECEIVED'
       order by case i.status when 'PROCESSED' then 0 when 'PROCESSING' then 1
         when 'PENDING_PROCESSING' then 2 else 3 end, i.received_at
       limit 1
    ) ib on true
  ), eva_only as (
    select pay.provider_payment_id, pay.amount_cents
      from public.eva_finance_payments pay
     where pay.empresa_id=p_empresa_id and pay.provider='asaas' and pay.status='confirmed'
       and (pay.paid_at at time zone 'America/Sao_Paulo')::date=p_date
       and not exists (
         select 1 from private.eva_finance_asaas_provider_payments p
          where p.empresa_id=p_empresa_id and p.account_ref=p_account_ref
            and p.provider_payment_id=pay.provider_payment_id and p.provider_status='RECEIVED')
  ), items as (
    select provider_payment_id, gross_amount_cents as amount_cents, category, hold_reason from classified
    union all
    select provider_payment_id, amount_cents, 'EVA_ONLY', null from eva_only
  )
  select
    jsonb_build_object(
      'reportDate', pg_catalog.to_char(p_date,'YYYY-MM-DD'),
      'asaasReceived', jsonb_build_object(
        'count', count(*) filter (where category<>'EVA_ONLY'),
        'amountCents', coalesce(sum(amount_cents) filter (where category<>'EVA_ONLY'),0)),
      'posted', jsonb_build_object('count', count(*) filter (where category='POSTED'),
        'amountCents', coalesce(sum(amount_cents) filter (where category='POSTED'),0)),
      'missing', count(*) filter (where category='MISSING'),
      'pending', count(*) filter (where category='PENDING'),
      'pendingStale', count(*) filter (where category='PENDING_STALE'),
      'held', count(*) filter (where category='HELD'),
      'notEvaCharge', count(*) filter (where category='NOT_EVA_CHARGE'),
      'evaOnly', count(*) filter (where category='EVA_ONLY'),
      'divergences', count(*) filter (where category in ('MISSING','PENDING_STALE','HELD','EVA_ONLY'))),
    coalesce((
      select jsonb_agg(jsonb_build_object('paymentId',d.provider_payment_id,'category',d.category,
        'holdReason',d.hold_reason,'amountCents',d.amount_cents) order by d.category, d.provider_payment_id)
        from (select * from items where category in ('MISSING','PENDING_STALE','HELD','EVA_ONLY')
              order by category, provider_payment_id limit 200) d), '[]'::jsonb)
  into v_summary, v_divergences
  from items;

  insert into private.eva_finance_asaas_reconciliation_daily(empresa_id,account_ref,report_date,final,summary,divergences,generated_at)
    values (p_empresa_id,p_account_ref,p_date,p_final,v_summary,v_divergences,pg_catalog.now())
  on conflict (empresa_id,account_ref,report_date) do update set
    final = private.eva_finance_asaas_reconciliation_daily.final or excluded.final,
    summary=excluded.summary, divergences=excluded.divergences, generated_at=excluded.generated_at
  returning * into v_row;
  return jsonb_build_object('id',v_row.id,'summary',v_row.summary,
    'finalizedNow', p_final and not coalesce(v_was_final,false));
end; $$;
revoke all on function private.eva_finance_asaas_reconciliation_daily_build(uuid,text,date,boolean)
  from public, anon, authenticated, service_role;

-- Um alerta aberto por código e por dia (entity_id = linha do relatório do
-- dia), para a fila pausada não virar um alerta a cada 15 minutos.
create function private.eva_finance_asaas_reconciliation_alert(
  p_empresa_id uuid, p_daily_id uuid, p_code text, p_severity text, p_evidence jsonb
) returns integer language plpgsql security definer set search_path='' as $$
declare v_count integer;
begin
  insert into public.eva_data_quality_issues(empresa_id,entity_type,entity_id,issue_code,severity,evidence)
  values (p_empresa_id,'finance.asaas_reconciliation',p_daily_id,p_code,p_severity,
    p_evidence || jsonb_build_object('externalEffects',false))
  on conflict (empresa_id,entity_type,entity_id,issue_code,status) do nothing;
  get diagnostics v_count = row_count;
  return v_count;
end; $$;
revoke all on function private.eva_finance_asaas_reconciliation_alert(uuid,uuid,text,text,jsonb)
  from public, anon, authenticated, service_role;

-- p_webhook: {"state": ok|interrupted|disabled|not_found|unavailable, "webhooks": n}
create function public.eva_finance_asaas_reconciliation_finish(
  p_run_id uuid, p_error_code text, p_truncated boolean, p_webhook jsonb, p_alerts boolean
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
  r private.eva_finance_asaas_reconciliation_runs;
  v_today date := (pg_catalog.now() at time zone 'America/Sao_Paulo')::date;
  v_today_report jsonb;
  v_yesterday_report jsonb;
  v_state text := p_webhook->>'state';
  v_alerts integer := 0;
  v_daily uuid;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  if p_run_id is null or p_truncated is null or p_alerts is null
     or (p_error_code is not null and p_error_code !~ '^[a-z0-9_]{1,80}$')
     or jsonb_typeof(p_webhook) is distinct from 'object'
     or v_state is null or v_state not in ('ok','interrupted','disabled','not_found','unavailable','skipped')
     or (p_webhook ? 'webhooks' and jsonb_typeof(p_webhook->'webhooks') is distinct from 'number')
     or exists (select 1 from jsonb_object_keys(p_webhook) k where k not in ('state','webhooks')) then
    raise exception 'asaas_reconciliation_invalid_input' using errcode='22023';
  end if;
  select * into r from private.eva_finance_asaas_reconciliation_runs where id=p_run_id for update;
  if r.id is null or r.status is distinct from 'RUNNING' then
    raise exception 'asaas_reconciliation_run_not_running' using errcode='22023';
  end if;
  update private.eva_finance_asaas_reconciliation_runs set
    status=case when p_error_code is null then 'DONE' else 'FAILED' end,
    finished_at=pg_catalog.now(), error_code=p_error_code, truncated=p_truncated, webhook=p_webhook
  where id=r.id returning * into r;

  v_today_report := private.eva_finance_asaas_reconciliation_daily_build(r.empresa_id,r.account_ref,v_today,false);
  -- Depois da virada do dia, o relatório de ontem fica final.
  v_yesterday_report := private.eva_finance_asaas_reconciliation_daily_build(r.empresa_id,r.account_ref,v_today-1,true);

  if p_alerts then
    v_daily := (v_today_report->>'id')::uuid;
    if v_state in ('interrupted','disabled','not_found') then
      v_alerts := v_alerts + private.eva_finance_asaas_reconciliation_alert(r.empresa_id,v_daily,
        'asaas_webhook_'||v_state,'BLOCKING',jsonb_build_object('runId',r.id,'webhook',p_webhook,
        'action',case v_state
          when 'interrupted' then 'Fila de webhooks pausada no Asaas. Reativar em Integrações > Webhooks; a conciliação cobre os pagamentos recebidos enquanto isso.'
          when 'disabled' then 'Webhook da EVA desativado no Asaas. Reativar em Integrações > Webhooks.'
          else 'Webhook da EVA não encontrado na conta Asaas. Conferir a URL do asaas-webhook.' end));
    end if;
    if r.injected > 0 or r.missing > 0 then
      v_alerts := v_alerts + private.eva_finance_asaas_reconciliation_alert(r.empresa_id,v_daily,
        'asaas_payments_missing_from_webhook','ERROR',jsonb_build_object('runId',r.id,'mode',r.mode,
        'injected',r.injected,'missing',r.missing,
        'action',case when r.mode='repair'
          then 'Pagamentos recebidos no Asaas sem evento do webhook foram postos na inbox pela conciliação. Conferir o webhook.'
          else 'Pagamentos recebidos no Asaas sem evento do webhook (modo observe: nada foi baixado). Conferir o webhook.' end));
    end if;
    if p_error_code is not null or p_truncated then
      v_alerts := v_alerts + private.eva_finance_asaas_reconciliation_alert(r.empresa_id,v_daily,
        'asaas_reconciliation_incomplete','WARNING',jsonb_build_object('runId',r.id,
        'errorCode',p_error_code,'truncated',p_truncated));
    end if;
    if (v_yesterday_report->>'finalizedNow')::boolean
       and coalesce((v_yesterday_report#>>'{summary,divergences}')::integer,0) > 0 then
      v_alerts := v_alerts + private.eva_finance_asaas_reconciliation_alert(r.empresa_id,
        (v_yesterday_report->>'id')::uuid,'asaas_daily_reconciliation_divergence','ERROR',
        jsonb_build_object('summary',v_yesterday_report->'summary'));
    end if;
  end if;

  return jsonb_build_object('status',r.status,'alertsOpened',v_alerts,
    'today',v_today_report->'summary','yesterday',v_yesterday_report->'summary',
    'externalEffects',false);
end; $$;
revoke all on function public.eva_finance_asaas_reconciliation_finish(uuid,text,boolean,jsonb,boolean) from public, anon, authenticated;
grant execute on function public.eva_finance_asaas_reconciliation_finish(uuid,text,boolean,jsonb,boolean) to service_role;

-- Leitura do relatório diário (operação/financeiro via service role).
create function public.eva_finance_asaas_reconciliation_report(p_empresa_id uuid, p_date date)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  if p_empresa_id is null or p_date is null then
    raise exception 'asaas_reconciliation_invalid_input' using errcode='22023';
  end if;
  return jsonb_build_object(
    'reports', coalesce((select jsonb_agg(jsonb_build_object('accountRef',d.account_ref,'final',d.final,
        'generatedAt',d.generated_at,'summary',d.summary,'divergences',d.divergences) order by d.account_ref)
      from private.eva_finance_asaas_reconciliation_daily d
     where d.empresa_id=p_empresa_id and d.report_date=p_date),'[]'::jsonb),
    'lastRun', (select jsonb_build_object('id',x.id,'mode',x.mode,'status',x.status,'startedAt',x.started_at,
        'finishedAt',x.finished_at,'fetched',x.fetched,'present',x.present,'injected',x.injected,
        'missing',x.missing,'pendingGrace',x.pending_grace,'invalid',x.invalid,'truncated',x.truncated,
        'webhook',x.webhook,'errorCode',x.error_code)
      from private.eva_finance_asaas_reconciliation_runs x
     where x.empresa_id=p_empresa_id order by x.started_at desc limit 1),
    'externalEffects', false);
end; $$;
revoke all on function public.eva_finance_asaas_reconciliation_report(uuid,date) from public, anon, authenticated;
grant execute on function public.eva_finance_asaas_reconciliation_report(uuid,date) to service_role;

notify pgrst, 'reload schema';
commit;
