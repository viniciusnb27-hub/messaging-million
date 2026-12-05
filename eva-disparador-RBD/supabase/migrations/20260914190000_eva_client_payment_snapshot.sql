-- Patient payment read surface: authenticated holder only. This function is
-- deliberately separate from the clinical beneficiary snapshot: a dependent
-- may receive care through the portal but must never receive the holder's
-- financial information or checkout URL.
begin;

create or replace function public.eva_client_payment_snapshot(
  p_empresa_id uuid,
  p_product_id uuid
) returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := private.eva_resolve_profile_user_id(auth.uid());
  v_holder uuid;
  v_open jsonb;
  v_paid jsonb;
begin
  if v_user is null
    or not private.eva_profile_is_active(v_user)
    or not exists (
      select 1 from public.crm_empresas empresa
      where empresa.id = p_empresa_id and empresa.active
    )
    or not exists (
      select 1 from public.eva_products product
      where product.id = p_product_id
        and product.code = 'MOBIMEDICAL'
        and product.status = 'active'
    ) then
    raise exception 'Patient payment scope unavailable' using errcode = '42501';
  end if;

  -- The auth link is intentionally exact. No org role and no relationship
  -- delegation is accepted here, so a dependent cannot request holder data.
  v_holder := private.eva_current_client_id(p_empresa_id, v_user);
  if v_holder is null
    or not private.eva_clinic_exact_self_actor(p_empresa_id, v_holder, v_user) then
    raise exception 'Patient payment access denied' using errcode = '42501';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'installmentNumber', installment.installment_number,
    'dueDate', installment.due_date,
    'amountCents', installment.amount_cents,
    'status', installment.status,
    'paymentUrl', case
      when intent.id is not null
        and intent.status = 'CREATED'
        and installment.external_charge_id = intent.provider_payment_id
        and intent.checkout_url ~ '^https://(www\\.)?asaas\\.com/[^[:space:]#]+$'
        and exists (
          select 1 from private.eva_finance_asaas_payment_correlations correlation
          where correlation.empresa_id = p_empresa_id
            and correlation.installment_id = installment.id
            and correlation.provider_payment_id = intent.provider_payment_id
            and correlation.source_contract_id = contract.id
            and correlation.product_id = p_product_id
            and correlation.beneficiary_client_id = v_holder
        )
      then intent.checkout_url
      else null
    end,
    -- A persisted intent without every receipt/correlation check is never a
    -- reusable charge from the patient perspective. Keep it unavailable for
    -- human reconciliation instead of returning a misleading pay affordance.
    'reusedExistingCharge', intent.id is not null
      and intent.status = 'CREATED'
      and installment.external_charge_id = intent.provider_payment_id
      and intent.checkout_url ~ '^https://(www\\.)?asaas\\.com/[^[:space:]#]+$'
      and exists (
        select 1 from private.eva_finance_asaas_payment_correlations correlation
        where correlation.empresa_id = p_empresa_id
          and correlation.installment_id = installment.id
          and correlation.provider_payment_id = intent.provider_payment_id
          and correlation.source_contract_id = contract.id
          and correlation.product_id = p_product_id
          and correlation.beneficiary_client_id = v_holder
      )
  ) order by installment.due_date, installment.installment_number), '[]'::jsonb)
  into v_open
  from public.eva_finance_contracts contract
  join public.eva_finance_offers offer
    on offer.id = contract.offer_id and offer.empresa_id = contract.empresa_id
  join public.eva_finance_installments installment
    on installment.contract_id = contract.id and installment.empresa_id = contract.empresa_id
  left join private.eva_finance_accepted_sale_checkout_intents intent
    on intent.empresa_id = installment.empresa_id
      and intent.contract_id = contract.id
      and intent.installment_id = installment.id
      and intent.product_id = p_product_id
  where contract.empresa_id = p_empresa_id
    and contract.source_lead_id = v_holder
    and offer.sale_product_id = p_product_id
    and contract.status in ('draft', 'active', 'suspended', 'completed')
    and contract.cancelled_at is null
    and installment.status in ('pending', 'overdue');

  select coalesce(jsonb_agg(jsonb_build_object(
    'installmentNumber', installment.installment_number,
    'amountCents', payment.amount_cents,
    'paidAt', payment.paid_at,
    'status', 'confirmed'
  ) order by payment.paid_at desc, installment.installment_number), '[]'::jsonb)
  into v_paid
  from public.eva_finance_contracts contract
  join public.eva_finance_offers offer
    on offer.id = contract.offer_id and offer.empresa_id = contract.empresa_id
  join public.eva_finance_installments installment
    on installment.contract_id = contract.id and installment.empresa_id = contract.empresa_id
  join public.eva_finance_payments payment
    on payment.installment_id = installment.id and payment.empresa_id = installment.empresa_id
  where contract.empresa_id = p_empresa_id
    and contract.source_lead_id = v_holder
    and offer.sale_product_id = p_product_id
    and contract.cancelled_at is null
    and payment.provider = 'asaas'
    and payment.status = 'confirmed'
    and payment.paid_at is not null;

  return jsonb_build_object(
    'snapshotClass', 'EVA_CLIENT_PAYMENTS',
    'empresaId', p_empresa_id,
    'productId', p_product_id,
    'open', v_open,
    'paid', v_paid,
    'externalEffects', false,
    'generatedAt', now()
  );
end;
$$;

revoke all on function public.eva_client_payment_snapshot(uuid, uuid)
  from public, anon, service_role;
grant execute on function public.eva_client_payment_snapshot(uuid, uuid) to authenticated;

commit;
