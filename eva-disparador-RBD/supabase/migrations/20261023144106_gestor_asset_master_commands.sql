-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200022_asset_master_commands.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

alter table gestor.counterparties
  add column if not exists external_reference text;
alter table gestor.business_assets
  add column if not exists external_reference text;

create unique index if not exists counterparties_external_reference_unique
  on gestor.counterparties(organization_id, external_reference)
  where external_reference is not null;

create unique index if not exists business_assets_external_reference_unique
  on gestor.business_assets(organization_id, external_reference)
  where external_reference is not null;

create or replace function gestor.command_upsert_counterparty(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_scope text := 'asset:upsert_counterparty';
  v_key text := input->>'idempotencyKey';
  v_cached jsonb;
  v_party_type text := input->>'partyType';
  v_identifier_type text := input->>'identifierType';
  v_identifier_hash text := input->>'identifierHash';
  v_identifier_last4 text := input->>'identifierLast4';
  v_person_id uuid := nullif(input->>'personId', '')::uuid;
  v_counterparty_id uuid;
  v_response jsonb;
begin
  if v_key is null or length(v_key) < 8 then
    raise exception 'idempotencyKey is required';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(v_scope || ':' || v_key, 0));
  v_cached := gestor_private.get_idempotent_response(v_scope, v_key, input);
  if v_cached is not null then return v_cached; end if;

  if auth.uid() is not null
     and auth.role() <> 'service_role'
     and not (
       gestor_private.has_permission(target_org_id, 'customers.write')
       or gestor_private.has_permission(target_org_id, 'assets.write')
     ) then
    raise exception 'Customer or asset write permission required';
  end if;

  if v_party_type not in ('PERSON', 'LEGAL_ENTITY') then
    raise exception 'invalid party type';
  end if;
  if v_identifier_type not in ('CPF', 'CNPJ') then
    raise exception 'invalid identifier type';
  end if;
  if (v_party_type = 'PERSON' and v_identifier_type <> 'CPF')
     or (v_party_type = 'LEGAL_ENTITY' and v_identifier_type <> 'CNPJ') then
    raise exception 'party and identifier types are incompatible';
  end if;
  if nullif(input->>'displayName', '') is null
     or nullif(v_identifier_hash, '') is null
     or length(v_identifier_last4) <> 4 then
    raise exception 'counterparty identity is incomplete';
  end if;

  if v_person_id is not null and not exists (
    select 1
    from gestor.people
    where id = v_person_id
      and organization_id = target_org_id
      and status <> 'MERGED'
  ) then
    raise exception 'person does not belong to organization';
  end if;

  if v_party_type = 'PERSON' and v_person_id is null then
    select id into v_person_id
    from gestor.people
    where organization_id = target_org_id
      and cpf_hash = v_identifier_hash
      and status <> 'MERGED'
    limit 1;

    if v_person_id is null then
      insert into gestor.people (
        organization_id,
        full_name,
        cpf_hash,
        cpf_last4,
        encrypted_private_data,
        source,
        status,
        created_by
      ) values (
        target_org_id,
        input->>'displayName',
        v_identifier_hash,
        v_identifier_last4,
        input->>'encryptedPrivateData',
        coalesce(input->>'source', 'API'),
        'ACTIVE',
        auth.uid()
      )
      returning id into v_person_id;
    end if;
  end if;

  insert into gestor.counterparties (
    organization_id,
    external_reference,
    party_type,
    person_id,
    display_name,
    legal_name,
    trade_name,
    identifier_type,
    identifier_hash,
    identifier_last4,
    encrypted_private_data,
    billing_contact_ciphertext,
    billing_contact_hash,
    billing_contact_masked,
    billing_email_ciphertext,
    billing_email_masked,
    status,
    metadata,
    created_by
  ) values (
    target_org_id,
    nullif(input->>'externalReference', ''),
    v_party_type,
    v_person_id,
    input->>'displayName',
    nullif(input->>'legalName', ''),
    nullif(input->>'tradeName', ''),
    v_identifier_type,
    v_identifier_hash,
    v_identifier_last4,
    input->>'encryptedPrivateData',
    nullif(input->>'billingContactCiphertext', ''),
    nullif(input->>'billingContactHash', ''),
    nullif(input->>'billingContactMasked', ''),
    nullif(input->>'billingEmailCiphertext', ''),
    nullif(input->>'billingEmailMasked', ''),
    coalesce(input->>'status', 'ACTIVE'),
    coalesce(input->'metadata', '{}'::jsonb),
    auth.uid()
  )
  on conflict (organization_id, identifier_type, identifier_hash)
  do update set
    external_reference = coalesce(
      excluded.external_reference,
      gestor.counterparties.external_reference
    ),
    person_id = coalesce(excluded.person_id, gestor.counterparties.person_id),
    display_name = excluded.display_name,
    legal_name = excluded.legal_name,
    trade_name = excluded.trade_name,
    encrypted_private_data = coalesce(
      excluded.encrypted_private_data,
      gestor.counterparties.encrypted_private_data
    ),
    billing_contact_ciphertext = coalesce(
      excluded.billing_contact_ciphertext,
      gestor.counterparties.billing_contact_ciphertext
    ),
    billing_contact_hash = coalesce(
      excluded.billing_contact_hash,
      gestor.counterparties.billing_contact_hash
    ),
    billing_contact_masked = coalesce(
      excluded.billing_contact_masked,
      gestor.counterparties.billing_contact_masked
    ),
    billing_email_ciphertext = coalesce(
      excluded.billing_email_ciphertext,
      gestor.counterparties.billing_email_ciphertext
    ),
    billing_email_masked = coalesce(
      excluded.billing_email_masked,
      gestor.counterparties.billing_email_masked
    ),
    status = excluded.status,
    metadata = gestor.counterparties.metadata || excluded.metadata,
    updated_at = timezone('utc', now())
  returning id into v_counterparty_id;

  v_response := jsonb_build_object(
    'counterpartyId', v_counterparty_id,
    'personId', v_person_id
  );
  perform gestor_private.save_idempotent_response(
    target_org_id,
    v_scope,
    v_key,
    input,
    v_response
  );
  return v_response;
