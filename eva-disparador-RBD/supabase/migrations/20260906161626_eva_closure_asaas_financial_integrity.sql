-- Forward-only closure for the Asaas inbox.  The commercial correlation is
-- established before a webhook arrives; this worker only validates and posts
-- that authority.  Provider fees are not taxes: tax continues to come from
-- the approved company tax policy.
-- The beneficiary is explicit and auditable, and must match the contract's
-- canonical source lead (or the linked finance customer's source lead).
begin;

-- Receipt uniqueness must not prohibit processing a later refund of that
-- same payment. Keep exactly one received event, while inbox event identity
-- and the reversal state machine make compensating events idempotent.
drop index if exists private.eva_finance_asaas_processed_payment_uq;
create unique index eva_finance_asaas_processed_payment_uq
  on private.eva_finance_asaas_event_inbox(empresa_id,(normalized_event->>'paymentId'))
  where status='PROCESSED' and normalized_event->>'eventType'='PAYMENT_RECEIVED';

alter table private.eva_finance_asaas_payment_correlations
  add column if not exists source_contract_id uuid references public.eva_finance_contracts(id) on delete restrict,
  add column if not exists expected_amount_cents bigint check(expected_amount_cents > 0),
  add column if not exists command_id uuid references public.eva_commands(id) on delete restrict;

update private.eva_finance_asaas_payment_correlations correlation
   set source_contract_id=installment.contract_id
  from public.eva_finance_installments installment
 where correlation.installment_id=installment.id
   and correlation.source_contract_id is null;

alter table public.eva_finance_receivables
  add column if not exists provider_fee_amount_cents bigint not null default 0
  check(provider_fee_amount_cents >= 0);
-- Existing receipts are immutable: an INSERT-only guard protects new Asaas
-- postings without making a later reversal of historical rows fail.
alter table public.eva_finance_receivables drop constraint if exists eva_finance_receivables_net_fee_integrity_chk;
create or replace function private.eva_finance_assert_receivable_fee_integrity()
returns trigger language plpgsql security definer set search_path=pg_catalog,public,private
as $$ begin
  if new.net_amount_cents<>new.gross_amount_cents-new.tax_amount_cents-new.provider_fee_amount_cents then
    raise exception 'Receivable net, tax and provider fee are inconsistent' using errcode='22023';
  end if;
  return new;
end; $$;
drop trigger if exists trg_eva_finance_receivable_fee_integrity on public.eva_finance_receivables;
create trigger trg_eva_finance_receivable_fee_integrity before insert on public.eva_finance_receivables
for each row execute function private.eva_finance_assert_receivable_fee_integrity();

-- DB6 posts gross revenue and tax. Provider cost is a separate financial
-- expense. It is deliberately not reversed by a PAYMENT_REFUNDED receipt:
-- only a future verified PAYMENT_FEE_REVERSAL authority may compensate it.
create or replace function private.eva_finance_post_provider_fee(p_payment_id uuid)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private
as $$
declare v_r public.eva_finance_receivables; v_c public.eva_finance_contracts; v_unit uuid; v_date date;
begin
  select * into v_r from public.eva_finance_receivables where payment_id=p_payment_id;
  if not found or v_r.status<>'available' or v_r.reversed_at is not null or v_r.provider_fee_amount_cents<=0 then return jsonb_build_object('posted',0,'reason','no_available_provider_fee'); end if;
  if not private.eva_v11_runtime_gate_enabled(v_r.empresa_id,'finance_posting') then return jsonb_build_object('posted',0,'reason','finance_posting_gate_disabled'); end if;
  select * into v_c from public.eva_finance_contracts where id=v_r.source_contract_id;
  v_unit:=private.eva_management_business_unit_for_contract(v_r.source_contract_id);
  v_date:=coalesce(v_r.available_at::date,v_r.created_at::date,current_date);
  insert into private.eva_finance_management_entries(empresa_id,event_key,line_key,entry_date,competence_month,account_code,direction,amount_cents,ledger_scope,business_unit_id,customer_id,contract_id,seller_user_id,source_entity_type,source_entity_id,trust_level,metadata)
  values(v_r.empresa_id,'receivable:'||v_r.id::text,'provider_fee',v_date,date_trunc('month',v_date)::date,'5.03','debit',v_r.provider_fee_amount_cents,'corporate',v_unit,v_c.customer_id,v_c.id,v_c.seller_user_id,'eva_finance_receivable',v_r.id,'verified_by_eva',jsonb_build_object('providerFeeReversal','requires_PAYMENT_FEE_REVERSAL'))
  on conflict(empresa_id,event_key,line_key) do nothing;
  return jsonb_build_object('posted',1,'receivableId',v_r.id,'providerFeeCents',v_r.provider_fee_amount_cents);
end $$;
-- Reuse the existing management posting/reconciliation authority so fee
-- entries participate in manual ledger sync too. No parallel posting lane.
create or replace function private.eva_finance_sync_payment_management(p_payment_id uuid)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private
as $$ declare v_receivable jsonb; v_share jsonb; v_fee jsonb; begin
  v_receivable:=private.eva_finance_post_receivable(p_payment_id);
  v_share:=private.eva_finance_post_franchise_share(p_payment_id);
  v_fee:=private.eva_finance_post_provider_fee(p_payment_id);
  return jsonb_build_object('receivable',v_receivable,'franchiseShare',v_share,'providerFee',v_fee);
end $$;

-- Pausing new accrual must not prevent compensation of a verified reversal.
create or replace function private.eva_finance_management_receivable_trigger()
returns trigger language plpgsql security definer set search_path=pg_catalog,public,private
as $$ begin
  if new.reversed_at is not null or private.eva_v11_runtime_gate_enabled(new.empresa_id,'finance_posting') then
    perform private.eva_finance_sync_payment_management(new.payment_id);
  end if;
  return new;
end $$;
create or replace function private.eva_sales_receivable_commission_trigger()
returns trigger language plpgsql security definer set search_path=pg_catalog,public,private
as $$ begin
  if new.reversed_at is not null then
    perform private.eva_sales_reverse_settlement_for_payment(new.payment_id,new.reversal_reason);
  elsif new.status='available' and private.eva_v11_runtime_gate_enabled(new.empresa_id,'sales_commission') then
    perform private.eva_sales_accrue_settlement_for_payment(new.payment_id);
  end if;
  return new;
end $$;
revoke all on function private.eva_finance_post_provider_fee(uuid) from public,anon,authenticated,service_role;
revoke all on function private.eva_finance_sync_payment_management(uuid) from public,anon,authenticated,service_role;
revoke all on function private.eva_finance_management_receivable_trigger() from public,anon,authenticated,service_role;
revoke all on function private.eva_sales_receivable_commission_trigger() from public,anon,authenticated,service_role;

create or replace function public.eva_finance_register_asaas_payment_correlation(
  p_empresa_id uuid,p_account_ref text,p_provider_payment_id text,p_contract_id uuid,p_installment_id uuid,
  p_product_id uuid,p_beneficiary_client_id uuid,p_entitlement_type text,p_expected_amount_cents bigint,
  p_external_reference text,p_remaining_uses integer,p_valid_until timestamptz,p_idempotency_key text,p_reason text,p_actor_user_id uuid
) returns jsonb language plpgsql security definer
set search_path=pg_catalog,public,private
as $eva_asaas_correlation_command$
declare v_actor uuid; v_contract public.eva_finance_contracts; v_installment public.eva_finance_installments; v_product public.eva_products; v_existing private.eva_finance_asaas_payment_correlations; v_command uuid; v_confirmed bigint:=0; v_beneficiary uuid; v_contract_beneficiary uuid;
begin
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
  if v_beneficiary is null or v_contract_beneficiary is distinct from p_beneficiary_client_id or v_contract.id is null or v_installment.contract_id<>p_contract_id or v_contract.status not in ('active','completed') or v_contract.cancelled_at is not null or v_installment.status in ('cancelled','refunded','paid') or v_product.status<>'active' or p_expected_amount_cents>v_installment.amount_cents-v_confirmed or v_installment.external_charge_id is distinct from trim(p_provider_payment_id) then raise exception 'Commercial correlation is not receivable' using errcode='22023'; end if;
  insert into public.eva_commands(empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,dry_run,reason_code,actor_user_id)
  values(p_empresa_id,p_product_id,'finance.asaas.correlation.register','finance.contract',p_contract_id,trim(p_idempotency_key),jsonb_build_object('accountRef',trim(p_account_ref),'providerPaymentId',trim(p_provider_payment_id),'installmentId',p_installment_id,'beneficiaryClientId',p_beneficiary_client_id,'expectedAmountCents',p_expected_amount_cents,'reason',trim(p_reason)),'completed','finance.management.manage','HIGH',false,false,'SYSTEM_RECONCILIATION',v_actor) returning id into v_command;
  insert into private.eva_finance_asaas_payment_correlations(empresa_id,account_ref,provider_payment_id,external_reference,installment_id,product_id,beneficiary_client_id,entitlement_type,remaining_uses,valid_until,source_contract_id,expected_amount_cents,command_id)
  values(p_empresa_id,trim(p_account_ref),trim(p_provider_payment_id),p_external_reference,p_installment_id,p_product_id,p_beneficiary_client_id,trim(p_entitlement_type),p_remaining_uses,p_valid_until,p_contract_id,p_expected_amount_cents,v_command) returning * into v_existing;
  return jsonb_build_object('correlationId',v_existing.id,'commandId',v_command,'replayed',false,'externalEffects',false);
end;
$eva_asaas_correlation_command$;

create or replace function public.eva_finance_asaas_payment_inbox_process(p_limit integer default 25)
returns jsonb language plpgsql security definer
set search_path=pg_catalog,public,private
as $eva_asaas_closure$
declare
  i private.eva_finance_asaas_event_inbox;
  c private.eva_finance_asaas_payment_correlations;
  inst public.eva_finance_installments;
  contract public.eva_finance_contracts;
  product public.eva_products;
  payment public.eva_finance_payments;
  entitlement public.eva_clinic_entitlements;
  v_paid_at timestamptz; v_tax bigint:=0; v_provider_fee bigint:=0;
  v_remaining bigint:=0; v_confirmed bigint:=0;
  v_claimed integer:=0; v_processed integer:=0; v_held integer:=0;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
  if p_limit is null or p_limit not between 1 and 100 then raise exception 'Invalid inbox worker limit' using errcode='22023'; end if;
  for i in select * from private.eva_finance_asaas_event_inbox where status='PENDING_PROCESSING' order by received_at,id for update skip locked limit p_limit loop
    v_claimed:=v_claimed+1;
    update private.eva_finance_asaas_event_inbox set status='PROCESSING',processing_attempts=processing_attempts+1 where id=i.id;
    if i.normalized_event->>'category'='REVIEW_REQUIRED' then
      if i.normalized_event->>'eventType' not in ('PAYMENT_REFUNDED','PAYMENT_RECEIVED_IN_CASH_UNDONE') or i.normalized_event->>'paymentStatus' is distinct from 'REFUNDED' or not ((i.normalized_event->>'grossAmountCents') ~ '^[1-9][0-9]*$') then
        update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='review_event_not_terminal' where id=i.id;
        v_held:=v_held+1; continue;
      end if;
      begin
        perform private.eva_finance_reverse_asaas_payment_from_inbox(i.id);
      exception when invalid_parameter_value then
        update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='refund_requires_verified_full_receipt' where id=i.id;
        v_held:=v_held+1; continue;
      end;
      update private.eva_finance_asaas_event_inbox set status='PROCESSED',processed_at=now(),hold_reason=null where id=i.id;
      v_processed:=v_processed+1; continue;
    end if;
    if i.normalized_event->>'eventType' is distinct from 'PAYMENT_RECEIVED'
       or i.normalized_event->>'paymentStatus' is distinct from 'RECEIVED'
       or i.normalized_event->>'category' is distinct from 'RECEIVED' then
      update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='event_not_payment_received' where id=i.id; v_held:=v_held+1; continue;
    end if;
    if not (case when (i.normalized_event->>'grossAmountCents') ~ '^(0|[1-9][0-9]*)$' then (i.normalized_event->>'grossAmountCents')::numeric<=9007199254740991 else false end)
       or not (case when (i.normalized_event->>'netAmountCents') is null then true when (i.normalized_event->>'netAmountCents') ~ '^(0|[1-9][0-9]*)$' then (i.normalized_event->>'netAmountCents')::numeric<=9007199254740991 else false end) then
      update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='invalid_amount_encoding' where id=i.id; v_held:=v_held+1; continue;
    end if;
    if (i.normalized_event->>'netAmountCents') is not null and (i.normalized_event->>'netAmountCents')::bigint>(i.normalized_event->>'grossAmountCents')::bigint then
      update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='net_amount_exceeds_gross' where id=i.id; v_held:=v_held+1; continue;
    end if;
    if exists(select 1 from private.eva_finance_asaas_event_inbox prior where prior.empresa_id=i.empresa_id and prior.normalized_event->>'paymentId'=i.normalized_event->>'paymentId' and prior.status='PROCESSED') then
      update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='payment_already_processed' where id=i.id; v_held:=v_held+1; continue;
    end if;
    select * into c from private.eva_finance_asaas_payment_correlations where empresa_id=i.empresa_id and account_ref=i.account_ref and provider_payment_id=i.normalized_event->>'paymentId' for update;
    if not found or c.source_contract_id is null or (c.external_reference is not null and c.external_reference is distinct from i.normalized_event->>'externalReference') then
      update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='canonical_correlation_missing_or_mismatched' where id=i.id; v_held:=v_held+1; continue;
    end if;
    select * into contract from public.eva_finance_contracts where id=c.source_contract_id and empresa_id=i.empresa_id for update;
    select * into inst from public.eva_finance_installments where id=c.installment_id and empresa_id=i.empresa_id for update;
    select * into product from public.eva_products where id=c.product_id;
    if not found or product.status<>'active' or not exists(select 1 from public.crm_leads beneficiary where beneficiary.id=c.beneficiary_client_id and beneficiary.empresa_id=i.empresa_id) or not exists(select 1 from public.eva_finance_contracts contract_scope left join public.eva_finance_customers customer_scope on customer_scope.id=contract_scope.customer_id and customer_scope.empresa_id=contract_scope.empresa_id where contract_scope.id=c.source_contract_id and coalesce(contract_scope.source_lead_id,customer_scope.source_lead_id)=c.beneficiary_client_id) or inst.contract_id<>c.source_contract_id or contract.id is null or contract.status not in ('active','completed') or contract.cancelled_at is not null or inst.status in ('cancelled','refunded') or inst.external_charge_id is distinct from c.provider_payment_id then
      update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='commercial_correlation_not_receivable' where id=i.id; v_held:=v_held+1; continue;
    end if;
    select coalesce(sum(amount_cents),0) into v_confirmed from public.eva_finance_payments where installment_id=inst.id and status='confirmed';
    v_remaining:=inst.amount_cents-v_confirmed;
    if (i.normalized_event->>'grossAmountCents')::bigint is distinct from c.expected_amount_cents or (i.normalized_event->>'grossAmountCents')::bigint>v_remaining then
      update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='amount_exceeds_installment_balance' where id=i.id; v_held:=v_held+1; continue;
    end if;
    if (i.normalized_event->>'grossAmountCents')::bigint<v_remaining then
      update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='partial_receipt_requires_reconciliation' where id=i.id;
      v_held:=v_held+1; continue;
    end if;
    select * into payment from public.eva_finance_payments where empresa_id=i.empresa_id and provider='asaas' and provider_payment_id=c.provider_payment_id for update;
    if found then
      if payment.installment_id<>inst.id or payment.amount_cents<>(i.normalized_event->>'grossAmountCents')::bigint or payment.status<>'confirmed' then
        update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='payment_identity_conflict' where id=i.id; v_held:=v_held+1; continue;
      end if;
    else
      v_paid_at:=coalesce((i.normalized_event->>'paymentDate')::date::timestamptz,now());
      select round((i.normalized_event->>'grossAmountCents')::bigint*tax_rate_bps/10000.0)::bigint into v_tax from public.eva_finance_settings where empresa_id=i.empresa_id;
      if v_tax is null or i.normalized_event->>'netAmountCents' is null then
        update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='tax_policy_or_provider_net_missing' where id=i.id;
        v_held:=v_held+1; continue;
      end if;
      v_provider_fee:=(i.normalized_event->>'grossAmountCents')::bigint-(i.normalized_event->>'netAmountCents')::bigint;
      if v_tax+v_provider_fee>(i.normalized_event->>'grossAmountCents')::bigint then
        update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='tax_and_provider_fee_exceed_gross' where id=i.id;
        v_held:=v_held+1; continue;
      end if;
      insert into public.eva_finance_payments(empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at,raw_event_id)
      values(i.empresa_id,inst.id,'asaas',c.provider_payment_id,'confirmed',(i.normalized_event->>'grossAmountCents')::bigint,v_paid_at,i.event_id) returning * into payment;
      insert into public.eva_finance_receivables(empresa_id,payment_id,source_contract_id,gross_amount_cents,tax_amount_cents,provider_fee_amount_cents,net_amount_cents,status,available_at)
      values(i.empresa_id,payment.id,contract.id,payment.amount_cents,v_tax,v_provider_fee,payment.amount_cents-v_tax-v_provider_fee,'available',v_paid_at) on conflict(payment_id) do nothing;
      update public.eva_finance_installments set status=case when v_confirmed+payment.amount_cents<amount_cents then 'partial' else 'paid' end,updated_at=now() where id=inst.id;
    end if;
    insert into public.eva_clinic_entitlements(empresa_id,product_id,client_id,entitlement_type,status,remaining_uses,valid_until,source_ref,metadata)
    values(i.empresa_id,c.product_id,c.beneficiary_client_id,c.entitlement_type,'ACTIVE',c.remaining_uses,c.valid_until,'asaas:'||payment.id::text,jsonb_build_object('source','asaas_payment_inbox','inboxId',i.id,'paymentId',payment.id,'contractId',contract.id))
    on conflict do nothing returning * into entitlement;
    if entitlement.id is null then select * into entitlement from public.eva_clinic_entitlements where empresa_id=i.empresa_id and source_ref='asaas:'||payment.id::text for update; end if;
    insert into private.eva_clinic_received_entitlements(entitlement_id,payment_id,inbox_id) values(entitlement.id,payment.id,i.id) on conflict(entitlement_id) do nothing;
    insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload)
    values(i.empresa_id,c.product_id,'finance.asaas_payment',payment.id,'finance.asaas_payment.received','SYSTEM_RECONCILIATION',jsonb_build_object('inboxId',i.id,'eventId',i.event_id,'grossAmountCents',payment.amount_cents,'taxAmountCents',v_tax,'providerFeeAmountCents',v_provider_fee,'entitlementId',entitlement.id,'contractId',contract.id));
    update private.eva_finance_asaas_event_inbox set status='PROCESSED',processed_at=now(),hold_reason=null where id=i.id; v_processed:=v_processed+1;
  end loop;
  return jsonb_build_object('claimed',v_claimed,'processed',v_processed,'held',v_held,'externalEffects',false);
