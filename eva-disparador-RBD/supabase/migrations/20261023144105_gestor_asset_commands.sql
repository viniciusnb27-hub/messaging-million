-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200021_asset_commands.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

create or replace function gestor_private.get_idempotent_response(
  target_scope text,
  target_key text,
  target_request jsonb
)
returns jsonb
language plpgsql
stable
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  stored_hash text;
  stored_response jsonb;
  target_hash text := encode(digest(target_request::text, 'sha256'), 'hex');
begin
  select request_hash, response_body
  into stored_hash, stored_response
  from gestor.idempotency_keys
  where scope = target_scope
    and idempotency_key = target_key
    and (expires_at is null or expires_at > timezone('utc', now()))
  limit 1;

  if stored_hash is null then
    return null;
  end if;

  if stored_hash <> target_hash then
    raise exception 'idempotency key reused with a different request';
  end if;

  return stored_response;
end;
$$;

create or replace function gestor_private.save_idempotent_response(
  target_organization_id uuid,
  target_scope text,
  target_key text,
  target_request jsonb,
  target_response jsonb
)
returns void
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
begin
  insert into gestor.idempotency_keys (
    organization_id,
    scope,
    idempotency_key,
    request_hash,
    response_status,
    response_body,
    expires_at
  )
  values (
    target_organization_id,
    target_scope,
    target_key,
    encode(digest(target_request::text, 'sha256'), 'hex'),
    200,
    target_response,
    timezone('utc', now()) + interval '7 days'
  )
  on conflict (scope, idempotency_key) do update
  set response_body = excluded.response_body,
      response_status = excluded.response_status,
      expires_at = excluded.expires_at
  where gestor.idempotency_keys.request_hash = excluded.request_hash;

  if not found then
    raise exception 'idempotency key reused with a different request';
  end if;
end;
$$;