end;
$$;

create or replace function gestor.command_create_vehicle(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_scope text := 'asset:create_vehicle';
  v_key text := input->>'idempotencyKey';
  v_cached jsonb;
  v_asset_id uuid;
  v_response jsonb;
begin
  if v_key is null or length(v_key) < 8 then
    raise exception 'idempotencyKey is required';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(v_scope || ':' || v_key, 0));
  v_cached := gestor_private.get_idempotent_response(v_scope, v_key, input);
  if v_cached is not null then return v_cached; end if;

  if auth.uid() is not null
     and auth.role() <> 'service_role'
     and not gestor_private.has_permission(target_org_id, 'assets.write') then
    raise exception 'Asset write permission required';
  end if;

  if nullif(input->>'code', '') is null
     or nullif(input->>'name', '') is null
     or nullif(input->>'make', '') is null
     or nullif(input->>'model', '') is null then
    raise exception 'vehicle identity is incomplete';
  end if;

  insert into gestor.business_assets (
    organization_id,
    unit_id,
    external_reference,
    code,
    asset_type,
    name,
    status,
    acquisition_date,
    acquisition_cost_cents,
    current_value_cents,
    notes,
    metadata,
    created_by
  ) values (
    target_org_id,
    nullif(input->>'unitId', '')::uuid,
    nullif(input->>'externalReference', ''),
    input->>'code',
    'VEHICLE',
    input->>'name',
    coalesce(input->>'status', 'AVAILABLE'),
    nullif(input->>'acquisitionDate', '')::date,
    nullif(input->>'acquisitionCostCents', '')::bigint,
    nullif(input->>'currentValueCents', '')::bigint,
    nullif(input->>'notes', ''),
    coalesce(input->'metadata', '{}'::jsonb),
    auth.uid()
  )
  returning id into v_asset_id;

  insert into gestor.vehicles (
    asset_id,
    organization_id,
    plate_hash,
    plate_masked,
    renavam_hash,
    encrypted_vehicle_data,
    chassis_last6,
    make,
    model,
    trim,
    manufacture_year,
    model_year,
    color,
    fuel,
    category,
    usage_type,
    mileage,
    licensed_until,
    insurance_until
  ) values (
    v_asset_id,
    target_org_id,
    nullif(input->>'plateHash', ''),
    nullif(input->>'plateMasked', ''),
    nullif(input->>'renavamHash', ''),
    nullif(input->>'encryptedVehicleData', ''),
    nullif(input->>'chassisLast6', ''),
    input->>'make',
    input->>'model',
    nullif(input->>'trim', ''),
    (input->>'manufactureYear')::integer,
    (input->>'modelYear')::integer,
    nullif(input->>'color', ''),
    nullif(input->>'fuel', ''),
    nullif(input->>'category', ''),
    coalesce(input->>'usageType', 'STOCK'),
    coalesce(nullif(input->>'mileage', '')::integer, 0),
    nullif(input->>'licensedUntil', '')::date,
    nullif(input->>'insuranceUntil', '')::date
  );

  v_response := jsonb_build_object('assetId', v_asset_id, 'assetType', 'VEHICLE');
  perform gestor_private.save_idempotent_response(
    target_org_id,
    v_scope,
    v_key,
    input,
    v_response
  );
  return v_response;
