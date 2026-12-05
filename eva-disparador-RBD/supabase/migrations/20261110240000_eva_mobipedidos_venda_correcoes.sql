-- MobiPedidos, correções da revisão da venda (E2). Forward-fix: as migrations 20261110180000 a 180300
-- ficam como estão e os corpos abaixo substituem os delas.
--
-- 1. Venda FAILED não segue cobrando. Ao entrar em FAILED, a assinatura vai para cancel_status REQUESTED
--    (o worker repete o DELETE sob a permissão de checkout) e abre alerta para estorno humano. Nada é
--    estornado aqui. Assinatura de venda só entra no financeiro com a loja criada (PROVISIONED): sem isso o
--    recebido viraria receita e comissão na mesma rodada que antecede o provisionamento.
--    public.eva_mobipedidos_sale_reprocess: a Diretoria devolve a venda à fila com outro e-mail, só enquanto
--    o worker não pegou o cancelamento. Depois disso o caminho é estorno humano e venda nova.
-- 3. Carência conta do OVERDUE mais antigo em aberto e exige RECEIVED logo antes dele.
-- 5. Período que já existe compara com o valor dele: estorno no valor antigo depois da troca de plano passa.
--    Período em aberto ainda aceita o valor da assinatura; período novo segue só com o valor da assinatura.
-- 6. Contrato só leva source_lead_id com commission_enabled do produto. Sem ele, o lead fica no snapshot:
--    os gatilhos de eva_finance_contracts carimbam vendedor e regra a partir do lead, sem olhar o produto.
--    Os gatilhos são da MobiMedical e não mudam.
-- 7. Aceite com documento e e-mail de venda aberta não abre outra assinatura: sem cobrança no provedor,
--    aproveita a venda; com cobrança, só devolve a mesma se todos os dados baterem; senão recusa com o
--    código genérico, para não revelar a venda a quem só sabe o documento.
-- 8. Expiração pula venda com período RECEIVED.
-- 9. Recusa do provedor não queima o link: mesmo token reaceita com assinatura DRAFT ou FAILED sem id do provedor.
-- 11. Rodada de sync: assinatura sem loja e sem venda ACCEPTED ou PAID sai da fila; as tocadas vêm primeiro.
-- 12. A rodada do financeiro leva ao contrato o cancelamento e o valor novo da assinatura.
--
-- Nenhuma flag nova, nenhuma ligada aqui. Tudo segue atrás de 'eva_mobipedidos_commercial', 'eva_paid_checkout'
-- e 'eva_mobipedidos_finance_posting'.
-- SECURITY DEFINER (justificativa): as tabelas são privadas, sem GRANT para papel de API. As públicas de serviço
-- checam auth.role(); a de reprocessamento checa a trava da Gestão. search_path vazio.
-- Rollback: forward-fix (reaplicar os corpos anteriores e revogar o GRANT de eva_mobipedidos_sale_reprocess).
begin;

-- SECURITY DEFINER (justificativa): lê as tabelas privadas da assinatura; sem GRANT.
create or replace function private.eva_product_subscription_grace_until(p_subscription_id uuid)
returns date language plpgsql stable security definer set search_path = '' as $$
declare v_days integer := private.eva_product_commercial_grace_days(); v_latest text; v_oldest date; v_before text;
begin
  if v_days = 0 then return null; end if;
  select p.status into v_latest from private.eva_product_subscription_periods p
  where p.subscription_id = p_subscription_id and p.status <> 'PENDING'
  order by p.due_date desc limit 1;
  if v_latest is distinct from 'OVERDUE' then return null; end if;
  -- Conta da dívida mais antiga: cada mês vencido não abre outra carência.
  select min(p.due_date) into v_oldest from private.eva_product_subscription_periods p
  where p.subscription_id = p_subscription_id and p.status = 'OVERDUE';
  select p.status into v_before from private.eva_product_subscription_periods p
  where p.subscription_id = p_subscription_id and p.due_date < v_oldest and p.status not in ('PENDING', 'CANCELLED')
  order by p.due_date desc limit 1;
  if v_before is distinct from 'RECEIVED' then return null; end if;
  return v_oldest + v_days;
end; $$;
revoke all on function private.eva_product_subscription_grace_until(uuid) from public, anon, authenticated, service_role;

-- Mesmo corpo de 20261110180000, com o valor conferido pelo período quando ele já existe.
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
  v_status := case
    when e ->> 'eventType' like '%CHARGEBACK%' then 'CHARGEBACK'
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

