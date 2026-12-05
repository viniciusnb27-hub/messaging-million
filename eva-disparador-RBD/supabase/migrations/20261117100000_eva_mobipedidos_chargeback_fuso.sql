-- Pente fino 09/11, lote financeiro. Forward-fix do MobiPedidos: os corpos abaixo substituem os de
-- 20261110240000 (apply_event) e 20261110180100 (finance_post), com a mesma assinatura e o mesmo GRANT.
--
-- 1. Chargeback não é desfecho. O Asaas manda PAYMENT_CHARGEBACK_REQUESTED, PAYMENT_CHARGEBACK_DISPUTE e
--    PAYMENT_AWAITING_CHARGEBACK_REVERSAL (disputa ganha) enquanto a disputa corre; disputa perdida não tem
--    evento próprio: chega PAYMENT_REFUNDED (decisão do dono, 20261107110000). Antes, '%CHARGEBACK%' fechava
--    o período em CHARGEBACK e a rodada estornava pagamento, recebível e comissão já no pedido, sem volta se a
--    disputa fosse ganha. Agora os três ficam só na trilha (period-chargeback) e o período mantém o status.
--    O estorno sai pelo PAYMENT_REFUNDED, como já saía. Pedido e disputa devolvem um código próprio
--    (product_subscription_chargeback_open): o worker grava esse hold_reason e abre a pendência de cobrança,
--    então a disputa fica visível no backoffice e no relatório de divergências. Enquanto a disputa está
--    aberta, o lançamento financeiro do período espera (finance_post devolve 'chargeback_open'): nada novo
--    é liberado. Disputa ganha (AWAITING_CHARGEBACK_REVERSAL) fecha a disputa. Evento de disputa em período
--    já final (REFUNDED, CANCELLED) devolve product_subscription_period_terminal.
-- 2. paid_at do pagamento usa o dia de São Paulo: paymentDate 2026-11-01 vira 01/11 00:00 em SP, não
--    31/10 21:00 (o cast direto para timestamptz usava o fuso da sessão). Mesma regra de 20261019230100.
--
-- Nenhuma flag nova, nenhuma ligada aqui. Tudo segue atrás de 'eva_mobipedidos_commercial', 'eva_paid_checkout'
-- e 'eva_mobipedidos_finance_posting'.
-- Rollback: forward-fix (reaplicar os corpos anteriores).
begin;

-- Disputa aberta = o último evento de chargeback do pagamento (pela chegada na inbox) é pedido ou disputa.
-- SECURITY DEFINER (justificativa): lê a inbox privada do Asaas; sem GRANT, só as funções privadas chamam.
create or replace function private.eva_product_subscription_chargeback_open(p_account_ref text, p_payment_id text)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce((
    select x.normalized_event ->> 'eventType' in ('PAYMENT_CHARGEBACK_REQUESTED', 'PAYMENT_CHARGEBACK_DISPUTE')
    from private.eva_finance_asaas_event_inbox x
    where x.account_ref = p_account_ref and x.normalized_event ->> 'paymentId' = p_payment_id
      and x.normalized_event ->> 'eventType' in
        ('PAYMENT_CHARGEBACK_REQUESTED', 'PAYMENT_CHARGEBACK_DISPUTE', 'PAYMENT_AWAITING_CHARGEBACK_REVERSAL')
    order by x.received_at desc, x.id desc
    limit 1), false);
$$;
revoke all on function private.eva_product_subscription_chargeback_open(text, text)
  from public, anon, authenticated, service_role;

