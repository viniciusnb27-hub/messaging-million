-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202609200024_cross_vertical_event_handlers.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- One signature command handles both Yatta commercial products. Asset contracts
-- have no order_id; plan/benefit contracts continue through the original order flow.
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
  agreement_row gestor.asset_agreements%rowtype;
  already_exists boolean;
  order_correlation_id uuid;
begin
  select exists(
    select 1
    from gestor.signature_events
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

  select * into contract_row
  from gestor.contracts
  where id = envelope.contract_id
    and organization_id = (input->>'organizationId')::uuid
  for update;

  if contract_row.id is null then
    raise exception 'Contract not found';
  end if;

  select * into agreement_row
  from gestor.asset_agreements
  where contract_id = contract_row.id
    and organization_id = contract_row.organization_id
  for update;

  if contract_row.order_id is not null then
    select correlation_id into order_correlation_id
    from gestor.orders
    where id = contract_row.order_id
      and organization_id = contract_row.organization_id;
  else
    order_correlation_id := agreement_row.id;
  end if;

  if already_exists then
    return jsonb_build_object(
      'contractId', contract_row.id,
      'orderId', contract_row.order_id,
      'agreementId', agreement_row.id,
      'correlationId', order_correlation_id,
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
    contract_row.organization_id,
    envelope.id,
    input->>'providerEventId',
    'ENVELOPE_SIGNED',
    (input->>'signedAt')::timestamptz,
    coalesce(input->'payload', '{}'::jsonb)
  );

  update gestor.signature_envelopes
  set status = 'SIGNED',
      signed_at = (input->>'signedAt')::timestamptz,
      updated_at = timezone('utc', now())
  where id = envelope.id;

  update gestor.contracts
  set status = 'SIGNED',
      signed_at = (input->>'signedAt')::timestamptz,
      updated_at = timezone('utc', now())
  where id = envelope.contract_id;

  if agreement_row.id is not null then
    perform gestor.command_activate_asset_agreement(
      jsonb_build_object(
        'organizationId', contract_row.organization_id,
        'agreementId', agreement_row.id,
        'activationEvidence', jsonb_build_object(
          'providerEventId', input->>'providerEventId',
          'externalEnvelopeId', input->>'externalEnvelopeId',
          'signedAt', input->>'signedAt'
        )
      )
    );

    return jsonb_build_object(
      'contractId', contract_row.id,
      'orderId', null,
      'agreementId', agreement_row.id,
      'correlationId', agreement_row.id,
      'duplicate', false,
      'vertical', 'ASSET_RECEIVABLES'
    );
  end if;

  update gestor.subscriptions
  set status = 'PENDING_PAYMENT',
      updated_at = timezone('utc', now())
  where contract_id = envelope.contract_id
    and status = 'PENDING_SIGNATURE';

  if not exists (
    select 1
    from gestor.contracts c
    where c.order_id = contract_row.order_id
      and c.status not in ('SIGNED', 'AWAITING_FIRST_PAYMENT', 'ACTIVE')
  ) then
    update gestor.orders
    set status = 'AWAITING_PAYMENT',
        updated_at = timezone('utc', now())
    where id = contract_row.order_id;
  end if;

  return jsonb_build_object(
    'contractId', contract_row.id,
    'orderId', contract_row.order_id,
    'agreementId', null,
    'correlationId', order_correlation_id,
    'duplicate', false,
    'vertical', 'PLANS_BENEFITS'
  );
end;
$$;

revoke all on function gestor.command_mark_contract_signed(jsonb)
  from public, anon, authenticated;
grant execute on function gestor.command_mark_contract_signed(jsonb)
  to service_role;

commit;

reset search_path;