-- Mesmo corpo de 20261110180100. Com a comissão do produto desligada, o lead vai só para o snapshot.
-- SECURITY DEFINER (justificativa): grava em eva_finance_customers e eva_finance_contracts em nome do sistema; sem GRANT.
create or replace function private.eva_product_subscription_finance_contract(p_subscription_id uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare s private.eva_product_subscriptions; v_customer uuid; v_contract uuid := gen_random_uuid(); v_commission boolean;
begin
  select * into strict s from private.eva_product_subscriptions where id = p_subscription_id for update;
  if s.contract_id is not null then return s.contract_id; end if;
  select coalesce(p.commission_enabled, false) into v_commission from public.eva_products p where p.id = s.product_id;
  select c.id into v_customer from public.eva_finance_customers c
  where c.empresa_id = s.empresa_id and c.document = s.customer_document;
  if v_customer is null then
    insert into public.eva_finance_customers(empresa_id, person_kind, legal_name, document, phone, legacy_source, legacy_id, source_lead_id)
    values (s.empresa_id, case when length(s.customer_document) = 14 then 'company' else 'person' end, s.customer_legal_name,
      s.customer_document, s.customer_phone, 'eva_product_subscription', s.id::text, s.source_lead_id)
    returning id into v_customer;
  end if;
  insert into public.eva_finance_contracts(id, empresa_id, customer_id, source_lead_id, seller_user_id, contract_number, status,
    starts_at, activated_at, gross_amount_cents, billing_interval, monthly_amount_cents, lives_count, product_id,
    billing_account_id, legacy_source, legacy_id, commercial_snapshot)
  values (v_contract, s.empresa_id, v_customer, case when v_commission then s.source_lead_id end,
    case when s.seller_user_id is not null and v_commission then private.eva_resolve_profile_user_id(s.seller_user_id) end,
    'PRD-MOBIPEDIDOS-' || upper(substr(replace(v_contract::text, '-', ''), 1, 10)), 'active',
    s.first_due_date, now(), s.amount_cents, 'monthly', s.amount_cents, 1, s.product_id,
    s.route_billing_account_id, 'eva_product_subscription', s.id::text,
    jsonb_build_object('productSubscription', jsonb_strip_nulls(jsonb_build_object('id', s.id, 'productCode', s.product_code,
      'planCode', s.plan_code, 'amountCents', s.amount_cents, 'sourceLeadId', s.source_lead_id))));
  update private.eva_product_subscriptions set contract_id = v_contract, version = version + 1, updated_at = now() where id = s.id;
  return v_contract;
end; $$;
revoke all on function private.eva_product_subscription_finance_contract(uuid) from public, anon, authenticated, service_role;

-- Leva ao contrato o que mudou na assinatura. Fim só depois de o provedor fechar: antes disso ele ainda pode
-- cobrar. gross_amount_cents fica: é o valor vendido.
-- SECURITY DEFINER (justificativa): grava em eva_finance_contracts em nome do sistema; sem GRANT.
create function private.eva_product_subscription_contract_sync(p_subscription_id uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare s private.eva_product_subscriptions; c public.eva_finance_contracts;
begin
  select * into strict s from private.eva_product_subscriptions where id = p_subscription_id for update;
  select * into c from public.eva_finance_contracts where id = s.contract_id for update;
  if c.id is null or c.cancelled_at is not null or c.status in ('cancelled', 'completed') then return 'not_due'; end if;
  if s.status = 'CANCELLED' then
    update public.eva_finance_contracts set status = 'cancelled', cancelled_at = now(),
      cancellation_reason = 'product_subscription_cancelled', updated_at = now() where id = c.id;
    perform private.eva_product_subscription_record(s.id, 'finance-contract-cancelled', jsonb_build_object('contractId', c.id), null);
    return 'cancelled';
  end if;
  if c.monthly_amount_cents is not distinct from s.amount_cents then return 'not_due'; end if;
  update public.eva_finance_contracts set monthly_amount_cents = s.amount_cents, updated_at = now() where id = c.id;
  perform private.eva_product_subscription_record(s.id, 'finance-contract-amount',
    jsonb_build_object('contractId', c.id, 'from', c.monthly_amount_cents, 'to', s.amount_cents), null);
  return 'amount';
end; $$;
revoke all on function private.eva_product_subscription_contract_sync(uuid) from public, anon, authenticated, service_role;

-- Mesmo corpo de 20261110180100, com a venda sem loja fora do lançamento e os contratos no fim.
-- SECURITY DEFINER (justificativa): lê flag e tabelas privadas e abre alerta; sem GRANT.
create or replace function private.eva_product_subscription_finance_round(p_empresa_id uuid, p_product_id uuid, p_limit integer)
returns integer language plpgsql security definer set search_path = '' as $$
declare v_on boolean; v_item record; v_outcome text; v_posted integer := 0;
begin
  select coalesce(f.enabled, false) into v_on from pedidos_private.runtime_flags f where f.key = 'eva_mobipedidos_finance_posting';
  if not coalesce(v_on, false) then return 0; end if;
  for v_item in
    select p.id, p.status from private.eva_product_subscription_periods p
    join private.eva_product_subscriptions s on s.id = p.subscription_id
    left join private.eva_product_sales x on x.id = s.sale_id
    where s.product_id = p_product_id and coalesce(s.route_receiver_empresa_id, s.empresa_id) = p_empresa_id
      -- Sem loja o recebido pode voltar ao cliente: receita e comissão esperam a loja nascer.
      and ((p.status = 'RECEIVED' and p.finance_payment_id is null and (s.sale_id is null or x.status = 'PROVISIONED'))
        or (p.status in ('REFUNDED', 'CHARGEBACK') and p.finance_payment_id is not null and p.finance_reversed_at is null))
    order by p.finance_error_code nulls first, p.due_date, p.id
    limit p_limit
  loop
    begin
      v_outcome := case when v_item.status = 'RECEIVED' then private.eva_product_subscription_finance_post(v_item.id)
        else private.eva_product_subscription_finance_reverse(v_item.id) end;
    exception when others then
      v_outcome := 'finance_error_' || lower(sqlstate);
    end;
    if v_outcome in ('posted', 'reversed') then
      v_posted := v_posted + 1;
      update public.eva_data_quality_issues set status = 'RESOLVED', resolved_at = now()
      where empresa_id = p_empresa_id and entity_type = 'product.subscription_period' and entity_id = v_item.id
        and issue_code = 'cobranca_travada' and status = 'OPEN';
    elsif v_outcome <> 'not_due' then
      update private.eva_product_subscription_periods set finance_error_code = v_outcome, updated_at = now() where id = v_item.id;
      perform private.eva_cobranca_travada(p_empresa_id, p_product_id, 'product.subscription_period', v_item.id,
        'financeiro_produto_pendente', jsonb_build_object('outcome', v_outcome));
    end if;
  end loop;
  for v_item in
    select s.id from private.eva_product_subscriptions s
    join public.eva_finance_contracts c on c.id = s.contract_id
    where s.product_id = p_product_id and coalesce(s.route_receiver_empresa_id, s.empresa_id) = p_empresa_id
      and c.cancelled_at is null and c.status not in ('cancelled', 'completed')
      and (s.status = 'CANCELLED' or c.monthly_amount_cents is distinct from s.amount_cents)
    order by s.updated_at, s.id
    limit p_limit
  loop
    begin
      perform private.eva_product_subscription_contract_sync(v_item.id);
    exception when others then
      -- updated_at leva o item para o fim da fila: um contrato com erro não trava os outros.
      update private.eva_product_subscriptions set updated_at = now() where id = v_item.id;
      perform private.eva_cobranca_travada(p_empresa_id, p_product_id, 'product.subscription', v_item.id,
        'contrato_produto_pendente', jsonb_build_object('outcome', 'finance_error_' || lower(sqlstate)));
    end;
  end loop;
  return v_posted;
end; $$;
revoke all on function private.eva_product_subscription_finance_round(uuid, uuid, integer) from public, anon, authenticated, service_role;

-- Mesmo corpo de 20261110180100, com a fila do sync sem as vendas que não vão ter loja.
-- SECURITY DEFINER (justificativa): lê e marca a inbox privada do Asaas; EXECUTE só service_role (asaas-payment-inbox-worker) e checa auth.role().
create or replace function public.eva_product_subscription_inbox_process(p_empresa_id uuid, p_product_id uuid, p_account_ref text, p_limit integer default 25)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_gate jsonb; v_product public.eva_products; i record; v_outcome text; v_sync text; v_refused boolean;
  v_claimed integer := 0; v_recorded integer := 0; v_held integer := 0; v_applied integer := 0; v_touched uuid[] := array[]::uuid[];
  v_sub uuid; v_posted integer := 0;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501'; end if;
  select * into v_product from public.eva_products where id = p_product_id;
  if v_product.code is distinct from 'MOBIPEDIDOS' or p_empresa_id is null
    or coalesce(p_account_ref, '') !~ '^[^[:space:][:cntrl:]]{1,255}$' then
    raise exception 'product_inbox_scope_denied' using errcode = '42501'; end if;
  if p_limit is null or p_limit not between 1 and 100 then
    raise exception 'Invalid inbox worker limit' using errcode = '22023'; end if;
  if not pg_catalog.pg_try_advisory_xact_lock(pg_catalog.hashtextextended('product:subscription_inbox_process', 0)) then
    return jsonb_build_object('claimed', 0, 'recorded', 0, 'held', 0, 'applied', 0, 'posted', 0, 'externalEffects', false);
  end if;
  for i in
    select inbox.id, inbox.normalized_event, sub.id as subscription_id
    from private.eva_finance_asaas_event_inbox inbox
    join lateral (
      select s.id from private.eva_product_subscriptions s
      where s.product_id = p_product_id and coalesce(s.route_receiver_empresa_id, s.empresa_id) = inbox.empresa_id and s.account_ref = inbox.account_ref
        and (s.provider_subscription_id = inbox.normalized_event ->> 'subscriptionId'
          or (not (inbox.normalized_event ? 'subscriptionId') and s.first_payment_id = inbox.normalized_event ->> 'paymentId'))
      order by s.id limit 1) sub on true
    where inbox.empresa_id = p_empresa_id and inbox.account_ref = p_account_ref
      and (inbox.status = 'PENDING_PROCESSING'
        or (inbox.status = 'HELD' and inbox.hold_reason in
          ('canonical_subscription_missing', 'canonical_correlation_missing_or_mismatched', 'event_not_payment_received',
           'product_subscription_requeued')))
      and not exists (select 1 from private.eva_product_subscription_inbox_receipts r where r.inbox_id = inbox.id)
    order by inbox.received_at, inbox.id
    for update of inbox skip locked
    limit p_limit
  loop
    v_claimed := v_claimed + 1;
    v_outcome := private.eva_product_subscription_apply_event(i.id, i.subscription_id);
    v_refused := v_outcome not in ('product_subscription_recorded', 'product_subscription_observed', 'product_subscription_duplicate');
    insert into private.eva_product_subscription_inbox_receipts(inbox_id, subscription_id, outcome)
    values (i.id, i.subscription_id, v_outcome);
    -- Sem lançamento ainda: o evento fica retido com motivo próprio até a rodada do financeiro.
    update private.eva_finance_asaas_event_inbox
    set status = 'HELD',
        hold_reason = case when v_refused then v_outcome else 'product_subscription_recorded_no_financial_posting' end
    where id = i.id;
    -- Evento recusado pode ser dinheiro recebido: uma pessoa confere e devolve à fila
    -- (eva_product_subscription_inbox_requeue, 20261106153020).
    if v_refused then
      perform private.eva_cobranca_travada(p_empresa_id, p_product_id, 'finance.asaas_event_inbox', i.id, 'evento_produto_recusado',
        jsonb_build_object('outcome', v_outcome, 'subscriptionId', i.subscription_id,
          'eventType', i.normalized_event ->> 'eventType', 'paymentId', i.normalized_event ->> 'paymentId'));
    else
      update public.eva_data_quality_issues set status = 'RESOLVED', resolved_at = now()
      where empresa_id = p_empresa_id and entity_type = 'finance.asaas_event_inbox' and entity_id = i.id
        and issue_code = 'cobranca_travada' and status = 'OPEN';
    end if;
    if v_outcome = 'product_subscription_recorded' then v_recorded := v_recorded + 1; v_touched := array_append(v_touched, i.subscription_id);
    elsif v_refused then v_held := v_held + 1; end if;
  end loop;
  -- Recalcula as tocadas agora e as que ficaram para trás (flag ligada depois). Assinatura sem loja e sem
  -- venda viva nunca sai da diferença entre desejado e aplicado: na fila, ocuparia o limite para sempre.
  for v_sub in
    select s.id from private.eva_product_subscriptions s
    left join private.eva_product_sales x on x.id = s.sale_id
    where s.product_id = p_product_id and coalesce(s.route_receiver_empresa_id, s.empresa_id) = p_empresa_id
      and (s.id = any (v_touched)
        or ((s.restaurant_id is not null or x.status in ('ACCEPTED', 'PAID'))
          and (s.desired_plan_code is distinct from coalesce(s.applied_plan_code, 'FREE')
            or private.eva_product_subscription_desired_plan(s.id) is distinct from s.desired_plan_code)))
    order by (s.id = any (v_touched)) desc, s.id limit 100
  loop
    begin
      v_sync := private.eva_product_subscription_sync(v_sub);
      if v_sync = 'applied' then v_applied := v_applied + 1; end if;
    exception when others then
      -- Loja sem entitlement ou plano fora do catálogo: tenta de novo na próxima rodada.
      perform private.eva_product_subscription_record(v_sub, 'plan-apply-failed', jsonb_build_object('error', left(sqlerrm, 80)), null);
    end;
  end loop;
  v_posted := private.eva_product_subscription_finance_round(p_empresa_id, p_product_id, p_limit);
  return jsonb_build_object('claimed', v_claimed, 'recorded', v_recorded, 'held', v_held, 'applied', v_applied,
    'posted', v_posted, 'externalEffects', false);
end; $$;
revoke all on function public.eva_product_subscription_inbox_process(uuid, uuid, text, integer) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_subscription_inbox_process(uuid, uuid, text, integer) to service_role;

-- Nada chegou ao provedor: dá para refazer o aceite sem risco de segunda cobrança.
-- SECURITY DEFINER (justificativa): lê tabela privada; sem GRANT.
create function private.eva_product_sale_retryable(p_subscription_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce((select s.status in ('DRAFT', 'FAILED') and s.provider_subscription_id is null and s.cancel_status = 'NONE'
    from private.eva_product_subscriptions s where s.id = p_subscription_id), false);
$$;
revoke all on function private.eva_product_sale_retryable(uuid) from public, anon, authenticated, service_role;

-- Mesmo corpo de 20261110180200. O link segue aberto enquanto o aceite pode ser refeito.
-- SECURITY DEFINER (justificativa): lê flag, catálogo e tabela privada; EXECUTE só service_role e checa auth.role().
create or replace function public.eva_product_sale_offer(p_token_hash text default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_gate jsonb; v_sale private.eva_product_sales; v_plans jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'product_sale_access_denied' using errcode = '42501'; end if;
  v_gate := private.eva_product_sale_gate();
  if v_gate is null then return jsonb_build_object('sellable', false, 'plans', '[]'::jsonb, 'terms', null, 'sale', null); end if;
  if p_token_hash is not null then
    select * into v_sale from private.eva_product_sales where token_hash = p_token_hash;
    if v_sale.id is null or not (v_sale.status = 'OPEN'
      or (v_sale.status = 'ACCEPTED' and private.eva_product_sale_retryable(v_sale.subscription_id))) then
      raise exception 'product_sale_link_invalid' using errcode = '42501'; end if;
    if v_sale.valid_until < (now() at time zone 'America/Sao_Paulo')::date then
      raise exception 'product_sale_link_expired' using errcode = '42501'; end if;
  elsif (v_gate ->> 'selfService')::boolean is not true then
    return jsonb_build_object('sellable', false, 'plans', '[]'::jsonb, 'terms', null, 'sale', null);
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('code', plan.code, 'name', plan.name, 'priceCents', plan.price_cents,
      'ordersPerMonth', case when plan.metadata #>> '{limits,orders_per_month}' ~ '^[0-9]{1,9}$'
        then (plan.metadata #>> '{limits,orders_per_month}')::bigint end)
      order by plan.sort_order, plan.code), '[]'::jsonb)
  into v_plans from public.eva_product_plans plan
  where plan.product_id = (v_gate ->> 'productId')::uuid and plan.status = 'approved' and plan.price_cents > 0
    and plan.billing_interval = 'monthly' and coalesce(plan.setup_fee_cents, 0) = 0
    and (v_sale.id is null or plan.id = v_sale.plan_id);
  return jsonb_build_object('sellable', true, 'plans', v_plans,
    'terms', jsonb_build_object('version', v_gate ->> 'termsVersion', 'url', v_gate ->> 'termsUrl'),
    'sale', case when v_sale.id is not null then jsonb_build_object('planCode', v_sale.plan_code, 'validUntil', v_sale.valid_until) end);
end; $$;
revoke all on function public.eva_product_sale_offer(text) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_sale_offer(text) to service_role;

-- Mesmo corpo de 20261110180200, com o reaceite e a trava de venda aberta do mesmo comprador.
-- SECURITY DEFINER (justificativa): grava em tabelas privadas; EXECUTE só service_role e checa auth.role().
create or replace function public.eva_product_sale_accept(p_input jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_gate jsonb; v_key uuid; v_code text := p_input ->> 'plan_code'; v_plan public.eva_product_plans;
  v_token text := p_input ->> 'token_hash'; v_status_hash text := p_input ->> 'status_token_hash';
  v_customer jsonb := p_input -> 'customer'; v_name text; v_document text; v_phone text; v_email text; v_store text;
  v_sale private.eva_product_sales; s private.eva_product_subscriptions; v_id uuid := gen_random_uuid(); v_sale_id uuid;
  v_today date := (now() at time zone 'America/Sao_Paulo')::date; v_open private.eva_product_sales;
  v_open_sub private.eva_product_subscriptions; v_retry boolean := false;
begin
  if auth.role() is distinct from 'service_role' or jsonb_typeof(p_input) is distinct from 'object' then
    raise exception 'product_sale_access_denied' using errcode = '42501'; end if;
  v_gate := private.eva_product_sale_gate();
  if v_gate is null then raise exception 'product_sale_disabled' using errcode = '42501'; end if;
  if coalesce(p_input ->> 'idempotency_key', '') !~ '^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$'
    or coalesce(v_code, '') not in ('COMPLETO', 'IA') or coalesce(v_status_hash, '') !~ '^[0-9a-f]{64}$'
    or (v_token is not null and v_token !~ '^[0-9a-f]{64}$') or jsonb_typeof(v_customer) is distinct from 'object' then
    raise exception 'product_sale_invalid_input' using errcode = '22023'; end if;
  if p_input ->> 'accepted_terms_version' is distinct from v_gate ->> 'termsVersion' then
    raise exception 'product_sale_terms_outdated' using errcode = '22023'; end if;
  v_key := (p_input ->> 'idempotency_key')::uuid;
  v_name := btrim(coalesce(v_customer ->> 'legal_name', ''));
  v_document := coalesce(v_customer ->> 'document', '');
  v_phone := coalesce(v_customer ->> 'phone', '');
  v_email := lower(btrim(coalesce(v_customer ->> 'email', '')));
  v_store := btrim(coalesce(p_input ->> 'store_name', ''));
  if length(v_name) not between 3 and 180 or v_document !~ '^([0-9]{11}|[0-9]{14})$' or v_phone !~ '^[0-9]{10,13}$'
    or length(v_email) > 320 or v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'
    or length(v_store) not between 2 and 120 then
    raise exception 'product_sale_invalid_customer' using errcode = '22023'; end if;

  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('product-sale:' || v_key, 0));
  select * into v_sale from private.eva_product_sales where idempotency_key = v_key for update;
  if v_sale.id is not null then
    -- Repetição do mesmo aceite: nada novo, só um token de consulta novo para esta aba.
    select * into strict s from private.eva_product_subscriptions where id = v_sale.subscription_id;
    if s.customer_document is distinct from v_document or s.plan_code is distinct from v_code then
      raise exception 'product_sale_idempotency_conflict' using errcode = '23505'; end if;
    update private.eva_product_sales set status_token_hash = v_status_hash, updated_at = now() where id = v_sale.id;
    return private.eva_product_subscription_context(s) || jsonb_build_object('saleKey', v_sale.id, 'actorKey', s.actor_user_id);
  end if;

  if v_token is not null then
    select * into v_sale from private.eva_product_sales where token_hash = v_token for update;
    if v_sale.id is null or v_sale.plan_code is distinct from v_code then
      raise exception 'product_sale_link_invalid' using errcode = '42501'; end if;
    if v_sale.status = 'ACCEPTED' then
      -- O provedor recusou ou nada saiu ainda: o comprador corrige os dados pelo mesmo link.
      select * into s from private.eva_product_subscriptions where id = v_sale.subscription_id for update;
      if not private.eva_product_sale_retryable(s.id) then
        raise exception 'product_sale_link_invalid' using errcode = '42501'; end if;
      v_retry := true;
    elsif v_sale.status <> 'OPEN' then
      raise exception 'product_sale_link_invalid' using errcode = '42501';
    end if;
    if v_sale.valid_until < v_today then raise exception 'product_sale_link_expired' using errcode = '42501'; end if;
  elsif (v_gate ->> 'selfService')::boolean is not true then
    raise exception 'product_sale_link_invalid' using errcode = '42501';
  end if;
  v_plan := private.eva_product_sale_plan((v_gate ->> 'productId')::uuid, v_code);
  if v_plan.id is null then raise exception 'product_sale_plan_not_approved' using errcode = '42501'; end if;

  -- Uma venda aberta por comprador: outra aba ou outra chave não abre segunda assinatura. A trava fecha a
  -- corrida entre duas chaves do mesmo comprador. A recusa usa o código genérico da edge, sem dizer o motivo.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('product-sale-buyer:' || v_document || ':' || v_email, 0));
  select x.* into v_open from private.eva_product_sales x
  join private.eva_product_subscriptions o on o.id = x.subscription_id
  where x.product_id = (v_gate ->> 'productId')::uuid and x.customer_email = v_email and o.customer_document = v_document
    and x.id is distinct from v_sale.id and o.status <> 'CANCELLED' and o.cancel_status = 'NONE'
    and (x.status = 'PAID' or (x.status = 'ACCEPTED' and x.valid_until >= v_today))
  order by x.accepted_at desc, x.id limit 1
  for update of x;
  if v_open.id is not null then
    select * into strict v_open_sub from private.eva_product_subscriptions where id = v_open.subscription_id for update;
    if v_token is not null or v_open.status = 'PAID' then
      raise exception 'product_sale_not_available' using errcode = '42501'; end if;
    if private.eva_product_sale_retryable(v_open_sub.id) and (v_open.source = 'SELF_SERVICE' or v_open.plan_code = v_code) then
      v_sale := v_open;
      s := v_open_sub;
      v_retry := true;
    elsif (v_open_sub.customer_legal_name, v_open_sub.customer_phone, v_open_sub.plan_code, v_open.store_name)
      is not distinct from (v_name, v_phone, v_code, v_store) then
      -- Mesma compra, em outra aba: a mesma cobrança, com um token de consulta novo para esta aba.
      update private.eva_product_sales set status_token_hash = v_status_hash, updated_at = now() where id = v_open.id;
      return private.eva_product_subscription_context(v_open_sub)
        || jsonb_build_object('saleKey', v_open.id, 'actorKey', v_open_sub.actor_user_id);
    else
      raise exception 'product_sale_not_available' using errcode = '42501';
    end if;
  end if;

  if v_retry then
    update private.eva_product_subscriptions set plan_id = v_plan.id, plan_code = v_plan.code, amount_cents = v_plan.price_cents,
      idempotency_key = v_key, first_due_date = v_today, customer_legal_name = v_name, customer_document = v_document,
      customer_phone = v_phone, version = version + 1, updated_at = now()
    where id = s.id returning * into s;
    update private.eva_product_sales set plan_id = v_plan.id, plan_code = v_plan.code, accepted_at = now(), idempotency_key = v_key,
      status_token_hash = v_status_hash, terms_version = v_gate ->> 'termsVersion', store_name = v_store, customer_email = v_email,
      acceptance = jsonb_build_object('termsVersion', v_gate ->> 'termsVersion', 'termsUrl', v_gate ->> 'termsUrl',
        'acceptedByName', v_name, 'ipHash', p_input ->> 'ip_hash', 'userAgentHash', p_input ->> 'user_agent_hash'),
      updated_at = now()
    where id = v_sale.id;
    perform private.eva_product_subscription_record(s.id, 'accept-retried',
      jsonb_build_object('planCode', s.plan_code, 'amountCents', s.amount_cents, 'saleId', v_sale.id, 'key', v_key), null);
    return private.eva_product_subscription_context(s) || jsonb_build_object('saleKey', v_sale.id, 'actorKey', s.actor_user_id);
  end if;

  v_sale_id := coalesce(v_sale.id, gen_random_uuid());
  if v_sale.id is null then
    insert into private.eva_product_sales(id, empresa_id, product_id, plan_id, plan_code, source, valid_until)
    values (v_sale_id, (v_gate ->> 'empresaId')::uuid, (v_gate ->> 'productId')::uuid, v_plan.id, v_plan.code, 'SELF_SERVICE', v_today + 7)
    returning * into v_sale;
  end if;
  insert into private.eva_product_subscriptions(id, empresa_id, product_id, product_code, plan_id, plan_code, sale_id,
    actor_user_id, idempotency_key, external_reference, amount_cents, first_due_date,
    customer_legal_name, customer_document, customer_phone, seller_user_id, source_lead_id)
  values (v_id, v_sale.empresa_id, v_sale.product_id, 'MOBIPEDIDOS', v_plan.id, v_plan.code, v_sale_id,
    v_sale_id, v_key, 'EVA-MP-' || replace(v_id::text, '-', ''), v_plan.price_cents, v_today,
    v_name, v_document, v_phone, v_sale.seller_user_id, v_sale.lead_id)
  returning * into s;
  update private.eva_product_sales set status = 'ACCEPTED', accepted_at = now(), idempotency_key = v_key, subscription_id = s.id,
    status_token_hash = v_status_hash, terms_version = v_gate ->> 'termsVersion', store_name = v_store, customer_email = v_email,
    valid_until = v_today + 7,
    acceptance = jsonb_build_object('termsVersion', v_gate ->> 'termsVersion', 'termsUrl', v_gate ->> 'termsUrl',
      'acceptedByName', v_name, 'ipHash', p_input ->> 'ip_hash', 'userAgentHash', p_input ->> 'user_agent_hash'),
    updated_at = now()
  where id = v_sale_id;
  perform private.eva_product_subscription_record(s.id, 'prepared',
    jsonb_build_object('planCode', s.plan_code, 'amountCents', s.amount_cents, 'saleId', v_sale_id), null);
  return private.eva_product_subscription_context(s) || jsonb_build_object('saleKey', v_sale_id, 'actorKey', v_sale_id);
end; $$;
revoke all on function public.eva_product_sale_accept(jsonb) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_sale_accept(jsonb) to service_role;

-- Mesmo corpo de 20261110180200. Venda já paga não expira: com a flag de checkout desligada ela fica ACCEPTED.
-- SECURITY DEFINER (justificativa): lê e grava tabelas privadas; EXECUTE só service_role e checa auth.role().
create or replace function public.eva_product_sale_provision_due(p_limit integer default 10)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v record; v_items jsonb := '[]'::jsonb; v_today date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'product_sale_access_denied' using errcode = '42501'; end if;
  if p_limit is null or p_limit not between 1 and 50 then
    raise exception 'product_sale_invalid_input' using errcode = '22023'; end if;
  -- Sem pagamento em 7 dias: a cobrança aberta vai para o cancelamento que o worker já repete.
  for v in select x.id, x.subscription_id from private.eva_product_sales x
    where x.status = 'ACCEPTED' and x.valid_until < v_today
      and not exists (select 1 from private.eva_product_subscription_periods p
        where p.subscription_id = x.subscription_id and p.status = 'RECEIVED')
    order by x.valid_until, x.id
    for update skip locked limit 50
  loop
    update private.eva_product_subscriptions
    set cancel_status = case when provider_subscription_id is null and status in ('DRAFT', 'FAILED') then 'NOT_NEEDED' else 'REQUESTED' end,
        status = case when status in ('DRAFT', 'FAILED') then 'CANCELLED' else status end,
        version = version + 1, updated_at = now()
    where id = v.subscription_id and cancel_status = 'NONE' and status <> 'CANCELLED';
    update private.eva_product_sales set status = 'EXPIRED', updated_at = now() where id = v.id;
    perform private.eva_product_subscription_record(v.subscription_id, 'sale-expired', '{}'::jsonb, null);
  end loop;
  if private.eva_product_sale_gate() is null then return jsonb_build_object('items', '[]'::jsonb); end if;
  for v in select x.id, x.customer_email, x.store_name, x.admin_user_id, s.customer_legal_name
    from private.eva_product_sales x join private.eva_product_subscriptions s on s.id = x.subscription_id
    where x.status = 'PAID' and coalesce(x.provision_retry_after, x.updated_at) <= now()
      and private.eva_product_subscription_desired_plan(s.id) <> 'FREE'
    order by x.paid_at, x.id for update of x skip locked limit p_limit
  loop
    update private.eva_product_sales set provision_retry_after = now() + interval '1 minute' * power(2, least(provision_attempts, 9))
    where id = v.id;
    v_items := v_items || jsonb_build_array(jsonb_build_object('saleKey', v.id, 'email', v.customer_email,
      'name', v.customer_legal_name, 'adminUserId', v.admin_user_id));
  end loop;
  return jsonb_build_object('items', v_items);
end; $$;
revoke all on function public.eva_product_sale_provision_due(integer) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_sale_provision_due(integer) to service_role;

-- Mesmo corpo de 20261110180200. FAILED para a cobrança e pede o estorno a uma pessoa: daqui não sai estorno.
-- SECURITY DEFINER (justificativa): grava tabela privada e abre o alerta; EXECUTE só service_role e checa auth.role().
create or replace function public.eva_product_sale_provision_fail(p_sale_id uuid, p_code text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v private.eva_product_sales; v_received bigint;
begin
  if auth.role() is distinct from 'service_role' or coalesce(p_code, '') !~ '^[a-z0-9_]{1,60}$' then
    raise exception 'product_sale_access_denied' using errcode = '42501'; end if;
  update private.eva_product_sales
  set provision_attempts = provision_attempts + 1, provision_error_code = p_code,
      status = case when p_code = 'email_in_use' or provision_attempts + 1 >= 10 then 'FAILED' else status end,
      updated_at = now()
  where id = p_sale_id and status = 'PAID' returning * into v;
  if v.id is null then raise exception 'product_sale_invalid_input' using errcode = '22023'; end if;
  if v.status = 'FAILED' or v.provision_attempts >= 3 then
    perform private.eva_cobranca_travada(v.empresa_id, v.product_id, 'product.sale', v.id, 'venda_produto_sem_loja',
      jsonb_build_object('code', p_code, 'attempts', v.provision_attempts));
  end if;
  if v.status = 'FAILED' then
    update private.eva_product_subscriptions
    set cancel_status = case when provider_subscription_id is null and status in ('DRAFT', 'FAILED') then 'NOT_NEEDED' else 'REQUESTED' end,
        status = case when status in ('DRAFT', 'FAILED') then 'CANCELLED' else status end,
        version = version + 1, updated_at = now()
    where id = v.subscription_id and cancel_status = 'NONE' and status <> 'CANCELLED';
    perform private.eva_product_subscription_record(v.subscription_id, 'sale-failed', jsonb_build_object('code', p_code), null);
    select coalesce(sum(p.amount_cents), 0) into v_received from private.eva_product_subscription_periods p
    where p.subscription_id = v.subscription_id and p.status = 'RECEIVED';
    -- Entidade própria: o alerta de sem loja pode já estar aberto, e o aviso de estorno não pode se perder nele.
    perform private.eva_cobranca_travada(v.empresa_id, v.product_id, 'product.sale_refund', v.id, 'venda_produto_estorno_humano',
      jsonb_build_object('code', p_code, 'receivedCents', v_received, 'subscriptionId', v.subscription_id));
  end if;
  return jsonb_build_object('saleKey', v.id, 'status', v.status, 'attempts', v.provision_attempts);
end; $$;
revoke all on function public.eva_product_sale_provision_fail(uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_sale_provision_fail(uuid, text) to service_role;

-- A Diretoria devolve a venda à fila com outro e-mail. Só enquanto o worker não pegou o cancelamento:
-- cancel_due marca cancel_retry_after antes do DELETE, e voltar atrás depois deixaria a assinatura ativa
-- aqui e morta no provedor. Sem período recebido também não volta: o estorno já saiu.
-- SECURITY DEFINER (justificativa): grava tabelas privadas; só authenticated e só quem passa pela trava da Gestão (admin ou c_level).
create function public.eva_mobipedidos_sale_reprocess(p_sale_id uuid, p_email text, p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v private.eva_product_sales; s private.eva_product_subscriptions;
  v_email text := lower(btrim(coalesce(p_email, ''))); v_reason text := btrim(coalesce(p_reason, ''));
begin
  perform pedidos_private.mobipedidos_backoffice_require();
  if length(v_email) > 320 or v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'
    or char_length(v_reason) not between 5 and 300 then
    raise exception 'product_sale_invalid_input' using errcode = '22023'; end if;
  select * into v from private.eva_product_sales where id = p_sale_id for update;
  if v.id is null or v.status <> 'FAILED' then raise exception 'product_sale_invalid_input' using errcode = '22023'; end if;
  select * into strict s from private.eva_product_subscriptions where id = v.subscription_id for update;
  if s.status = 'CANCELLED' or s.cancel_status <> 'REQUESTED' or s.cancel_attempts > 0 or s.cancel_retry_after is not null then
    raise exception 'product_sale_reprocess_closed' using errcode = '42501'; end if;
  update private.eva_product_subscriptions set cancel_status = 'NONE', version = version + 1, updated_at = now() where id = s.id;
  if private.eva_product_subscription_desired_plan(s.id) = 'FREE' then
    raise exception 'product_sale_reprocess_closed' using errcode = '42501'; end if;
  update private.eva_product_sales set status = 'PAID', customer_email = v_email,
    admin_user_id = case when v_email = customer_email then admin_user_id end,
    provision_attempts = 0, provision_retry_after = null, provision_error_code = null, updated_at = now()
  where id = v.id;
  update public.eva_data_quality_issues set status = 'RESOLVED', resolved_at = now()
  where empresa_id = v.empresa_id and entity_type = 'product.sale_refund' and entity_id = v.id
    and issue_code = 'cobranca_travada' and status = 'OPEN';
  perform private.eva_product_subscription_record(s.id, 'sale-reprocessed',
    jsonb_build_object('saleId', v.id, 'reason', v_reason, 'at', now()), auth.uid());
  return jsonb_build_object('saleKey', v.id, 'status', 'PAID');
end; $$;
revoke all on function public.eva_mobipedidos_sale_reprocess(uuid, text, text) from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_sale_reprocess(uuid, text, text) to authenticated;

notify pgrst, 'reload schema';
commit;