-- Mesmo corpo de 20261110240000, com o chargeback fora dos desfechos.
-- SECURITY DEFINER (justificativa): lê a inbox privada do Asaas e grava o período; sem GRANT.
create or replace function private.eva_product_subscription_apply_event(p_inbox_id uuid, p_subscription_id uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare i private.eva_finance_asaas_event_inbox; s private.eva_product_subscriptions;
  p private.eva_product_subscription_periods; e jsonb; v_status text; v_due date; v_url text;
  v_gross text; v_new_amount boolean; v_amount_ok boolean;
begin
  select * into strict i from private.eva_finance_asaas_event_inbox where id = p_inbox_id for update;
  select * into strict s from private.eva_product_subscriptions where id = p_subscription_id for update;
  e := i.normalized_event;
  v_gross := e ->> 'grossAmountCents';
  -- O valor novo só vale depois de o provedor receber a troca.
  v_new_amount := s.plan_change_status in ('PROVIDER_UPDATED', 'PROVIDER_UNKNOWN')
    and v_gross is not distinct from s.pending_amount_cents::text;
  select * into p from private.eva_product_subscription_periods
  where account_ref = s.account_ref and provider_payment_id = e ->> 'paymentId' for update;
  -- Período fechado responde pelo valor dele: o estorno vem no valor pago, mesmo depois da troca de plano.
  -- Período em aberto ainda pode ser pago no valor antigo ou no novo enquanto a troca não fecha.
  v_amount_ok := case
    when p.id is not null and p.subscription_id = s.id then v_gross is not distinct from p.amount_cents::text
      or (p.status in ('PENDING', 'OVERDUE') and (v_gross is not distinct from s.amount_cents::text or v_new_amount))
    else v_gross is not distinct from s.amount_cents::text or v_new_amount end;
  if coalesce(s.route_receiver_empresa_id, s.empresa_id) is distinct from i.empresa_id or s.account_ref is distinct from i.account_ref
    or (e ? 'subscriptionId' and e ->> 'subscriptionId' is distinct from s.provider_subscription_id)
    or (not (e ? 'subscriptionId') and e ->> 'paymentId' is distinct from s.first_payment_id)
    or (e ? 'customerId' and e ->> 'customerId' is distinct from s.provider_customer_id)
    or (e ->> 'externalReference' is not null and e ->> 'externalReference' is distinct from s.external_reference)
    or not v_amount_ok
    or coalesce(e ->> 'paymentId', '') !~ '^[^[:space:][:cntrl:]]{1,255}$' then
    return 'product_subscription_mismatch';
  end if;
  v_due := case when coalesce(e ->> 'dueDate', '') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then (e ->> 'dueDate')::date end;
  v_url := case when coalesce(e ->> 'paymentUrl', '') ~ '^https://(www\.|sandbox\.)?asaas\.com/[^[:space:][:cntrl:]#]*$' then e ->> 'paymentUrl' end;
  if p.id is null then
    if v_due is null then return 'product_subscription_due_date_missing'; end if;
    if exists (select 1 from private.eva_product_subscription_periods where subscription_id = s.id and due_date = v_due) then
      return 'product_subscription_period_conflict'; end if;
    insert into private.eva_product_subscription_periods(subscription_id, account_ref, provider_payment_id, due_date, amount_cents, payment_url)
    values (s.id, s.account_ref, e ->> 'paymentId', v_due, v_gross::bigint, v_url) returning * into p;
  elsif p.subscription_id is distinct from s.id or (v_due is not null and v_due is distinct from p.due_date) then
    return 'product_subscription_period_conflict';
  end if;
  -- O cliente nasce sem aviso do Asaas: a renovação só se paga pelo link deste período.
  if v_url is not null and p.payment_url is distinct from v_url then
    update private.eva_product_subscription_periods set payment_url = v_url, updated_at = now() where id = p.id;
  end if;
  -- Pedido, disputa e disputa ganha não fecham o período nem estornam nada: ficam só na trilha.
  -- Disputa perdida chega como PAYMENT_REFUNDED e segue o estorno abaixo.
  if e ->> 'eventType' in ('PAYMENT_CHARGEBACK_REQUESTED', 'PAYMENT_CHARGEBACK_DISPUTE', 'PAYMENT_AWAITING_CHARGEBACK_REVERSAL') then
    -- Período já final não reabre por disputa (ex.: disputa ganha depois do estorno).
    if p.status in ('CANCELLED', 'REFUNDED', 'CHARGEBACK') then return 'product_subscription_period_terminal'; end if;
    perform private.eva_product_subscription_record(s.id, 'period-chargeback',
      jsonb_build_object('periodId', p.id, 'inboxId', i.id, 'dueDate', p.due_date, 'eventType', e ->> 'eventType'), null);
    return case when e ->> 'eventType' = 'PAYMENT_AWAITING_CHARGEBACK_REVERSAL' then 'product_subscription_observed'
      else 'product_subscription_chargeback_open' end;
  end if;
  v_status := case
    when e ->> 'eventType' in ('PAYMENT_REFUNDED', 'PAYMENT_RECEIVED_IN_CASH_UNDONE') then 'REFUNDED'
    when e ->> 'eventType' in ('PAYMENT_DELETED', 'PAYMENT_CANCELLED') then 'CANCELLED'
    when e ->> 'category' = 'RECEIVED' and e ->> 'eventType' = 'PAYMENT_RECEIVED' then 'RECEIVED'
    when e ->> 'paymentStatus' = 'OVERDUE' then 'OVERDUE'
    else null end;
  if v_status is null then return 'product_subscription_observed'; end if;
  -- Estados finais não voltam; atraso atrasado não desfaz pagamento recebido.
  if p.status in ('CANCELLED', 'REFUNDED', 'CHARGEBACK') then
    return case when v_status = p.status then 'product_subscription_duplicate' else 'product_subscription_period_terminal' end;
  end if;
  if v_status = 'OVERDUE' and p.status = 'RECEIVED' then return 'product_subscription_observed'; end if;
  if v_status = p.status then return 'product_subscription_duplicate'; end if;
  if v_status in ('CANCELLED') and p.status = 'RECEIVED' then return 'product_subscription_period_terminal'; end if;
  update private.eva_product_subscription_periods set status = v_status, last_inbox_id = i.id,
    amount_cents = case when v_status = 'RECEIVED' then v_gross::bigint else amount_cents end, updated_at = now()
  where id = p.id;
  perform private.eva_product_subscription_record(s.id, 'period-' || lower(v_status),
    jsonb_build_object('periodId', p.id, 'inboxId', i.id, 'dueDate', p.due_date), null);
  -- O valor novo foi pago: o plano novo vale agora. O sync do worker aplica na loja.
  if v_status = 'RECEIVED' and v_new_amount then
    update private.eva_product_subscriptions set plan_id = pending_plan_id, plan_code = pending_plan_code,
      amount_cents = pending_amount_cents, pending_plan_id = null, pending_plan_code = null,
      pending_amount_cents = null, plan_change_status = 'NONE', version = version + 1, updated_at = now()
    where id = s.id;
    perform private.eva_product_subscription_record(s.id, 'plan-changed',
      jsonb_build_object('from', s.plan_code, 'to', s.pending_plan_code, 'periodId', p.id), null);
  end if;
  return 'product_subscription_recorded';
end; $$;
revoke all on function private.eva_product_subscription_apply_event(uuid, uuid) from public, anon, authenticated, service_role;

-- Mesmo corpo de 20261110180100, com o dia do pagamento no fuso de São Paulo.
-- Devolve 'posted' ou o motivo de não lançar. Motivo não é erro: o período espera a causa ser resolvida.
-- SECURITY DEFINER (justificativa): grava parcela, pagamento e recebível em nome do sistema; sem GRANT.
create or replace function private.eva_product_subscription_finance_post(p_period_id uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare p private.eva_product_subscription_periods; s private.eva_product_subscriptions;
  i private.eva_finance_asaas_event_inbox; e jsonb; v_contract uuid; v_installment uuid; v_payment uuid;
  v_tax bigint; v_gross bigint; v_fee bigint; v_paid_at timestamptz; v_number integer;
begin
  select * into strict p from private.eva_product_subscription_periods where id = p_period_id for update;
  if p.finance_payment_id is not null or p.status <> 'RECEIVED' then return 'not_due'; end if;
  select * into strict s from private.eva_product_subscriptions where id = p.subscription_id for update;
  if coalesce(s.route_receiver_empresa_id, s.empresa_id) is distinct from s.empresa_id then return 'receiver_differs'; end if;
  -- Disputa aberta: o período espera, nada novo é liberado (recebível, comissão, repasse).
  if private.eva_product_subscription_chargeback_open(s.account_ref, p.provider_payment_id) then return 'chargeback_open'; end if;
  select * into i from private.eva_finance_asaas_event_inbox where id = p.last_inbox_id;
  e := i.normalized_event;
  if i.id is null or e ->> 'grossAmountCents' is distinct from p.amount_cents::text then return 'event_mismatch'; end if;
  if exists (select 1 from public.eva_finance_payments x where x.empresa_id = s.empresa_id and x.provider = 'asaas'
    and x.provider_payment_id = p.provider_payment_id) then return 'payment_identity_conflict'; end if;
  v_gross := p.amount_cents;
  select round(v_gross * f.tax_rate_bps / 10000.0)::bigint into v_tax from public.eva_finance_settings f where f.empresa_id = s.empresa_id;
  if v_tax is null or coalesce(e ->> 'netAmountCents', '') !~ '^[0-9]{1,15}$' then return 'tax_policy_or_provider_net_missing'; end if;
  v_fee := v_gross - (e ->> 'netAmountCents')::bigint;
  if v_fee < 0 or v_tax + v_fee > v_gross then return 'tax_and_provider_fee_exceed_gross'; end if;
  -- O Asaas manda só o dia: meia-noite de São Paulo, não do fuso da sessão.
  v_paid_at := case when coalesce(e ->> 'paymentDate', '') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}'
    then (e ->> 'paymentDate')::date::timestamp at time zone 'America/Sao_Paulo' else now() end;

  v_contract := private.eva_product_subscription_finance_contract(s.id);
  select coalesce(max(x.installment_number), 0) + 1 into v_number from public.eva_finance_installments x where x.contract_id = v_contract;
  insert into public.eva_finance_installments(empresa_id, contract_id, installment_number, due_date, amount_cents, legacy_source, legacy_id)
  values (s.empresa_id, v_contract, v_number, p.due_date, v_gross, 'eva_product_subscription_period', p.id::text)
  returning id into v_installment;
  insert into public.eva_finance_payments(empresa_id, installment_id, provider, provider_payment_id, status, amount_cents, paid_at, raw_event_id)
  values (s.empresa_id, v_installment, 'asaas', p.provider_payment_id, 'confirmed', v_gross, v_paid_at, i.event_id)
  returning id into v_payment;
  insert into public.eva_finance_receivables(empresa_id, payment_id, source_contract_id, gross_amount_cents, tax_amount_cents,
    provider_fee_amount_cents, net_amount_cents, status, available_at)
  values (s.empresa_id, v_payment, v_contract, v_gross, v_tax, v_fee, v_gross - v_tax - v_fee, 'available', v_paid_at);
  update public.eva_finance_installments set status = 'paid', updated_at = now() where id = v_installment;
  update private.eva_product_subscription_periods set installment_id = v_installment, finance_payment_id = v_payment,
    finance_error_code = null, updated_at = now() where id = p.id;
  update private.eva_finance_asaas_event_inbox set status = 'PROCESSED', hold_reason = null where id = i.id;
  perform private.eva_product_subscription_record(s.id, 'finance-posted',
    jsonb_build_object('periodId', p.id, 'paymentId', v_payment, 'contractId', v_contract), null);
  return 'posted';
end; $$;
revoke all on function private.eva_product_subscription_finance_post(uuid) from public, anon, authenticated, service_role;

commit;