create or replace function gestor.command_create_vehicle_sale(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_scope text := 'asset:create_vehicle_sale';
  v_idempotency_key text := input->>'idempotencyKey';
  v_cached jsonb;
  v_agreement_id uuid;
  v_contract_id uuid;
  v_plan_id uuid;
  v_number text;
  v_contract_number text;
  v_sale_mode text := input->>'saleMode';
  v_sale_price bigint := (input->>'salePriceCents')::bigint;
  v_down_payment bigint := coalesce(nullif(input->>'downPaymentCents', '')::bigint, 0);
  v_principal bigint := (input->>'receivablePrincipalCents')::bigint;
  v_installments integer := coalesce(nullif(input->>'installmentCount', '')::integer, 1);
  v_response jsonb;
  v_asset gestor.business_assets%rowtype;
begin
  if v_idempotency_key is null or length(v_idempotency_key) < 8 then
    raise exception 'idempotencyKey is required';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(v_scope || ':' || v_idempotency_key, 0));
  v_cached := gestor_private.get_idempotent_response(v_scope, v_idempotency_key, input);
  if v_cached is not null then return v_cached; end if;

  if auth.uid() is not null
     and auth.role() <> 'service_role'
     and not gestor_private.has_permission(target_org_id, 'vehicle_sales.write') then
    raise exception 'Vehicle sales permission required';
  end if;

  select * into v_asset
  from gestor.business_assets
  where id = (input->>'assetId')::uuid
    and organization_id = target_org_id
  for update;
  if v_asset.id is null or v_asset.asset_type <> 'VEHICLE' then
    raise exception 'vehicle not found';
  end if;
  if v_asset.status <> 'AVAILABLE' then
    raise exception 'vehicle is not available';
  end if;
  if not exists (
    select 1
    from gestor.counterparties
    where id = (input->>'counterpartyId')::uuid
      and organization_id = target_org_id
      and status = 'ACTIVE'
  ) then
    raise exception 'active counterparty not found';
  end if;
  if nullif(input->>'sellerId', '') is not null and not exists (
    select 1
    from gestor.sellers
    where id = (input->>'sellerId')::uuid
      and organization_id = target_org_id
      and status = 'ACTIVE'
  ) then
    raise exception 'active seller not found';
  end if;

  if v_sale_mode not in ('CASH', 'INSTALLMENT') then raise exception 'invalid sale mode'; end if;
  if v_sale_price <= 0 or v_principal <= 0 then raise exception 'invalid sale values'; end if;
  if v_down_payment < 0 or v_down_payment + v_principal > v_sale_price then
    raise exception 'down payment and principal exceed sale price';
  end if;
  if v_sale_mode = 'CASH' then v_installments := 1; end if;

  v_number := coalesce(nullif(input->>'agreementNumber', ''), gestor_private.next_number(target_org_id, 'VEHICLE_SALE'));

  insert into gestor.asset_agreements (
    organization_id,
    number,
    agreement_type,
    asset_id,
    counterparty_id,
    responsible_seller_id,
    status,
    starts_at,
    total_contract_cents,
    due_day,
    terms_snapshot,
    metadata,
    created_by
  ) values (
    target_org_id,
    v_number,
    'VEHICLE_SALE',
    (input->>'assetId')::uuid,
    (input->>'counterpartyId')::uuid,
    nullif(input->>'sellerId', '')::uuid,
    'AWAITING_SIGNATURE',
    coalesce(nullif(input->>'startsAt', '')::date, current_date),
    v_sale_price,
    extract(day from (input->>'firstDueDate')::date)::integer,
    coalesce(input->'termsSnapshot', '{}'::jsonb),
    coalesce(input->'metadata', '{}'::jsonb),
    auth.uid()
  ) returning id into v_agreement_id;

  insert into gestor.vehicle_sales (
    agreement_id,
    organization_id,
    sale_mode,
    sale_price_cents,
    down_payment_cents,
    financed_principal_cents,
    installment_count,
    first_due_date,
    installment_frequency,
    contract_interest_basis_points,
    delivery_date,
    trade_in_asset_description,
    trade_in_value_cents
  ) values (
    v_agreement_id,
    target_org_id,
    v_sale_mode,
    v_sale_price,
    v_down_payment,
    v_principal,
    v_installments,
    (input->>'firstDueDate')::date,
    coalesce(input->>'frequency', case when v_sale_mode = 'CASH' then 'ONCE' else 'MONTHLY' end),
    coalesce(nullif(input->>'contractInterestBasisPoints', '')::integer, 0),
    nullif(input->>'deliveryDate', '')::date,
    nullif(input->>'tradeInDescription', ''),
    nullif(input->>'tradeInValueCents', '')::bigint
  );

  v_contract_number := gestor_private.next_number(target_org_id, 'CONTRACT');
  insert into gestor.contracts (
    organization_id,
    order_id,
    household_id,
    counterparty_id,
    number,
    contract_type,
    status,
    template_snapshot,
    product_snapshot,
    pricing_snapshot,
    coverage_snapshot
  ) values (
    target_org_id,
    null,
    null,
    (input->>'counterpartyId')::uuid,
    v_contract_number,
    'VEHICLE_SALE',
    'AWAITING_SIGNATURE',
    jsonb_build_object('template', 'vehicle-sale.html', 'legalApproved', false),
    jsonb_build_object('agreementId', v_agreement_id, 'assetId', input->>'assetId'),
    jsonb_build_object(
      'salePriceCents', v_sale_price,
      'downPaymentCents', v_down_payment,
      'receivablePrincipalCents', v_principal,
      'installmentCount', v_installments
    ),
    '{}'::jsonb
  ) returning id into v_contract_id;

  update gestor.asset_agreements
  set contract_id = v_contract_id
  where id = v_agreement_id;

  insert into gestor.receivable_plans (
    organization_id,
    agreement_id,
    counterparty_id,
    schedule_type,
    frequency,
    principal_cents,
    installment_count,
    first_due_date,
    due_day,
    late_fee_basis_points,
    daily_interest_basis_points,
    grace_days,
    early_discount_basis_points,
    early_discount_days_before_due,
    correction_mode,
    correction_reference,
    status,
    terms_snapshot
  ) values (
    target_org_id,
    v_agreement_id,
    (input->>'counterpartyId')::uuid,
    'VEHICLE_SALE',
    coalesce(input->>'frequency', case when v_sale_mode = 'CASH' then 'ONCE' else 'MONTHLY' end),
    v_principal,
    v_installments,
    (input->>'firstDueDate')::date,
    extract(day from (input->>'firstDueDate')::date)::integer,
    coalesce(nullif(input->>'lateFeeBasisPoints', '')::integer, 0),
    coalesce(nullif(input->>'dailyInterestBasisPoints', '')::integer, 0),
    coalesce(nullif(input->>'graceDays', '')::integer, 0),
    coalesce(nullif(input->>'earlyDiscountBasisPoints', '')::integer, 0),
    coalesce(nullif(input->>'earlyDiscountDaysBeforeDue', '')::integer, 0),
    coalesce(input->>'correctionMode', 'NONE'),
    nullif(input->>'correctionReference', ''),
    'DRAFT',
    coalesce(input->'termsSnapshot', '{}'::jsonb)
  ) returning id into v_plan_id;

  perform gestor_private.generate_receivable_installments(v_plan_id);
  update gestor.business_assets set status = 'RESERVED', updated_at = timezone('utc', now()) where id = v_asset.id;

  v_response := jsonb_build_object(
    'agreementId', v_agreement_id,
    'agreementNumber', v_number,
    'contractId', v_contract_id,
    'contractNumber', v_contract_number,
    'receivablePlanId', v_plan_id,
    'installments', v_installments
  );
  perform gestor_private.save_idempotent_response(target_org_id, v_scope, v_idempotency_key, input, v_response);
  return v_response;
