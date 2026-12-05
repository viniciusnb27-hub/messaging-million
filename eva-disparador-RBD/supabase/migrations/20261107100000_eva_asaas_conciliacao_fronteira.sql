-- Fronteira da conciliação Asaas (auditoria financeira de 04/11): a cobrança SaaS do GestorFlow
-- usa a mesma conta Asaas da EVA, separada só pela referência gf-saas:<invoiceId>.
--
-- Tudo nasce desligado. Com as flags desligadas e sem EVA_ASAAS_RECONCILIATION_CASH, as duas
-- funções reescritas fazem o que faziam; só o resumo do relatório ganha chaves novas zeradas.
--
--   1. eva.asaas_conciliacao_separa_saas: a conciliação da EVA pula as referências gf-saas:. Elas
--      não entram na caixa do financeiro, em provider_payments nem no relatório como
--      NOT_EVA_CHARGE. Ligar ANTES de eva.gestor_saas_billing: sem ela, em modo repair, cada fatura
--      SaaS paga cai na caixa da EVA.
--   2. eva.gestor_saas_conciliacao: fatura SaaS OPEN/OVERDUE cujo webhook se perdeu. A nova
--      gestor.saas_invoices_to_reconcile entrega as faturas para o asaas-payment-inbox-worker ler a
--      cobrança no Asaas (GET) e chamar a mesma gestor.saas_apply_payment_event do webhook, que
--      confere conta, id da cobrança e valor. Só dá baixa em cobrança paga: vencida, apagada,
--      estornada e chargeback não mudam a fatura.
--   3. eva.asaas_relatorio_divergencias (só relatório, nenhuma baixa):
--        * pagamento HELD sem correlação com referência eva_sale: é checkout da EVA que ficou
--          UNKNOWN ou perdeu o finish: vira divergência EVA_CHECKOUT_UNCORRELATED, não NOT_EVA_CHARGE;
--        * chargeback e estorno parcial retidos na caixa entram como divergência no dia em que
--          chegaram (CHARGEBACK, PARTIAL_REFUND). A baixa deles continua sem regra: decisão do dono.
--   4. Recebimento em dinheiro: o Asaas manda PAYMENT_RECEIVED com status RECEIVED_IN_CASH, que o
--      normalizador do webhook recusa (200 sem gravar). Com EVA_ASAAS_RECONCILIATION_CASH=true no
--      worker, a conciliação também lê esse status e guarda em provider_payments: sai no relatório
--      como CASH_NOT_POSTED e a guarda de inadimplência (20261031210000) passa a enxergar o
--      pagamento. Nunca entra na caixa nem baixa parcela: a baixa em dinheiro é decisão do dono.
--
-- As duas funções do financeiro vêm com o corpo inteiro de 20261024270100 (nenhuma migration
-- posterior as alterou), sem live patch. Migration só aditiva: flags, uma coluna, uma função nova
-- e create or replace com a mesma assinatura e os mesmos GRANTs.
--
-- dono: a Diretoria liga eva.asaas_conciliacao_separa_saas por empresa antes da primeira cobrança SaaS.
-- dono: a Diretoria liga eva.asaas_relatorio_divergencias por empresa depois de conferir o relatório diário.
-- dono: a Diretoria (Ederson) liga eva.gestor_saas_conciliacao junto com eva.gestor_saas_billing.
-- padrao-eva: nome-livre schema gestor segue o padrão do GestorFlow (gestor.saas_*)
-- SECURITY DEFINER (justificativa): as funções do financeiro leem e gravam o schema private, sem
-- grant para nenhum papel da API; a ingest fica só em service_role e a daily_build sem EXECUTE para
-- nenhum papel, como antes. gestor.saas_invoices_to_reconcile lê a conta de cobrança em private e
-- só o service_role executa, igual a gestor.saas_invoices_to_emit.
begin;

