-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200041_universal_charge_commands.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

alter table gestor.invoice_items drop constraint if exists invoice_items_product_code_check;
alter table gestor.invoice_items add constraint invoice_items_product_code_check
check (product_code in (
  'FUNERAL','TELEMEDICINE','VEHICLE_SALE','PROPERTY_RENT','VEHICLE_RENT','GENERIC_RECEIVABLE'
));

alter table gestor.invoice_items drop constraint if exists invoice_items_line_type_check;
alter table gestor.invoice_items add constraint invoice_items_line_type_check
check (line_type in (
  'ADHESION','INSTALLMENT','MAINTENANCE','TELEMEDICINE','ADDON','DISCOUNT','ADJUSTMENT',
  'SALE_INSTALLMENT','PROPERTY_RENT','VEHICLE_RENT','EXPENSE_REIMBURSEMENT','GENERIC_RECEIVABLE'
));

create or replace function gestor.command_create_universal_charge(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_obligation gestor.receivable_obligations%rowtype;
  v_agreement gestor.billing_agreements%rowtype;
  v_account gestor.customer_accounts%rowtype;
  v_invoice_id uuid;
  v_invoice_item_id uuid;
  v_charge_id uuid;
  v_existing gestor.charges%rowtype;
  v_adjustments bigint;
  v_base bigint;
  v_days_late integer;
  v_late_fee bigint;
  v_interest bigint;
  v_total bigint;
  v_product_code text := 'GENERIC_RECEIVABLE';
  v_line_type text := 'GENERIC_RECEIVABLE';
begin
  if nullif(input->>'idempotencyKey','') is null or length(input->>'idempotencyKey') < 8 then
    raise exception 'idempotencyKey is required';
  end if;
  if input->>'method' not in ('PIX','BOLETO') then raise exception 'invalid payment method'; end if;
  if auth.uid() is not null and auth.role() <> 'service_role'
     and not gestor_private.has_permission(target_org_id,'finance.write') then
    raise exception 'Finance permission required';
  end if;

  select * into v_existing from gestor.charges
  where organization_id=target_org_id and idempotency_key=input->>'idempotencyKey';
  if v_existing.id is not null then
    return jsonb_build_object('invoiceId',v_existing.invoice_id,'chargeId',v_existing.id,'amountCents',v_existing.amount_cents,'duplicate',true);
  end if;

  select * into v_obligation
  from gestor.receivable_obligations
  where id=(input->>'receivableObligationId')::uuid and organization_id=target_org_id
  for update;
  if v_obligation.id is null then raise exception 'receivable obligation not found'; end if;
  if v_obligation.status not in ('OPEN','OVERDUE','PARTIALLY_PAID') then raise exception 'receivable is not open'; end if;

  select * into v_agreement from gestor.billing_agreements
  where id=v_obligation.billing_agreement_id and organization_id=target_org_id;
  if v_agreement.id is null or v_agreement.status not in ('ACTIVE','SUSPENDED') then raise exception 'billing agreement unavailable'; end if;

  select * into v_account from gestor.customer_accounts
  where id=v_agreement.customer_account_id and organization_id=target_org_id;
  if v_account.id is null then raise exception 'customer account not found'; end if;

  select coalesce(sum(amount_cents),0)::bigint into v_adjustments
  from gestor.receivable_adjustments where receivable_obligation_id=v_obligation.id;
  v_base := greatest(v_obligation.original_amount_cents + v_obligation.correction_cents + v_adjustments - v_obligation.paid_amount_cents - v_obligation.waived_amount_cents,0);
  v_days_late := greatest(coalesce(nullif(input->>'asOfDate','')::date,current_date) - v_obligation.due_date - v_agreement.grace_days,0);
  v_late_fee := case when v_days_late > 0 then round(v_base * v_agreement.late_fee_basis_points / 10000.0)::bigint else 0 end;
  v_interest := case when v_days_late > 0 then round(v_base * v_agreement.daily_interest_basis_points * v_days_late / 10000.0)::bigint else 0 end;
  v_total := v_base + v_late_fee + v_interest;
  if v_total <= 0 then raise exception 'receivable has no open balance'; end if;

  if v_agreement.subscription_id is not null then
    select p.code into v_product_code
    from gestor.subscriptions s join gestor.products p on p.id=s.product_id
    where s.id=v_agreement.subscription_id;
    v_line_type := case when v_product_code='TELEMEDICINE' then 'TELEMEDICINE' else 'INSTALLMENT' end;
  elsif v_agreement.asset_agreement_id is not null then
    select case aa.agreement_type when 'VEHICLE_SALE' then 'VEHICLE_SALE' when 'PROPERTY_LEASE' then 'PROPERTY_RENT' else 'VEHICLE_RENT' end,
           case aa.agreement_type when 'VEHICLE_SALE' then 'SALE_INSTALLMENT' when 'PROPERTY_LEASE' then 'PROPERTY_RENT' else 'VEHICLE_RENT' end
    into v_product_code,v_line_type
    from gestor.asset_agreements aa where aa.id=v_agreement.asset_agreement_id;
  end if;

  if v_obligation.invoice_id is null then
    insert into gestor.invoices (
      organization_id,household_id,counterparty_id,customer_account_id,number,status,
      issue_date,due_date,subtotal_cents,discount_cents,interest_cents,fine_cents,total_cents,metadata
    ) values (
      target_org_id,v_account.household_id,v_account.counterparty_id,v_account.id,
      gestor_private.next_number(target_org_id,'INVOICE'),'OPEN',current_date,
      coalesce(nullif(input->>'chargeDueDate','')::date,current_date),
      v_base,0,v_interest,v_late_fee,v_total,
      jsonb_build_object('billingAgreementId',v_agreement.id,'receivableObligationId',v_obligation.id,'asOfDate',coalesce(input->>'asOfDate',current_date::text))
    ) returning id into v_invoice_id;

    insert into gestor.invoice_items (
      organization_id,invoice_id,product_code,line_type,description,quantity,
      unit_amount_cents,total_amount_cents,pricing_snapshot,receivable_obligation_id
    ) values (
      target_org_id,v_invoice_id,coalesce(v_product_code,'GENERIC_RECEIVABLE'),coalesce(v_line_type,'GENERIC_RECEIVABLE'),
      concat(v_agreement.number,' — ',v_obligation.description),1,v_total,v_total,
      jsonb_build_object('baseCents',v_base,'lateFeeCents',v_late_fee,'interestCents',v_interest,'updatedAmountCents',v_total),
      v_obligation.id
    ) returning id into v_invoice_item_id;

    update gestor.receivable_obligations set invoice_id=v_invoice_id,invoice_item_id=v_invoice_item_id,updated_at=timezone('utc',now()) where id=v_obligation.id;
  else
    v_invoice_id := v_obligation.invoice_id;
    update gestor.invoices
    set issue_date=current_date,due_date=coalesce(nullif(input->>'chargeDueDate','')::date,current_date),
        subtotal_cents=v_base,discount_cents=0,interest_cents=v_interest,fine_cents=v_late_fee,total_cents=v_total,
        status=case when paid_cents>0 then 'PARTIALLY_PAID' else 'OPEN' end,
        updated_at=timezone('utc',now())
    where id=v_invoice_id and status<>'PAID';
    if not found then raise exception 'invoice already paid or unavailable'; end if;
    update gestor.invoice_items
    set unit_amount_cents=v_total,total_amount_cents=v_total,
        pricing_snapshot=jsonb_build_object('baseCents',v_base,'lateFeeCents',v_late_fee,'interestCents',v_interest,'updatedAmountCents',v_total)
    where receivable_obligation_id=v_obligation.id
    returning id into v_invoice_item_id;
  end if;

  select * into v_existing from gestor.charges
  where organization_id=target_org_id and invoice_id=v_invoice_id and method=input->>'method'
    and status in ('CREATED','REGISTERED','PENDING')
  order by created_at desc limit 1;
  if v_existing.id is not null then
    if v_existing.amount_cents=v_total then
      return jsonb_build_object('invoiceId',v_invoice_id,'chargeId',v_existing.id,'amountCents',v_total,'duplicate',true);
    end if;
    raise exception 'open charge with different amount requires reconciliation';
  end if;

  insert into gestor.charges (
    organization_id,invoice_id,provider,idempotency_key,method,status,amount_cents,due_date
  ) values (
    target_org_id,v_invoice_id,'MANUAL',input->>'idempotencyKey',input->>'method','CREATED',v_total,
    coalesce(nullif(input->>'chargeDueDate','')::date,current_date)
  ) returning id into v_charge_id;

  return jsonb_build_object('invoiceId',v_invoice_id,'invoiceItemId',v_invoice_item_id,'chargeId',v_charge_id,'amountCents',v_total,'duplicate',false);
end;
$$;

create or replace function gestor.command_record_universal_payment(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_charge gestor.charges%rowtype;
  v_invoice gestor.invoices%rowtype;
  v_item gestor.invoice_items%rowtype;
  v_obligation gestor.receivable_obligations%rowtype;
  v_payment_id uuid;
  v_amount bigint := (input->>'amountCents')::bigint;
  v_new_paid bigint;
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

  insert into gestor.payment_transactions (
    organization_id,charge_id,provider_event_id,transaction_type,amount_cents,occurred_at,provider_payload
  ) values (
    target_org_id,v_charge.id,input->>'providerEventId','PAYMENT',v_amount,(input->>'paidAt')::timestamptz,coalesce(input->'rawPayload','{}'::jsonb)
  ) returning id into v_payment_id;

  v_new_paid := v_invoice.paid_cents + v_amount;
  update gestor.invoices set paid_cents=v_new_paid,status=case when v_new_paid>=total_cents then 'PAID' else 'PARTIALLY_PAID' end,updated_at=timezone('utc',now()) where id=v_invoice.id;
  update gestor.charges set status=case when v_amount>=amount_cents then 'PAID' else status end,paid_at=coalesce(paid_at,(input->>'paidAt')::timestamptz),updated_at=timezone('utc',now()) where id=v_charge.id;
  perform gestor_private.allocate_payment_waterfall(target_org_id,v_payment_id,v_obligation.billing_agreement_id,v_amount);

  return jsonb_build_object('duplicate',false,'paymentTransactionId',v_payment_id,'invoiceId',v_invoice.id,'receivableObligationId',v_obligation.id);
end;
$$;

revoke all on function gestor.command_create_universal_charge(jsonb) from public,anon;
revoke all on function gestor.command_record_universal_payment(jsonb) from public,anon,authenticated;
grant execute on function gestor.command_create_universal_charge(jsonb) to authenticated,service_role;
grant execute on function gestor.command_record_universal_payment(jsonb) to service_role;

commit;

reset search_path;