end;
$$;

create or replace function gestor.command_create_property(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_scope text := 'asset:create_property';
  v_key text := input->>'idempotencyKey';
  v_cached jsonb;
  v_asset_id uuid;
  v_address_id uuid;
  v_response jsonb;
begin
  if v_key is null or length(v_key) < 8 then
    raise exception 'idempotencyKey is required';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(v_scope || ':' || v_key, 0));
  v_cached := gestor_private.get_idempotent_response(v_scope, v_key, input);
  if v_cached is not null then return v_cached; end if;

  if auth.uid() is not null
     and auth.role() <> 'service_role'
     and not gestor_private.has_permission(target_org_id, 'assets.write') then
    raise exception 'Asset write permission required';
  end if;

  if nullif(input->>'code', '') is null
     or nullif(input->>'name', '') is null
     or nullif(input->>'street', '') is null
     or nullif(input->>'city', '') is null
     or length(input->>'state') <> 2 then
    raise exception 'property identity or address is incomplete';
  end if;

  insert into gestor.addresses (
    organization_id,
    label,
    street,
    number,
    complement,
    neighborhood,
    city,
    state,
    postal_code,
    country,
    is_primary
  ) values (
    target_org_id,
    concat('Imóvel ', input->>'code'),
    input->>'street',
    nullif(input->>'number', ''),
    nullif(input->>'complement', ''),
    nullif(input->>'neighborhood', ''),
    input->>'city',
    upper(input->>'state'),
    nullif(input->>'postalCode', ''),
    'BR',
    true
  )
  returning id into v_address_id;

  insert into gestor.business_assets (
    organization_id,
    unit_id,
    external_reference,
    code,
    asset_type,
    name,
    status,
    acquisition_date,
    acquisition_cost_cents,
    current_value_cents,
    notes,
    metadata,
    created_by
  ) values (
    target_org_id,
    nullif(input->>'unitId', '')::uuid,
    nullif(input->>'externalReference', ''),
    input->>'code',
    'PROPERTY',
    input->>'name',
    coalesce(input->>'status', 'AVAILABLE'),
    nullif(input->>'acquisitionDate', '')::date,
    nullif(input->>'acquisitionCostCents', '')::bigint,
    nullif(input->>'currentValueCents', '')::bigint,
    nullif(input->>'notes', ''),
    coalesce(input->'metadata', '{}'::jsonb),
    auth.uid()
  )
  returning id into v_asset_id;

  insert into gestor.properties (
    asset_id,
    organization_id,
    property_type,
    address_id,
    registry_hash,
    registry_last4,
    encrypted_registry_data,
    area_square_meters,
    bedrooms,
    bathrooms,
    parking_spaces,
    furnished,
    condominium_name
  ) values (
    v_asset_id,
    target_org_id,
    input->>'propertyType',
    v_address_id,
    nullif(input->>'registryHash', ''),
    nullif(input->>'registryLast4', ''),
    nullif(input->>'encryptedRegistryData', ''),
    nullif(input->>'areaSquareMeters', '')::numeric,
    nullif(input->>'bedrooms', '')::integer,
    nullif(input->>'bathrooms', '')::integer,
    nullif(input->>'parkingSpaces', '')::integer,
    coalesce(nullif(input->>'furnished', '')::boolean, false),
    nullif(input->>'condominiumName', '')
  );

  v_response := jsonb_build_object(
    'assetId', v_asset_id,
    'addressId', v_address_id,
    'assetType', 'PROPERTY'
  );
  perform gestor_private.save_idempotent_response(
    target_org_id,
    v_scope,
    v_key,
    input,
    v_response
  );
  return v_response;
end;
$$;