end;
$$;

create or replace function gestor.command_create_property_lease(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_scope text := 'asset:create_property_lease';
  v_key text := input->>'idempotencyKey';
  v_cached jsonb;
  v_agreement_id uuid;
  v_contract_id uuid;
  v_plan_id uuid;
  v_number text;
  v_contract_number text;
  v_response jsonb;
  v_rent bigint := (input->>'monthlyRentCents')::bigint;
  v_asset gestor.business_assets%rowtype;
begin
  if v_key is null or length(v_key) < 8 then raise exception 'idempotencyKey is required'; end if;
  perform pg_advisory_xact_lock(hashtextextended(v_scope || ':' || v_key, 0));
  v_cached := gestor_private.get_idempotent_response(v_scope, v_key, input);
  if v_cached is not null then return v_cached; end if;
  if auth.uid() is not null and auth.role() <> 'service_role'
     and not gestor_private.has_permission(target_org_id, 'leases.write') then
    raise exception 'Lease permission required';
  end if;

  select * into v_asset
  from gestor.business_assets
  where id = (input->>'assetId')::uuid
    and organization_id = target_org_id
  for update;
  if v_asset.id is null or v_asset.asset_type <> 'PROPERTY' then
    raise exception 'property not found';
  end if;
  if v_asset.status <> 'AVAILABLE' then
    raise exception 'property is not available';
  end if;
  if not exists (
    select 1
    from gestor.counterparties
    where id = (input->>'counterpartyId')::uuid
      and organization_id = target_org_id
      and status = 'ACTIVE'
  ) then
    raise exception 'active counterparty not found';
  end if;
  if v_rent <= 0 then raise exception 'invalid rent'; end if;

  v_number := coalesce(nullif(input->>'agreementNumber', ''), gestor_private.next_number(target_org_id, 'PROPERTY_LEASE'));
  insert into gestor.asset_agreements (
    organization_id, number, agreement_type, asset_id, counterparty_id,
    status, starts_at, ends_at, recurring_amount_cents, due_day,
    terms_snapshot, metadata, created_by
  ) values (
    target_org_id, v_number, 'PROPERTY_LEASE', (input->>'assetId')::uuid,
    (input->>'counterpartyId')::uuid, 'AWAITING_SIGNATURE',
    (input->>'startsAt')::date, nullif(input->>'endsAt', '')::date,
    v_rent, (input->>'dueDay')::integer,
    coalesce(input->'termsSnapshot', '{}'::jsonb),
    coalesce(input->'metadata', '{}'::jsonb), auth.uid()
  ) returning id into v_agreement_id;

  insert into gestor.property_leases (
    agreement_id, organization_id, monthly_rent_cents, security_deposit_cents,
    guarantee_type, guarantor_counterparty_id, adjustment_mode, adjustment_index,
    adjustment_basis_points, adjustment_anniversary_month, utilities_responsibility
  ) values (
    v_agreement_id, target_org_id, v_rent,
    coalesce(nullif(input->>'securityDepositCents', '')::bigint, 0),
    coalesce(input->>'guaranteeType', 'NONE'),
    nullif(input->>'guarantorCounterpartyId', '')::uuid,
    coalesce(input->>'adjustmentMode', 'MANUAL'),
    nullif(input->>'adjustmentIndex', ''),
    nullif(input->>'adjustmentBasisPoints', '')::integer,
    nullif(input->>'adjustmentAnniversaryMonth', '')::integer,
    coalesce(input->'utilitiesResponsibility', '{}'::jsonb)
  );

  v_contract_number := gestor_private.next_number(target_org_id, 'CONTRACT');
  insert into gestor.contracts (
    organization_id, order_id, household_id, counterparty_id, number,
    contract_type, status, template_snapshot, product_snapshot,
    pricing_snapshot, coverage_snapshot
  ) values (
    target_org_id, null, null, (input->>'counterpartyId')::uuid,
    v_contract_number, 'PROPERTY_LEASE', 'AWAITING_SIGNATURE',
    jsonb_build_object('template', 'property-lease.html', 'legalApproved', false),
    jsonb_build_object('agreementId', v_agreement_id, 'assetId', input->>'assetId'),
    jsonb_build_object('monthlyRentCents', v_rent, 'dueDay', input->>'dueDay'),
    '{}'::jsonb
  ) returning id into v_contract_id;
  update gestor.asset_agreements set contract_id = v_contract_id where id = v_agreement_id;

  insert into gestor.receivable_plans (
    organization_id, agreement_id, counterparty_id, schedule_type, frequency,
    principal_cents, installment_count, first_due_date, due_day,
    late_fee_basis_points, daily_interest_basis_points, grace_days,
    early_discount_basis_points, early_discount_days_before_due,
    correction_mode, correction_reference, status, terms_snapshot
  ) values (
    target_org_id, v_agreement_id, (input->>'counterpartyId')::uuid,
    'PROPERTY_RENT', 'MONTHLY', v_rent, null,
    (input->>'firstDueDate')::date, (input->>'dueDay')::integer,
    coalesce(nullif(input->>'lateFeeBasisPoints', '')::integer, 0),
    coalesce(nullif(input->>'dailyInterestBasisPoints', '')::integer, 0),
    coalesce(nullif(input->>'graceDays', '')::integer, 0),
    coalesce(nullif(input->>'earlyDiscountBasisPoints', '')::integer, 0),
    coalesce(nullif(input->>'earlyDiscountDaysBeforeDue', '')::integer, 0),
    coalesce(input->>'correctionMode', 'INDEX'),
    nullif(input->>'correctionReference', ''), 'DRAFT',
    coalesce(input->'termsSnapshot', '{}'::jsonb)
  ) returning id into v_plan_id;

  insert into gestor.receivable_installments (
    organization_id, receivable_plan_id, sequence, due_date,
    original_amount_cents, status
  ) values (
    target_org_id, v_plan_id, 1, (input->>'firstDueDate')::date, v_rent, 'PLANNED'
  );
  update gestor.business_assets set status = 'RESERVED', updated_at = timezone('utc', now()) where id = v_asset.id;

  v_response := jsonb_build_object(
    'agreementId', v_agreement_id, 'agreementNumber', v_number,
    'contractId', v_contract_id, 'contractNumber', v_contract_number,
    'receivablePlanId', v_plan_id
  );
  perform gestor_private.save_idempotent_response(target_org_id, v_scope, v_key, input, v_response);
  return v_response;
end;
$$;

create or replace function gestor.command_create_vehicle_rental(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_scope text := 'asset:create_vehicle_rental';
  v_key text := input->>'idempotencyKey';
  v_cached jsonb;
  v_agreement_id uuid;
  v_contract_id uuid;
  v_plan_id uuid;
  v_number text;
  v_contract_number text;
  v_response jsonb;
  v_amount bigint := (input->>'rentalAmountCents')::bigint;
  v_frequency text := input->>'frequency';
  v_asset gestor.business_assets%rowtype;
begin
  if v_key is null or length(v_key) < 8 then raise exception 'idempotencyKey is required'; end if;
  perform pg_advisory_xact_lock(hashtextextended(v_scope || ':' || v_key, 0));
  v_cached := gestor_private.get_idempotent_response(v_scope, v_key, input);
  if v_cached is not null then return v_cached; end if;
  if auth.uid() is not null and auth.role() <> 'service_role'
     and not gestor_private.has_permission(target_org_id, 'leases.write') then
    raise exception 'Lease permission required';
  end if;

  select * into v_asset
  from gestor.business_assets
  where id = (input->>'assetId')::uuid
    and organization_id = target_org_id
  for update;
  if v_asset.id is null or v_asset.asset_type <> 'VEHICLE' then
    raise exception 'vehicle not found';
  end if;
  if v_asset.status <> 'AVAILABLE' then
    raise exception 'vehicle is not available';
  end if;
  if not exists (
    select 1
    from gestor.counterparties
    where id = (input->>'counterpartyId')::uuid
      and organization_id = target_org_id
      and status = 'ACTIVE'
  ) then
    raise exception 'active counterparty not found';
  end if;
  if nullif(input->>'driverCounterpartyId', '') is not null and not exists (
    select 1
    from gestor.counterparties
    where id = (input->>'driverCounterpartyId')::uuid
      and organization_id = target_org_id
      and status = 'ACTIVE'
  ) then
    raise exception 'active driver not found';
  end if;
  if v_amount <= 0 or v_frequency not in ('DAILY', 'WEEKLY', 'MONTHLY') then
    raise exception 'invalid rental terms';
  end if;

  v_number := coalesce(nullif(input->>'agreementNumber', ''), gestor_private.next_number(target_org_id, 'VEHICLE_RENTAL'));
  insert into gestor.asset_agreements (
    organization_id, number, agreement_type, asset_id, counterparty_id,
    status, starts_at, ends_at, recurring_amount_cents, due_day,
    terms_snapshot, metadata, created_by
  ) values (
    target_org_id, v_number, 'VEHICLE_RENTAL', (input->>'assetId')::uuid,
    (input->>'counterpartyId')::uuid, 'AWAITING_SIGNATURE',
    (input->>'startsAt')::date, nullif(input->>'endsAt', '')::date,
    v_amount, nullif(input->>'dueDay', '')::integer,
    coalesce(input->'termsSnapshot', '{}'::jsonb),
    coalesce(input->'metadata', '{}'::jsonb), auth.uid()
  ) returning id into v_agreement_id;

  insert into gestor.vehicle_rentals (
    agreement_id, organization_id, driver_counterparty_id, rental_frequency,
    rental_amount_cents, security_deposit_cents, start_mileage,
    mileage_limit_per_period, excess_mileage_amount_cents,
    maintenance_responsibility, insurance_responsibility,
    traffic_fine_responsibility, ride_hailing_platform,
    driver_license_expires_at
  ) values (
    v_agreement_id, target_org_id,
    coalesce(nullif(input->>'driverCounterpartyId', '')::uuid, (input->>'counterpartyId')::uuid),
    v_frequency, v_amount,
    coalesce(nullif(input->>'securityDepositCents', '')::bigint, 0),
    coalesce(nullif(input->>'startMileage', '')::integer, 0),
    nullif(input->>'mileageLimitPerPeriod', '')::integer,
    nullif(input->>'excessMileageAmountCents', '')::bigint,
    coalesce(input->>'maintenanceResponsibility', 'OWNER'),
    coalesce(input->>'insuranceResponsibility', 'OWNER'),
    coalesce(input->>'trafficFineResponsibility', 'DRIVER'),
    nullif(input->>'rideHailingPlatform', ''),
    nullif(input->>'driverLicenseExpiresAt', '')::date
  );

  v_contract_number := gestor_private.next_number(target_org_id, 'CONTRACT');
  insert into gestor.contracts (
    organization_id, order_id, household_id, counterparty_id, number,
    contract_type, status, template_snapshot, product_snapshot,
    pricing_snapshot, coverage_snapshot
  ) values (
    target_org_id, null, null, (input->>'counterpartyId')::uuid,
    v_contract_number, 'VEHICLE_RENTAL', 'AWAITING_SIGNATURE',
    jsonb_build_object('template', 'vehicle-rental.html', 'legalApproved', false),
    jsonb_build_object('agreementId', v_agreement_id, 'assetId', input->>'assetId'),
    jsonb_build_object('rentalAmountCents', v_amount, 'frequency', v_frequency),
    '{}'::jsonb
  ) returning id into v_contract_id;
  update gestor.asset_agreements set contract_id = v_contract_id where id = v_agreement_id;

  insert into gestor.receivable_plans (
    organization_id, agreement_id, counterparty_id, schedule_type, frequency,
    principal_cents, installment_count, first_due_date, due_day,
    late_fee_basis_points, daily_interest_basis_points, grace_days,
    early_discount_basis_points, early_discount_days_before_due,
    correction_mode, correction_reference, status, terms_snapshot
  ) values (
    target_org_id, v_agreement_id, (input->>'counterpartyId')::uuid,
    'VEHICLE_RENT', v_frequency, v_amount, null,
    (input->>'firstDueDate')::date, nullif(input->>'dueDay', '')::integer,
    coalesce(nullif(input->>'lateFeeBasisPoints', '')::integer, 0),
    coalesce(nullif(input->>'dailyInterestBasisPoints', '')::integer, 0),
    coalesce(nullif(input->>'graceDays', '')::integer, 0),
    coalesce(nullif(input->>'earlyDiscountBasisPoints', '')::integer, 0),
    coalesce(nullif(input->>'earlyDiscountDaysBeforeDue', '')::integer, 0),
    coalesce(input->>'correctionMode', 'NONE'),
    nullif(input->>'correctionReference', ''), 'DRAFT',
    coalesce(input->'termsSnapshot', '{}'::jsonb)
  ) returning id into v_plan_id;

  insert into gestor.receivable_installments (
    organization_id, receivable_plan_id, sequence, due_date,
    original_amount_cents, status
  ) values (
    target_org_id, v_plan_id, 1, (input->>'firstDueDate')::date, v_amount, 'PLANNED'
  );
  update gestor.business_assets set status = 'RESERVED', updated_at = timezone('utc', now()) where id = v_asset.id;

  v_response := jsonb_build_object(
    'agreementId', v_agreement_id, 'agreementNumber', v_number,
    'contractId', v_contract_id, 'contractNumber', v_contract_number,
    'receivablePlanId', v_plan_id
  );
  perform gestor_private.save_idempotent_response(target_org_id, v_scope, v_key, input, v_response);
  return v_response;
end;
$$;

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
  v_invoice_id uuid;
  v_charge_id uuid;
  v_existing_charge gestor.charges%rowtype;
  v_amount bigint;
  v_product_code text;
  v_line_type text;
  v_calc record;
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
  select * into v_agreement
  from gestor.asset_agreements
  where id = v_plan.agreement_id
    and organization_id = target_org_id;

  if v_plan.id is null or v_agreement.id is null then
    raise exception 'receivable agreement not found';
  end if;
  if v_plan.status <> 'ACTIVE'
     or v_agreement.status not in ('ACTIVE', 'OVERDUE')
     or v_installment.status not in ('OPEN', 'OVERDUE', 'PARTIALLY_PAID') then
    raise exception 'receivable is not available for billing';
  end if;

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
    else 'VEHICLE_RENT'
  end;
  v_line_type := case v_plan.schedule_type
    when 'VEHICLE_SALE' then 'SALE_INSTALLMENT'
    when 'PROPERTY_RENT' then 'PROPERTY_RENT'
    else 'VEHICLE_RENT'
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
        'receivableInstallmentId', v_installment.id,
        'calculationAsOfDate', coalesce(input->>'asOfDate', current_date::text)
      )
    ) returning id into v_invoice_id;

    insert into gestor.invoice_items (
      organization_id, invoice_id, product_code, line_type, description,
      quantity, unit_amount_cents, total_amount_cents, pricing_snapshot
    ) values (
      target_org_id, v_invoice_id, v_product_code, v_line_type,
      concat(v_agreement.number, ' — parcela ', v_installment.sequence),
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
        updated_amount_snapshot = jsonb_build_object(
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
        description = concat(v_agreement.number, ' — parcela ', v_installment.sequence),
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
        concat(v_agreement.number, ' — parcela ', v_installment.sequence),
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
    set updated_amount_snapshot = jsonb_build_object(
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
    'duplicate', false
  );
end;
$$;

create or replace function gestor.command_record_asset_payment(input jsonb)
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
  v_installment gestor.receivable_installments%rowtype;
  v_plan gestor.receivable_plans%rowtype;
  v_payment_id uuid;
  v_amount bigint := (input->>'amountCents')::bigint;
  v_new_paid bigint;
  v_new_invoice_paid bigint;
  v_charge_paid_total bigint;
begin
  if exists (
    select 1 from gestor.payment_transactions
    where provider_event_id = input->>'providerEventId'
  ) then
    return jsonb_build_object('duplicate', true);
  end if;

  select * into v_charge
  from gestor.charges
  where organization_id = target_org_id
    and provider = input->>'provider'
    and external_id = input->>'externalChargeId'
  for update;
  if v_charge.id is null then raise exception 'charge not found'; end if;

  select * into v_invoice from gestor.invoices where id = v_charge.invoice_id for update;
  select * into v_installment
  from gestor.receivable_installments
  where invoice_id = v_invoice.id
  for update;
  if v_installment.id is null then raise exception 'asset installment not found'; end if;
  select * into v_plan from gestor.receivable_plans where id = v_installment.receivable_plan_id;

  if v_amount <= 0 or v_amount > v_invoice.balance_cents then
    raise exception 'invalid payment amount';
  end if;

  insert into gestor.payment_transactions (
    organization_id, charge_id, provider_event_id, transaction_type,
    amount_cents, occurred_at, provider_payload
  ) values (
    target_org_id, v_charge.id, input->>'providerEventId', 'PAYMENT',
    v_amount, (input->>'paidAt')::timestamptz, coalesce(input->'rawPayload', '{}'::jsonb)
  ) returning id into v_payment_id;

  select coalesce(sum(amount_cents), 0)
  into v_charge_paid_total
  from gestor.payment_transactions
  where charge_id = v_charge.id
    and transaction_type = 'PAYMENT';

  update gestor.charges
  set status = case
        when v_charge_paid_total >= amount_cents then 'PAID'
        else 'PENDING'
      end,
      paid_at = case
        when v_charge_paid_total >= amount_cents
          then (input->>'paidAt')::timestamptz
        else paid_at
      end,
      updated_at = timezone('utc', now())
  where id = v_charge.id;

  v_new_invoice_paid := least(v_invoice.total_cents, v_invoice.paid_cents + v_amount);
  update gestor.invoices
  set paid_cents = v_new_invoice_paid,
      status = case
        when v_new_invoice_paid >= total_cents then 'PAID'
        else 'PARTIALLY_PAID'
      end,
      updated_at = timezone('utc', now())
  where id = v_invoice.id;

  v_new_paid := v_installment.paid_amount_cents + v_amount;
  update gestor.receivable_installments
  set paid_amount_cents = v_new_paid,
      status = case
        when v_new_invoice_paid >= v_invoice.total_cents then 'PAID'
        else 'PARTIALLY_PAID'
      end,
      paid_at = case
        when v_new_invoice_paid >= v_invoice.total_cents
          then (input->>'paidAt')::timestamptz
        else paid_at
      end,
      updated_at = timezone('utc', now())
  where id = v_installment.id;

  if not exists (
    select 1 from gestor.receivable_installments ri
    where ri.receivable_plan_id = v_plan.id
      and ri.status not in ('PAID', 'CANCELLED', 'RENEGOTIATED')
  ) and v_plan.installment_count is not null then
    update gestor.receivable_plans set status = 'COMPLETED' where id = v_plan.id;
    update gestor.asset_agreements
    set status = 'COMPLETED', updated_at = timezone('utc', now())
    where id = v_plan.agreement_id and agreement_type = 'VEHICLE_SALE';
  end if;

  return jsonb_build_object(
    'duplicate', false,
    'paymentTransactionId', v_payment_id,
    'installmentId', v_installment.id,
    'invoiceId', v_invoice.id,
    'paidAmountCents', v_amount
  );
end;
$$;

revoke all on function gestor_private.get_idempotent_response(text, text, jsonb) from public, anon;
revoke all on function gestor_private.save_idempotent_response(uuid, text, text, jsonb, jsonb) from public, anon;
revoke all on function gestor.command_create_vehicle_sale(jsonb) from public, anon;
revoke all on function gestor.command_create_property_lease(jsonb) from public, anon;
revoke all on function gestor.command_create_vehicle_rental(jsonb) from public, anon;
revoke all on function gestor.command_create_asset_charge(jsonb) from public, anon;
revoke all on function gestor.command_record_asset_payment(jsonb) from public, anon;

grant execute on function gestor_private.get_idempotent_response(text, text, jsonb) to service_role;
grant execute on function gestor_private.save_idempotent_response(uuid, text, text, jsonb, jsonb) to service_role;
grant execute on function gestor.command_create_vehicle_sale(jsonb) to authenticated, service_role;
grant execute on function gestor.command_create_property_lease(jsonb) to authenticated, service_role;
grant execute on function gestor.command_create_vehicle_rental(jsonb) to authenticated, service_role;
grant execute on function gestor.command_create_asset_charge(jsonb) to authenticated, service_role;
grant execute on function gestor.command_record_asset_payment(jsonb) to service_role;

commit;

reset search_path;
