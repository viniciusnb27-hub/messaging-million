-- Asaas: PAYMENT_OVERDUE e PAYMENT_DELETED na parcela + fila pausada no painel
-- de saúde (FIN-11/FIN-12, 23/10/2026).
--
-- 1. O webhook já guarda OVERDUE e DELETED na inbox (categoria OBSERVE) e o
--    worker os deixa HELD sem lançamento. Assinaturas mensais já mudam o
--    período (20261007193327). Faltava a parcela da cobrança avulsa:
--    public.eva_finance_asaas_installment_events_apply(empresa, limite), só
--    service_role, chamada pelo asaas-payment-inbox-worker atrás de
--    EVA_ASAAS_INSTALLMENT_EVENTS_MODE (padrão off):
--      * OVERDUE: parcela 'pending' sem pagamento confirmado vira 'overdue'.
--        Nunca mexe em paid, partial, refunded ou cancelled; um RECEIVED
--        posterior continua dando baixa (o worker aceita 'overdue').
--      * DELETED: a parcela não muda (cancelar dívida é decisão do
--        financeiro). Abre um alerta em eva_data_quality_issues para revisão.
--    Cada evento é aplicado uma vez (private.eva_finance_asaas_installment_events,
--    chave = linha da inbox) e deixa rastro no eva_event_ledger.
-- 2. private.eva_system_health_signals ganha três itens críticos, lidos pelo
--    painel C-Level e pelo alerta (eva.system_health_alerts):
--      * asaas_webhook:paused — a última conciliação (2 h) viu a fila
--        interrompida, desativada ou sem o webhook da EVA;
--      * asaas_webhook:auth — 3+ respostas 401 na última hora;
--      * asaas_webhook:rejected — evento recusado de vez pelo banco em 24 h
--        (o webhook responde 200 para não pausar a fila; precisa de conferência).
--    A função atual vira private.eva_system_health_signals_base e a nova a
--    embrulha, sem copiar o corpo.
--
-- SECURITY DEFINER: a RPC escreve em private.* e public.eva_finance_installments,
-- que nenhum papel de API alcança; EXECUTE só para service_role.
-- Migration só aditiva; sem segredo, provedor ou Edge Function.
begin;

create table private.eva_finance_asaas_installment_events (
  inbox_id uuid primary key references private.eva_finance_asaas_event_inbox(id) on delete restrict,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  event_type text not null check (event_type in ('PAYMENT_OVERDUE','PAYMENT_DELETED')),
  installment_id uuid references public.eva_finance_installments(id) on delete set null,
  outcome text not null check (outcome in ('marked_overdue','already_overdue','not_pending',
    'charge_deleted_review','installment_not_found','installment_ambiguous')),
  applied_at timestamptz not null default now()
);
create index eva_finance_asaas_installment_events_empresa_idx
  on private.eva_finance_asaas_installment_events(empresa_id,applied_at desc);
create index eva_finance_asaas_installment_events_installment_idx
  on private.eva_finance_asaas_installment_events(installment_id);
alter table private.eva_finance_asaas_installment_events enable row level security;
revoke all on private.eva_finance_asaas_installment_events from public,anon,authenticated,service_role;
create policy eva_finance_asaas_installment_events_finance_read
  on private.eva_finance_asaas_installment_events for select to authenticated
  using ((select private.eva_finance_can_access(empresa_id,false)));
create policy eva_finance_asaas_installment_events_service_write
  on private.eva_finance_asaas_installment_events for all to service_role
  using (true) with check (true);

-- Busca da parcela pelo id da cobrança no Asaas.
create index if not exists eva_finance_installments_external_charge_idx
  on public.eva_finance_installments(empresa_id,external_charge_id)
  where external_charge_id is not null;