create or replace function gestor.command_activate_asset_agreement(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_agreement gestor.asset_agreements%rowtype;
  v_contract gestor.contracts%rowtype;
  v_contract_signed_at timestamptz;
  v_required_permission text;
begin
  select * into v_agreement
  from gestor.asset_agreements
  where id = (input->>'agreementId')::uuid
    and organization_id = target_org_id
  for update;

  if v_agreement.id is null then raise exception 'agreement not found'; end if;

  v_required_permission := case
    when v_agreement.agreement_type = 'VEHICLE_SALE'
      then 'vehicle_sales.write'
    else 'leases.write'
  end;

  if auth.uid() is not null
     and auth.role() <> 'service_role'
     and not gestor_private.has_permission(target_org_id, v_required_permission) then
    raise exception 'Agreement write permission required';
  end if;

  if v_agreement.status not in ('AWAITING_SIGNATURE', 'DRAFT', 'SUSPENDED') then
    raise exception 'agreement cannot be activated from current status';
  end if;

  if v_agreement.contract_id is not null then
    select * into v_contract
    from gestor.contracts
    where id = v_agreement.contract_id;

    if v_contract.status not in (
      'SIGNED',
      'AWAITING_FIRST_PAYMENT',
      'ACTIVE'
    ) then
      raise exception 'contract must be signed before activation';
    end if;
    v_contract_signed_at := v_contract.signed_at;
  end if;

  update gestor.asset_agreements
  set status = 'ACTIVE',
      activated_at = timezone('utc', now()),
      signed_at = coalesce(signed_at, v_contract_signed_at),
      metadata = metadata || jsonb_build_object(
        'activationEvidence', coalesce(input->'activationEvidence', '{}'::jsonb),
        'activatedBy', auth.uid(),
        'activatedAt', timezone('utc', now())
      ),
      updated_at = timezone('utc', now())
  where id = v_agreement.id;

  update gestor.contracts
  set status = case when status in ('SIGNED', 'AWAITING_FIRST_PAYMENT') then 'ACTIVE' else status end,
      active_at = coalesce(active_at, timezone('utc', now())),
      updated_at = timezone('utc', now())
  where id = v_agreement.contract_id;

  update gestor.receivable_plans
  set status = 'ACTIVE',
      updated_at = timezone('utc', now())
  where agreement_id = v_agreement.id
    and organization_id = target_org_id
    and status in ('DRAFT', 'SUSPENDED');

  update gestor.receivable_installments
  set status = case
        when due_date < current_date then 'OVERDUE'
        else 'OPEN'
      end,
      updated_at = timezone('utc', now())
  where receivable_plan_id in (
      select id
      from gestor.receivable_plans
      where agreement_id = v_agreement.id
        and organization_id = target_org_id
    )
    and status = 'PLANNED';

  update gestor.business_assets
  set status = case v_agreement.agreement_type
        when 'VEHICLE_SALE' then 'SOLD'
        when 'PROPERTY_LEASE' then 'LEASED'
        when 'VEHICLE_RENTAL' then 'RENTED'
        else status
      end,
      updated_at = timezone('utc', now())
  where id = v_agreement.asset_id
    and organization_id = target_org_id;

  return jsonb_build_object(
    'agreementId', v_agreement.id,
    'status', 'ACTIVE'
  );
end;
$$;

create or replace function gestor.command_terminate_asset_agreement(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_agreement gestor.asset_agreements%rowtype;
  v_required_permission text;
begin
  select * into v_agreement
  from gestor.asset_agreements
  where id = (input->>'agreementId')::uuid
    and organization_id = target_org_id
  for update;

  if v_agreement.id is null then raise exception 'agreement not found'; end if;
  if nullif(input->>'reason', '') is null then raise exception 'termination reason required'; end if;

  v_required_permission := case
    when v_agreement.agreement_type = 'VEHICLE_SALE'
      then 'vehicle_sales.write'
    else 'leases.write'
  end;

  if auth.uid() is not null
     and auth.role() <> 'service_role'
     and not gestor_private.has_permission(target_org_id, v_required_permission) then
    raise exception 'Agreement write permission required';
  end if;

  if v_agreement.status in ('TERMINATED', 'CANCELLED', 'COMPLETED') then
    return jsonb_build_object(
      'agreementId', v_agreement.id,
      'status', v_agreement.status,
      'duplicate', true
    );
  end if;

  update gestor.asset_agreements
  set status = 'TERMINATED',
      terminated_at = timezone('utc', now()),
      termination_reason = input->>'reason',
      updated_at = timezone('utc', now())
  where id = v_agreement.id;

  update gestor.receivable_plans
  set status = 'CANCELLED',
      updated_at = timezone('utc', now())
  where agreement_id = v_agreement.id
    and status in ('DRAFT', 'ACTIVE', 'SUSPENDED');

  update gestor.receivable_installments
  set status = 'CANCELLED',
      updated_at = timezone('utc', now())
  where receivable_plan_id in (
      select id
      from gestor.receivable_plans
      where agreement_id = v_agreement.id
    )
    and status in ('PLANNED', 'OPEN', 'OVERDUE');

  update gestor.business_assets
  set status = case
        when input->>'assetStatusAfterTermination' in (
          'AVAILABLE',
          'MAINTENANCE',
          'INACTIVE'
        ) then input->>'assetStatusAfterTermination'
        else 'AVAILABLE'
      end,
      updated_at = timezone('utc', now())
  where id = v_agreement.asset_id
    and organization_id = target_org_id;

  update gestor.contracts
  set status = 'CANCELLED',
      cancelled_at = timezone('utc', now()),
      cancellation_reason = input->>'reason',
      updated_at = timezone('utc', now())
  where id = v_agreement.contract_id
    and status not in ('CANCELLED', 'SUPERSEDED');

  return jsonb_build_object(
    'agreementId', v_agreement.id,
    'status', 'TERMINATED',
    'duplicate', false
  );
end;
$$;

create or replace function gestor.command_update_vehicle_mileage(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_asset_id uuid := (input->>'assetId')::uuid;
  v_current integer;
  v_new integer := (input->>'mileage')::integer;
  v_event_id uuid;
begin
  if auth.uid() is not null
     and auth.role() <> 'service_role'
     and not gestor_private.has_permission(target_org_id, 'assets.write') then
    raise exception 'Asset write permission required';
  end if;

  select mileage into v_current
  from gestor.vehicles
  where asset_id = v_asset_id
    and organization_id = target_org_id
  for update;

  if v_current is null then raise exception 'vehicle not found'; end if;
  if v_new < v_current then raise exception 'mileage cannot decrease'; end if;

  update gestor.vehicles
  set mileage = v_new,
      updated_at = timezone('utc', now())
  where asset_id = v_asset_id;

  insert into gestor.asset_events (
    organization_id,
    asset_id,
    agreement_id,
    event_type,
    occurred_at,
    mileage,
    description,
    metadata
  ) values (
    target_org_id,
    v_asset_id,
    nullif(input->>'agreementId', '')::uuid,
    'MILEAGE',
    coalesce(nullif(input->>'occurredAt', '')::timestamptz, timezone('utc', now())),
    v_new,
    nullif(input->>'description', ''),
    coalesce(input->'metadata', '{}'::jsonb)
  )
  returning id into v_event_id;

  return jsonb_build_object(
    'assetId', v_asset_id,
    'eventId', v_event_id,
    'mileage', v_new
  );
end;
$$;

create or replace function gestor.command_add_asset_expense(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := (input->>'organizationId')::uuid;
  v_expense_id uuid;
begin
  if auth.uid() is not null
     and auth.role() <> 'service_role'
     and not (
       gestor_private.has_permission(target_org_id, 'assets.write')
       or gestor_private.has_permission(target_org_id, 'finance.write')
     ) then
    raise exception 'Asset or finance write permission required';
  end if;

  if (input->>'amountCents')::bigint <= 0 then
    raise exception 'expense amount must be positive';
  end if;

  insert into gestor.asset_expenses (
    organization_id,
    asset_id,
    category,
    description,
    amount_cents,
    due_date,
    paid_at,
    status,
    receipt_file_id,
    metadata
  ) values (
    target_org_id,
    (input->>'assetId')::uuid,
    input->>'category',
    input->>'description',
    (input->>'amountCents')::bigint,
    nullif(input->>'dueDate', '')::date,
    nullif(input->>'paidAt', '')::timestamptz,
    coalesce(input->>'status', 'OPEN'),
    nullif(input->>'receiptFileId', '')::uuid,
    coalesce(input->'metadata', '{}'::jsonb)
  )
  returning id into v_expense_id;

  return jsonb_build_object('expenseId', v_expense_id);
end;
$$;

revoke all on function gestor.command_upsert_counterparty(jsonb) from public, anon;
revoke all on function gestor.command_create_vehicle(jsonb) from public, anon;
revoke all on function gestor.command_create_property(jsonb) from public, anon;
revoke all on function gestor.command_activate_asset_agreement(jsonb) from public, anon;
revoke all on function gestor.command_terminate_asset_agreement(jsonb) from public, anon;
revoke all on function gestor.command_update_vehicle_mileage(jsonb) from public, anon;
revoke all on function gestor.command_add_asset_expense(jsonb) from public, anon;

grant execute on function gestor.command_upsert_counterparty(jsonb) to authenticated, service_role;
grant execute on function gestor.command_create_vehicle(jsonb) to authenticated, service_role;
grant execute on function gestor.command_create_property(jsonb) to authenticated, service_role;
grant execute on function gestor.command_activate_asset_agreement(jsonb) to authenticated, service_role;
grant execute on function gestor.command_terminate_asset_agreement(jsonb) to authenticated, service_role;
grant execute on function gestor.command_update_vehicle_mileage(jsonb) to authenticated, service_role;
grant execute on function gestor.command_add_asset_expense(jsonb) to authenticated, service_role;

commit;

reset search_path;
