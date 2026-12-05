-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610170021_asaas_webhook_terms_fix.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Frente 22: command_process_asaas_webhook_event (202610170002) lia
-- receivable_plans.early_discount_basis_points, renomeada pela 202610170003
-- para early_payment_discount_basis_points. Em PL/pgSQL o campo do record só é
-- resolvido na execução, então a baixa de pagamento ASSET quebrava em runtime
-- ("record v_plan has no field ...") ao avaliar o desconto de pontualidade.
--
-- Redefinição idêntica à da 0002, exceto:
--   * multa e desconto lidos de gestor_private.receivable_plan_charge_terms (0003):
--     lateFeeBasisPoints, earlyPaymentDiscountBasisPoints e
--     earlyDiscountDaysBeforeDue;
--   * teto do desconto com gestor_private.round_half_up_div (mesmo resultado de round()
--     para valores não negativos; mesma função de calculate_receivable_amount);
--   * parcela EARLY_PAYOFF não recebe desconto de pontualidade, como em
--     gestor_private.calculate_receivable_amount (202610170019).
-- A 0002 não é editada (pode já estar aplicada).

-- Processamento assíncrono de um evento (integration-worker, caso ASAAS).
create or replace function gestor.command_process_asaas_webhook_event(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_event gestor.asaas_webhook_events%rowtype;
  v_installment gestor.receivable_installments%rowtype;
  v_plan gestor.receivable_plans%rowtype;
  v_obligation gestor.receivable_obligations%rowtype;
  v_billing gestor.billing_agreements%rowtype;
  v_charge gestor.charges%rowtype;
  v_invoice gestor.invoices%rowtype;
  v_payment gestor.payment_transactions%rowtype;
  v_path text;
  v_invoice_id uuid;
  v_candidates integer;
  v_posting_key text;
  v_reversal_key text;
  v_paid_at timestamptz;
  v_balance bigint;
  v_excess bigint := 0;
  v_shortfall bigint := 0;
  v_late_fee bigint := 0;
  v_interest bigint := 0;
  v_discount bigint := 0;
  v_late_fee_bp integer := 0;
  v_plan_terms jsonb;
  v_result jsonb;
  v_reversal_id uuid;
  v_new_paid bigint;
  v_allocation record;
begin
  if target_org_id is null or nullif(input->>'eventId', '') is null then
    raise exception 'organizationId and eventId are required' using errcode = '22023';
  end if;

  select * into v_event
  from gestor.asaas_webhook_events
  where organization_id = target_org_id
    and event_id = input->>'eventId'
  for update;
  if v_event.id is null then raise exception 'asaas webhook event not found'; end if;
  if v_event.status <> 'RECEIVED' then
    return jsonb_build_object(
      'duplicate', true, 'eventId', v_event.event_id, 'status', v_event.status,
      'outcome', coalesce(v_event.outcome, v_event.hold_reason)
    );
  end if;

  if v_event.category = 'OBSERVE' then
    return gestor_private.asaas_webhook_finish(v_event.id, 'IGNORED', 'observed');
  end if;
  if v_event.category = 'REVIEW' then
    return gestor_private.asaas_webhook_finish(v_event.id, 'HELD', 'review_required');
  end if;

  -- Recebível referenciado no externalReference, sempre dentro da organização.
  select * into v_installment
  from gestor.receivable_installments
  where id = v_event.receivable_id and organization_id = target_org_id
  for update;
  if v_installment.id is not null then
    v_path := 'ASSET';
    v_invoice_id := v_installment.invoice_id;
    select * into v_plan from gestor.receivable_plans where id = v_installment.receivable_plan_id;
    v_plan_terms := gestor_private.receivable_plan_charge_terms(v_plan.id);
    v_late_fee_bp := coalesce((v_plan_terms->>'lateFeeBasisPoints')::integer, 0);
  else
    select * into v_obligation
    from gestor.receivable_obligations
    where id = v_event.receivable_id and organization_id = target_org_id
    for update;
    if v_obligation.id is null then
      -- Fallback: a cobrança da própria organização pelo id do pagamento Asaas.
      select ri.* into v_installment
      from gestor.charges c
      join gestor.receivable_installments ri
        on ri.invoice_id = c.invoice_id and ri.organization_id = c.organization_id
      where c.organization_id = target_org_id and c.external_id = v_event.payment_id
      order by (c.provider = 'ASAAS') desc, c.created_at desc
      limit 1;
      if v_installment.id is null then
        select ro.* into v_obligation
        from gestor.charges c
        join gestor.invoice_items ii on ii.invoice_id = c.invoice_id
        join gestor.receivable_obligations ro
          on ro.id = ii.receivable_obligation_id and ro.organization_id = c.organization_id
        where c.organization_id = target_org_id and c.external_id = v_event.payment_id
        order by (c.provider = 'ASAAS') desc, c.created_at desc
        limit 1;
      end if;
    end if;
    if v_installment.id is not null then
      perform 1 from gestor.receivable_installments where id = v_installment.id for update;
      v_path := 'ASSET';
      v_invoice_id := v_installment.invoice_id;
      select * into v_plan from gestor.receivable_plans where id = v_installment.receivable_plan_id;
      v_plan_terms := gestor_private.receivable_plan_charge_terms(v_plan.id);
      v_late_fee_bp := coalesce((v_plan_terms->>'lateFeeBasisPoints')::integer, 0);
    elsif v_obligation.id is not null then
      perform 1 from gestor.receivable_obligations where id = v_obligation.id for update;
      v_path := 'UNIVERSAL';
      v_invoice_id := v_obligation.invoice_id;
      select * into v_billing from gestor.billing_agreements where id = v_obligation.billing_agreement_id;
      v_late_fee_bp := coalesce(v_billing.late_fee_basis_points, 0);
    else
      return gestor_private.asaas_webhook_finish(v_event.id, 'HELD', 'receivable_not_found');
    end if;
  end if;

  -- Cobrança local do pagamento Asaas: pelo id externo; na falta, a única
  -- cobrança aberta e ainda sem id externo da fatura do recebível.
  select * into v_charge
  from gestor.charges
  where organization_id = target_org_id and external_id = v_event.payment_id
  order by (provider = 'ASAAS') desc, created_at desc
  limit 1
  for update;
  if v_charge.id is null and v_invoice_id is not null and v_event.category = 'PAYMENT' then
    select count(*) into v_candidates
    from gestor.charges
    where organization_id = target_org_id
      and invoice_id = v_invoice_id
      and external_id is null
      and status in ('CREATED', 'REGISTERED', 'PENDING');
    if v_candidates = 1 then
      update gestor.charges
      set provider = 'ASAAS', external_id = v_event.payment_id, status = 'PENDING',
          updated_at = timezone('utc', now())
      where organization_id = target_org_id
        and invoice_id = v_invoice_id
        and external_id is null
        and status in ('CREATED', 'REGISTERED', 'PENDING')
      returning * into v_charge;
    end if;
  end if;

  if v_charge.id is not null then
    -- O pagamento precisa ser do mesmo recebível do externalReference.
    if (v_path = 'ASSET' and v_charge.invoice_id is distinct from v_installment.invoice_id)
       or (v_path = 'UNIVERSAL' and not exists (
         select 1 from gestor.invoice_items ii
         where ii.invoice_id = v_charge.invoice_id
           and ii.receivable_obligation_id = v_obligation.id
       )) then
      return gestor_private.asaas_webhook_finish(
        v_event.id, 'HELD', 'reference_mismatch', jsonb_build_object('chargeId', v_charge.id)
      );
    end if;
  end if;

  v_posting_key := 'ASAAS:' || v_event.payment_id;
  v_reversal_key := 'ASAAS:' || v_event.payment_id || ':REVERSAL';
  v_paid_at := coalesce(
    ((v_event.normalized_event->>'paymentDate')::date::timestamp at time zone 'America/Sao_Paulo'),
    now()
  );

  ---------------------------------------------------------------------------
  -- Atraso: só marca o que ainda está em aberto. Nunca desfaz quitação.
  ---------------------------------------------------------------------------
  if v_event.category = 'OVERDUE' then
    -- Atraso de cobrança já cancelada (reemissão) não mexe no recebível.
    if v_charge.status = 'CANCELLED' then
      return gestor_private.asaas_webhook_finish(v_event.id, 'PROCESSED', 'overdue_not_applicable');
    end if;
    if v_path = 'ASSET' then
      update gestor.receivable_installments
      set status = 'OVERDUE', updated_at = timezone('utc', now())
      where id = v_installment.id
        and status in ('PLANNED', 'OPEN', 'PARTIALLY_PAID')
        and paid_amount_cents < original_amount_cents;
      if not found then
        return gestor_private.asaas_webhook_finish(v_event.id, 'PROCESSED', 'overdue_not_applicable');
      end if;
      update gestor.invoices
      set status = 'OVERDUE', updated_at = timezone('utc', now())
      where id = v_installment.invoice_id and status = 'OPEN';
      update gestor.asset_agreements
      set status = 'OVERDUE', updated_at = timezone('utc', now())
      where id = v_plan.agreement_id and organization_id = target_org_id and status = 'ACTIVE';
    else
      update gestor.receivable_obligations
      set status = 'OVERDUE', updated_at = timezone('utc', now())
      where id = v_obligation.id
        and status in ('OPEN', 'PARTIALLY_PAID')
        and paid_amount_cents < original_amount_cents + correction_cents - waived_amount_cents;
      if not found then
        return gestor_private.asaas_webhook_finish(v_event.id, 'PROCESSED', 'overdue_not_applicable');
      end if;
      update gestor.invoices
      set status = 'OVERDUE', updated_at = timezone('utc', now())
      where id = v_obligation.invoice_id and status = 'OPEN';
    end if;
    return gestor_private.asaas_webhook_finish(v_event.id, 'PROCESSED', 'marked_overdue', jsonb_build_object(
      'path', v_path, 'chargeId', v_charge.id
    ));
  end if;

  if v_charge.id is null then
    if v_event.category in ('CANCELLED', 'RESTORED') then
      return gestor_private.asaas_webhook_finish(v_event.id, 'IGNORED', 'charge_not_found');
    end if;
    return gestor_private.asaas_webhook_finish(v_event.id, 'HELD', 'charge_not_found');
  end if;

  ---------------------------------------------------------------------------
  -- Chargeback: cobrança local vira CHARGEBACK (mapeamento da frente 1), mas o
  -- razão não é revertido automaticamente; fica retido para revisão, como na EVA.
  ---------------------------------------------------------------------------
  if v_event.category = 'CHARGEBACK' then
    update gestor.charges
    set status = 'CHARGEBACK', updated_at = timezone('utc', now())
    where id = v_charge.id and status in ('PAID', 'SETTLED', 'PENDING', 'CHARGEBACK');
    return gestor_private.asaas_webhook_finish(
      v_event.id, 'HELD', 'chargeback_review_required', jsonb_build_object('chargeId', v_charge.id)
    );
  end if;

  ---------------------------------------------------------------------------
  -- Restauração no Asaas: cobrança cancelada volta a PENDING (CHARGE_PENDING).
  ---------------------------------------------------------------------------
  if v_event.category = 'RESTORED' then
    -- Não ressuscita cobrança se a parcela já tem outra cobrança viva.
    update gestor.charges
    set status = 'PENDING', updated_at = timezone('utc', now())
    where id = v_charge.id and status = 'CANCELLED'
      and not exists (
        select 1 from gestor.charges other
        where other.invoice_id = v_charge.invoice_id
          and other.id <> v_charge.id
          and other.status in ('CREATED', 'REGISTERED', 'PENDING', 'PAID', 'SETTLED')
      );
    return gestor_private.asaas_webhook_finish(
      v_event.id, 'PROCESSED',
      case when found then 'charge_restored' else 'restore_not_applicable' end,
      jsonb_build_object('path', v_path, 'chargeId', v_charge.id)
    );
  end if;

  ---------------------------------------------------------------------------
  -- Exclusão da cobrança no Asaas: cancela a cobrança local, a parcela segue
  -- devida. Cobrança já paga nunca é cancelada por este caminho.
  ---------------------------------------------------------------------------
  if v_event.category = 'CANCELLED' then
    if v_charge.status in ('PAID', 'SETTLED')
       or exists (select 1 from gestor.payment_transactions where provider_event_id = v_posting_key) then
      return gestor_private.asaas_webhook_finish(
        v_event.id, 'HELD', 'deleted_after_payment', jsonb_build_object('chargeId', v_charge.id)
      );
    end if;
    -- Só a cobrança muda; a parcela segue devida. Cobrança já cancelada pela
    -- reemissão (uma única cobrança viva por parcela) não altera nada.
    update gestor.charges
    set status = 'CANCELLED', updated_at = timezone('utc', now())
    where id = v_charge.id and status in ('CREATED', 'REGISTERED', 'PENDING', 'EXPIRED', 'FAILED');
    return gestor_private.asaas_webhook_finish(
      v_event.id, 'PROCESSED',
      case when found then 'charge_cancelled' else 'charge_already_cancelled' end,
      jsonb_build_object('path', v_path, 'chargeId', v_charge.id)
    );
  end if;

  ---------------------------------------------------------------------------
  -- Estorno: reverte só um recebimento integral já baixado por este pagamento.
  ---------------------------------------------------------------------------
  if v_event.category = 'REVERSAL' then
    select * into v_payment
    from gestor.payment_transactions
    where provider_event_id = v_posting_key and transaction_type = 'PAYMENT';
    if v_payment.id is null then
      return gestor_private.asaas_webhook_finish(
        v_event.id, 'HELD', 'reversal_requires_recorded_payment', jsonb_build_object('chargeId', v_charge.id)
      );
    end if;
    if exists (select 1 from gestor.payment_transactions where provider_event_id = v_reversal_key) then
      return gestor_private.asaas_webhook_finish(v_event.id, 'PROCESSED', 'duplicate_reversal', jsonb_build_object(
        'chargeId', v_charge.id
      ));
    end if;
    if v_event.value_cents <> v_payment.amount_cents then
      return gestor_private.asaas_webhook_finish(
        v_event.id, 'HELD', 'reversal_requires_full_receipt', jsonb_build_object('chargeId', v_charge.id)
      );
    end if;

    insert into gestor.payment_transactions (
      organization_id, charge_id, provider_event_id, transaction_type,
      amount_cents, occurred_at, provider_payload
    ) values (
      target_org_id, v_charge.id, v_reversal_key,
      case when v_event.event_type = 'PAYMENT_REFUNDED' then 'REFUND' else 'REVERSAL' end,
      v_payment.amount_cents, timezone('utc', now()), v_event.normalized_event
    ) returning id into v_reversal_id;

    update gestor.charges
    set status = case when v_event.event_type = 'PAYMENT_REFUNDED' then 'REFUNDED' else 'PENDING' end,
        paid_at = null,
        settled_at = null,
        updated_at = timezone('utc', now())
    where id = v_charge.id;

    update gestor.invoices
    set paid_cents = greatest(paid_cents - v_payment.amount_cents, 0),
        status = case
          when greatest(paid_cents - v_payment.amount_cents, 0) > 0 then 'PARTIALLY_PAID'
          when due_date < current_date then 'OVERDUE'
          else 'OPEN'
        end,
        updated_at = timezone('utc', now())
    where id = v_charge.invoice_id;

    if v_path = 'ASSET' then
      v_new_paid := greatest(v_installment.paid_amount_cents - v_payment.amount_cents, 0);
      update gestor.receivable_installments
      set paid_amount_cents = v_new_paid,
          status = case
            when v_new_paid >= original_amount_cents then 'PAID'
            when v_new_paid > 0 then 'PARTIALLY_PAID'
            when due_date < current_date then 'OVERDUE'
            else 'OPEN'
          end,
          paid_at = case when v_new_paid >= original_amount_cents then paid_at end,
          updated_at = timezone('utc', now())
      where id = v_installment.id;

      update gestor.receivable_plans
      set status = 'ACTIVE'
      where id = v_plan.id and status = 'COMPLETED';
      update gestor.asset_agreements ag
      set status = case
            when exists (
              select 1 from gestor.receivable_installments ri
              where ri.receivable_plan_id = v_plan.id and ri.status = 'OVERDUE'
            ) then 'OVERDUE'
            else 'ACTIVE'
          end,
          updated_at = timezone('utc', now())
      where ag.id = v_plan.agreement_id and ag.status in ('ACTIVE', 'COMPLETED');
    else
      for v_allocation in
        select pa.*
        from gestor.payment_allocations pa
        where pa.payment_transaction_id = v_payment.id and pa.reversal_of_id is null
        order by pa.allocation_order
      loop
        insert into gestor.payment_allocations (
          organization_id, payment_transaction_id, receivable_obligation_id,
          amount_cents, allocation_order, allocation_snapshot, reversal_of_id
        ) values (
          target_org_id, v_reversal_id, v_allocation.receivable_obligation_id,
          v_allocation.amount_cents, v_allocation.allocation_order,
          jsonb_build_object('reason', 'ASAAS_' || v_event.event_type), v_allocation.id
        );
        update gestor.receivable_obligations
        set paid_amount_cents = greatest(paid_amount_cents - v_allocation.amount_cents, 0),
            status = case
              when greatest(paid_amount_cents - v_allocation.amount_cents, 0) > 0 then 'PARTIALLY_PAID'
              when due_date < current_date then 'OVERDUE'
              else 'OPEN'
            end,
            updated_at = timezone('utc', now())
        where id = v_allocation.receivable_obligation_id;
      end loop;
    end if;

    return gestor_private.asaas_webhook_finish(v_event.id, 'PROCESSED', 'payment_reversed', jsonb_build_object(
      'path', v_path, 'chargeId', v_charge.id, 'paymentTransactionId', v_reversal_id
    ));
  end if;

  ---------------------------------------------------------------------------
  -- Pagamento (PAYMENT_CONFIRMED / PAYMENT_RECEIVED). Uma baixa por pagamento
  -- Asaas: CONFIRMED e depois RECEIVED do mesmo pagamento não baixam duas vezes.
  ---------------------------------------------------------------------------
  select * into v_payment
  from gestor.payment_transactions
  where provider_event_id = v_posting_key;
  if v_payment.id is not null then
    if v_event.event_type = 'PAYMENT_RECEIVED' then
      update gestor.charges
      set settled_at = coalesce(settled_at, v_paid_at), updated_at = timezone('utc', now())
      where id = v_charge.id;
    end if;
    return gestor_private.asaas_webhook_finish(v_event.id, 'PROCESSED', 'duplicate_payment', jsonb_build_object(
      'path', v_path, 'chargeId', v_charge.id, 'paymentTransactionId', v_payment.id
    ));
  end if;
  if exists (select 1 from gestor.payment_transactions where provider_event_id = v_reversal_key) then
    return gestor_private.asaas_webhook_finish(
      v_event.id, 'HELD', 'payment_after_reversal', jsonb_build_object('chargeId', v_charge.id)
    );
  end if;

  select * into v_invoice from gestor.invoices where id = v_charge.invoice_id for update;
  v_balance := coalesce(v_invoice.balance_cents, 0);
  if v_event.value_cents <= 0 then
    return gestor_private.asaas_webhook_finish(
      v_event.id, 'HELD', 'invalid_payment_amount', jsonb_build_object('chargeId', v_charge.id)
    );
  end if;
  if v_balance <= 0 then
    return gestor_private.asaas_webhook_finish(
      v_event.id, 'HELD', 'invoice_already_paid', jsonb_build_object('chargeId', v_charge.id)
    );
  end if;

  if v_event.value_cents > v_balance then
    -- Valor acima do saldo: encargo cobrado pelo Asaas (fine/interest nativos).
    -- Multa pelo percentual do cadastro, limitada ao excedente; o resto é mora.
    v_excess := v_event.value_cents - v_balance;
    v_late_fee := least(v_excess, round((v_balance::numeric * v_late_fee_bp::numeric) / 10000)::bigint);
    v_interest := v_excess - v_late_fee;

    update gestor.invoices
    set fine_cents = fine_cents + v_late_fee,
        interest_cents = interest_cents + v_interest,
        total_cents = total_cents + v_excess,
        updated_at = timezone('utc', now())
    where id = v_invoice.id;

    if v_path = 'ASSET' then
      update gestor.receivable_installments
      set updated_amount_snapshot = coalesce(updated_amount_snapshot, '{}'::jsonb)
            || jsonb_build_object(
              'asaasPaymentId', v_event.payment_id,
              'asaasLateFeeCents', v_late_fee,
              'asaasInterestCents', v_interest
            ),
          updated_at = timezone('utc', now())
      where id = v_installment.id;
    else
      if v_late_fee > 0 then
        insert into gestor.receivable_adjustments (
          organization_id, receivable_obligation_id, adjustment_type, amount_cents,
          reason, calculation_snapshot
        ) values (
          target_org_id, v_obligation.id, 'LATE_FEE', v_late_fee,
          'Multa cobrada pelo Asaas no pagamento',
          jsonb_build_object('asaasPaymentId', v_event.payment_id, 'lateFeeBasisPoints', v_late_fee_bp)
        );
      end if;
      if v_interest > 0 then
        insert into gestor.receivable_adjustments (
          organization_id, receivable_obligation_id, adjustment_type, amount_cents,
          reason, calculation_snapshot
        ) values (
          target_org_id, v_obligation.id, 'INTEREST', v_interest,
          'Juros de mora cobrados pelo Asaas no pagamento',
          jsonb_build_object('asaasPaymentId', v_event.payment_id)
        );
      end if;
    end if;
  elsif v_event.value_cents < v_balance and v_path = 'ASSET'
        and v_installment.installment_kind <> 'EARLY_PAYOFF'
        and coalesce((v_plan_terms->>'earlyPaymentDiscountBasisPoints')::integer, 0) > 0
        and v_paid_at::date <= v_installment.due_date
          - coalesce((v_plan_terms->>'earlyDiscountDaysBeforeDue')::integer, 0) then
    -- Desconto de pontualidade do cadastro aplicado pelo Asaas (termos da
    -- 0003; parcela EARLY_PAYOFF já é valor presente e não tem desconto).
    v_shortfall := v_balance - v_event.value_cents;
    if v_shortfall <= gestor_private.round_half_up_div(
      v_balance::numeric * (v_plan_terms->>'earlyPaymentDiscountBasisPoints')::integer,
      10000
    ) then
      v_discount := v_shortfall;
      update gestor.invoices
      set discount_cents = discount_cents + v_discount,
          total_cents = total_cents - v_discount,
          updated_at = timezone('utc', now())
      where id = v_invoice.id;
    end if;
  end if;

  if v_path = 'ASSET' then
    v_result := gestor.command_record_asset_payment(jsonb_build_object(
      'organizationId', target_org_id,
      'provider', v_charge.provider,
      'providerEventId', v_posting_key,
      'externalChargeId', v_event.payment_id,
      'amountCents', v_event.value_cents::text,
      'paidAt', v_paid_at,
      'rawPayload', v_event.normalized_event
    ));
    -- Parcela em dia de novo: contrato volta de OVERDUE para ACTIVE.
    update gestor.asset_agreements ag
    set status = 'ACTIVE', updated_at = timezone('utc', now())
    where ag.id = v_plan.agreement_id
      and ag.status = 'OVERDUE'
      and not exists (
        select 1 from gestor.receivable_installments ri
        where ri.receivable_plan_id = v_plan.id and ri.status = 'OVERDUE'
      );
  else
    v_result := gestor.command_record_universal_payment(jsonb_build_object(
      'organizationId', target_org_id,
      'provider', v_charge.provider,
      'providerEventId', v_posting_key,
      'externalChargeId', v_event.payment_id,
      'amountCents', v_event.value_cents::text,
      'paidAt', v_paid_at,
      'rawPayload', v_event.normalized_event
    ));
  end if;

  if v_event.event_type = 'PAYMENT_RECEIVED' then
    update gestor.charges
    set settled_at = coalesce(settled_at, v_paid_at), updated_at = timezone('utc', now())
    where id = v_charge.id;
  end if;

  return gestor_private.asaas_webhook_finish(v_event.id, 'PROCESSED', 'payment_recorded', jsonb_build_object(
    'path', v_path,
    'chargeId', v_charge.id,
    'paymentTransactionId', v_result->>'paymentTransactionId',
    'receivableObligationId', case when v_path = 'UNIVERSAL' then v_obligation.id end,
    'lateFeeCents', v_late_fee,
    'interestCents', v_interest,
    'discountCents', v_discount
  ));
end;
$$;

revoke all on function gestor.command_process_asaas_webhook_event(jsonb) from public, anon, authenticated;
grant execute on function gestor.command_process_asaas_webhook_event(jsonb) to service_role;

commit;

reset search_path;
