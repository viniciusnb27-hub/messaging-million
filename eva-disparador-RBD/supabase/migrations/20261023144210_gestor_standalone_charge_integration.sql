-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610170019_standalone_charge_integration.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Frente 22 (costura entre 202610170003 e 202610170011).
--
-- 1. gestor_private.calculate_receivable_amount: a parcela EARLY_PAYOFF já é o valor
--    presente das parcelas antecipadas (CDC art. 52 § 2º); o desconto de
--    antecipação do plano (early_payment_discount_basis_points) não pode ser
--    aplicado de novo sobre ela.
-- 2. gestor.command_create_asset_charge: aceita planos STANDALONE_CHARGE sem
--    contrato (cobrança avulsa), mantendo a checagem dos termos contra o
--    snapshot do plano (gestor_private.assert_charge_terms_match_plan). Planos de venda e
--    locação seguem exigindo contrato ACTIVE/OVERDUE.
-- 3. gestor.app_public_receivable_directory (lida pelo portal de segunda via
--    via app_public_payment_directory_v2): inclui parcelas avulsas, com ou sem
--    contrato, além das parcelas EARLY_PAYOFF. Mesmas colunas, na mesma ordem.

-- ---------------------------------------------------------------------------
-- 1. Valor atualizado sem desconto em dobro na quitação antecipada
-- ---------------------------------------------------------------------------

-- Mesma assinatura e regras de 202610170003; a única mudança é o desconto
-- zerado para installment_kind = 'EARLY_PAYOFF'.
create or replace function gestor_private.calculate_receivable_amount(
  target_installment_id uuid,
  as_of_date date default current_date
)
returns table (
  principal_balance_cents bigint,
  days_late integer,
  days_until_due integer,
  discount_cents bigint,
  late_fee_cents bigint,
  interest_cents bigint,
  correction_cents bigint,
  updated_amount_cents bigint
)
language sql
stable
security definer
set search_path = gestor, gestor_private, extensions
as $$
  with source as (
    select
      greatest(i.original_amount_cents - i.paid_amount_cents, 0)::bigint as principal,
      i.correction_cents as correction,
      i.due_date as due,
      i.installment_kind as kind,
      p.late_fee_basis_points as fee_bp,
      p.daily_interest_basis_points as daily_bp,
      p.late_interest_monthly_basis_points as monthly_bp,
      p.late_interest_mode as mode,
      p.grace_days as grace,
      p.early_payment_discount_basis_points as discount_bp,
      p.early_discount_days_before_due as discount_days
    from gestor.receivable_installments i
    join gestor.receivable_plans p on p.id = i.receivable_plan_id
    where i.id = target_installment_id
  ),
  amounts as (
    select
      s.principal,
      s.correction,
      greatest(s.due - as_of_date, 0)::integer as until_due,
      case
        when s.mode = 'MONTHLY_PRO_RATA' then lc.days_late
        else greatest((as_of_date - s.due) - s.grace, 0)::integer
      end as late_days,
      case
        -- Quitação antecipada já embute o desconto do valor presente.
        when s.kind = 'EARLY_PAYOFF' then 0::bigint
        when s.mode = 'MONTHLY_PRO_RATA' then
          case
            when s.principal > 0
              and s.discount_bp > 0
              and as_of_date <= s.due - s.discount_days
            then gestor_private.round_half_up_div(s.principal::numeric * s.discount_bp, 10000)
            else 0::bigint
          end
        else
          case
            when s.principal > 0
              and greatest(s.due - as_of_date, 0) >= s.discount_days
              and s.discount_bp > 0
            then round((s.principal::numeric * s.discount_bp::numeric) / 10000)::bigint
            else 0::bigint
          end
      end as discount,
      case
        when s.mode = 'MONTHLY_PRO_RATA' then lc.late_fee_cents
        when greatest((as_of_date - s.due) - s.grace, 0) > 0 then
          round((s.principal::numeric * s.fee_bp::numeric) / 10000)::bigint
        else 0::bigint
      end as late_fee,
      case
        when s.mode = 'MONTHLY_PRO_RATA' then lc.late_interest_cents
        when greatest((as_of_date - s.due) - s.grace, 0) > 0 then
          round(
            (
              s.principal::numeric
              * s.daily_bp::numeric
              * greatest((as_of_date - s.due) - s.grace, 0)::numeric
            ) / 10000
          )::bigint
        else 0::bigint
      end as interest
    from source s
    cross join lateral gestor_private.calculate_late_charges(
      s.principal,
      s.due,
      as_of_date,
      s.fee_bp,
      s.monthly_bp,
      s.grace
    ) lc
  )
  select
    a.principal,
    a.late_days,
    a.until_due,
    a.discount,
    a.late_fee,
    a.interest,
    a.correction,
    greatest(a.principal + a.late_fee + a.interest + a.correction - a.discount, 0)::bigint
  from amounts a;
