-- Correct the existing correlation command only; no charge, entitlement or data seeding.
begin;
insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
values('finance.asaas.correlation.register','FINANCE','CONTRACT','CUSTOM','finance.management.manage','HIGH',false,false)
on conflict(command_type) do nothing;

create or replace function public.eva_finance_register_asaas_payment_correlation(
  p_empresa_id uuid,p_account_ref text,p_provider_payment_id text,p_contract_id uuid,p_installment_id uuid,
  p_product_id uuid,p_beneficiary_client_id uuid,p_entitlement_type text,p_expected_amount_cents bigint,
  p_external_reference text,p_remaining_uses integer,p_valid_until timestamptz,p_idempotency_key text,p_reason text,p_actor_user_id uuid
) returns jsonb language plpgsql security definer
set search_path=pg_catalog,public,private
as $eva_asaas_correlation_command$
declare v_actor uuid; v_contract public.eva_finance_contracts; v_installment public.eva_finance_installments; v_product public.eva_products; v_existing private.eva_finance_asaas_payment_correlations; v_command uuid; v_confirmed bigint:=0; v_beneficiary uuid; v_contract_beneficiary uuid;
begin
  p_actor_user_id:=private.eva_resolve_profile_user_id(p_actor_user_id);
  if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
  if p_actor_user_id is null or not private.eva_is_member(p_empresa_id,p_actor_user_id) or not private.eva_has_capability(p_empresa_id,p_actor_user_id,'finance.management.manage') then raise exception 'Actor is not authorized for Asaas correlation command' using errcode='42501'; end if;
  v_actor:=p_actor_user_id;
  if nullif(trim(coalesce(p_account_ref,'')),'') is null or nullif(trim(coalesce(p_provider_payment_id,'')),'') is null or nullif(trim(coalesce(p_entitlement_type,'')),'') is null or nullif(trim(coalesce(p_idempotency_key,'')),'') is null or nullif(trim(coalesce(p_reason,'')),'') is null or p_expected_amount_cents is null or p_expected_amount_cents<=0 or p_remaining_uses<0 then raise exception 'Invalid Asaas correlation command' using errcode='22023'; end if;
  select * into v_existing from private.eva_finance_asaas_payment_correlations where empresa_id=p_empresa_id and account_ref=trim(p_account_ref) and provider_payment_id=trim(p_provider_payment_id) for update;
  if found then
    if v_existing.source_contract_id is distinct from p_contract_id or v_existing.installment_id is distinct from p_installment_id or v_existing.product_id is distinct from p_product_id or v_existing.beneficiary_client_id is distinct from p_beneficiary_client_id or v_existing.entitlement_type is distinct from trim(p_entitlement_type) or v_existing.expected_amount_cents is distinct from p_expected_amount_cents or v_existing.external_reference is distinct from p_external_reference or v_existing.remaining_uses is distinct from p_remaining_uses or v_existing.valid_until is distinct from p_valid_until then raise exception 'Asaas correlation identity conflict' using errcode='23505'; end if;
    return jsonb_build_object('correlationId',v_existing.id,'replayed',true,'externalEffects',false);
  end if;
  select * into v_contract from public.eva_finance_contracts where id=p_contract_id and empresa_id=p_empresa_id for update;
  select * into v_installment from public.eva_finance_installments where id=p_installment_id and empresa_id=p_empresa_id for update;
  select * into v_product from public.eva_products where id=p_product_id;
  select id into v_beneficiary from public.crm_leads where id=p_beneficiary_client_id and empresa_id=p_empresa_id;
  select coalesce(contract.source_lead_id,customer.source_lead_id) into v_contract_beneficiary from public.eva_finance_contracts contract left join public.eva_finance_customers customer on customer.id=contract.customer_id and customer.empresa_id=contract.empresa_id where contract.id=p_contract_id;
  select coalesce(sum(amount_cents),0) into v_confirmed from public.eva_finance_payments where installment_id=p_installment_id and status='confirmed';
  if v_beneficiary is null or v_contract_beneficiary is distinct from p_beneficiary_client_id or v_contract.id is null or v_installment.id is null or v_product.id is null or v_installment.contract_id<>p_contract_id or v_contract.status not in ('active','completed') or v_contract.cancelled_at is not null or v_installment.status in ('cancelled','refunded','paid') or v_product.status<>'active' or p_expected_amount_cents>v_installment.amount_cents-v_confirmed or v_installment.external_charge_id is distinct from trim(p_provider_payment_id) then raise exception 'Commercial correlation is not receivable' using errcode='22023'; end if;
  insert into public.eva_commands(empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,dry_run,reason_code,actor_user_id)
  values(p_empresa_id,p_product_id,'finance.asaas.correlation.register','finance.contract',p_contract_id,trim(p_idempotency_key),jsonb_build_object('accountRef',trim(p_account_ref),'providerPaymentId',trim(p_provider_payment_id),'installmentId',p_installment_id,'beneficiaryClientId',p_beneficiary_client_id,'expectedAmountCents',p_expected_amount_cents,'reason',trim(p_reason)),'EXECUTED','finance.management.manage','HIGH',false,false,'SYSTEM_RECONCILIATION',v_actor) returning id into v_command;
  insert into private.eva_finance_asaas_payment_correlations(empresa_id,account_ref,provider_payment_id,external_reference,installment_id,product_id,beneficiary_client_id,entitlement_type,remaining_uses,valid_until,source_contract_id,expected_amount_cents,command_id)
  values(p_empresa_id,trim(p_account_ref),trim(p_provider_payment_id),p_external_reference,p_installment_id,p_product_id,p_beneficiary_client_id,trim(p_entitlement_type),p_remaining_uses,p_valid_until,p_contract_id,p_expected_amount_cents,v_command) returning * into v_existing;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
  values(p_empresa_id,p_product_id,'finance.contract',p_contract_id,'finance.asaas.correlation.registered','SYSTEM_RECONCILIATION',
    jsonb_build_object('correlationId',v_existing.id,'commandId',v_command,'installmentId',p_installment_id,
      'beneficiaryClientId',p_beneficiary_client_id,'accountRef',trim(p_account_ref),'providerPaymentId',trim(p_provider_payment_id),
      'expectedAmountCents',p_expected_amount_cents,'reason',trim(p_reason),'externalEffects',false),v_command,v_actor);
  return jsonb_build_object('correlationId',v_existing.id,'commandId',v_command,'replayed',false,'externalEffects',false);
end;
$eva_asaas_correlation_command$;
revoke all on function public.eva_finance_register_asaas_payment_correlation(uuid,text,text,uuid,uuid,uuid,uuid,text,bigint,text,integer,timestamptz,text,text,uuid) from public,anon,authenticated;
grant execute on function public.eva_finance_register_asaas_payment_correlation(uuid,text,text,uuid,uuid,uuid,uuid,text,bigint,text,integer,timestamptz,text,text,uuid) to service_role;
commit;