end;
$eva_asaas_closure$;

create or replace function private.eva_finance_reverse_asaas_payment_from_inbox(p_inbox_id uuid)
returns jsonb language plpgsql security definer
set search_path=pg_catalog,public,private
as $eva_asaas_reverse$
declare i private.eva_finance_asaas_event_inbox; c private.eva_finance_asaas_payment_correlations; v_payment public.eva_finance_payments; v_installment public.eva_finance_installments; v_remaining bigint; v_entitlements integer; v_status text; v_reason text;
begin
  select * into i from private.eva_finance_asaas_event_inbox where id=p_inbox_id for update;
  if not found or i.normalized_event->>'category'<>'REVIEW_REQUIRED' or i.normalized_event->>'eventType' not in ('PAYMENT_REFUNDED','PAYMENT_RECEIVED_IN_CASH_UNDONE') or i.normalized_event->>'paymentStatus' is distinct from 'REFUNDED' or i.normalized_event->>'paymentId' is null then raise exception 'Verified terminal Asaas review inbox event required' using errcode='22023'; end if;
  v_status:='refunded';
  v_reason:='Asaas review event '||i.event_id||': '||(i.normalized_event->>'eventType');
  select * into v_payment from public.eva_finance_payments where empresa_id=i.empresa_id and provider='asaas' and provider_payment_id=i.normalized_event->>'paymentId' for update;
  if not found then raise exception 'Asaas payment not found' using errcode='22023'; end if;
  select * into c from private.eva_finance_asaas_payment_correlations where empresa_id=i.empresa_id and account_ref=i.account_ref and provider_payment_id=v_payment.provider_payment_id for update;
  if not found or not exists(select 1 from private.eva_finance_asaas_event_inbox received where received.empresa_id=i.empresa_id and received.account_ref=i.account_ref and received.normalized_event->>'paymentId'=v_payment.provider_payment_id and received.normalized_event->>'eventType'='PAYMENT_RECEIVED' and received.normalized_event->>'category'='RECEIVED' and received.status='PROCESSED') then raise exception 'Refund account does not match canonical received payment' using errcode='22023'; end if;
  if not (case when (i.normalized_event->>'grossAmountCents') ~ '^[1-9][0-9]*$' then (i.normalized_event->>'grossAmountCents')::bigint=v_payment.amount_cents else false end) then raise exception 'Partial or unproven refund requires review hold' using errcode='22023'; end if;
  if v_payment.status in ('refunded','chargeback') then return jsonb_build_object('paymentId',v_payment.id,'inboxId',i.id,'idempotent',true,'status',v_payment.status); end if;
  if v_payment.status<>'confirmed' then raise exception 'Only confirmed Asaas payment can be reversed' using errcode='22023'; end if;
  update public.eva_finance_payments set status=v_status,reversed_at=now(),reversal_reason=v_reason,updated_at=now() where id=v_payment.id returning * into v_payment;
  update public.eva_finance_receivables set status='reversed',reversed_at=now(),reversal_reason=v_reason,updated_at=now() where payment_id=v_payment.id and status<>'reversed';
  update public.eva_clinic_entitlements set status='SUSPENDED',updated_at=now(),metadata=metadata || jsonb_build_object('reversedAt',now(),'reversalReason',v_reason,'reversalStatus',v_status,'inboxId',i.id) where empresa_id=i.empresa_id and source_ref='asaas:'||v_payment.id::text and status='ACTIVE';
  get diagnostics v_entitlements=row_count;
  select * into v_installment from public.eva_finance_installments where id=v_payment.installment_id for update;
  select coalesce(sum(amount_cents),0) into v_remaining from public.eva_finance_payments where installment_id=v_installment.id and status='confirmed';
  update public.eva_finance_installments set status=case when v_remaining=0 then 'pending' when v_remaining<amount_cents then 'partial' else 'paid' end,updated_at=now() where id=v_installment.id;
  insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,reason_code,payload)
  values(i.empresa_id,'finance.asaas_payment',v_payment.id,'finance.asaas_payment.reversed','SYSTEM_RECONCILIATION',jsonb_build_object('status',v_status,'reason',v_reason,'inboxId',i.id,'suspendedEntitlements',v_entitlements));
  return jsonb_build_object('paymentId',v_payment.id,'inboxId',i.id,'idempotent',false,'status',v_status,'suspendedEntitlements',v_entitlements,'remainingPaidCents',v_remaining,'externalEffects',false);
end;
$eva_asaas_reverse$;

revoke all on function public.eva_finance_asaas_payment_inbox_process(integer) from public,anon,authenticated;
grant execute on function public.eva_finance_asaas_payment_inbox_process(integer) to service_role;
revoke all on function private.eva_finance_reverse_asaas_payment_from_inbox(uuid) from public,anon,authenticated,service_role;
revoke all on function public.eva_finance_register_asaas_payment_correlation(uuid,text,text,uuid,uuid,uuid,uuid,text,bigint,text,integer,timestamptz,text,text,uuid) from public,anon,authenticated;
grant execute on function public.eva_finance_register_asaas_payment_correlation(uuid,text,text,uuid,uuid,uuid,uuid,text,bigint,text,integer,timestamptz,text,text,uuid) to service_role;

commit;
