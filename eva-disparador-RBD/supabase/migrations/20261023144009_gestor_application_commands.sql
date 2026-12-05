-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609190009_application_commands.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

create or replace function gestor.command_create_order(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  order_id uuid;
  order_number text;
  item jsonb;
  order_item_id uuid;
  contract_id uuid;
  contract_number text;
  subscription_id uuid;
  contract_ids jsonb := '[]'::jsonb;
  subscription_ids jsonb := '[]'::jsonb;
  product_snapshot jsonb;
begin
  if auth.uid() is not null
     and auth.role() <> 'service_role'
     and not gestor_private.has_permission(target_org_id, 'sales.write') then
    raise exception 'Sales permission required';
  end if;

  if jsonb_array_length(coalesce(input->'items', '[]'::jsonb)) = 0 then
    raise exception 'Order requires at least one item';
  end if;

  order_number := gestor_private.next_number(target_org_id, 'ORDER');

  insert into gestor.orders (
    organization_id,
    proposal_id,
    sales_intent_id,
    household_id,
    seller_id,
    offer_id,
    number,
    status,
    correlation_id,
    source,
    pricing_snapshot,
    total_first_cycle_cents,
    recurring_total_cents
  ) values (
    target_org_id,
    nullif(input->>'proposalId', '')::uuid,
    nullif(input->>'salesIntentId', '')::uuid,
    (input->>'householdId')::uuid,
    nullif(input->>'sellerId', '')::uuid,
    (input->>'offerId')::uuid,
    order_number,
    'AWAITING_SIGNATURE',
    (input->>'correlationId')::uuid,
    input->>'source',
    input->'pricingSnapshot',
    (input->>'totalFirstCycleCents')::bigint,
    (input->>'recurringTotalCents')::bigint
  ) returning id into order_id;

  for item in select value from jsonb_array_elements(input->'items')
  loop
    insert into gestor.order_items (
      organization_id,
      order_id,
      product_id,
      product_version_id,
      pricing_rule_id,
      product_code,
      status,
      pricing_snapshot,
      first_cycle_cents,
      recurring_cents
    ) values (
      target_org_id,
      order_id,
      (item->>'productId')::uuid,
      (item->>'productVersionId')::uuid,
      (item->>'pricingRuleId')::uuid,
      item->>'productCode',
      'PENDING',
      item->'pricingSnapshot',
      (item->>'firstCycleCents')::bigint,
      (item->>'recurringCents')::bigint
    ) returning id into order_item_id;

    contract_number := gestor_private.next_number(target_org_id, 'CONTRACT');
    product_snapshot := jsonb_build_object(
      'productId', item->>'productId',
      'productVersionId', item->>'productVersionId',
      'pricingRuleId', item->>'pricingRuleId',
      'productCode', item->>'productCode'
    );

    insert into gestor.contracts (
      organization_id,
      order_id,
      order_item_id,
      household_id,
      number,
      contract_type,
      status,
      template_snapshot,
      product_snapshot,
      pricing_snapshot,
      coverage_snapshot
    ) values (
      target_org_id,
      order_id,
      order_item_id,
      (input->>'householdId')::uuid,
      contract_number,
      item->>'productCode',
      'AWAITING_SIGNATURE',
      jsonb_build_object('pendingLegalTemplate', true),
      product_snapshot,
      item->'pricingSnapshot',
      coalesce(item->'coverageSnapshot', '{}'::jsonb)
    ) returning id into contract_id;

    insert into gestor.subscriptions (
      organization_id,
      order_item_id,
      contract_id,
      household_id,
      product_id,
      product_version_id,
      product_code,
      status,
      recurring_amount_cents,
      snapshot
    ) values (
      target_org_id,
      order_item_id,
      contract_id,
      (input->>'householdId')::uuid,
      (item->>'productId')::uuid,
      (item->>'productVersionId')::uuid,
      item->>'productCode',
      'PENDING_SIGNATURE',
      (item->>'recurringCents')::bigint,
      product_snapshot || jsonb_build_object('pricing', item->'pricingSnapshot')
    ) returning id into subscription_id;

    contract_ids := contract_ids || jsonb_build_array(contract_id);
    subscription_ids := subscription_ids || jsonb_build_array(subscription_id);
  end loop;

  if nullif(input->>'salesIntentId', '') is not null then
    update gestor.sales_intents
    set status = 'CONVERTED'
    where id = (input->>'salesIntentId')::uuid
      and sales_intents.organization_id = target_org_id;
  end if;

  return jsonb_build_object(
    'id', order_id,
    'number', order_number,
    'contractIds', contract_ids,
    'subscriptionIds', subscription_ids,
    'correlationId', input->>'correlationId'
  );
end;
$$;

create or replace function gestor.command_create_billing(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  order_id uuid := (input->>'orderId')::uuid;
  invoice_id uuid;
  invoice_number text;
  charge_id uuid;
  line jsonb;
  allocation jsonb;
  order_item_id uuid;
  invoice_item_id uuid;
  split_rule_id uuid;
  line_type text;
  quote jsonb := input->'quote';
begin
  if auth.uid() is not null
     and auth.role() <> 'service_role'
     and not gestor_private.has_permission(target_org_id, 'finance.write') then
    raise exception 'Finance permission required';
  end if;

  invoice_number := gestor_private.next_number(target_org_id, 'INVOICE');

  insert into gestor.invoices (
    organization_id,
    household_id,
    order_id,
    number,
    status,
    issue_date,
    due_date,
    subtotal_cents,
    discount_cents,
    total_cents
  ) values (
    target_org_id,
    (input->>'householdId')::uuid,
    order_id,
    invoice_number,
    'OPEN',
    current_date,
    (input->>'dueDate')::date,
    (quote->>'grandFirstCycleCents')::bigint,
    abs(least((quote->>'discountTotalCents')::bigint, 0)),
    (quote->>'grandFirstCycleCents')::bigint
  ) returning id into invoice_id;

  for line in select value from jsonb_array_elements(quote->'lines')
  loop
    select oi.id into order_item_id
    from gestor.order_items oi
    where oi.order_id = order_id
      and oi.product_code = line->>'productCode'
    order by oi.created_at
    limit 1;

    line_type := case
      when upper(line->>'componentCode') like '%ADHESION%' then 'ADHESION'
      when upper(line->>'componentCode') like '%MAINTENANCE%' then 'MAINTENANCE'
      when line->>'productCode' = 'TELEMEDICINE' then 'TELEMEDICINE'
      when line->>'cadence' = 'DISCOUNT' then 'DISCOUNT'
      when line->>'cadence' = 'INSTALLMENT' then 'INSTALLMENT'
      else 'ADDON'
    end;

    insert into gestor.invoice_items (
      organization_id,
      invoice_id,
      order_item_id,
      subscription_id,
      product_code,
      line_type,
      description,
      quantity,
      unit_amount_cents,
      total_amount_cents,
      pricing_snapshot
    ) values (
      target_org_id,
      invoice_id,
      order_item_id,
      (select s.id from gestor.subscriptions s where s.order_item_id = order_item_id),
      line->>'productCode',
      line_type,
      coalesce(line->>'label', line->>'componentCode'),
      (line->>'quantity')::integer,
      (line->>'unitAmountCents')::bigint,
      case
        when line->>'cadence' = 'INSTALLMENT'
          then (line->>'totalAmountCents')::bigint / greatest((line->>'installments')::integer, 1)
        else (line->>'totalAmountCents')::bigint
      end,
      line
    );
  end loop;

  insert into gestor.charges (
    organization_id,
    invoice_id,
    provider,
    idempotency_key,
    method,
    status,
    amount_cents,
    due_date
  ) values (
    target_org_id,
    invoice_id,
    'MANUAL',
    input->>'idempotencyKey',
    input->>'method',
    'CREATED',
    (quote->>'grandFirstCycleCents')::bigint,
    (input->>'dueDate')::date
  ) returning id into charge_id;

  for allocation in select value from jsonb_array_elements(input->'allocations')
  loop
    select sr.id into split_rule_id
    from gestor.split_rules sr
    where sr.organization_id = target_org_id
      and sr.product_code = allocation->>'productCode'
      and sr.version = (allocation->>'ruleVersion')::integer
      and sr.status = 'ACTIVE'
      and sr.effective_from <= current_date
      and (sr.effective_to is null or sr.effective_to >= current_date)
    order by sr.effective_from desc
    limit 1;

    if split_rule_id is null then
      raise exception 'Active split rule not found for product % version %',
        allocation->>'productCode', allocation->>'ruleVersion';
    end if;

    select ii.id into invoice_item_id
    from gestor.invoice_items ii
    where ii.invoice_id = invoice_id
      and ii.product_code = allocation->>'productCode'
    order by ii.created_at
    limit 1;

    insert into gestor.charge_split_allocations (
      organization_id,
      charge_id,
      invoice_item_id,
      split_rule_id,
      split_rule_version,
      product_code,
      recipient_code,
      amount_cents,
      status
    ) values (
      target_org_id,
      charge_id,
      invoice_item_id,
      split_rule_id,
      (allocation->>'ruleVersion')::integer,
      allocation->>'productCode',
      allocation->>'recipientCode',
      (allocation->>'amountCents')::bigint,
      'EXPECTED'
    );
  end loop;

  update gestor.orders set status = 'AWAITING_PAYMENT' where id = order_id;
  update gestor.contracts
  set status = case when status = 'SIGNED' then 'AWAITING_FIRST_PAYMENT' else status end
  where gestor.contracts.order_id = order_id;

  return jsonb_build_object(
    'invoiceId', invoice_id,
    'chargeId', charge_id,
    'chargeAmountCents', quote->>'grandFirstCycleCents',
    'idempotencyKey', input->>'idempotencyKey'
  );
end;
$$;

create or replace function gestor.command_mark_contract_signed(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  envelope gestor.signature_envelopes%rowtype;
  contract_row gestor.contracts%rowtype;
  already_exists boolean;
begin
  select exists(
    select 1 from gestor.signature_events
    where provider_event_id = input->>'providerEventId'
  ) into already_exists;

  select * into envelope
  from gestor.signature_envelopes
  where organization_id = (input->>'organizationId')::uuid
    and external_id = input->>'externalEnvelopeId'
  for update;

  if envelope.id is null then
    raise exception 'Signature envelope not found';
  end if;

  select * into contract_row from gestor.contracts where id = envelope.contract_id;

  if already_exists then
    return jsonb_build_object(
      'contractId', contract_row.id,
      'orderId', contract_row.order_id,
      'correlationId', (select correlation_id from gestor.orders where id = contract_row.order_id),
      'duplicate', true
    );
  end if;

  insert into gestor.signature_events (
    organization_id,
    envelope_id,
    provider_event_id,
    event_type,
    occurred_at,
    payload
  ) values (
    (input->>'organizationId')::uuid,
    envelope.id,
    input->>'providerEventId',
    'ENVELOPE_SIGNED',
    (input->>'signedAt')::timestamptz,
    input->'payload'
  );

  update gestor.signature_envelopes
  set status = 'SIGNED', signed_at = (input->>'signedAt')::timestamptz
  where id = envelope.id;

  update gestor.contracts
  set status = 'SIGNED', signed_at = (input->>'signedAt')::timestamptz
  where id = envelope.contract_id;

  update gestor.subscriptions
  set status = 'PENDING_PAYMENT'
  where contract_id = envelope.contract_id
    and status = 'PENDING_SIGNATURE';

  if not exists (
    select 1 from gestor.contracts c
    where c.order_id = contract_row.order_id
      and c.status not in ('SIGNED', 'AWAITING_FIRST_PAYMENT', 'ACTIVE')
  ) then
    update gestor.orders set status = 'AWAITING_PAYMENT' where id = contract_row.order_id;
  end if;

  return jsonb_build_object(
    'contractId', contract_row.id,
    'orderId', contract_row.order_id,
    'correlationId', (select correlation_id from gestor.orders where id = contract_row.order_id),
    'duplicate', false
  );
end;
$$;

create or replace function gestor.command_record_payment_confirmation(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  charge_row gestor.charges%rowtype;
  invoice_row gestor.invoices%rowtype;
  order_row gestor.orders%rowtype;
  payment_id uuid;
  duplicate boolean := false;
  paid_amount bigint := (input->>'amountCents')::bigint;
  subscription_row gestor.subscriptions%rowtype;
  order_item_row gestor.order_items%rowtype;
  commission_rule_row gestor.commission_rules%rowtype;
  commission_amount bigint;
  commission_status text;
  commission_id uuid;
  activated jsonb := '[]'::jsonb;
  commissions jsonb := '[]'::jsonb;
begin
  if exists (
    select 1 from gestor.payment_transactions
    where provider_event_id = input->>'providerEventId'
  ) then
    return jsonb_build_object(
      'duplicate', true,
      'newlyActiveSubscriptions', '[]'::jsonb,
      'commissions', '[]'::jsonb
    );
  end if;

  select * into charge_row
  from gestor.charges
  where organization_id = (input->>'organizationId')::uuid
    and provider = input->>'provider'
    and external_id = input->>'externalChargeId'
  for update;

  if charge_row.id is null then
    raise exception 'Charge not found for external id';
  end if;

  if paid_amount <= 0 or paid_amount > charge_row.amount_cents then
    raise exception 'Invalid payment amount';
  end if;

  select * into invoice_row from gestor.invoices where id = charge_row.invoice_id for update;
  select * into order_row from gestor.orders where id = invoice_row.order_id for update;

  insert into gestor.payment_transactions (
    organization_id,
    charge_id,
    provider_event_id,
    transaction_type,
    amount_cents,
    occurred_at,
    provider_payload
  ) values (
    (input->>'organizationId')::uuid,
    charge_row.id,
    input->>'providerEventId',
    'PAYMENT',
    paid_amount,
    (input->>'paidAt')::timestamptz,
    input->'rawPayload'
  ) returning id into payment_id;

  update gestor.charges
  set status = 'PAID', paid_at = (input->>'paidAt')::timestamptz
  where id = charge_row.id;

  update gestor.invoices
  set paid_cents = least(total_cents, paid_cents + paid_amount),
      status = case
        when paid_cents + paid_amount >= total_cents then 'PAID'
        else 'PARTIALLY_PAID'
      end
  where id = invoice_row.id;

  for subscription_row in
    select * from gestor.subscriptions where order_item_id in (
      select id from gestor.order_items where order_id = order_row.id
    )
    for update
  loop
    update gestor.contracts
    set status = 'ACTIVE', active_at = coalesce(active_at, (input->>'paidAt')::timestamptz)
    where id = subscription_row.contract_id
      and status in ('SIGNED', 'AWAITING_FIRST_PAYMENT');

    update gestor.subscriptions
    set status = case
          when product_code = 'TELEMEDICINE' then 'PROVISIONING'
          when waiting_period_ends_at is not null and waiting_period_ends_at > current_date then 'WAITING_CARENCY'
          else 'ACTIVE'
        end,
        starts_at = coalesce(starts_at, current_date)
    where id = subscription_row.id;

    activated := activated || jsonb_build_array(jsonb_build_object(
      'id', subscription_row.id,
      'productCode', subscription_row.product_code,
      'status', case
        when subscription_row.product_code = 'TELEMEDICINE' then 'PROVISIONING'
        when subscription_row.waiting_period_ends_at is not null and subscription_row.waiting_period_ends_at > current_date then 'WAITING_CARENCY'
        else 'ACTIVE'
      end
    ));
  end loop;

  if order_row.seller_id is not null then
    for order_item_row in select * from gestor.order_items where order_id = order_row.id
    loop
      select * into commission_rule_row
      from gestor.commission_rules cr
      where cr.organization_id = order_row.organization_id
        and cr.product_code = order_item_row.product_code
        and cr.status = 'ACTIVE'
        and cr.effective_from <= current_date
        and (cr.effective_to is null or cr.effective_to >= current_date)
      order by cr.version desc
      limit 1;

      if commission_rule_row.id is not null then
        commission_amount := case
          when commission_rule_row.mode = 'FIXED'
            then commission_rule_row.fixed_amount_cents
          else ((order_item_row.first_cycle_cents * commission_rule_row.basis_points)::numeric / 10000)::bigint
        end;
        commission_status := case
          when commission_rule_row.validation_days = 0 then 'ELIGIBLE'
          else 'AWAITING_ELIGIBILITY'
        end;

        insert into gestor.commission_entries (
          organization_id,
          seller_id,
          order_item_id,
          payment_transaction_id,
          commission_rule_id,
          product_code,
          amount_cents,
          status,
          eligible_at,
          rule_snapshot
        ) values (
          order_row.organization_id,
          order_row.seller_id,
          order_item_row.id,
          payment_id,
          commission_rule_row.id,
          order_item_row.product_code,
          commission_amount,
          commission_status,
          (input->>'paidAt')::timestamptz + make_interval(days => commission_rule_row.validation_days),
          jsonb_build_object(
            'ruleId', commission_rule_row.id,
            'version', commission_rule_row.version,
            'mode', commission_rule_row.mode,
            'basis', commission_rule_row.basis,
            'fixedAmountCents', commission_rule_row.fixed_amount_cents,
            'basisPoints', commission_rule_row.basis_points,
            'reverseOnRefund', commission_rule_row.reverse_on_refund
          )
        ) returning id into commission_id;

        commissions := commissions || jsonb_build_array(jsonb_build_object(
          'id', commission_id,
          'sellerId', order_row.seller_id,
          'orderItemId', order_item_row.id,
          'paymentId', payment_id,
          'productCode', order_item_row.product_code,
          'amountCents', commission_amount::text,
          'status', commission_status,
          'eligibleAt', ((input->>'paidAt')::timestamptz + make_interval(days => commission_rule_row.validation_days)),
          'ruleSnapshot', jsonb_build_object(
            'ruleId', commission_rule_row.id,
            'version', commission_rule_row.version,
            'mode', commission_rule_row.mode,
            'basis', commission_rule_row.basis,
            'reverseOnRefund', commission_rule_row.reverse_on_refund
          )
        ));
      end if;
    end loop;
  end if;

  update gestor.orders
  set status = case
    when exists (
      select 1 from gestor.subscriptions s
      join gestor.order_items oi on oi.id = s.order_item_id
      where oi.order_id = order_row.id
        and s.status in ('PROVISIONING', 'WAITING_CARENCY', 'PENDING_PAYMENT')
    ) then 'PARTIALLY_ACTIVE'
    else 'ACTIVE'
  end
  where id = order_row.id;

  return jsonb_build_object(
    'duplicate', duplicate,
    'chargeId', charge_row.id,
    'orderId', order_row.id,
    'correlationId', order_row.correlation_id,
    'newlyActiveSubscriptions', activated,
    'commissions', commissions
  );
end;
$$;

grant execute on function gestor.command_create_order(jsonb) to authenticated, service_role;
grant execute on function gestor.command_create_billing(jsonb) to authenticated, service_role;
grant execute on function gestor.command_mark_contract_signed(jsonb) to service_role;
grant execute on function gestor.command_record_payment_confirmation(jsonb) to service_role;

commit;

reset search_path;
