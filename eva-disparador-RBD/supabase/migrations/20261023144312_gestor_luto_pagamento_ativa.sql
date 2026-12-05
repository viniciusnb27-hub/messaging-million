-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610200020_luto_pagamento_ativa.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Frente G15 / L16 (Cruzeiro do Sul): a mensalidade paga ativa o plano.
--
-- Caminhos de pagamento:
--   * Asaas pelo motor universal: o webhook chama
--     gestor.command_record_universal_payment (mesma assinatura da 0041; o
--     retorno só ganha campos novos);
--   * baixa manual no balcão (dinheiro, cobrador, PIX fora do sistema etc.):
--     gestor.command_record_plan_offline_payment, no molde do PAID_OFFLINE do
--     Flow (202610170011): quem registrou, forma de pagamento, data, recibo
--     opcional (uploaded_files) e chave de idempotência. Fica em
--     gestor.plan_offline_payments.
--
-- Depois do pagamento (gestor_private.plan_after_payment), só para acordo SUBSCRIPTION:
--   * o plano é ativado quando o 1º ciclo (tudo que vence até o 1º vencimento)
--     fica pago e o contrato está assinado (SIGNED ou AWAITING_FIRST_PAYMENT,
--     que vem da L13). Contrato sem assinatura: o pagamento fica registrado,
--     o plano não ativa (reason CONTRACT_NOT_SIGNED);
--   * a carência começa: planRules.waitingPeriods.startsAt = "SALE_DATE" mantém
--     as datas da venda; qualquer outro valor ou pendente começa na data do
--     pagamento. Os dias são os do catálogo da venda (versão do produto e, por
--     benefício, product_version_benefits), gravados por benefício em
--     funeral_coverages, nas pessoas (subscription_members) e no contrato
--     (contract_parties);
--   * comissão: a mesma regra de command_record_payment_confirmation (0009):
--     commission_rules ativa do produto, FIXED ou % do 1º ciclo do item,
--     validation_days define ELIGIBLE ou AWAITING_ELIGIBILITY. Uma comissão
--     por item de pedido (o 1º pagamento);
--   * avisos à EVA pelo outbox, os mesmos do caminho antigo:
--     funeral.subscription.activated.v1, telemedicine.subscription.provisioning.v1
--     (com a lista de vidas, sem CPF) e commission.eligible.v1.
-- Pagamento repetido não duplica nada: o webhook já para no providerEventId
-- repetido; a ativação só acontece em PENDING_PAYMENT; a comissão só nasce se o
-- item ainda não tem; a baixa manual usa a chave de idempotência e recusa
-- mensalidade já paga.
--
-- Alocação do pagamento universal: em acordo SUBSCRIPTION o valor vai primeiro
-- para a mensalidade da fatura paga (e para a multa e os juros calculados na
-- emissão, que viram ajustes), e só o que sobrar segue a ordem de vencimento.
-- Acordos que não são de assinatura (Flow) continuam com
-- gestor_private.allocate_payment_waterfall, sem mudança.

-- ---------------------------------------------------------------------------
-- 1. Baixa manual: registro
-- ---------------------------------------------------------------------------

create table if not exists gestor.plan_offline_payments (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  receivable_obligation_id uuid not null references gestor.receivable_obligations(id),
  billing_agreement_id uuid not null references gestor.billing_agreements(id),
  amount_cents bigint not null check (amount_cents > 0),
  principal_cents bigint not null check (principal_cents >= 0),
  late_fee_cents bigint not null default 0 check (late_fee_cents >= 0),
  interest_cents bigint not null default 0 check (interest_cents >= 0),
  payment_method text not null check (payment_method in ('CASH', 'PIX', 'TRANSFER', 'CARD', 'OTHER')),
  channel text not null default 'COUNTER' check (channel in ('COUNTER', 'COLLECTOR', 'OTHER')),
  collected_by text check (collected_by is null or char_length(collected_by) <= 120),
  receipt_file_id uuid references gestor.uploaded_files(id),
  receipt_number text check (receipt_number is null or char_length(receipt_number) <= 60),
  notes text check (notes is null or char_length(notes) <= 500),
  paid_at timestamptz not null,
  registered_by uuid not null references gestor.profiles(id),
  idempotency_key text not null,
  request_id text,
  created_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, idempotency_key)
);

create index if not exists plan_offline_payments_obligation_idx
  on gestor.plan_offline_payments(organization_id, receivable_obligation_id);

alter table gestor.plan_offline_payments enable row level security;

drop policy if exists plan_offline_payments_finance_read on gestor.plan_offline_payments;
create policy plan_offline_payments_finance_read
on gestor.plan_offline_payments for select
to authenticated
using (
  gestor_private.has_permission(organization_id, 'finance.read')
  or gestor_private.has_permission(organization_id, 'admin.full')
  or gestor_private.is_platform_member(null)
);

-- Só leitura pela tela; gravação só pelo comando (security definer).
revoke all on table gestor.plan_offline_payments from public, anon, authenticated;
grant select on table gestor.plan_offline_payments to authenticated;
grant select, insert on table gestor.plan_offline_payments to service_role;

-- ---------------------------------------------------------------------------
-- 2. Ativação do plano, carência e comissão
-- ---------------------------------------------------------------------------