$$;

-- ---------------------------------------------------------------------------
-- 2. Emissão de cobrança aceitando planos STANDALONE_CHARGE
-- ---------------------------------------------------------------------------

-- Mesma lógica de 202610170003 com:
--   * plano STANDALONE_CHARGE: contrato opcional; se houver, não precisa estar
--     ACTIVE/OVERDUE (a dívida avulsa existe por si, ex.: multa após a venda);
--     item da fatura GENERIC_RECEIVABLE (não exige módulo vertical);
--   * parcela EARLY_PAYOFF: descrição "quitação antecipada";
--   * metadados da fatura com plano, tipo de cronograma e tipo de parcela.
create or replace function gestor.command_create_asset_charge(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_installment gestor.receivable_installments%rowtype;
  v_plan gestor.receivable_plans%rowtype;
  v_agreement gestor.asset_agreements%rowtype;
  v_standalone boolean;
  v_invoice_id uuid;
  v_charge_id uuid;
  v_existing_charge gestor.charges%rowtype;
  v_amount bigint;
  v_product_code text;
  v_line_type text;
  v_item_description text;
  v_calc record;
  v_terms jsonb;
begin
  if nullif(input->>'idempotencyKey', '') is null
     or length(input->>'idempotencyKey') < 8 then
    raise exception 'idempotencyKey is required';
  end if;
  if input->>'method' not in ('PIX', 'BOLETO') then
    raise exception 'invalid payment method';
  end if;
  if auth.uid() is not null and auth.role() <> 'service_role'
     and not gestor_private.has_permission(target_org_id, 'finance.write') then
    raise exception 'Finance permission required';
  end if;

  select * into v_existing_charge
  from gestor.charges
  where organization_id = target_org_id
    and idempotency_key = input->>'idempotencyKey';
  if v_existing_charge.id is not null then
    return jsonb_build_object(
      'invoiceId', v_existing_charge.invoice_id,
      'chargeId', v_existing_charge.id,
      'amountCents', v_existing_charge.amount_cents,
      'duplicate', true
    );
  end if;

  select * into v_installment
  from gestor.receivable_installments
  where id = (input->>'installmentId')::uuid
    and organization_id = target_org_id
  for update;
  if v_installment.id is null then raise exception 'installment not found'; end if;

  select * into v_plan
  from gestor.receivable_plans
  where id = v_installment.receivable_plan_id
    and organization_id = target_org_id;
  if v_plan.id is null then
    raise exception 'receivable agreement not found';
  end if;
  v_standalone := v_plan.schedule_type = 'STANDALONE_CHARGE';

  if v_plan.agreement_id is not null then
    select * into v_agreement
    from gestor.asset_agreements
    where id = v_plan.agreement_id
      and organization_id = target_org_id;
  end if;

  if not v_standalone and v_agreement.id is null then
    raise exception 'receivable agreement not found';
  end if;
  if v_standalone and v_plan.agreement_id is not null and v_agreement.id is null then
    raise exception 'receivable agreement not found';
  end if;
  if v_plan.status <> 'ACTIVE'
     or (not v_standalone and v_agreement.status not in ('ACTIVE', 'OVERDUE'))
     or v_installment.status not in ('OPEN', 'OVERDUE', 'PARTIALLY_PAID') then
    raise exception 'receivable is not available for billing';
  end if;

  -- Termos definidos no cadastro do plano; campos enviados precisam coincidir.
  v_terms := gestor_private.assert_charge_terms_match_plan(v_plan.id, input);

  select * into v_calc
  from gestor_private.calculate_receivable_amount(
    v_installment.id,
    coalesce(nullif(input->>'asOfDate', '')::date, current_date)
  );
  v_amount := v_calc.updated_amount_cents;
  if v_amount <= 0 then raise exception 'installment has no open balance'; end if;

  v_product_code := case v_plan.schedule_type
    when 'VEHICLE_SALE' then 'VEHICLE_SALE'
    when 'PROPERTY_RENT' then 'PROPERTY_RENT'
    when 'VEHICLE_RENT' then 'VEHICLE_RENT'
    else 'GENERIC_RECEIVABLE'
  end;
  v_line_type := case v_plan.schedule_type
    when 'VEHICLE_SALE' then 'SALE_INSTALLMENT'
    when 'PROPERTY_RENT' then 'PROPERTY_RENT'
    when 'VEHICLE_RENT' then 'VEHICLE_RENT'
    else 'GENERIC_RECEIVABLE'
  end;
  v_item_description := case
    when v_installment.installment_kind = 'EARLY_PAYOFF' then
      concat_ws(' — ', v_agreement.number, 'quitação antecipada')
    when v_standalone then
      concat_ws(
        ' — ',
        v_agreement.number,
        coalesce(nullif(btrim(v_plan.description), ''), 'Cobrança avulsa'),
        case when coalesce(v_plan.installment_count, 1) > 1
          then concat('parcela ', v_installment.sequence) end
      )
    else concat(v_agreement.number, ' — parcela ', v_installment.sequence)
  end;

  if v_installment.invoice_id is null then
    insert into gestor.invoices (
      organization_id, household_id, counterparty_id, order_id, number, status,
      issue_date, due_date, subtotal_cents, discount_cents, interest_cents,
      fine_cents, total_cents, metadata
    ) values (
      target_org_id, null, v_plan.counterparty_id, null,
      gestor_private.next_number(target_org_id, 'INVOICE'), 'OPEN', current_date,
      coalesce(nullif(input->>'chargeDueDate', '')::date, current_date),
      v_calc.principal_balance_cents + v_calc.correction_cents,
      v_calc.discount_cents, v_calc.interest_cents, v_calc.late_fee_cents,
      v_amount,
      jsonb_build_object(
        'agreementId', v_agreement.id,
        'receivablePlanId', v_plan.id,
        'receivableInstallmentId', v_installment.id,
        'scheduleType', v_plan.schedule_type,
        'installmentKind', v_installment.installment_kind,
        'chargeCategory', v_plan.charge_category,
        'calculationAsOfDate', coalesce(input->>'asOfDate', current_date::text),
        'chargeTerms', v_terms
      )
    ) returning id into v_invoice_id;

    insert into gestor.invoice_items (
      organization_id, invoice_id, product_code, line_type, description,
      quantity, unit_amount_cents, total_amount_cents, pricing_snapshot
    ) values (
      target_org_id, v_invoice_id, v_product_code, v_line_type,
      v_item_description,
      1, v_amount, v_amount,
      jsonb_build_object(
        'principalBalanceCents', v_calc.principal_balance_cents,
        'discountCents', v_calc.discount_cents,
        'lateFeeCents', v_calc.late_fee_cents,
        'interestCents', v_calc.interest_cents,
        'correctionCents', v_calc.correction_cents,
        'updatedAmountCents', v_amount
      )
    );
    update gestor.receivable_installments
    set invoice_id = v_invoice_id,
        updated_amount_snapshot = coalesce(updated_amount_snapshot, '{}'::jsonb)
          || jsonb_build_object(
            'asOfDate', coalesce(input->>'asOfDate', current_date::text),
            'updatedAmountCents', v_amount,
            'lateFeeCents', v_calc.late_fee_cents,
            'interestCents', v_calc.interest_cents,
            'correctionCents', v_calc.correction_cents,
            'discountCents', v_calc.discount_cents
          )
    where id = v_installment.id;
  else
    v_invoice_id := v_installment.invoice_id;
    if exists (
      select 1
      from gestor.invoices
      where id = v_invoice_id
        and status = 'PAID'
    ) then
      raise exception 'invoice already paid';
    end if;

    update gestor.invoices
    set issue_date = current_date,
        due_date = coalesce(nullif(input->>'chargeDueDate', '')::date, current_date),
        subtotal_cents = v_calc.principal_balance_cents + v_calc.correction_cents,
        discount_cents = v_calc.discount_cents,
        interest_cents = v_calc.interest_cents,
        fine_cents = v_calc.late_fee_cents,
        total_cents = v_amount,
        paid_cents = least(paid_cents, v_amount),
        status = case when paid_cents > 0 then 'PARTIALLY_PAID' else 'OPEN' end,
        updated_at = timezone('utc', now())
    where id = v_invoice_id;

    update gestor.invoice_items
    set product_code = v_product_code,
        line_type = v_line_type,
        description = v_item_description,
        quantity = 1,
        unit_amount_cents = v_amount,
        total_amount_cents = v_amount,
        pricing_snapshot = jsonb_build_object(
          'principalBalanceCents', v_calc.principal_balance_cents,
          'discountCents', v_calc.discount_cents,
          'lateFeeCents', v_calc.late_fee_cents,
          'interestCents', v_calc.interest_cents,
          'correctionCents', v_calc.correction_cents,
          'updatedAmountCents', v_amount
        )
    where invoice_id = v_invoice_id;

    if not found then
      insert into gestor.invoice_items (
        organization_id, invoice_id, product_code, line_type, description,
        quantity, unit_amount_cents, total_amount_cents, pricing_snapshot
      ) values (
        target_org_id, v_invoice_id, v_product_code, v_line_type,
        v_item_description,
        1, v_amount, v_amount,
        jsonb_build_object(
          'principalBalanceCents', v_calc.principal_balance_cents,
          'discountCents', v_calc.discount_cents,
          'lateFeeCents', v_calc.late_fee_cents,
          'interestCents', v_calc.interest_cents,
          'correctionCents', v_calc.correction_cents,
          'updatedAmountCents', v_amount
        )
      );
    end if;

    update gestor.receivable_installments
    set updated_amount_snapshot = coalesce(updated_amount_snapshot, '{}'::jsonb)
          || jsonb_build_object(
            'asOfDate', coalesce(input->>'asOfDate', current_date::text),
            'updatedAmountCents', v_amount,
            'lateFeeCents', v_calc.late_fee_cents,
            'interestCents', v_calc.interest_cents,
            'correctionCents', v_calc.correction_cents,
            'discountCents', v_calc.discount_cents
          ),
        updated_at = timezone('utc', now())
    where id = v_installment.id;
  end if;

  select * into v_existing_charge
  from gestor.charges
  where organization_id = target_org_id
    and invoice_id = v_invoice_id
    and method = input->>'method'
    and status in ('CREATED', 'REGISTERED', 'PENDING')
  order by created_at desc
  limit 1;

  if v_existing_charge.id is not null then
    if v_existing_charge.amount_cents = v_amount then
      return jsonb_build_object(
        'invoiceId', v_existing_charge.invoice_id,
        'chargeId', v_existing_charge.id,
        'amountCents', v_existing_charge.amount_cents,
        'chargeTerms', v_terms,
        'duplicate', true
      );
    end if;
    raise exception 'an open charge with a different amount must be reconciled before reissue';
  end if;

  insert into gestor.charges (
    organization_id, invoice_id, provider, idempotency_key, method,
    status, amount_cents, due_date
  ) values (
    target_org_id, v_invoice_id, 'MANUAL', input->>'idempotencyKey',
    input->>'method', 'CREATED', v_amount,
    coalesce(nullif(input->>'chargeDueDate', '')::date, current_date)
  ) returning id into v_charge_id;

  return jsonb_build_object(
    'invoiceId', v_invoice_id,
    'chargeId', v_charge_id,
    'amountCents', v_amount,
    'chargeTerms', v_terms,
    'duplicate', false
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- 3. Diretório do portal de segunda via
-- ---------------------------------------------------------------------------

-- Mesmas colunas de 202609200017 (app_public_payment_directory_v2 depende
-- delas). Cobrança avulsa: contrato opcional e status do contrato ignorado;
-- agreement_type 'STANDALONE_CHARGE'; agreement_number do contrato ou, sem
-- contrato, o número da operação; asset_name com a descrição da cobrança.
-- Parcelas EARLY_PAYOFF entram como qualquer parcela aberta do plano.
create or replace view gestor.app_public_receivable_directory
with (security_invoker = true)
as
select
  i.id as installment_id,
  i.organization_id,
  rp.counterparty_id,
  coalesce(ag.number, op.number, 'Cobrança avulsa')::text as agreement_number,
  case
    when rp.schedule_type = 'STANDALONE_CHARGE' then 'STANDALONE_CHARGE'
    else ag.agreement_type
  end::text as agreement_type,
  case
    when rp.schedule_type = 'STANDALONE_CHARGE' then
      concat_ws(' · ', nullif(btrim(rp.description), ''), a.name)
    else a.name
  end::text as asset_name,
  i.sequence,
  i.due_date,
  i.original_amount_cents,
  i.paid_amount_cents,
  i.status,
  calc.days_late,
  calc.days_until_due,
  calc.discount_cents,
  calc.late_fee_cents,
  calc.interest_cents,
  calc.correction_cents,
  calc.updated_amount_cents
from gestor.receivable_installments i
join gestor.receivable_plans rp on rp.id = i.receivable_plan_id
left join gestor.asset_agreements ag
  on ag.id = rp.agreement_id and ag.organization_id = rp.organization_id
left join gestor.business_assets a
  on a.id = coalesce(rp.asset_id, ag.asset_id) and a.organization_id = rp.organization_id
left join gestor.receivable_operations op
  on op.id = i.operation_id and op.organization_id = i.organization_id
left join lateral gestor_private.calculate_receivable_amount(i.id, current_date) calc on true
where i.status in ('OPEN', 'PARTIALLY_PAID', 'OVERDUE')
  and rp.status = 'ACTIVE'
  and (
    (rp.schedule_type = 'STANDALONE_CHARGE'
      and (rp.agreement_id is null or ag.id is not null))
    or (rp.schedule_type <> 'STANDALONE_CHARGE'
      and ag.status in ('ACTIVE', 'OVERDUE')
      and a.id is not null)
  );

-- ---------------------------------------------------------------------------
-- 4. Permissões (mantêm as de 202610170003)
-- ---------------------------------------------------------------------------

revoke all on function gestor_private.calculate_receivable_amount(uuid, date) from public, anon;
grant execute on function gestor_private.calculate_receivable_amount(uuid, date) to authenticated, service_role;
revoke all on function gestor.command_create_asset_charge(jsonb) from public, anon;
grant execute on function gestor.command_create_asset_charge(jsonb) to authenticated, service_role;

commit;

reset search_path;
