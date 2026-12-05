-- MobiPedidos, frente E2: a mensalidade entra no financeiro da EVA, com comissão e BI.
--
-- Até aqui o evento ficava HELD sem lançamento (20261106153000). Com a flag ligada, cada período
-- recebido vira contrato do produto, parcela, pagamento confirmado e recebível. A comissão sai do
-- gatilho que já existe em eva_finance_receivables e o BI lê contract.product_id.
--
-- * Flag pedidos_private.runtime_flags 'eva_mobipedidos_finance_posting' nasce false: nada é lançado.
--   Ligada depois, o worker lança também os períodos que já estavam recebidos.
-- * Colunas seller_user_id e source_lead_id: quem vendeu. Preenchidas pela venda (20261110180200).
--   Upgrade feito pelo lojista não tem vendedor, então não gera comissão. O vendedor só vai para o
--   contrato com commission_enabled do produto ligado: o motor de comissão não olha o produto e
--   pagaria pela regra da MobiMedical, e a regra do MobiPedidos não foi decidida.
-- * private.eva_product_subscription_finance_post: lança um período. Sem taxa do provedor ou política de
--   imposto não lança: abre alerta e tenta de novo na próxima rodada.
-- * private.eva_product_subscription_finance_reverse: estorno e chargeback revertem pagamento e recebível;
--   a reversão da comissão sai do mesmo gatilho.
-- * public.eva_product_subscription_inbox_process: mesmo corpo de 20261106153020 mais a rodada de lançamento.
-- * Recebedor diferente da empresa vendedora não é lançado: abre alerta. O dinheiro seria de outro CNPJ e
--   a regra contábil desse caso não foi decidida.
--
-- GMV do restaurante não entra aqui: só a mensalidade paga à Yatta.
-- dono: Diretoria (Ederson) liga 'eva_mobipedidos_finance_posting' e commission_enabled do produto.
-- SECURITY DEFINER (justificativa): grava financeiro e lê tabelas privadas em nome do sistema; sem GRANT.
-- O inbox_process só executa como service_role. search_path vazio.
-- Rollback: forward-fix (desligar a flag; lançamento feito é trilha e sai por estorno, nunca por apagar).
begin;

insert into pedidos_private.runtime_flags (key, enabled, value)
values ('eva_mobipedidos_finance_posting', false, '{}'::jsonb)
on conflict (key) do nothing;

alter table private.eva_product_subscriptions
  add column contract_id uuid references public.eva_finance_contracts(id) on delete restrict,
  add column seller_user_id uuid references auth.users(id) on delete set null,
  add column source_lead_id uuid references public.crm_leads(id) on delete set null;
create index eva_product_subscriptions_contract_idx on private.eva_product_subscriptions (contract_id) where contract_id is not null;
create index eva_product_subscriptions_seller_idx on private.eva_product_subscriptions (seller_user_id) where seller_user_id is not null;
create index eva_product_subscriptions_lead_idx on private.eva_product_subscriptions (source_lead_id) where source_lead_id is not null;

alter table private.eva_product_subscription_periods
  add column installment_id uuid references public.eva_finance_installments(id) on delete restrict,
  add column finance_payment_id uuid references public.eva_finance_payments(id) on delete restrict,
  add column finance_reversed_at timestamptz,
  add column finance_error_code text check (finance_error_code is null or finance_error_code ~ '^[a-z0-9_]{1,80}$');
create index eva_product_subscription_periods_installment_idx
  on private.eva_product_subscription_periods (installment_id) where installment_id is not null;
create index eva_product_subscription_periods_payment_idx
  on private.eva_product_subscription_periods (finance_payment_id) where finance_payment_id is not null;
create index eva_product_subscription_periods_finance_due_idx
  on private.eva_product_subscription_periods (due_date)
  where (status = 'RECEIVED' and finance_payment_id is null)
    or (status in ('REFUNDED', 'CHARGEBACK') and finance_payment_id is not null and finance_reversed_at is null);