create function public.eva_finance_asaas_installment_events_apply(p_empresa_id uuid,p_limit integer default 50)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  i private.eva_finance_asaas_event_inbox;
  n public.eva_finance_installments;
  v_matches integer;
  v_outcome text;
  v_event text;
  v_checked integer:=0;
  v_outcomes jsonb:='{}'::jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  if p_empresa_id is null or p_limit is null or p_limit not between 1 and 200 then
    raise exception 'asaas_installment_events_invalid_input' using errcode='22023';
  end if;
  -- Só depois do worker: PENDING/PROCESSING ainda podem virar período de assinatura.
  for i in
    select ib.* from private.eva_finance_asaas_event_inbox ib
    where ib.empresa_id=p_empresa_id
      and ib.status in ('HELD','PROCESSED')
      and ib.normalized_event->>'eventType' in ('PAYMENT_OVERDUE','PAYMENT_DELETED')
      and not exists (select 1 from private.eva_finance_asaas_installment_events e where e.inbox_id=ib.id)
    order by ib.received_at,ib.id
    limit p_limit
    for update of ib skip locked
  loop
    v_checked:=v_checked+1;
    v_event:=i.normalized_event->>'eventType';
    n:=null;
    select count(*) into v_matches from public.eva_finance_installments x
    where x.empresa_id=i.empresa_id and x.external_charge_id=i.normalized_event->>'paymentId';
    if v_matches=1 then
      select * into n from public.eva_finance_installments x
      where x.empresa_id=i.empresa_id and x.external_charge_id=i.normalized_event->>'paymentId'
      for update;
    end if;

    if v_matches=0 then
      v_outcome:='installment_not_found';
    elsif v_matches>1 then
      v_outcome:='installment_ambiguous';
      insert into public.eva_data_quality_issues(empresa_id,entity_type,entity_id,issue_code,severity,evidence)
      values (i.empresa_id,'finance.asaas_event_inbox',i.id,'asaas_charge_ambiguous_installment','ERROR',
        jsonb_build_object('eventId',i.event_id,'eventType',v_event,'paymentId',i.normalized_event->>'paymentId',
          'installments',v_matches,'externalEffects',false,
          'action','Mais de uma parcela com a mesma cobrança do Asaas. Conferir no financeiro.'))
      on conflict (empresa_id,entity_type,entity_id,issue_code,status) do nothing;
    elsif v_event='PAYMENT_OVERDUE' then
      if n.status='overdue' then
        v_outcome:='already_overdue';
      elsif n.status<>'pending' or exists (select 1 from public.eva_finance_payments p
          where p.installment_id=n.id and p.status='confirmed') then
        -- Pago, parcial, estornado ou cancelado: um OVERDUE atrasado não volta atrás.
        v_outcome:='not_pending';
      else
        update public.eva_finance_installments set status='overdue',updated_at=pg_catalog.now()
        where id=n.id and status='pending';
        insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,reason_code,payload)
        values (i.empresa_id,'finance.installment',n.id,'finance.installment.overdue','SYSTEM_RECONCILIATION',
          jsonb_build_object('source','asaas_webhook','inboxId',i.id,'eventId',i.event_id,
            'paymentId',i.normalized_event->>'paymentId','dueDate',n.due_date,'externalEffects',false));
        v_outcome:='marked_overdue';
      end if;
    else
      -- PAYMENT_DELETED: a cobrança sumiu no Asaas; a parcela fica como está.
      insert into public.eva_data_quality_issues(empresa_id,entity_type,entity_id,issue_code,severity,evidence)
      values (i.empresa_id,'finance.installment',n.id,'asaas_charge_deleted',
        case when n.status in ('paid','partial') then 'ERROR' else 'WARNING' end,
        jsonb_build_object('inboxId',i.id,'eventId',i.event_id,'paymentId',i.normalized_event->>'paymentId',
          'installmentStatus',n.status,'externalEffects',false,
          'action',case when n.status in ('paid','partial')
            then 'Cobrança apagada no Asaas depois de pagamento. Conferir estorno e o financeiro.'
            else 'Cobrança apagada no Asaas; a parcela segue em aberto sem PIX. Gerar nova cobrança ou cancelar a parcela.' end))
      on conflict (empresa_id,entity_type,entity_id,issue_code,status) do nothing;
      insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,reason_code,payload)
      values (i.empresa_id,'finance.installment',n.id,'finance.installment.asaas_charge_deleted','SYSTEM_RECONCILIATION',
        jsonb_build_object('source','asaas_webhook','inboxId',i.id,'eventId',i.event_id,
          'paymentId',i.normalized_event->>'paymentId','installmentStatus',n.status,'externalEffects',false));
      v_outcome:='charge_deleted_review';
    end if;

    insert into private.eva_finance_asaas_installment_events(inbox_id,empresa_id,event_type,installment_id,outcome)
    values (i.id,i.empresa_id,v_event,n.id,v_outcome);
    v_outcomes:=v_outcomes||jsonb_build_object(v_outcome,coalesce((v_outcomes->>v_outcome)::integer,0)+1);
  end loop;
  return jsonb_build_object('checked',v_checked,'outcomes',v_outcomes,'externalEffects',false);