create or replace function gestor_private.plan_try_activate_subscription(
  target_subscription_id uuid,
  paid_at timestamptz,
  target_payment_transaction_id uuid default null,
  payment_source text default 'UNIVERSAL'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_sub gestor.subscriptions%rowtype;
  v_contract gestor.contracts%rowtype;
  v_agreement gestor.billing_agreements%rowtype;
  v_order gestor.orders%rowtype;
  v_item gestor.order_items%rowtype;
  v_rule gestor.commission_rules%rowtype;
  v_timezone text;
  v_paid_at timestamptz := coalesce(paid_at, now());
  v_paid_date date;
  v_today date;
  v_rules jsonb;
  v_basis text;
  v_start date;
  v_days integer;
  v_ends date;
  v_status text;
  v_commission_amount bigint;
  v_commission_status text;
  v_commission_id uuid;
  v_commission jsonb;
  v_lives jsonb;
begin
  select * into v_sub from gestor.subscriptions s where s.id = target_subscription_id for update;
  if v_sub.id is null then
    return jsonb_build_object('activated', false, 'reason', 'SUBSCRIPTION_NOT_FOUND');
  end if;
  if v_sub.status <> 'PENDING_PAYMENT' then
    return jsonb_build_object('activated', false, 'reason', 'NOT_PENDING_PAYMENT', 'status', v_sub.status);
  end if;

  select * into v_contract from gestor.contracts c where c.id = v_sub.contract_id for update;
  if v_contract.status not in ('SIGNED', 'AWAITING_FIRST_PAYMENT') then
    return jsonb_build_object('activated', false, 'reason', 'CONTRACT_NOT_SIGNED', 'contractStatus', v_contract.status);
  end if;

  select * into v_agreement
  from gestor.billing_agreements ba
  where ba.subscription_id = v_sub.id and ba.status <> 'CANCELLED'
  order by ba.created_at
  limit 1;
  if v_agreement.id is null then
    return jsonb_build_object('activated', false, 'reason', 'NO_BILLING_AGREEMENT');
  end if;

  -- 1º ciclo: tudo que vence até o 1º vencimento precisa estar pago.
  if exists (
    select 1 from gestor.receivable_obligations ro
    where ro.billing_agreement_id = v_agreement.id
      and ro.due_date <= v_agreement.first_due_date
      and ro.status not in ('PAID', 'CANCELLED', 'WRITTEN_OFF', 'RENEGOTIATED')
  ) then
    return jsonb_build_object('activated', false, 'reason', 'FIRST_CYCLE_NOT_PAID');
  end if;

  select coalesce(nullif(o.timezone, ''), 'America/Sao_Paulo') into v_timezone
  from gestor.organizations o where o.id = v_sub.organization_id;
  v_paid_date := (timezone(coalesce(v_timezone, 'America/Sao_Paulo'), v_paid_at))::date;
  v_today := gestor_private.organization_today(v_sub.organization_id);

  v_rules := gestor_private.plan_rules(v_sub.organization_id);
  v_basis := coalesce(gestor_private.plan_rule_text(v_rules, array['waitingPeriods','startsAt']), 'FIRST_PAYMENT_CONFIRMED');
  if v_basis = 'SALE_DATE' then
    v_start := coalesce(nullif(v_sub.snapshot #>> '{waitingPeriod,startsAt}', '')::date, v_paid_date);
  else
    v_basis := 'FIRST_PAYMENT_CONFIRMED';
    v_start := v_paid_date;
  end if;

  select coalesce(pv.waiting_period_days, 0) into v_days
  from gestor.product_versions pv where pv.id = v_sub.product_version_id;
  v_days := coalesce(v_days, 0);
  v_ends := v_start + v_days;

  v_status := case
    when v_sub.product_code = 'TELEMEDICINE' then 'PROVISIONING'
    when v_ends > v_today then 'WAITING_CARENCY'
    else 'ACTIVE'
  end;

  update gestor.subscriptions
  set status = v_status,
      starts_at = coalesce(starts_at, v_start),
      active_at = coalesce(active_at, v_paid_at),
      waiting_period_ends_at = v_ends,
      snapshot = snapshot || jsonb_build_object(
        'waitingPeriod', coalesce(snapshot->'waitingPeriod', '{}'::jsonb) || jsonb_build_object(
          'days', v_days,
          'basis', v_basis,
          'startsAt', v_start,
          'endsAt', v_ends,
          'saleStartsAt', snapshot #>> '{waitingPeriod,startsAt}',
          'saleEndsAt', snapshot #>> '{waitingPeriod,endsAt}'
        ),
        'activation', jsonb_build_object(
          'paidAt', v_paid_at,
          'source', payment_source,
          'paymentTransactionId', target_payment_transaction_id,
          'billingAgreementId', v_agreement.id
        )
      ),
      updated_at = timezone('utc', now())
  where id = v_sub.id;

  -- Carência por benefício (cobertura funeral).
  update gestor.funeral_coverages fc
  set waiting_period_ends_at = v_start + coalesce(pvb.waiting_period_days, v_days)
  from gestor.product_version_benefits pvb
  where fc.subscription_id = v_sub.id
    and pvb.product_version_id = v_sub.product_version_id
    and pvb.benefit_id = fc.benefit_id;

  update gestor.subscription_members sm
  set status = case when v_ends > v_today then 'WAITING_CARENCY' else 'ACTIVE' end,
      starts_at = coalesce(sm.starts_at, v_start),
      waiting_period_ends_at = v_ends,
      updated_at = timezone('utc', now())
  where sm.subscription_id = v_sub.id
    and sm.status = 'PENDING';

  update gestor.contract_parties cp
  set waiting_period_starts_at = v_start,
      waiting_period_ends_at = v_ends
  where cp.contract_id = v_contract.id
    and cp.role <> 'CONTRACTING_PARTY';

  update gestor.contracts
  set status = 'ACTIVE',
      active_at = coalesce(active_at, v_paid_at),
      updated_at = timezone('utc', now())
  where id = v_contract.id;

  update gestor.customer_accounts ca
  set contract_status = 'ACTIVE', updated_at = timezone('utc', now())
  where ca.organization_id = v_sub.organization_id
    and ca.household_id = v_sub.household_id
    and ca.contract_status in ('NOT_CONTRACTED', 'PENDING_SIGNATURE', 'SUSPENDED');

  select * into v_item from gestor.order_items oi where oi.id = v_sub.order_item_id;
  select * into v_order from gestor.orders o where o.id = v_item.order_id for update;

  update gestor.orders o
  set status = case
        when exists (
          select 1 from gestor.subscriptions s
          join gestor.order_items oi on oi.id = s.order_item_id
          where oi.order_id = o.id
            and s.status in ('PROVISIONING', 'WAITING_CARENCY', 'PENDING_PAYMENT', 'PENDING_SIGNATURE')
        ) then 'PARTIALLY_ACTIVE'
        else 'ACTIVE'
      end,
      updated_at = timezone('utc', now())
  where o.id = v_order.id;

  -- Comissão do 1º pagamento, com a regra existente.
  if v_order.seller_id is not null and not exists (
    select 1 from gestor.commission_entries ce
    where ce.order_item_id = v_item.id
      and ce.reversal_of_id is null
      and ce.status not in ('CANCELLED', 'REVERSED')
  ) then
    select * into v_rule
    from gestor.commission_rules cr
    where cr.organization_id = v_sub.organization_id
      and cr.product_code = v_item.product_code
      and cr.status = 'ACTIVE'
      and cr.effective_from <= v_paid_date
      and (cr.effective_to is null or cr.effective_to >= v_paid_date)
    order by cr.version desc
    limit 1;

    if v_rule.id is not null then
      v_commission_amount := case
        when v_rule.mode = 'FIXED' then v_rule.fixed_amount_cents
        else ((coalesce(v_item.first_cycle_cents, 0) * v_rule.basis_points)::numeric / 10000)::bigint
      end;
      v_commission_status := case when v_rule.validation_days = 0 then 'ELIGIBLE' else 'AWAITING_ELIGIBILITY' end;

      insert into gestor.commission_entries (
        organization_id, seller_id, order_item_id, payment_transaction_id, commission_rule_id,
        product_code, amount_cents, status, eligible_at, rule_snapshot
      ) values (
        v_sub.organization_id, v_order.seller_id, v_item.id, target_payment_transaction_id, v_rule.id,
        v_item.product_code, v_commission_amount, v_commission_status,
        v_paid_at + make_interval(days => v_rule.validation_days),
        jsonb_build_object(
          'ruleId', v_rule.id,
          'version', v_rule.version,
          'mode', v_rule.mode,
          'basis', v_rule.basis,
          'fixedAmountCents', v_rule.fixed_amount_cents,
          'basisPoints', v_rule.basis_points,
          'reverseOnRefund', v_rule.reverse_on_refund,
          'paymentSource', payment_source,
          'billingAgreementId', v_agreement.id
        )
      ) returning id into v_commission_id;

      v_commission := jsonb_build_object(
        'id', v_commission_id,
        'sellerId', v_order.seller_id,
        'orderItemId', v_item.id,
        'productCode', v_item.product_code,
        'amountCents', v_commission_amount::text,
        'status', v_commission_status
      );

      if v_commission_status = 'ELIGIBLE' then
        perform gestor_private.enqueue_outbox(
          v_sub.organization_id, 'EVA', 'commission.eligible.v1', 'commission', v_commission_id,
          v_order.correlation_id,
          jsonb_build_object(
            'eventType', 'commission.eligible.v1',
            'sellerId', v_order.seller_id,
            'productCode', v_item.product_code,
            'amountCents', v_commission_amount::text
          )
        );
      end if;
    end if;
  end if;

  -- Aviso à EVA (mesmos eventos do caminho antigo). Vidas sem CPF.
  select coalesce(jsonb_agg(jsonb_build_object(
           'subscriptionMemberId', sm.id,
           'personId', sm.person_id,
           'role', sm.role
         ) order by sm.role desc, sm.created_at), '[]'::jsonb)
  into v_lives
  from gestor.subscription_members sm
  where sm.subscription_id = v_sub.id and sm.status <> 'CANCELLED';

  perform gestor_private.enqueue_outbox(
    v_sub.organization_id, 'EVA',
    case when v_sub.product_code = 'FUNERAL' then 'funeral.subscription.activated.v1'
      else 'telemedicine.subscription.provisioning.v1' end,
    'subscription', v_sub.id, coalesce(v_order.correlation_id, v_sub.id),
    jsonb_build_object(
      'eventType', case when v_sub.product_code = 'FUNERAL' then 'funeral.subscription.activated.v1'
        else 'telemedicine.subscription.provisioning.v1' end,
      'subscriptionId', v_sub.id,
      'orderId', v_order.id,
      'productCode', v_sub.product_code,
      'status', v_status,
      'waitingPeriodEndsAt', v_ends,
      'lives', v_lives
    )
  );

  insert into gestor.audit_logs (
    organization_id, actor_profile_id, source, table_name, record_id, operation, old_data, new_data, metadata
  ) values (
    v_sub.organization_id, null, 'PLAN_PAYMENT', 'subscriptions', v_sub.id::text, 'STATE_TRANSITION',
    jsonb_build_object('status', v_sub.status),
    jsonb_build_object('status', v_status, 'waitingPeriodStartsAt', v_start, 'waitingPeriodEndsAt', v_ends),
    jsonb_build_object('paymentSource', payment_source, 'paymentTransactionId', target_payment_transaction_id,
      'waitingPeriodBasis', v_basis, 'commissionId', v_commission_id)
  );

  return jsonb_build_object(
    'activated', true,
    'subscriptionId', v_sub.id,
    'productCode', v_sub.product_code,
    'status', v_status,
    'waitingPeriodBasis', v_basis,
    'waitingPeriodStartsAt', v_start,
    'waitingPeriodEndsAt', v_ends,
    'commission', v_commission
  );
end;
$$;

-- Depois de qualquer pagamento de um acordo. Só age em acordo SUBSCRIPTION.
-- (A 202610200030 acrescenta a reativação do plano suspenso por atraso.)
create or replace function gestor_private.plan_after_payment(
  target_billing_agreement_id uuid,
  paid_at timestamptz,
  target_payment_transaction_id uuid default null,
  payment_source text default 'UNIVERSAL'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_agreement gestor.billing_agreements%rowtype;
begin
  select * into v_agreement from gestor.billing_agreements ba where ba.id = target_billing_agreement_id;
  if v_agreement.id is null or v_agreement.source_kind <> 'SUBSCRIPTION' or v_agreement.subscription_id is null then
    return '{}'::jsonb;
  end if;
  return jsonb_build_object(
    'activation', gestor_private.plan_try_activate_subscription(
      v_agreement.subscription_id, paid_at, target_payment_transaction_id, payment_source
    )
  );
end;
$$;

-- Assinatura que já teve o 1º ciclo pago antes do contrato ser assinado:
-- ativa quando a assinatura chega a PENDING_PAYMENT (depois de criar o acordo).
create or replace function gestor_private.subscription_activate_if_paid_on_signature()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform gestor_private.plan_try_activate_subscription(new.id, now(), null, 'SIGNATURE_AFTER_PAYMENT')
  where exists (
    select 1 from gestor.billing_agreements ba
    join gestor.receivable_obligations ro on ro.billing_agreement_id = ba.id
    where ba.subscription_id = new.id and ba.status <> 'CANCELLED'
      and ro.status = 'PAID'
  );
  return new;
end;
$$;

-- O nome vem depois de subscriptions_billing_agreement_on_signature (0010):
-- gatilhos AFTER rodam em ordem alfabética, então o acordo já existe.
drop trigger if exists subscriptions_paid_before_signature on gestor.subscriptions;
create trigger subscriptions_paid_before_signature
after update of status on gestor.subscriptions
for each row
when (new.status = 'PENDING_PAYMENT' and old.status is distinct from 'PENDING_PAYMENT')
execute function gestor_private.subscription_activate_if_paid_on_signature();

-- Contrato assinado depois do pagamento, com a assinatura já em
-- PENDING_PAYMENT (o gatilho acima não roda): ativa pelo contrato.
create or replace function gestor_private.contract_activate_if_paid_on_signature()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_sub record;
begin
  for v_sub in
    select s.id from gestor.subscriptions s
    where s.contract_id = new.id and s.status = 'PENDING_PAYMENT'
      and exists (
        select 1 from gestor.billing_agreements ba
        join gestor.receivable_obligations ro on ro.billing_agreement_id = ba.id
        where ba.subscription_id = s.id and ba.status <> 'CANCELLED' and ro.status = 'PAID'
      )
  loop
    perform gestor_private.plan_try_activate_subscription(v_sub.id, now(), null, 'SIGNATURE_AFTER_PAYMENT');
  end loop;
  return new;
end;
$$;

drop trigger if exists contracts_activate_paid_plan_on_signature on gestor.contracts;
create trigger contracts_activate_paid_plan_on_signature
after update of status on gestor.contracts
for each row
when (new.status in ('SIGNED', 'AWAITING_FIRST_PAYMENT') and old.status is distinct from new.status)
execute function gestor_private.contract_activate_if_paid_on_signature();

revoke all on function gestor_private.contract_activate_if_paid_on_signature() from public, anon, authenticated;
revoke all on function gestor_private.plan_try_activate_subscription(uuid, timestamptz, uuid, text) from public, anon, authenticated;
revoke all on function gestor_private.plan_after_payment(uuid, timestamptz, uuid, text) from public, anon, authenticated;
revoke all on function gestor_private.subscription_activate_if_paid_on_signature() from public, anon, authenticated;
grant execute on function gestor_private.plan_try_activate_subscription(uuid, timestamptz, uuid, text) to service_role;
grant execute on function gestor_private.plan_after_payment(uuid, timestamptz, uuid, text) to service_role;

-- ---------------------------------------------------------------------------
-- 3. Alocação do pagamento universal (acordo de assinatura)
-- ---------------------------------------------------------------------------

-- Valor primeiro na mensalidade da fatura paga; multa e juros calculados na
-- emissão (invoice_items.pricing_snapshot) viram ajustes; o resto segue a
-- ordem de vencimento das demais mensalidades em aberto.
create or replace function gestor_private.plan_allocate_payment(
  target_organization_id uuid,
  target_payment_transaction_id uuid,
  target_obligation_id uuid,
  allocation_amount_cents bigint
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_obligation gestor.receivable_obligations%rowtype;
  v_snapshot jsonb;
  v_remaining bigint := allocation_amount_cents;
  v_allocated bigint := 0;
  v_order integer := 1;
  v_outstanding bigint;
  v_fee bigint;
  v_interest bigint;
  v_take bigint;
  v_row record;
begin
  if allocation_amount_cents <= 0 then raise exception 'allocation amount must be positive'; end if;
  if exists (
    select 1 from gestor.payment_allocations pa
    where pa.payment_transaction_id = target_payment_transaction_id and pa.reversal_of_id is null
  ) then
    return jsonb_build_object('duplicate', true, 'allocated', 0, 'unallocated', allocation_amount_cents);
  end if;

  select * into v_obligation
  from gestor.receivable_obligations ro
  where ro.id = target_obligation_id and ro.organization_id = target_organization_id
  for update;
  if v_obligation.id is null then raise exception 'receivable obligation not found'; end if;

  select ii.pricing_snapshot into v_snapshot
  from gestor.invoice_items ii
  where ii.receivable_obligation_id = v_obligation.id
  order by ii.created_at desc
  limit 1;

  select greatest(
    v_obligation.original_amount_cents + v_obligation.correction_cents
    + coalesce((select sum(a.amount_cents) from gestor.receivable_adjustments a
                where a.receivable_obligation_id = v_obligation.id), 0)
    - v_obligation.paid_amount_cents - v_obligation.waived_amount_cents, 0)
  into v_outstanding;

  -- Multa e juros da emissão: entram como ajuste só se o pagamento cobre mais
  -- que o saldo da mensalidade.
  if v_remaining > v_outstanding then
    v_fee := least(greatest(coalesce((v_snapshot->>'lateFeeCents')::bigint, 0), 0), v_remaining - v_outstanding);
    if v_fee > 0 then
      insert into gestor.receivable_adjustments (
        organization_id, receivable_obligation_id, adjustment_type, amount_cents, reason, calculation_snapshot
      ) values (
        target_organization_id, v_obligation.id, 'LATE_FEE', v_fee, 'Multa cobrada na emissão da mensalidade',
        jsonb_build_object('paymentTransactionId', target_payment_transaction_id)
      );
      v_outstanding := v_outstanding + v_fee;
    end if;
    v_interest := least(greatest(coalesce((v_snapshot->>'interestCents')::bigint, 0), 0), v_remaining - v_outstanding);
    if v_interest > 0 then
      insert into gestor.receivable_adjustments (
        organization_id, receivable_obligation_id, adjustment_type, amount_cents, reason, calculation_snapshot
      ) values (
        target_organization_id, v_obligation.id, 'INTEREST', v_interest, 'Juros de mora cobrados na emissão da mensalidade',
        jsonb_build_object('paymentTransactionId', target_payment_transaction_id)
      );
      v_outstanding := v_outstanding + v_interest;
    end if;
  end if;

  if v_outstanding > 0 then
    v_take := least(v_remaining, v_outstanding);
    insert into gestor.payment_allocations (
      organization_id, payment_transaction_id, receivable_obligation_id,
      amount_cents, allocation_order, allocation_snapshot
    ) values (
      target_organization_id, target_payment_transaction_id, v_obligation.id,
      v_take, v_order, jsonb_build_object('outstandingBefore', v_outstanding, 'rule', 'CHARGED_OBLIGATION_FIRST')
    );
    update gestor.receivable_obligations
    set paid_amount_cents = paid_amount_cents + v_take,
        status = case when v_take >= v_outstanding then 'PAID' else 'PARTIALLY_PAID' end,
        updated_at = timezone('utc', now())
    where id = v_obligation.id;
    v_remaining := v_remaining - v_take;
    v_allocated := v_allocated + v_take;
    v_order := v_order + 1;
  end if;

  for v_row in
    select ro.id,
      greatest(
        ro.original_amount_cents + ro.correction_cents
        + coalesce((select sum(a.amount_cents) from gestor.receivable_adjustments a
                    where a.receivable_obligation_id = ro.id), 0)
        - ro.paid_amount_cents - ro.waived_amount_cents, 0
      )::bigint as outstanding_cents
    from gestor.receivable_obligations ro
    where ro.organization_id = target_organization_id
      and ro.billing_agreement_id = v_obligation.billing_agreement_id
      and ro.id <> v_obligation.id
      and ro.status in ('OPEN', 'OVERDUE', 'PARTIALLY_PAID')
    order by ro.due_date, ro.sequence
    for update of ro
  loop
    exit when v_remaining <= 0;
    continue when v_row.outstanding_cents <= 0;
    v_take := least(v_remaining, v_row.outstanding_cents);
    insert into gestor.payment_allocations (
      organization_id, payment_transaction_id, receivable_obligation_id,
      amount_cents, allocation_order, allocation_snapshot
    ) values (
      target_organization_id, target_payment_transaction_id, v_row.id,
      v_take, v_order, jsonb_build_object('outstandingBefore', v_row.outstanding_cents, 'rule', 'DUE_DATE_ORDER')
    );
    update gestor.receivable_obligations
    set paid_amount_cents = paid_amount_cents + v_take,
        status = case when v_take >= v_row.outstanding_cents then 'PAID' else 'PARTIALLY_PAID' end,
        updated_at = timezone('utc', now())
    where id = v_row.id;
    v_remaining := v_remaining - v_take;
    v_allocated := v_allocated + v_take;
    v_order := v_order + 1;
  end loop;

  return jsonb_build_object('duplicate', false, 'allocated', v_allocated, 'unallocated', v_remaining);
end;
$$;

revoke all on function gestor_private.plan_allocate_payment(uuid, uuid, uuid, bigint) from public, anon, authenticated;
grant execute on function gestor_private.plan_allocate_payment(uuid, uuid, uuid, bigint) to service_role;

-- Mesma assinatura e mesmas regras da 202609200041. Mudanças:
--   * acordo SUBSCRIPTION aloca com gestor_private.plan_allocate_payment;
--   * depois da alocação chama gestor_private.plan_after_payment (ativação, carência,
--     comissão e, com a 0030, reativação);
--   * o retorno ganha billingAgreementId e plan (resultado do pós-pagamento).
create or replace function gestor.command_record_universal_payment(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_charge gestor.charges%rowtype;
  v_invoice gestor.invoices%rowtype;
  v_item gestor.invoice_items%rowtype;
  v_obligation gestor.receivable_obligations%rowtype;
  v_agreement gestor.billing_agreements%rowtype;
  v_payment_id uuid;
  v_amount bigint := (input->>'amountCents')::bigint;
  v_new_paid bigint;
  v_plan jsonb := '{}'::jsonb;
begin
  if exists (select 1 from gestor.payment_transactions where provider_event_id=input->>'providerEventId') then
    return jsonb_build_object('duplicate',true);
  end if;
  select * into v_charge from gestor.charges
  where organization_id=target_org_id and provider=input->>'provider' and external_id=input->>'externalChargeId'
  for update;
  if v_charge.id is null then raise exception 'charge not found'; end if;
  select * into v_invoice from gestor.invoices where id=v_charge.invoice_id for update;
  select * into v_item from gestor.invoice_items where invoice_id=v_invoice.id and receivable_obligation_id is not null limit 1;
  if v_item.id is null then raise exception 'universal invoice item not found'; end if;
  select * into v_obligation from gestor.receivable_obligations where id=v_item.receivable_obligation_id for update;
  if v_amount<=0 or v_amount>v_invoice.balance_cents then raise exception 'invalid payment amount'; end if;
  select * into v_agreement from gestor.billing_agreements where id=v_obligation.billing_agreement_id;

  insert into gestor.payment_transactions (
    organization_id,charge_id,provider_event_id,transaction_type,amount_cents,occurred_at,provider_payload
  ) values (
    target_org_id,v_charge.id,input->>'providerEventId','PAYMENT',v_amount,(input->>'paidAt')::timestamptz,coalesce(input->'rawPayload','{}'::jsonb)
  ) returning id into v_payment_id;

  v_new_paid := v_invoice.paid_cents + v_amount;
  update gestor.invoices set paid_cents=v_new_paid,status=case when v_new_paid>=total_cents then 'PAID' else 'PARTIALLY_PAID' end,updated_at=timezone('utc',now()) where id=v_invoice.id;
  update gestor.charges set status=case when v_amount>=amount_cents then 'PAID' else status end,paid_at=coalesce(paid_at,(input->>'paidAt')::timestamptz),updated_at=timezone('utc',now()) where id=v_charge.id;

  if v_agreement.source_kind = 'SUBSCRIPTION' then
    perform gestor_private.plan_allocate_payment(target_org_id,v_payment_id,v_obligation.id,v_amount);
    v_plan := gestor_private.plan_after_payment(v_agreement.id,(input->>'paidAt')::timestamptz,v_payment_id,coalesce(input->>'provider','UNIVERSAL'));
  else
    perform gestor_private.allocate_payment_waterfall(target_org_id,v_payment_id,v_obligation.billing_agreement_id,v_amount);
  end if;

  return jsonb_build_object(
    'duplicate',false,'paymentTransactionId',v_payment_id,'invoiceId',v_invoice.id,
    'receivableObligationId',v_obligation.id,'billingAgreementId',v_agreement.id,'plan',v_plan
  );
end;
$$;

revoke all on function gestor.command_record_universal_payment(jsonb) from public,anon,authenticated;
grant execute on function gestor.command_record_universal_payment(jsonb) to service_role;

-- ---------------------------------------------------------------------------
-- 4. Encargos de uma mensalidade numa data (cálculo do Flow)
-- ---------------------------------------------------------------------------

-- Saldo, multa e juros pela regra de gestor_private.calculate_late_charges (0003):
-- multa única e juros pro rata die sobre o saldo, nada dentro da tolerância
-- (grace_days do acordo, "dias sem multa" no sentido do Flow). Juros ao mês
-- lidos de terms_snapshot.lateInterestMonthlyBasisPoints; sem ele, a coluna
-- diária antiga x30 (mesma regra de lateTermsFromRow na payment-gateway.ts).
create or replace function gestor_private.plan_obligation_charges(
  target_obligation_id uuid,
  as_of date
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_obligation gestor.receivable_obligations%rowtype;
  v_agreement gestor.billing_agreements%rowtype;
  v_outstanding bigint;
  v_monthly integer;
  v_calc record;
begin
  select * into v_obligation from gestor.receivable_obligations where id = target_obligation_id;
  if v_obligation.id is null then return null; end if;
  select * into v_agreement from gestor.billing_agreements where id = v_obligation.billing_agreement_id;

  select greatest(
    v_obligation.original_amount_cents + v_obligation.correction_cents
    + coalesce((select sum(a.amount_cents) from gestor.receivable_adjustments a
                where a.receivable_obligation_id = v_obligation.id), 0)
    - v_obligation.paid_amount_cents - v_obligation.waived_amount_cents, 0)
  into v_outstanding;

  v_monthly := coalesce(
    nullif(v_agreement.terms_snapshot->>'lateInterestMonthlyBasisPoints', '')::integer,
    v_agreement.daily_interest_basis_points * 30
  );

  select * into v_calc from gestor_private.calculate_late_charges(
    v_outstanding, v_obligation.due_date, as_of,
    v_agreement.late_fee_basis_points, v_monthly, v_agreement.grace_days
  );

  return jsonb_build_object(
    'principalCents', v_outstanding,
    'daysLate', v_calc.days_late,
    'lateFeeCents', v_calc.late_fee_cents,
    'interestCents', v_calc.late_interest_cents,
    'totalCents', v_calc.total_cents,
    'lateFeeBasisPoints', v_agreement.late_fee_basis_points,
    'lateInterestMonthlyBasisPoints', v_monthly,
    'graceDays', v_agreement.grace_days
  );
end;
$$;

revoke all on function gestor_private.plan_obligation_charges(uuid, date) from public, anon, authenticated;
grant execute on function gestor_private.plan_obligation_charges(uuid, date) to service_role;

-- ---------------------------------------------------------------------------
-- 5. Baixa manual no balcão
-- ---------------------------------------------------------------------------

create or replace function gestor.command_record_plan_offline_payment(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_org uuid;
  v_obligation_id uuid;
  v_actor uuid;
  v_amount bigint;
  v_paid_at timestamptz;
  v_receipt_file uuid;
  v_key text := nullif(btrim(coalesce(input->>'idempotencyKey', '')), '');
  v_method text := upper(coalesce(nullif(input->>'paymentMethod', ''), ''));
  v_channel text := upper(coalesce(nullif(input->>'channel', ''), 'COUNTER'));
  v_collected_by text := nullif(btrim(coalesce(input->>'collectedBy', '')), '');
  v_receipt_number text := nullif(btrim(coalesce(input->>'receiptNumber', '')), '');
  v_notes text := nullif(btrim(coalesce(input->>'notes', '')), '');
  v_request_id text := nullif(left(btrim(coalesce(input->>'requestId', '')), 120), '');
  v_scope text;
  v_hash text;
  v_existing gestor.idempotency_keys%rowtype;
  v_obligation gestor.receivable_obligations%rowtype;
  v_agreement gestor.billing_agreements%rowtype;
  v_timezone text;
  v_today date;
  v_paid_date date;
  v_charges jsonb;
  v_principal bigint;
  v_fee bigint;
  v_interest bigint;
  v_fee_part bigint := 0;
  v_interest_part bigint := 0;
  v_principal_part bigint;
  v_outstanding bigint;
  v_offline_id uuid;
  v_plan jsonb;
  v_result jsonb;
  v_charge record;
  v_manual_cancel jsonb := '[]'::jsonb;
  v_queued jsonb := '[]'::jsonb;
  v_order_id uuid;
  v_correlation uuid;
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception 'entrada inválida.' using errcode = '22023';
  end if;

  begin
    v_org := nullif(input->>'organizationId', '')::uuid;
    v_obligation_id := nullif(input->>'receivableObligationId', '')::uuid;
    v_actor := nullif(input->>'actorProfileId', '')::uuid;
    v_amount := nullif(input->>'amountCents', '')::bigint;
    v_paid_at := coalesce(nullif(input->>'paidAt', '')::timestamptz, now());
    v_receipt_file := nullif(input->>'receiptFileId', '')::uuid;
  exception
    when invalid_text_representation or invalid_datetime_format
      or datetime_field_overflow or numeric_value_out_of_range then
      raise exception 'campos inválidos na baixa manual.' using errcode = '22023';
  end;

  if v_org is null or v_obligation_id is null then
    raise exception 'organizationId e receivableObligationId são obrigatórios.' using errcode = '22023';
  end if;

  -- Quem registra: o usuário logado ou, pelo servidor, o actorProfileId.
  if coalesce(auth.role(), '') = 'service_role' then
    if v_actor is null then
      raise exception 'actorProfileId é obrigatório.' using errcode = '22023';
    end if;
  else
    if auth.uid() is null or (v_actor is not null and v_actor <> auth.uid()) then
      raise exception 'permissão negada para baixa manual.' using errcode = '42501';
    end if;
    v_actor := auth.uid();
  end if;

  if not gestor_private.tenant_uses_plan_jobs(v_org) then
    raise exception 'permissão negada: módulo de planos não habilitado.' using errcode = '42501';
  end if;
  if not gestor_private.profile_has_permission(v_actor, v_org, 'finance.write') then
    raise exception 'permissão negada para baixa manual.' using errcode = '42501';
  end if;

  if v_key is null or char_length(v_key) not between 8 and 200 then
    raise exception 'chave de idempotência inválida.' using errcode = '22023';
  end if;
  if v_method not in ('CASH', 'PIX', 'TRANSFER', 'CARD', 'OTHER') then
    raise exception 'forma de pagamento inválida.' using errcode = '22023';
  end if;
  if v_channel not in ('COUNTER', 'COLLECTOR', 'OTHER') then
    raise exception 'canal de pagamento inválido.' using errcode = '22023';
  end if;
  if v_amount is null or v_amount <= 0 then
    raise exception 'valor da baixa inválido.' using errcode = '22023';
  end if;
  if (v_collected_by is not null and char_length(v_collected_by) > 120)
     or (v_receipt_number is not null and char_length(v_receipt_number) > 60)
     or (v_notes is not null and char_length(v_notes) > 500) then
    raise exception 'texto muito longo na baixa manual.' using errcode = '22023';
  end if;

  v_scope := 'plan_offline_payment:' || v_org::text;
  v_hash := md5(jsonb_build_object(
    'obligation', v_obligation_id, 'amount', v_amount, 'method', v_method, 'channel', v_channel,
    'paidAt', input->>'paidAt', 'receiptFileId', v_receipt_file
  )::text);
  perform pg_advisory_xact_lock(hashtextextended(v_scope || ':' || v_key, 0));
  select * into v_existing from gestor.idempotency_keys k
  where k.scope = v_scope and k.idempotency_key = v_key;
  if v_existing.id is not null then
    if v_existing.request_hash is distinct from v_hash then
      raise exception 'chave de idempotência já usada em outra baixa.' using errcode = '22023';
    end if;
    return v_existing.response_body || jsonb_build_object('duplicate', true);
  end if;

  select coalesce(nullif(o.timezone, ''), 'America/Sao_Paulo') into v_timezone
  from gestor.organizations o where o.id = v_org;
  v_today := gestor_private.organization_today(v_org);
  v_paid_date := (timezone(coalesce(v_timezone, 'America/Sao_Paulo'), v_paid_at))::date;
  if v_paid_at > now() + interval '5 minutes' then
    raise exception 'data do pagamento no futuro é inválida.' using errcode = '22023';
  end if;
  if v_paid_date < v_today - 31 then
    raise exception 'pagamento com mais de 31 dias: registre com o financeiro.' using errcode = '22023';
  end if;

  if v_receipt_file is not null and not exists (
    select 1 from gestor.uploaded_files f where f.id = v_receipt_file and f.organization_id = v_org
  ) then
    raise exception 'comprovante não encontrado nesta empresa.' using errcode = '22023';
  end if;

  select * into v_obligation
  from gestor.receivable_obligations ro
  where ro.id = v_obligation_id and ro.organization_id = v_org
  for update;
  if v_obligation.id is null then
    raise exception 'mensalidade não encontrada.' using errcode = 'P0002';
  end if;
  select * into v_agreement from gestor.billing_agreements ba where ba.id = v_obligation.billing_agreement_id;
  if v_agreement.source_kind <> 'SUBSCRIPTION' then
    raise exception 'baixa manual só para mensalidade de plano.' using errcode = '22023';
  end if;
  if v_obligation.status = 'PAID' then
    raise exception 'mensalidade já está paga.' using errcode = '23505';
  end if;
  if v_obligation.status not in ('PLANNED', 'OPEN', 'OVERDUE', 'PARTIALLY_PAID') then
    raise exception 'mensalidade não está em aberto (status %).', v_obligation.status using errcode = '22023';
  end if;

  v_charges := gestor_private.plan_obligation_charges(v_obligation.id, v_paid_date);
  v_principal := (v_charges->>'principalCents')::bigint;
  v_fee := (v_charges->>'lateFeeCents')::bigint;
  v_interest := (v_charges->>'interestCents')::bigint;
  if v_principal <= 0 then
    raise exception 'mensalidade sem saldo em aberto.' using errcode = '23505';
  end if;
  if v_amount > v_principal + v_fee + v_interest then
    raise exception 'valor maior que o devido (R$ % em centavos).', v_principal + v_fee + v_interest
      using errcode = '22023';
  end if;

  -- Acima do saldo: multa e depois juros, como no webhook do Asaas.
  if v_amount > v_principal then
    v_fee_part := least(v_fee, v_amount - v_principal);
    v_interest_part := least(v_interest, v_amount - v_principal - v_fee_part);
  end if;
  v_principal_part := v_amount - v_fee_part - v_interest_part;

  if v_fee_part > 0 then
    insert into gestor.receivable_adjustments (
      organization_id, receivable_obligation_id, adjustment_type, amount_cents, reason, calculation_snapshot, created_by
    ) values (
      v_org, v_obligation.id, 'LATE_FEE', v_fee_part, 'Multa recebida na baixa manual', v_charges, v_actor
    );
  end if;
  if v_interest_part > 0 then
    insert into gestor.receivable_adjustments (
      organization_id, receivable_obligation_id, adjustment_type, amount_cents, reason, calculation_snapshot, created_by
    ) values (
      v_org, v_obligation.id, 'INTEREST', v_interest_part, 'Juros de mora recebidos na baixa manual', v_charges, v_actor
    );
  end if;

  v_outstanding := v_principal + v_fee_part + v_interest_part;

  insert into gestor.plan_offline_payments (
    organization_id, receivable_obligation_id, billing_agreement_id, amount_cents, principal_cents,
    late_fee_cents, interest_cents, payment_method, channel, collected_by, receipt_file_id,
    receipt_number, notes, paid_at, registered_by, idempotency_key, request_id
  ) values (
    v_org, v_obligation.id, v_agreement.id, v_amount, v_principal_part,
    v_fee_part, v_interest_part, v_method, v_channel, v_collected_by, v_receipt_file,
    v_receipt_number, v_notes, v_paid_at, v_actor, v_key, v_request_id
  ) returning id into v_offline_id;

  update gestor.receivable_obligations
  set paid_amount_cents = paid_amount_cents + v_amount,
      status = case when v_amount >= v_outstanding then 'PAID' else 'PARTIALLY_PAID' end,
      source_snapshot = source_snapshot || jsonb_build_object('lastOfflinePaymentId', v_offline_id),
      updated_at = timezone('utc', now())
  where id = v_obligation.id;

  -- Fatura já emitida: baixa nela e cancelamento das cobranças abertas (o
  -- cliente não pode pagar de novo no boleto ou PIX antigo).
  if v_obligation.invoice_id is not null then
    update gestor.invoices
    set paid_cents = least(total_cents, paid_cents + v_amount),
        status = case when paid_cents + v_amount >= total_cents then 'PAID' else 'PARTIALLY_PAID' end,
        updated_at = timezone('utc', now())
    where id = v_obligation.invoice_id;

    for v_charge in
      select ch.id, ch.provider, ch.external_id
      from gestor.charges ch
      where ch.organization_id = v_org
        and ch.invoice_id = v_obligation.invoice_id
        and ch.status in ('CREATED', 'REGISTERED', 'PENDING', 'EXPIRED')
      order by ch.created_at, ch.id
    loop
      if v_charge.external_id is null or v_charge.provider = 'ASAAS' then
        if not exists (
          select 1 from gestor.integration_outbox o
          where o.destination = 'ASAAS'
            and o.event_type = 'CHARGE_CANCELLATION_REQUESTED'
            and o.aggregate_id = v_charge.id
            and o.status in ('PENDING', 'PROCESSING', 'RETRY')
        ) then
          perform gestor_private.enqueue_outbox(
            v_org, 'ASAAS', 'CHARGE_CANCELLATION_REQUESTED', 'charge', v_charge.id, v_obligation.id,
            jsonb_build_object(
              'chargeId', v_charge.id,
              'receivableObligationId', v_obligation.id,
              'invoiceId', v_obligation.invoice_id,
              'reason', 'PLAN_PAID_OFFLINE'
            )
          );
        end if;
        v_queued := v_queued || jsonb_build_array(v_charge.id);
      else
        v_manual_cancel := v_manual_cancel || jsonb_build_array(jsonb_build_object(
          'chargeId', v_charge.id, 'provider', v_charge.provider
        ));
      end if;
    end loop;
  end if;

  v_plan := gestor_private.plan_after_payment(v_agreement.id, v_paid_at, null, 'OFFLINE');

  -- Mesmo aviso de pagamento confirmado que o gateway manual e o Asaas mandam à EVA.
  select oi.order_id, o.correlation_id into v_order_id, v_correlation
  from gestor.subscriptions s
  join gestor.order_items oi on oi.id = s.order_item_id
  join gestor.orders o on o.id = oi.order_id
  where s.id = v_agreement.subscription_id;
  if v_order_id is not null then
    perform gestor_private.enqueue_outbox(
      v_org, 'EVA', 'billing.payment.confirmed.v1', 'order', v_order_id, coalesce(v_correlation, v_order_id),
      jsonb_build_object(
        'eventType', 'billing.payment.confirmed.v1',
        'orderId', v_order_id,
        'receivableObligationId', v_obligation.id,
        'amountCents', v_amount::text,
        'paymentSource', 'OFFLINE'
      )
    );
  end if;

  insert into gestor.audit_logs (
    organization_id, actor_profile_id, request_id, source, table_name, record_id, operation,
    old_data, new_data, metadata
  ) values (
    v_org, v_actor, v_request_id, 'PLAN_OFFLINE_PAYMENT', 'receivable_obligations', v_obligation.id::text,
    'STATE_TRANSITION',
    jsonb_build_object('status', v_obligation.status, 'paidAmountCents', v_obligation.paid_amount_cents),
    jsonb_build_object('paidAmountCents', v_obligation.paid_amount_cents + v_amount),
    jsonb_build_object(
      'offlinePaymentId', v_offline_id, 'paymentMethod', v_method, 'channel', v_channel,
      'receiptFileId', v_receipt_file, 'lateFeeCents', v_fee_part, 'interestCents', v_interest_part
    )
  );

  v_result := jsonb_build_object(
    'offlinePaymentId', v_offline_id,
    'receivableObligationId', v_obligation.id,
    'billingAgreementId', v_agreement.id,
    'amountCents', v_amount,
    'principalCents', v_principal_part,
    'lateFeeCents', v_fee_part,
    'interestCents', v_interest_part,
    'obligationStatus', case when v_amount >= v_outstanding then 'PAID' else 'PARTIALLY_PAID' end,
    'chargesCancellationQueued', v_queued,
    'chargesToCancelManually', v_manual_cancel,
    'plan', v_plan,
    'duplicate', false
  );

  insert into gestor.idempotency_keys (
    organization_id, scope, idempotency_key, request_hash, response_status, response_body
  ) values (v_org, v_scope, v_key, v_hash, 200, v_result);

  return v_result;
end;
$$;

revoke all on function gestor.command_record_plan_offline_payment(jsonb) from public, anon;
grant execute on function gestor.command_record_plan_offline_payment(jsonb) to authenticated, service_role;

commit;

reset search_path;