insert into private.eva_feature_flag_defaults(flag_key, enabled, config) values
  ('eva.asaas_conciliacao_separa_saas', false, '{}'::jsonb),
  ('eva.asaas_relatorio_divergencias', false, '{}'::jsonb),
  ('eva.gestor_saas_conciliacao', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

-- p_events: eventos já normalizados pelo mesmo normalizador do webhook, com
-- eventId determinístico "eva_reconcile_<paymentId>" (uma injeção por
-- pagamento, mesmo que duas execuções concorram). Recebimento em dinheiro chega
-- como "eva_reconcile_cash_<paymentId>", categoria OBSERVE, e só fica registrado.
create or replace function public.eva_finance_asaas_reconciliation_ingest(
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
  v_saas_skipped integer := 0; v_cash_seen integer := 0;
  v_split_saas boolean;
  v_cash boolean;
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
  v_split_saas := private.eva_chips_flag(r.empresa_id, 'eva.asaas_conciliacao_separa_saas');

  for e in select value from jsonb_array_elements(p_events) loop
    begin
      v_cash := jsonb_typeof(e) = 'object'
         and e->>'eventType' is not distinct from 'PAYMENT_RECEIVED_IN_CASH'
         and e->>'paymentStatus' is not distinct from 'RECEIVED_IN_CASH'
         and e->>'category' is not distinct from 'OBSERVE'
         and e->>'eventId' is not distinct from 'eva_reconcile_cash_'||(e->>'paymentId');
      if jsonb_typeof(e) is distinct from 'object'
         or (not v_cash and (
           e->>'eventType' is distinct from 'PAYMENT_RECEIVED'
           or e->>'paymentStatus' is distinct from 'RECEIVED'
           or e->>'category' is distinct from 'RECEIVED'
           or e->>'eventId' is distinct from 'eva_reconcile_'||(e->>'paymentId')))
         or coalesce(e->>'paymentId','') !~ '^[^[:space:][:cntrl:]]{1,241}$'
         or jsonb_typeof(e->'grossAmountCents') is distinct from 'number'
         or (e->>'grossAmountCents') !~ '^(0|[1-9][0-9]{0,15})$'
         or (e->'netAmountCents' <> 'null'::jsonb and (e->>'netAmountCents') !~ '^(0|[1-9][0-9]{0,15})$')
         or (e->'paymentDate' <> 'null'::jsonb and (e->>'paymentDate') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$') then
        v_invalid := v_invalid + 1;
        continue;
      end if;
      -- Fatura SaaS do GestorFlow na mesma conta: não é dinheiro do financeiro da EVA.
      if v_split_saas and coalesce(e->>'externalReference','') like 'gf-saas:%' then
        v_saas_skipped := v_saas_skipped + 1;
        continue;
      end if;
      v_payment_id := e->>'paymentId';
      -- Serializa com outra execução para o mesmo pagamento.
      perform pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended('asaas-reconcile:'||r.account_ref||':'||v_payment_id,0));
      insert into private.eva_finance_asaas_provider_payments(
        empresa_id,account_ref,provider_payment_id,provider_status,gross_amount_cents,net_amount_cents,
        payment_date,subscription_id,external_reference,last_run_id)
      values (r.empresa_id,r.account_ref,v_payment_id,e->>'paymentStatus',(e->>'grossAmountCents')::bigint,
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

      -- Dinheiro fica só registrado: nunca entra na caixa, em nenhum modo.
      if v_cash then
        v_cash_seen := v_cash_seen + 1;
        continue;
      end if;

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
    'pendingGrace',v_grace,'invalid',v_invalid,'saasSkipped',v_saas_skipped,'cashSeen',v_cash_seen,
    'paymentIds',to_jsonb(v_missing_ids),'externalEffects',false);
end; $$;
revoke all on function public.eva_finance_asaas_reconciliation_ingest(uuid,jsonb,integer) from public, anon, authenticated;
grant execute on function public.eva_finance_asaas_reconciliation_ingest(uuid,jsonb,integer) to service_role;

-- Relatório de um dia: cada pagamento RECEBIDO no Asaas (paymentDate) com o
-- seu estado na EVA, e cada baixa da EVA naquele dia que o Asaas não mostrou
-- como recebida. Só identificadores e valores; nenhum dado pessoal.
create or replace function private.eva_finance_asaas_reconciliation_daily_build(
  p_empresa_id uuid, p_account_ref text, p_date date, p_final boolean
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_was_final boolean;
  v_summary jsonb;
  v_divergences jsonb;
  v_row private.eva_finance_asaas_reconciliation_daily;
  v_split_saas boolean := private.eva_chips_flag(p_empresa_id, 'eva.asaas_conciliacao_separa_saas');
  v_report boolean := private.eva_chips_flag(p_empresa_id, 'eva.asaas_relatorio_divergencias');
begin
  select final into v_was_final from private.eva_finance_asaas_reconciliation_daily
   where empresa_id=p_empresa_id and account_ref=p_account_ref and report_date=p_date;
  with asaas as (
    select p.provider_payment_id, p.gross_amount_cents, p.provider_status, p.external_reference
      from private.eva_finance_asaas_provider_payments p
     where p.empresa_id=p_empresa_id and p.account_ref=p_account_ref
       and p.payment_date=p_date and p.provider_status in ('RECEIVED','RECEIVED_IN_CASH')
       and not (v_split_saas and coalesce(p.external_reference,'') like 'gf-saas:%')
  ), classified as (
    select a.provider_payment_id, a.gross_amount_cents, ib.status as inbox_status, ib.hold_reason,
      case
        when pay.id is not null or ib.status='PROCESSED' then 'POSTED'
        when a.provider_status='RECEIVED_IN_CASH' then 'CASH_NOT_POSTED'
        when ib.status is null then 'MISSING'
        when ib.status in ('PENDING_PROCESSING','PROCESSING') then
          case when ib.received_at < pg_catalog.now() - interval '1 hour' then 'PENDING_STALE' else 'PENDING' end
        when ib.hold_reason='canonical_correlation_missing_or_mismatched' and not exists (
          select 1 from private.eva_finance_asaas_payment_correlations c
           where c.empresa_id=p_empresa_id and c.account_ref=p_account_ref
             and c.provider_payment_id=a.provider_payment_id) then
          case when v_report and coalesce(a.external_reference,'') like 'eva\_sale:%'
            then 'EVA_CHECKOUT_UNCORRELATED' else 'NOT_EVA_CHARGE' end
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
            and p.provider_payment_id=pay.provider_payment_id
            and p.provider_status in ('RECEIVED','RECEIVED_IN_CASH'))
  ), review as (
    -- Chargeback e estorno parcial retidos: o valor é o da cobrança, não o devolvido.
    select i.normalized_event->>'paymentId' as provider_payment_id,
      (i.normalized_event->>'grossAmountCents')::bigint as amount_cents,
      case when i.normalized_event->>'eventType' like '%CHARGEBACK%'
        then 'CHARGEBACK' else 'PARTIAL_REFUND' end as category,
      i.hold_reason
    from private.eva_finance_asaas_event_inbox i
    where v_report and i.empresa_id=p_empresa_id and i.account_ref=p_account_ref and i.status='HELD'
      and (i.received_at at time zone 'America/Sao_Paulo')::date=p_date
      and (i.normalized_event->>'eventType' like '%CHARGEBACK%'
        or i.normalized_event->>'eventType'='PAYMENT_PARTIALLY_REFUNDED')
  ), items as (
    select provider_payment_id, gross_amount_cents as amount_cents, category, hold_reason from classified
    union all
    select provider_payment_id, amount_cents, 'EVA_ONLY', null from eva_only
    union all
    select provider_payment_id, amount_cents, category, hold_reason from review
  )
  select
    jsonb_build_object(
      'reportDate', pg_catalog.to_char(p_date,'YYYY-MM-DD'),
      'asaasReceived', jsonb_build_object(
        'count', count(*) filter (where category not in ('EVA_ONLY','CASH_NOT_POSTED','CHARGEBACK','PARTIAL_REFUND')),
        'amountCents', coalesce(sum(amount_cents) filter (
          where category not in ('EVA_ONLY','CASH_NOT_POSTED','CHARGEBACK','PARTIAL_REFUND')),0)),
      'posted', jsonb_build_object('count', count(*) filter (where category='POSTED'),
        'amountCents', coalesce(sum(amount_cents) filter (where category='POSTED'),0)),
      'missing', count(*) filter (where category='MISSING'),
      'pending', count(*) filter (where category='PENDING'),
      'pendingStale', count(*) filter (where category='PENDING_STALE'),
      'held', count(*) filter (where category='HELD'),
      'notEvaCharge', count(*) filter (where category='NOT_EVA_CHARGE'),
      'evaOnly', count(*) filter (where category='EVA_ONLY'),
      'evaCheckoutUncorrelated', count(*) filter (where category='EVA_CHECKOUT_UNCORRELATED'),
      'cashNotPosted', count(*) filter (where category='CASH_NOT_POSTED'),
      'chargeback', count(*) filter (where category='CHARGEBACK'),
      'partialRefund', count(*) filter (where category='PARTIAL_REFUND'),
      'divergences', count(*) filter (where category in ('MISSING','PENDING_STALE','HELD','EVA_ONLY',
        'EVA_CHECKOUT_UNCORRELATED','CASH_NOT_POSTED','CHARGEBACK','PARTIAL_REFUND'))),
    coalesce((
      select jsonb_agg(jsonb_build_object('paymentId',d.provider_payment_id,'category',d.category,
        'holdReason',d.hold_reason,'amountCents',d.amount_cents) order by d.category, d.provider_payment_id)
        from (select * from items where category in ('MISSING','PENDING_STALE','HELD','EVA_ONLY',
                'EVA_CHECKOUT_UNCORRELATED','CASH_NOT_POSTED','CHARGEBACK','PARTIAL_REFUND')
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

-- Conciliação SaaS: quando a fatura foi conferida no Asaas pela última vez. Reserva a fatura
-- para duas rodadas não lerem a mesma cobrança e uma cobrança parada não prender a fila.
alter table gestor.platform_tenant_invoices
  add column if not exists reconcile_checked_at timestamptz;

-- Faturas emitidas e ainda em aberto para o worker conferir no Asaas. Flag desligada: lista vazia.
create or replace function gestor.saas_invoices_to_reconcile(
  max_rows integer default 20,
  grace_minutes integer default 30,
  recheck_minutes integer default 60
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_result jsonb;
begin
  if not private.eva_flag_enabled_anywhere('eva.gestor_saas_conciliacao') then
    return '[]'::jsonb;
  end if;

  with picked as (
    select i.id
    from gestor.platform_tenant_invoices i
    where i.status in ('OPEN', 'OVERDUE')
      and i.emission_status = 'EMITTED'
      and i.external_billing_reference is not null
      and i.billing_account_id is not null
      and i.emitted_at < now() - make_interval(mins => greatest(coalesce(grace_minutes, 30), 0))
      and (i.reconcile_checked_at is null
           or i.reconcile_checked_at < now() - make_interval(mins => greatest(coalesce(recheck_minutes, 60), 1)))
    order by i.reconcile_checked_at nulls first, i.due_date, i.id
    limit least(greatest(coalesce(max_rows, 20), 1), 100)
    for update of i skip locked
  ), reserved as (
    update gestor.platform_tenant_invoices i
    set reconcile_checked_at = now()
    from picked
    where i.id = picked.id
    returning i.id, i.external_billing_reference, i.billing_account_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'invoiceId', r.id, 'paymentId', r.external_billing_reference,
    'billingAccountId', r.billing_account_id, 'accountRef', a.account_ref,
    'environment', a.environment
  ) order by r.id), '[]'::jsonb)
  into v_result
  from reserved r
  join private.eva_billing_accounts a on a.id = r.billing_account_id;

  return v_result;
end;
$$;
revoke all on function gestor.saas_invoices_to_reconcile(integer, integer, integer) from public, anon, authenticated;
grant execute on function gestor.saas_invoices_to_reconcile(integer, integer, integer) to service_role;

notify pgrst, 'reload schema';
commit;