end; $$;
revoke all on function public.eva_finance_asaas_installment_events_apply(uuid,integer) from public,anon,authenticated;
grant execute on function public.eva_finance_asaas_installment_events_apply(uuid,integer) to service_role;
comment on function public.eva_finance_asaas_installment_events_apply(uuid,integer) is
  'Applies stored PAYMENT_OVERDUE (pending installment -> overdue) and PAYMENT_DELETED (review alert, installment unchanged) once per inbox row. service_role only; no provider call.';

-- Saúde: fila pausada, 401 em série e evento recusado.
alter function private.eva_system_health_signals() rename to eva_system_health_signals_base;
revoke all on function private.eva_system_health_signals_base() from public,anon,authenticated,service_role;

create function private.eva_system_health_signals()
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_now timestamptz := now();
  v_signals jsonb := private.eva_system_health_signals_base();
  v_extra jsonb := '[]'::jsonb;
  v_queue_state text;
  v_queue_checked_at timestamptz;
  v_auth_hour bigint;
  v_rejected_24h bigint;
begin
  select r.webhook->>'state', r.finished_at
  into v_queue_state, v_queue_checked_at
  from private.eva_finance_asaas_reconciliation_runs r
  where r.finished_at >= v_now - interval '2 hours'
    and r.webhook is not null
    and r.webhook->>'state' not in ('unavailable','skipped')
  order by r.finished_at desc
  limit 1;

  select
    coalesce(sum(e.occurrences) filter (where e.http_status = 401
      and e.last_seen_at >= v_now - interval '1 hour'
      and e.bucket_hour >= date_trunc('hour', v_now - interval '1 hour')), 0),
    coalesce(sum(e.occurrences) filter (where e.event = 'asaas_webhook_event_rejected'), 0)
  into v_auth_hour, v_rejected_24h
  from private.eva_edge_failure_events e
  where e.function_name = 'asaas-webhook'
    and e.bucket_hour >= date_trunc('hour', v_now - interval '24 hours');

  if v_queue_state in ('interrupted','disabled','not_found') then
    v_extra := v_extra || jsonb_build_object('key', 'asaas_webhook:paused',
      'label', case v_queue_state
        when 'interrupted' then 'Fila de webhooks do Asaas pausada: pagamentos sem baixa'
        when 'disabled' then 'Webhook da EVA desativado no Asaas'
        else 'Webhook da EVA não encontrado na conta Asaas' end,
      'detail', jsonb_build_object('state', v_queue_state, 'checkedAt', v_queue_checked_at));
  end if;
  if v_auth_hour >= 3 then
    v_extra := v_extra || jsonb_build_object('key', 'asaas_webhook:auth',
      'label', 'Webhook do Asaas recusado por token (401) na última hora',
      'detail', jsonb_build_object('unauthorizedLastHour', v_auth_hour));
  end if;
  if v_rejected_24h > 0 then
    v_extra := v_extra || jsonb_build_object('key', 'asaas_webhook:rejected',
      'label', 'Evento do Asaas recusado pelo banco nas últimas 24 h (conferir no Asaas)',
      'detail', jsonb_build_object('rejected24h', v_rejected_24h));
  end if;

  return v_signals
    || jsonb_build_object('critical', coalesce(v_signals->'critical','[]'::jsonb) || v_extra)
    || jsonb_build_object('asaasWebhookQueue', jsonb_build_object(
      'state', coalesce(v_queue_state, 'unknown'),
      'checkedAt', v_queue_checked_at,
      'unauthorizedLastHour', v_auth_hour,
      'rejected24h', v_rejected_24h));
end;
$$;
revoke all on function private.eva_system_health_signals() from public,anon,authenticated,service_role;

commit;
