-- Governed Asaas checkout issuance for an already reviewed accepted sale.
-- No provider request is performed by this migration; the Edge function is the
-- only effect adapter and must obtain an explicit, enabled runtime permit.
begin;

create table private.eva_finance_accepted_sale_checkout_intents (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  contract_id uuid not null references public.eva_finance_contracts(id) on delete restrict,
  installment_id uuid not null references public.eva_finance_installments(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  actor_user_id uuid not null references auth.users(id) on delete restrict,
  preparation_command_id uuid not null references public.eva_commands(id) on delete restrict,
  idempotency_key text not null check (length(idempotency_key) between 1 and 255),
  request_hash text not null check (request_hash ~ '^[0-9a-f]{64}$'),
  external_reference text not null unique check (length(external_reference) between 1 and 160),
  account_ref text,
  provider_customer_id text,
  provider_payment_id text unique,
  checkout_url text,
  issue_command_id uuid references public.eva_commands(id) on delete restrict,
  status text not null check (status in ('RESERVED','DISPATCHING','CREATED','UNKNOWN','FAILED')),
  error_code text check (error_code is null or error_code ~ '^[a-z0-9_]{1,80}$'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, idempotency_key),
  unique (installment_id)
);
alter table private.eva_finance_accepted_sale_checkout_intents enable row level security;
revoke all on table private.eva_finance_accepted_sale_checkout_intents from public, anon, authenticated, service_role;

insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
values ('finance.accepted-sale.checkout.issue','FINANCE','CONTRACT','CUSTOM','finance.management.manage','HIGH',true,true)
on conflict(command_type) do nothing;

create or replace function public.eva_finance_accepted_sale_checkout_claim(
  p_empresa_id uuid,p_actor_user_id uuid,p_contract_id uuid,p_installment_id uuid,
  p_idempotency_key text,p_acknowledge_external_effect boolean,p_reason text
) returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private
as $$
#variable_conflict use_variable
declare v_actor uuid; v_contract public.eva_finance_contracts; v_installment public.eva_finance_installments;
  v_offer public.eva_finance_offers; v_product public.eva_products; v_settings public.eva_finance_settings;
  v_command public.eva_commands; v_existing private.eva_finance_accepted_sale_checkout_intents;
  v_preparation uuid; v_hash text; v_reference text;
begin
  v_actor:=private.eva_resolve_profile_user_id(p_actor_user_id);
  if auth.role() is distinct from 'service_role' or not private.eva_finance_sale_actor_allowed(p_empresa_id,v_actor,true) then
    raise exception 'sale_checkout_actor_required' using errcode='42501'; end if;
  if nullif(btrim(p_idempotency_key),'') is null or length(p_idempotency_key)>255 or nullif(btrim(p_reason),'') is null or length(p_reason)>1000 or p_acknowledge_external_effect is not true then
    raise exception 'sale_checkout_explicit_approval_required' using errcode='22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended('finance.sale.checkout:'||p_empresa_id::text,0));
  select * into v_existing from private.eva_finance_accepted_sale_checkout_intents where empresa_id=p_empresa_id and idempotency_key=btrim(p_idempotency_key) for update;
  if found then
    if v_existing.contract_id is distinct from p_contract_id or v_existing.installment_id is distinct from p_installment_id then raise exception 'sale_checkout_idempotency_conflict' using errcode='23505'; end if;
    if v_existing.status='DISPATCHING' and v_existing.updated_at<=now()-interval '2 minutes' then update private.eva_finance_accepted_sale_checkout_intents set status='UNKNOWN',error_code='provider_outcome_unknown',updated_at=now() where id=v_existing.id returning * into v_existing; end if;
    return jsonb_build_object('intentId',v_existing.id,'outcome',lower(v_existing.status),'status',case when v_existing.status='DISPATCHING' then 'IN_PROGRESS' else v_existing.status end,'externalReference',v_existing.external_reference,'providerPaymentId',v_existing.provider_payment_id,'checkoutUrl',v_existing.checkout_url,'externalEffects',v_existing.status='CREATED');
  end if;
  select * into v_contract from public.eva_finance_contracts where id=p_contract_id and empresa_id=p_empresa_id for update;
  select * into v_installment from public.eva_finance_installments where id=p_installment_id and empresa_id=p_empresa_id for update;
  if not found or v_contract.id is null or v_installment.contract_id is distinct from v_contract.id or v_contract.status<>'draft' or v_contract.cancelled_at is not null or v_installment.status<>'pending' or v_installment.external_charge_id is not null then
    raise exception 'sale_checkout_not_issuable' using errcode='22023'; end if;
  select * into v_offer from public.eva_finance_offers where id=v_contract.offer_id and empresa_id=p_empresa_id for share;
  select * into v_product from public.eva_products where id=v_offer.sale_product_id for share;
  select * into v_settings from public.eva_finance_settings where empresa_id=p_empresa_id for share;
  if v_offer.id is null or v_product.id is null or not v_product.billing_enabled or v_product.status is distinct from 'active' or v_settings.gateway_provider is distinct from 'asaas' or v_settings.gateway_mode is distinct from 'live' then
    raise exception 'sale_checkout_billing_not_enabled' using errcode='22023'; end if;
  v_preparation:=(v_contract.commercial_snapshot->>'preparationCommandId')::uuid;
  select * into v_command from public.eva_commands where id=v_preparation and empresa_id=p_empresa_id and command_type='finance.accepted-sale.prepare' and aggregate_id=v_contract.id and status='EXECUTED';
  if not found or v_contract.commercial_snapshot->'offer' is distinct from to_jsonb(v_offer) or coalesce((v_contract.commercial_snapshot->'offer'->>'amount_cents')::bigint,-1)<>v_installment.amount_cents or v_contract.gross_amount_cents<>v_installment.amount_cents then
    raise exception 'sale_checkout_snapshot_invalid' using errcode='22023'; end if;
  v_hash:=encode(extensions.digest(jsonb_build_object('contractId',p_contract_id,'installmentId',p_installment_id,'amountCents',v_installment.amount_cents,'currency',v_contract.currency,'customerId',v_contract.customer_id,'preparationCommandId',v_preparation)::text,'sha256'),'hex');
  v_reference:='eva_sale:'||p_contract_id::text||':'||p_installment_id::text;
  insert into private.eva_finance_accepted_sale_checkout_intents(empresa_id,contract_id,installment_id,product_id,actor_user_id,preparation_command_id,idempotency_key,request_hash,external_reference,status)
  values(p_empresa_id,p_contract_id,p_installment_id,v_product.id,v_actor,v_preparation,btrim(p_idempotency_key),v_hash,v_reference,'DISPATCHING') returning * into v_existing;
  insert into public.eva_commands(empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,dry_run,reason_code,actor_user_id,approved_by,approved_at)
  values(p_empresa_id,v_product.id,'finance.accepted-sale.checkout.issue','finance.contract',p_contract_id,'sale-checkout:'||v_existing.id::text,jsonb_build_object('intentId',v_existing.id,'installmentId',p_installment_id,'externalReference',v_reference),'EXECUTED','finance.management.manage','HIGH',true,false,'CLEVEL_DECISION',v_actor,v_actor,now()) returning id into v_preparation;
  update private.eva_finance_accepted_sale_checkout_intents set issue_command_id=v_preparation where id=v_existing.id;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
  values(p_empresa_id,v_product.id,'finance.contract',p_contract_id,'finance.accepted-sale.checkout.issued','CLEVEL_DECISION',jsonb_build_object('intentId',v_existing.id,'externalReference',v_reference,'externalEffects',true),v_preparation,v_actor);
  return jsonb_build_object('intentId',v_existing.id,'outcome','claimed','externalReference',v_reference,'amountCents',v_installment.amount_cents,'currency',v_contract.currency);
end; $$;

create or replace function public.eva_finance_accepted_sale_checkout_finish(
  p_empresa_id uuid,p_actor_user_id uuid,p_intent_id uuid,p_account_ref text,p_provider_customer_id text,p_provider_payment_id text,p_checkout_url text,p_provider_amount_cents bigint,p_provider_currency text,p_external_reference text,p_reason text
) returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private
as $$
declare i private.eva_finance_accepted_sale_checkout_intents; c public.eva_finance_contracts; n public.eva_finance_installments; correlation jsonb; v_valid_until timestamptz;
begin
  if auth.role() is distinct from 'service_role' or not private.eva_finance_sale_actor_allowed(p_empresa_id,private.eva_resolve_profile_user_id(p_actor_user_id),true) then raise exception 'sale_checkout_service_role_required' using errcode='42501'; end if;
  select * into i from private.eva_finance_accepted_sale_checkout_intents where id=p_intent_id and empresa_id=p_empresa_id for update;
  if not found then raise exception 'sale_checkout_intent_missing' using errcode='P0002'; end if;
  if i.status='CREATED' then
    if i.account_ref is distinct from btrim(p_account_ref) or i.provider_customer_id is distinct from btrim(p_provider_customer_id) or i.provider_payment_id is distinct from btrim(p_provider_payment_id) or i.checkout_url is distinct from btrim(p_checkout_url) or p_provider_currency is distinct from 'BRL' or p_external_reference is distinct from i.external_reference then raise exception 'sale_checkout_receipt_conflict' using errcode='23505'; end if;
    return jsonb_build_object('intentId',i.id,'status','CREATED','checkoutUrl',i.checkout_url,'externalEffects',true,'replayed',true);
  end if;
  if i.status not in ('DISPATCHING','UNKNOWN') then raise exception 'sale_checkout_not_finishable' using errcode='22023'; end if;
  select * into c from public.eva_finance_contracts where id=i.contract_id and empresa_id=p_empresa_id for update;
  select * into n from public.eva_finance_installments where id=i.installment_id and empresa_id=p_empresa_id for update;
  if c.commercial_snapshot#>>'{offer,billing_interval}' is distinct from 'monthly' then raise exception 'sale_checkout_monthly_pa_required' using errcode='22023'; end if;
  if nullif(btrim(p_account_ref),'') is null or nullif(btrim(p_provider_customer_id),'') is null or nullif(btrim(p_provider_payment_id),'') is null or nullif(btrim(p_checkout_url),'') is null or p_provider_amount_cents is distinct from n.amount_cents or p_provider_currency is distinct from 'BRL' or p_external_reference is distinct from i.external_reference or n.external_charge_id is not null or c.status is distinct from 'draft' then raise exception 'sale_checkout_provider_receipt_invalid' using errcode='22023'; end if;
  update public.eva_finance_contracts set status='active',starts_at=coalesce(starts_at,current_date),updated_at=now() where id=c.id;
  update public.eva_finance_installments set external_charge_id=btrim(p_provider_payment_id),updated_at=now() where id=n.id;
  -- The approved B2C monthly plan covers PA 24/7 for its bounded billing cycle.
  -- PA is not a per-visit quota; a later renewal still needs new evidence.
  v_valid_until:=now()+interval '1 month';
  select public.eva_finance_register_asaas_payment_correlation(p_empresa_id,btrim(p_account_ref),btrim(p_provider_payment_id),c.id,n.id,i.product_id,c.source_lead_id,'PA',n.amount_cents,i.external_reference,null,v_valid_until,'sale-checkout:'||i.id::text,btrim(p_reason),p_actor_user_id) into correlation;
  update private.eva_finance_accepted_sale_checkout_intents set status='CREATED',account_ref=btrim(p_account_ref),provider_customer_id=btrim(p_provider_customer_id),provider_payment_id=btrim(p_provider_payment_id),checkout_url=btrim(p_checkout_url),error_code=null,updated_at=now() where id=i.id;
  return jsonb_build_object('intentId',i.id,'status','CREATED','checkoutUrl',btrim(p_checkout_url),'correlation',correlation,'externalEffects',true);
end; $$;

create or replace function public.eva_finance_accepted_sale_checkout_context(p_empresa_id uuid,p_actor_user_id uuid,p_intent_id uuid)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare i private.eva_finance_accepted_sale_checkout_intents; c public.eva_finance_contracts; n public.eva_finance_installments; u public.eva_finance_customers;
begin
 if auth.role() is distinct from 'service_role' or not private.eva_finance_sale_actor_allowed(p_empresa_id,private.eva_resolve_profile_user_id(p_actor_user_id),true) then raise exception 'sale_checkout_context_denied' using errcode='42501'; end if;
 select * into i from private.eva_finance_accepted_sale_checkout_intents where id=p_intent_id and empresa_id=p_empresa_id;
 select * into c from public.eva_finance_contracts where id=i.contract_id and empresa_id=p_empresa_id;
 select * into n from public.eva_finance_installments where id=i.installment_id and contract_id=c.id;
 select * into u from public.eva_finance_customers where id=c.customer_id and empresa_id=p_empresa_id;
 if i.id is null or c.id is null or n.id is null or u.id is null then raise exception 'sale_checkout_context_missing' using errcode='P0002'; end if;
 return jsonb_build_object('intentId',i.id,'status',case when i.status='DISPATCHING' then 'IN_PROGRESS' else i.status end,'checkoutUrl',i.checkout_url,'externalEffects',i.status='CREATED','externalReference',i.external_reference,'contractId',c.id,'installmentId',n.id,'amountCents',n.amount_cents,'dueDate',n.due_date,'currency',c.currency,'customer',jsonb_build_object('legalName',u.legal_name,'document',u.document,'phone',u.phone));
end; $$;

create or replace function public.eva_finance_accepted_sale_checkout_find(p_empresa_id uuid,p_actor_user_id uuid,p_contract_id uuid,p_installment_id uuid)
returns uuid language plpgsql security definer set search_path=pg_catalog,public,private as $$
declare v_id uuid;
begin
 if auth.role() is distinct from 'service_role' or not private.eva_finance_sale_actor_allowed(p_empresa_id,private.eva_resolve_profile_user_id(p_actor_user_id),true) then raise exception 'sale_checkout_context_denied' using errcode='42501'; end if;
 select id into v_id from private.eva_finance_accepted_sale_checkout_intents where empresa_id=p_empresa_id and contract_id=p_contract_id and installment_id=p_installment_id;
 return v_id;
end; $$;

create or replace function public.eva_finance_accepted_sale_checkout_unknown(p_empresa_id uuid,p_intent_id uuid,p_error_code text)
returns void language plpgsql security definer set search_path=pg_catalog,public,private as $$
begin
 if auth.role() is distinct from 'service_role' or p_error_code !~ '^[a-z0-9_]{1,80}$' then raise exception 'sale_checkout_unknown_denied' using errcode='42501'; end if;
 update private.eva_finance_accepted_sale_checkout_intents set status='UNKNOWN',error_code=p_error_code,updated_at=now() where id=p_intent_id and empresa_id=p_empresa_id and status='DISPATCHING';
end; $$;

revoke all on function public.eva_finance_accepted_sale_checkout_claim(uuid,uuid,uuid,uuid,text,boolean,text) from public,anon,authenticated;
revoke all on function public.eva_finance_accepted_sale_checkout_finish(uuid,uuid,uuid,text,text,text,text,bigint,text,text,text) from public,anon,authenticated;
revoke all on function public.eva_finance_accepted_sale_checkout_unknown(uuid,uuid,text) from public,anon,authenticated;
revoke all on function public.eva_finance_accepted_sale_checkout_context(uuid,uuid,uuid) from public,anon,authenticated;
revoke all on function public.eva_finance_accepted_sale_checkout_find(uuid,uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.eva_finance_accepted_sale_checkout_claim(uuid,uuid,uuid,uuid,text,boolean,text) to service_role;
grant execute on function public.eva_finance_accepted_sale_checkout_finish(uuid,uuid,uuid,text,text,text,text,bigint,text,text,text) to service_role;
grant execute on function public.eva_finance_accepted_sale_checkout_unknown(uuid,uuid,text) to service_role;
grant execute on function public.eva_finance_accepted_sale_checkout_context(uuid,uuid,uuid) to service_role;
grant execute on function public.eva_finance_accepted_sale_checkout_find(uuid,uuid,uuid,uuid) to service_role;
commit;