-- Contrato do produto, criado no primeiro recebimento. Cliente reaproveita o do mesmo documento.
-- SECURITY DEFINER (justificativa): grava em eva_finance_customers e eva_finance_contracts em nome do sistema; sem GRANT.
create function private.eva_product_subscription_finance_contract(p_subscription_id uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare s private.eva_product_subscriptions; v_customer uuid; v_contract uuid := gen_random_uuid();
begin
  select * into strict s from private.eva_product_subscriptions where id = p_subscription_id for update;
  if s.contract_id is not null then return s.contract_id; end if;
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
  values (v_contract, s.empresa_id, v_customer, s.source_lead_id,
    case when s.seller_user_id is not null and (select p.commission_enabled from public.eva_products p where p.id = s.product_id)
      then private.eva_resolve_profile_user_id(s.seller_user_id) end,
    'PRD-MOBIPEDIDOS-' || upper(substr(replace(v_contract::text, '-', ''), 1, 10)), 'active',
    s.first_due_date, now(), s.amount_cents, 'monthly', s.amount_cents, 1, s.product_id,
    s.route_billing_account_id, 'eva_product_subscription', s.id::text,
    jsonb_build_object('productSubscription', jsonb_build_object('id', s.id, 'productCode', s.product_code,
      'planCode', s.plan_code, 'amountCents', s.amount_cents)));
  update private.eva_product_subscriptions set contract_id = v_contract, version = version + 1, updated_at = now() where id = s.id;
  return v_contract;
end; $$;
revoke all on function private.eva_product_subscription_finance_contract(uuid) from public, anon, authenticated, service_role;

-- Devolve 'posted' ou o motivo de não lançar. Motivo não é erro: o período espera a causa ser resolvida.
-- SECURITY DEFINER (justificativa): grava parcela, pagamento e recebível em nome do sistema; sem GRANT.
create function private.eva_product_subscription_finance_post(p_period_id uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare p private.eva_product_subscription_periods; s private.eva_product_subscriptions;
  i private.eva_finance_asaas_event_inbox; e jsonb; v_contract uuid; v_installment uuid; v_payment uuid;
  v_tax bigint; v_gross bigint; v_fee bigint; v_paid_at timestamptz; v_number integer;
begin
  select * into strict p from private.eva_product_subscription_periods where id = p_period_id for update;
  if p.finance_payment_id is not null or p.status <> 'RECEIVED' then return 'not_due'; end if;
  select * into strict s from private.eva_product_subscriptions where id = p.subscription_id for update;
  if coalesce(s.route_receiver_empresa_id, s.empresa_id) is distinct from s.empresa_id then return 'receiver_differs'; end if;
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
  v_paid_at := case when coalesce(e ->> 'paymentDate', '') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}'
    then (e ->> 'paymentDate')::date::timestamptz else now() end;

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

-- SECURITY DEFINER (justificativa): reverte pagamento e recebível em nome do sistema; sem GRANT.
create function private.eva_product_subscription_finance_reverse(p_period_id uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare p private.eva_product_subscription_periods; s private.eva_product_subscriptions; v_reason text;
begin
  select * into strict p from private.eva_product_subscription_periods where id = p_period_id for update;
  if p.finance_payment_id is null or p.finance_reversed_at is not null or p.status not in ('REFUNDED', 'CHARGEBACK') then
    return 'not_due'; end if;
  select * into strict s from private.eva_product_subscriptions where id = p.subscription_id;
  v_reason := 'product_subscription_' || lower(p.status);
  update public.eva_finance_payments set status = case p.status when 'CHARGEBACK' then 'chargeback' else 'refunded' end,
    reversed_at = now(), reversal_reason = v_reason, updated_at = now()
  where id = p.finance_payment_id and status = 'confirmed';
  update public.eva_finance_receivables set status = 'reversed', reversed_at = now(), reversal_reason = v_reason, updated_at = now()
  where payment_id = p.finance_payment_id and status <> 'reversed';
  update public.eva_finance_installments set status = 'refunded', updated_at = now() where id = p.installment_id;
  update private.eva_product_subscription_periods set finance_reversed_at = now(), updated_at = now() where id = p.id;
  perform private.eva_product_subscription_record(s.id, 'finance-reversed',
    jsonb_build_object('periodId', p.id, 'paymentId', p.finance_payment_id, 'status', p.status), null);
  return 'reversed';
end; $$;
revoke all on function private.eva_product_subscription_finance_reverse(uuid) from public, anon, authenticated, service_role;

-- Uma rodada de lançamento. Um período com falha nunca para os outros.
-- SECURITY DEFINER (justificativa): lê flag e tabelas privadas e abre alerta; sem GRANT.
create function private.eva_product_subscription_finance_round(p_empresa_id uuid, p_product_id uuid, p_limit integer)
returns integer language plpgsql security definer set search_path = '' as $$
declare v_on boolean; v_item record; v_outcome text; v_posted integer := 0;
begin
  select coalesce(f.enabled, false) into v_on from pedidos_private.runtime_flags f where f.key = 'eva_mobipedidos_finance_posting';
  if not coalesce(v_on, false) then return 0; end if;
  for v_item in
    select p.id, p.status from private.eva_product_subscription_periods p
    join private.eva_product_subscriptions s on s.id = p.subscription_id
    where s.product_id = p_product_id and coalesce(s.route_receiver_empresa_id, s.empresa_id) = p_empresa_id
      and ((p.status = 'RECEIVED' and p.finance_payment_id is null)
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
  return v_posted;
end; $$;
revoke all on function private.eva_product_subscription_finance_round(uuid, uuid, integer) from public, anon, authenticated, service_role;

-- Mesmo corpo de 20261106153020 mais a rodada de lançamento no fim.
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
  -- Recalcula as tocadas agora e as que ficaram para trás (flag ligada depois).
  for v_sub in
    select s.id from private.eva_product_subscriptions s
    where s.product_id = p_product_id and coalesce(s.route_receiver_empresa_id, s.empresa_id) = p_empresa_id
      and (s.id = any (v_touched) or s.desired_plan_code is distinct from coalesce(s.applied_plan_code, 'FREE')
        or private.eva_product_subscription_desired_plan(s.id) is distinct from s.desired_plan_code)
    order by s.id limit 100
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

notify pgrst, 'reload schema';
commit;
