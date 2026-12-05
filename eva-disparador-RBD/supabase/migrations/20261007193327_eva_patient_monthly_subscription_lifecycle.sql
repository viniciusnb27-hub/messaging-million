-- Monthly PIX is an Asaas mapping over Finance V11 contracts/installments.
-- No provider calls, offer approval, patient backfill, or second ledger.
begin;

create table private.eva_patient_plan_subscriptions (
 id uuid primary key default gen_random_uuid(),
 contract_id uuid not null unique references public.eva_finance_contracts(id) on delete restrict,
 intent_id uuid not null unique references private.eva_finance_accepted_sale_checkout_intents(id) on delete restrict,
 empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
 product_id uuid not null references public.eva_products(id) on delete restrict,
 actor_user_id uuid not null references auth.users(id) on delete restrict,
 external_reference text not null unique,
 amount_cents bigint not null check(amount_cents>0),
 first_due_date date not null,
 account_ref text,
 provider_subscription_id text,
 provider_customer_id text,
 status text not null default 'DISPATCHING' check(status in ('DISPATCHING','UNKNOWN','CREATED','FAILED','CANCELLED')),
 version bigint not null default 1,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(account_ref,provider_subscription_id),
 check ((provider_subscription_id is null and provider_customer_id is null and account_ref is null)
   or (provider_subscription_id ~ '^[^[:space:][:cntrl:]]{1,255}$'
    and provider_customer_id ~ '^[^[:space:][:cntrl:]]{1,255}$'
    and account_ref ~ '^[^[:space:][:cntrl:]]{1,255}$'))
);
create table private.eva_patient_plan_subscription_periods (
 id uuid primary key default gen_random_uuid(),
 subscription_id uuid not null references private.eva_patient_plan_subscriptions(id) on delete restrict,
 installment_id uuid not null unique references public.eva_finance_installments(id) on delete restrict,
 account_ref text not null,
 provider_payment_id text not null,
 payment_url text check(payment_url is null or payment_url ~ '^https://(www\.)?asaas\.com/[^[:space:][:cntrl:]#]*$'),
 period_no integer not null check(period_no>=0),
 due_date date not null,
 coverage_until timestamptz not null,
 status text not null default 'PENDING' check(status in ('PENDING','OVERDUE','RECEIVED','CANCELLED','REFUNDED','CHARGEBACK')),
 last_inbox_id uuid references private.eva_finance_asaas_event_inbox(id) on delete restrict,
 unique(subscription_id,period_no),
 unique(subscription_id,due_date),
 unique(account_ref,provider_payment_id)
);
alter table private.eva_patient_plan_subscriptions enable row level security;
alter table private.eva_patient_plan_subscription_periods enable row level security;
revoke all on private.eva_patient_plan_subscriptions,private.eva_patient_plan_subscription_periods from public,anon,authenticated,service_role;

insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
values('patient.plan.subscription.transition','FINANCE','CONTRACT','CUSTOM','patient.plan.self','HIGH',false,false)
on conflict(command_type) do nothing;

create function private.eva_patient_plan_native_actor(p_actor uuid,p_input jsonb)
returns boolean language sql stable security definer set search_path='' as $$
 select coalesce(private.eva_patient_plan_actor(p_actor),false)
 and coalesce(p_input->>'nativeProof','') ~ '^[0-9a-f]{64}$'
 and exists(select 1 from private.eva_patient_auth_accounts a
  join private.eva_patient_auth_devices d on d.user_id=a.user_id
  join auth.sessions s on s.id=d.native_session_id and s.user_id=a.user_id
  where a.user_id=p_actor and private.eva_patient_auth_scoped(p_actor,a.empresa_id)
   and d.native_session_id::text=p_input->>'nativeSessionId'
   and d.proof_hash=encode(extensions.digest(p_input->>'nativeProof','sha256'),'hex')
   and d.revoked_at is null and d.expires_at>now() and d.unlocked_until>now()
   and (s.not_after is null or s.not_after>now()));
$$;
revoke all on function private.eva_patient_plan_native_actor(uuid,jsonb) from public,anon,authenticated,service_role;

create function private.eva_patient_plan_subscription_record(p_id uuid,p_action text,p_evidence jsonb)
returns void language plpgsql security definer set search_path='' as $$
declare s private.eva_patient_plan_subscriptions; cmd uuid:=gen_random_uuid(); key text;
begin
 select * into strict s from private.eva_patient_plan_subscriptions where id=p_id;
 key:='patient-subscription:'||s.id||':'||p_action||':'||encode(extensions.digest(p_evidence::text,'sha256'),'hex');
 if exists(select 1 from public.eva_commands where empresa_id=s.empresa_id and command_type='patient.plan.subscription.transition' and idempotency_key=key) then return; end if;
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id)
 values(cmd,s.empresa_id,s.product_id,'patient.plan.subscription.transition','finance.contract',s.contract_id,key,
  p_evidence||jsonb_build_object('subscriptionId',s.id,'action',p_action),'EXECUTED','patient.plan.self','HIGH',false,'FINANCE_CONTROL',s.actor_user_id);
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 values(s.empresa_id,s.product_id,'finance.contract',s.contract_id,'patient.plan.subscription.'||p_action,'FINANCE_CONTROL',
  p_evidence||jsonb_build_object('subscriptionId',s.id),cmd,s.actor_user_id);
end; $$;
revoke all on function private.eva_patient_plan_subscription_record(uuid,text,jsonb) from public,anon,authenticated,service_role;

-- A provider payment is correlated only to an already validated subscription.
-- The calendar anchor is the immutable first due date, never emission/receipt now().
create function private.eva_patient_plan_subscription_period(p_subscription_id uuid,p_payment_id text,p_due_date date)
returns uuid language plpgsql security definer set search_path='' as $$
declare s private.eva_patient_plan_subscriptions; c public.eva_finance_contracts;
 p private.eva_patient_plan_subscription_periods; n public.eva_finance_installments;
 period_no integer; expected_date date; deadline timestamptz; cmd uuid;
begin
 select * into strict s from private.eva_patient_plan_subscriptions where id=p_subscription_id for update;
 select * into strict c from public.eva_finance_contracts where id=s.contract_id and empresa_id=s.empresa_id for update;
 if s.provider_subscription_id is null or s.status='CANCELLED' or c.cancelled_at is not null
  or coalesce(p_payment_id,'') !~ '^[^[:space:][:cntrl:]]{1,255}$' or p_due_date is null then
  raise exception 'patient_subscription_period_denied' using errcode='22023'; end if;
 period_no:=(extract(year from p_due_date)::integer-extract(year from s.first_due_date)::integer)*12
   +extract(month from p_due_date)::integer-extract(month from s.first_due_date)::integer;
 if period_no<0 or period_no>1200 then raise exception 'patient_subscription_period_invalid' using errcode='22023'; end if;
 expected_date:=(s.first_due_date+make_interval(months=>period_no))::date;
 deadline:=((s.first_due_date+make_interval(months=>period_no+1))::date::timestamp at time zone 'UTC');
 if expected_date is distinct from p_due_date then raise exception 'patient_subscription_period_invalid' using errcode='22023'; end if;
 select * into p from private.eva_patient_plan_subscription_periods where subscription_id=s.id and due_date=p_due_date for update;
 if p.id is not null then
  if p.provider_payment_id is distinct from p_payment_id or p.account_ref is distinct from s.account_ref then
   raise exception 'patient_subscription_payment_conflict' using errcode='23505'; end if;
  return p.id;
 end if;
 if exists(select 1 from private.eva_patient_plan_subscription_periods where account_ref=s.account_ref and provider_payment_id=p_payment_id) then
  raise exception 'patient_subscription_payment_conflict' using errcode='23505'; end if;
 if period_no=0 then
  select * into strict n from public.eva_finance_installments where id=(select installment_id from private.eva_finance_accepted_sale_checkout_intents where id=s.intent_id) and contract_id=c.id for update;
  if n.due_date is distinct from p_due_date or n.amount_cents is distinct from s.amount_cents
   or (n.external_charge_id is not null and n.external_charge_id is distinct from p_payment_id) then
   raise exception 'patient_subscription_payment_conflict' using errcode='23505'; end if;
 else
  if exists(select 1 from public.eva_finance_installments where contract_id=c.id and (due_date=p_due_date or installment_number=period_no+1)) then
   raise exception 'patient_subscription_installment_conflict' using errcode='23505'; end if;
  insert into public.eva_finance_installments(empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id)
  values(s.empresa_id,c.id,period_no+1,p_due_date,s.amount_cents,'pending','eva_patient_subscription',s.id||':'||period_no) returning * into n;
 end if;
 update public.eva_finance_installments set external_charge_id=p_payment_id,updated_at=now() where id=n.id;
 perform private.eva_patient_plan_subscription_record(s.id,'period-correlated',jsonb_build_object('providerPaymentId',p_payment_id,'dueDate',p_due_date,'installmentId',n.id));
 select id into strict cmd from public.eva_commands where empresa_id=s.empresa_id and command_type='patient.plan.subscription.transition'
  and aggregate_id=c.id and payload->>'providerPaymentId'=p_payment_id and payload->>'action'='period-correlated';
 insert into private.eva_finance_asaas_payment_correlations(empresa_id,account_ref,provider_payment_id,external_reference,installment_id,product_id,beneficiary_client_id,entitlement_type,remaining_uses,valid_until,source_contract_id,expected_amount_cents,command_id)
 values(s.empresa_id,s.account_ref,p_payment_id,s.external_reference,n.id,s.product_id,c.source_lead_id,'PA',null,deadline,c.id,s.amount_cents,cmd)
 on conflict(installment_id) do nothing;
 if not exists(select 1 from private.eva_finance_asaas_payment_correlations where installment_id=n.id and empresa_id=s.empresa_id
   and account_ref=s.account_ref and provider_payment_id=p_payment_id and source_contract_id=c.id and expected_amount_cents=s.amount_cents
   and beneficiary_client_id=c.source_lead_id and product_id=s.product_id and external_reference=s.external_reference) then
  raise exception 'patient_subscription_correlation_conflict' using errcode='23505'; end if;
 update private.eva_finance_asaas_payment_correlations set valid_until=deadline where installment_id=n.id;
 insert into private.eva_patient_plan_subscription_periods(subscription_id,installment_id,account_ref,provider_payment_id,period_no,due_date,coverage_until)
 values(s.id,n.id,s.account_ref,p_payment_id,period_no,p_due_date,deadline) returning * into p;
 return p.id;
end; $$;
revoke all on function private.eva_patient_plan_subscription_period(uuid,text,date) from public,anon,authenticated,service_role;

create function public.eva_patient_plan_subscription_command(p_actor_user_id uuid,p_action text,p_input jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare s private.eva_patient_plan_subscriptions; i private.eva_finance_accepted_sale_checkout_intents;
 c public.eva_finance_contracts; n public.eva_finance_installments; ctx jsonb; result jsonb; first_payment jsonb; period_id uuid;
begin
 if auth.role() is distinct from 'service_role' or jsonb_typeof(p_input) is distinct from 'object'
  or not coalesce(private.eva_patient_plan_native_actor(p_actor_user_id,p_input),false)
  or p_action is null or p_action not in ('claim','context','finish','reconcile','unknown','failed','cancel') then
  raise exception 'patient_subscription_access_denied' using errcode='42501'; end if;
 if p_action='claim' then
  -- The existing self-checkout authority owns price, offer approval, tenant,
  -- actor, contract and idempotency. No management-capability impersonation.
  result:=public.eva_patient_plan_checkout_command(p_actor_user_id,'claim',p_input);
  select * into strict i from private.eva_finance_accepted_sale_checkout_intents where id=(result->>'intentId')::uuid for update;
  select * into s from private.eva_patient_plan_subscriptions where intent_id=i.id for update;
  if s.id is null then
   if result->>'status' is distinct from 'CLAIMED' then raise exception 'patient_subscription_reconciliation_required' using errcode='42501'; end if;
   select * into strict n from public.eva_finance_installments where id=i.installment_id;
   insert into private.eva_patient_plan_subscriptions(contract_id,intent_id,empresa_id,product_id,actor_user_id,external_reference,amount_cents,first_due_date)
   values(i.contract_id,i.id,i.empresa_id,i.product_id,p_actor_user_id,i.external_reference,n.amount_cents,n.due_date) returning * into s;
   perform private.eva_patient_plan_subscription_record(s.id,'claimed',jsonb_build_object('intentId',i.id));
  elsif s.status='CANCELLED' then raise exception 'patient_subscription_cancelled' using errcode='42501';
  elsif s.provider_subscription_id is not null and result->>'status'='CLAIMED' then
   raise exception 'patient_subscription_reconciliation_required' using errcode='42501';
  end if;
  return result||jsonb_build_object('subscriptionId',s.provider_subscription_id);
 end if;
 select * into s from private.eva_patient_plan_subscriptions where intent_id=(p_input->>'intentId')::uuid for update;
 if s.id is null or s.actor_user_id is distinct from p_actor_user_id then raise exception 'patient_subscription_access_denied' using errcode='42501'; end if;
 select * into strict i from private.eva_finance_accepted_sale_checkout_intents where id=s.intent_id for update;
 select * into strict c from public.eva_finance_contracts where id=s.contract_id and empresa_id=s.empresa_id for update;
 if not exists(select 1 from public.eva_client_auth_links where empresa_id=s.empresa_id and client_id=c.source_lead_id and user_id=p_actor_user_id and status='ACTIVE') then
  raise exception 'patient_subscription_access_denied' using errcode='42501'; end if;
 if p_action='cancel' then
  if s.status<>'CANCELLED' then
   update private.eva_patient_plan_subscriptions set status='CANCELLED',version=version+1,updated_at=now() where id=s.id;
   update public.eva_finance_contracts set status='cancelled',cancelled_at=coalesce(cancelled_at,now()),updated_at=now() where id=c.id;
   update public.eva_client_relationships set status='ENDED',valid_until=now()
    where empresa_id=c.empresa_id and product_id=s.product_id and responsible_client_id=c.source_lead_id
     and relationship_type='DEPENDENT' and status='ACTIVE' and metadata->>'patientPlanContractId'=c.id::text;
   perform private.eva_patient_plan_subscription_record(s.id,'cancelled',jsonb_build_object('providerCancellationPending',true));
   perform private.eva_patient_plan_subscription_restrict(s.id);
  end if;
  return jsonb_build_object('status','CANCELLED','providerCancellationPending',true,'benefitActivated',false);
 end if;
 if s.status='CANCELLED' or c.cancelled_at is not null then raise exception 'patient_subscription_cancelled' using errcode='42501'; end if;
 ctx:=public.eva_patient_plan_checkout_command(p_actor_user_id,'context',jsonb_build_object('intentId',s.intent_id));
 if p_action='context' then return ctx||jsonb_build_object('subscriptionId',s.provider_subscription_id,'customerId',s.provider_customer_id,
  'accountRef',s.account_ref,'status',i.status,'cycle','MONTHLY','billingType','PIX'); end if;
 if p_action in ('unknown','failed') and not(p_action='unknown' and p_input->>'subscriptionId' is not null) then
  if p_action='failed' and s.provider_subscription_id is not null then raise exception 'patient_subscription_retry_denied' using errcode='42501'; end if;
  perform public.eva_patient_plan_checkout_command(p_actor_user_id,p_action,jsonb_build_object('intentId',s.intent_id));
  if i.status='DISPATCHING' then
   update private.eva_patient_plan_subscriptions set status=case when p_action='unknown' then 'UNKNOWN' else 'FAILED' end,version=version+1,updated_at=now() where id=s.id;
   perform private.eva_patient_plan_subscription_record(s.id,p_action,'{}'::jsonb);
  end if;
  return jsonb_build_object('recorded',true,'benefitActivated',false);
 end if;
 if coalesce(p_input->>'accountRef','') !~ '^[^[:space:][:cntrl:]]{1,255}$'
  or coalesce(p_input->>'subscriptionId','') !~ '^[^[:space:][:cntrl:]]{1,255}$'
  or coalesce(p_input->>'customerId','') !~ '^[^[:space:][:cntrl:]]{1,255}$'
  or p_input->>'cycle' is distinct from 'MONTHLY' or p_input->>'billingType' is distinct from 'PIX'
  or p_input->>'externalReference' is distinct from s.external_reference
  or (p_input->>'amountCents')::bigint is distinct from s.amount_cents
  or p_input->>'dueDate' is distinct from s.first_due_date::text then
  raise exception 'patient_subscription_receipt_invalid' using errcode='22023'; end if;
 if s.provider_subscription_id is not null and (s.provider_subscription_id is distinct from p_input->>'subscriptionId'
  or s.provider_customer_id is distinct from p_input->>'customerId' or s.account_ref is distinct from p_input->>'accountRef') then
  raise exception 'patient_subscription_receipt_conflict' using errcode='23505'; end if;
 if i.status not in ('DISPATCHING','UNKNOWN','CREATED') then raise exception 'patient_subscription_receipt_invalid' using errcode='22023'; end if;
 update private.eva_patient_plan_subscriptions set provider_subscription_id=p_input->>'subscriptionId',provider_customer_id=p_input->>'customerId',
  account_ref=p_input->>'accountRef',status=case when status='CREATED' then status else 'UNKNOWN' end,version=version+1,updated_at=now()
  where id=s.id and provider_subscription_id is null;
 perform private.eva_patient_plan_subscription_record(s.id,'mapped',jsonb_build_object('subscriptionId',p_input->>'subscriptionId','accountRef',p_input->>'accountRef','customerId',p_input->>'customerId'));
 first_payment:=p_input->'firstPayment';
 if p_action='unknown' then first_payment:=null; end if;
 if first_payment is null or first_payment='null'::jsonb then
  if i.status='CREATED' then return jsonb_build_object('status','CREATED','intentId',i.id,'subscriptionId',p_input->>'subscriptionId','paymentUrl',i.checkout_url,'benefitActivated',false); end if;
  perform public.eva_patient_plan_checkout_command(p_actor_user_id,'unknown',jsonb_build_object('intentId',s.intent_id));
  -- The subscription exists; its first payment is still being reconciled.
  -- The contract can receive canonically matched webhook evidence now.
  update public.eva_finance_contracts set status='active',starts_at=coalesce(starts_at,s.first_due_date),updated_at=now() where id=c.id and status='draft';
  return jsonb_build_object('status','UNKNOWN','intentId',i.id,'subscriptionId',p_input->>'subscriptionId','paymentUrl',null,'benefitActivated',false);
 end if;
 if jsonb_typeof(first_payment)<>'object' or coalesce(first_payment->>'invoiceUrl','') !~ '^https://(www\.)?asaas\.com/[^[:space:][:cntrl:]#]*$'
  or first_payment->>'subscriptionId' is distinct from p_input->>'subscriptionId'
  or first_payment->>'customerId' is distinct from p_input->>'customerId' or first_payment->>'dueDate' is distinct from s.first_due_date::text
  or first_payment->>'externalReference' is distinct from s.external_reference or (first_payment->>'amountCents')::bigint is distinct from s.amount_cents then
  raise exception 'patient_subscription_first_payment_invalid' using errcode='22023'; end if;
 if exists(select 1 from private.eva_patient_plan_subscription_periods where subscription_id=s.id and period_no=0) then
  period_id:=private.eva_patient_plan_subscription_period(s.id,first_payment->>'paymentId',s.first_due_date);
  update private.eva_patient_plan_subscription_periods set payment_url=first_payment->>'invoiceUrl' where id=period_id;
  if i.checkout_url is not null and i.checkout_url is distinct from first_payment->>'invoiceUrl' then
   raise exception 'patient_subscription_receipt_conflict' using errcode='23505'; end if;
  update private.eva_finance_accepted_sale_checkout_intents set status='CREATED',account_ref=p_input->>'accountRef',
   provider_customer_id=p_input->>'customerId',provider_payment_id=first_payment->>'paymentId',checkout_url=first_payment->>'invoiceUrl',error_code=null,updated_at=now()
   where id=i.id;
  update private.eva_patient_plan_subscriptions set status='CREATED',version=version+1,updated_at=now() where id=s.id and status<>'CREATED';
  perform private.eva_patient_plan_subscription_record(s.id,'checkout-reconciled',jsonb_build_object('periodId',period_id,'paymentUrl',first_payment->>'invoiceUrl'));
  return jsonb_build_object('status','CREATED','intentId',i.id,'subscriptionId',p_input->>'subscriptionId','paymentUrl',first_payment->>'invoiceUrl','benefitActivated',false,'replayed',true);
 end if;
 -- Receipt validation and existing correlation writer stay canonical. A
 -- previously reconciled subscription may already have activated its contract.
 if i.status<>'CREATED' and c.status='active' and not exists(select 1 from private.eva_patient_plan_subscription_periods where subscription_id=s.id) then
  update public.eva_finance_contracts set status='draft' where id=c.id;
 end if;
 result:=public.eva_patient_plan_checkout_command(p_actor_user_id,'finish',jsonb_build_object('intentId',s.intent_id,
  'accountRef',p_input->>'accountRef','providerCustomerId',p_input->>'customerId','providerPaymentId',first_payment->>'paymentId',
  'paymentUrl',first_payment->>'invoiceUrl','currency','BRL','amountCents',s.amount_cents,'externalReference',s.external_reference));
 period_id:=private.eva_patient_plan_subscription_period(s.id,first_payment->>'paymentId',s.first_due_date);
 update private.eva_patient_plan_subscription_periods set payment_url=first_payment->>'invoiceUrl' where id=period_id;
 update private.eva_patient_plan_subscriptions set status='CREATED',version=version+1,updated_at=now() where id=s.id;
 return result||jsonb_build_object('subscriptionId',p_input->>'subscriptionId','intentId',i.id);
end; $$;
revoke all on function public.eva_patient_plan_subscription_command(uuid,text,jsonb) from public,anon,authenticated;
grant execute on function public.eva_patient_plan_subscription_command(uuid,text,jsonb) to service_role;

-- Suspend only entitlement projections. Financial refund compensation remains
-- exclusively in the existing Finance V11 inbox worker.
create function private.eva_patient_plan_subscription_restrict(p_subscription_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare s private.eva_patient_plan_subscriptions;
begin
 select * into strict s from private.eva_patient_plan_subscriptions where id=p_subscription_id;
 update public.eva_clinic_entitlements e set status='SUSPENDED'
 where e.status='ACTIVE' and exists(select 1 from private.eva_clinic_received_entitlements r
  join public.eva_finance_payments pay on pay.id=r.payment_id
  join private.eva_patient_plan_subscription_periods p on p.installment_id=pay.installment_id and p.subscription_id=s.id
  where r.entitlement_id=e.id and (s.status='CANCELLED' or p.status in ('CANCELLED','REFUNDED','CHARGEBACK')
   or exists(select 1 from private.eva_patient_plan_subscription_periods overdue where overdue.subscription_id=s.id
    and overdue.status='OVERDUE' and overdue.due_date<=current_date and overdue.due_date>=p.due_date)));
end; $$;
revoke all on function private.eva_patient_plan_subscription_restrict(uuid) from public,anon,authenticated,service_role;

create function private.eva_patient_plan_period_entitlement()
returns trigger language plpgsql security definer set search_path='' as $$
declare p private.eva_patient_plan_subscription_periods; subscription_status text;
begin
 select period.* into p
 from private.eva_patient_plan_subscription_periods period
 join public.eva_finance_payments payment on payment.installment_id=period.installment_id
 join private.eva_patient_plan_subscriptions sub on sub.id=period.subscription_id
 where new.source_ref='asaas:'||payment.id::text and payment.empresa_id=new.empresa_id;
 if p.id is not null then
  select status into subscription_status from private.eva_patient_plan_subscriptions where id=p.subscription_id;
  new.valid_from:=p.due_date::timestamp at time zone 'UTC';
  new.valid_until:=least(coalesce(new.valid_until,p.coverage_until),p.coverage_until);
  if subscription_status='CANCELLED' or p.status in ('CANCELLED','REFUNDED','CHARGEBACK') then new.status:='SUSPENDED';
  elsif new.valid_until<=now() then new.status:='EXPIRED'; end if;
 end if;
 return new;
end; $$;
revoke all on function private.eva_patient_plan_period_entitlement() from public,anon,authenticated,service_role;
create trigger eva_patient_plan_period_entitlement before insert on public.eva_clinic_entitlements
 for each row execute function private.eva_patient_plan_period_entitlement();

-- Preserve the original normalized-event validator and deduplication contract.
-- Optional subscription evidence is validated before it is attached to the inbox.
alter function public.eva_finance_asaas_event_receive(uuid,text,jsonb) rename to eva_finance_asaas_event_receive_without_subscription;
revoke all on function public.eva_finance_asaas_event_receive_without_subscription(uuid,text,jsonb) from public,anon,authenticated,service_role;
create function public.eva_finance_asaas_event_receive(p_empresa_id uuid,p_account_ref text,p_event jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare prior private.eva_finance_asaas_event_inbox; result jsonb; key text;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
 if jsonb_typeof(p_event) is distinct from 'object' then raise exception 'Invalid normalized Asaas event' using errcode='22023'; end if;
 foreach key in array array['subscriptionId','customerId'] loop
  if p_event ? key and (jsonb_typeof(p_event->key) is distinct from 'string' or coalesce(p_event->>key,'') !~ '^[^[:space:][:cntrl:]]{1,255}$') then
   raise exception 'Invalid normalized Asaas subscription event' using errcode='22023'; end if;
 end loop;
 if p_event ? 'dueDate' then
  if jsonb_typeof(p_event->'dueDate') is distinct from 'string' or coalesce(p_event->>'dueDate','') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
   or to_char((p_event->>'dueDate')::date,'YYYY-MM-DD') is distinct from p_event->>'dueDate' then
   raise exception 'Invalid normalized Asaas subscription event' using errcode='22023'; end if;
 end if;
 if p_event ? 'paymentUrl' and (jsonb_typeof(p_event->'paymentUrl') is distinct from 'string'
  or coalesce(p_event->>'paymentUrl','') !~ '^https://(www\.)?asaas\.com/[^[:space:][:cntrl:]#]*$') then
  raise exception 'Invalid normalized Asaas subscription event' using errcode='22023'; end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('asaas-inbox:'||p_account_ref||':'||(p_event->>'eventId'),0));
 select * into prior from private.eva_finance_asaas_event_inbox where account_ref=p_account_ref and event_id=p_event->>'eventId' for update;
 if prior.id is not null then
  if prior.empresa_id is distinct from p_empresa_id then raise exception 'Asaas event identity conflict' using errcode='23505'; end if;
  -- Pre-monthly normalization omitted these four fields, including when the
  -- upstream payment already belonged to a subscription. Accept only the
  -- exact historical envelope as an immutable duplicate, never as enrichment
  -- or authority to create a new period/receipt. Modern envelopes stay exact.
  if prior.normalized_event is distinct from p_event and not (
   not (prior.normalized_event ?| array['subscriptionId','customerId','dueDate','paymentUrl'])
   and prior.normalized_event=p_event-array['subscriptionId','customerId','dueDate','paymentUrl']) then
   raise exception 'Asaas event identity conflict' using errcode='23505'; end if;
  return jsonb_build_object('id',prior.id,'status',prior.status,'duplicate',true,'externalEffects',false);
 end if;
 result:=public.eva_finance_asaas_event_receive_without_subscription(p_empresa_id,p_account_ref,p_event-array['subscriptionId','customerId','dueDate','paymentUrl']);
 update private.eva_finance_asaas_event_inbox set normalized_event=p_event where id=(result->>'id')::uuid;
 return result;
end; $$;
revoke all on function public.eva_finance_asaas_event_receive(uuid,text,jsonb) from public,anon,authenticated;
grant execute on function public.eva_finance_asaas_event_receive(uuid,text,jsonb) to service_role;

create function private.eva_patient_plan_subscription_inbox(p_inbox_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare i private.eva_finance_asaas_event_inbox; s private.eva_patient_plan_subscriptions;
 p private.eva_patient_plan_subscription_periods; period_id uuid; event_status text;
begin
 select * into strict i from private.eva_finance_asaas_event_inbox where id=p_inbox_id for update;
 select sub.* into s from private.eva_patient_plan_subscriptions sub
 left join private.eva_finance_asaas_payment_correlations corr on corr.source_contract_id=sub.contract_id
  and corr.account_ref=i.account_ref and corr.provider_payment_id=i.normalized_event->>'paymentId'
 where (sub.account_ref=i.account_ref and sub.provider_subscription_id=i.normalized_event->>'subscriptionId') or corr.id is not null
 order by sub.id limit 1 for update of sub;
 if s.id is null then
  if i.normalized_event ? 'subscriptionId' then
   update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='canonical_subscription_missing' where id=i.id;
  end if;
  return;
 end if;
 if s.empresa_id is distinct from i.empresa_id or s.account_ref is distinct from i.account_ref
  or s.provider_subscription_id is distinct from i.normalized_event->>'subscriptionId'
  or s.provider_customer_id is distinct from i.normalized_event->>'customerId'
  or s.external_reference is distinct from i.normalized_event->>'externalReference'
  or s.amount_cents is distinct from (i.normalized_event->>'grossAmountCents')::bigint
  or not(i.normalized_event ? 'dueDate') or s.status='CANCELLED' then
  update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='canonical_subscription_mismatch_or_cancelled' where id=i.id; return;
 end if;
 begin
  period_id:=private.eva_patient_plan_subscription_period(s.id,i.normalized_event->>'paymentId',(i.normalized_event->>'dueDate')::date);
 exception when invalid_parameter_value or unique_violation then
  update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='subscription_period_conflict' where id=i.id; return;
 end;
 select * into strict p from private.eva_patient_plan_subscription_periods where id=period_id for update;
 if i.normalized_event->>'paymentUrl' is not null then
  update private.eva_patient_plan_subscription_periods set payment_url=i.normalized_event->>'paymentUrl' where id=p.id;
 end if;
 event_status:=case
  when i.normalized_event->>'eventType' like '%CHARGEBACK%' then 'CHARGEBACK'
  when i.normalized_event->>'eventType' in ('PAYMENT_REFUNDED','PAYMENT_RECEIVED_IN_CASH_UNDONE') then 'REFUNDED'
  when i.normalized_event->>'eventType' in ('PAYMENT_DELETED','PAYMENT_CANCELLED') then 'CANCELLED'
  when i.normalized_event->>'paymentStatus'='OVERDUE' then 'OVERDUE'
  else null end;
 if p.status in ('CANCELLED','REFUNDED','CHARGEBACK') and i.normalized_event->>'category'='RECEIVED' then
  update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='subscription_period_terminal' where id=i.id; return;
 end if;
 if event_status is not null then
  -- Terminal evidence is monotonic. A delayed overdue cannot undo RECEIVED,
  -- and an old period never supersedes a newer paid coverage period.
  if p.status not in ('CANCELLED','REFUNDED','CHARGEBACK') and not(event_status='OVERDUE' and
   (p.status='RECEIVED' or exists(select 1 from public.eva_finance_payments where installment_id=p.installment_id and status='confirmed'))) then
   update private.eva_patient_plan_subscription_periods set status=event_status,last_inbox_id=i.id where id=p.id;
   update private.eva_patient_plan_subscriptions set version=version+1,updated_at=now() where id=s.id;
   perform private.eva_patient_plan_subscription_record(s.id,lower(event_status),jsonb_build_object('periodId',p.id,'inboxId',i.id));
   perform private.eva_patient_plan_subscription_restrict(s.id);
  end if;
  if event_status<>'REFUNDED' then
   update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='subscription_state_recorded_no_financial_posting' where id=i.id;
  end if;
 end if;
end; $$;
revoke all on function private.eva_patient_plan_subscription_inbox(uuid) from public,anon,authenticated,service_role;

-- Project monthly coverage only after the canonical worker has posted receipts.
-- This helper never replaces the ledger, tax or compensating reversal engine.
create function private.eva_patient_plan_subscription_project_receipts(p_inbox_ids uuid[])
returns void language plpgsql security definer set search_path='' as $$
declare item record;
begin
 if p_inbox_ids is null or cardinality(p_inbox_ids)=0 then return; end if;
 if cardinality(p_inbox_ids)>100 then raise exception 'Invalid monthly projection scope' using errcode='22023'; end if;
 for item in select p.id,p.subscription_id,i.id inbox_id from private.eva_patient_plan_subscription_periods p
  join public.eva_finance_payments pay on pay.installment_id=p.installment_id and pay.provider='asaas' and pay.provider_payment_id=p.provider_payment_id and pay.status='confirmed'
  join private.eva_finance_asaas_event_inbox i on i.event_id=pay.raw_event_id and i.account_ref=p.account_ref and i.status='PROCESSED' and i.normalized_event->>'category'='RECEIVED'
  where i.id=any(p_inbox_ids) and p.status in ('PENDING','OVERDUE')
  order by p.subscription_id,p.id for update of p skip locked
 loop
  update private.eva_patient_plan_subscription_periods set status='RECEIVED',last_inbox_id=item.inbox_id where id=item.id and status in ('PENDING','OVERDUE');
  if not found then continue; end if;
  update private.eva_patient_plan_subscriptions set status='CREATED',version=version+1,updated_at=now() where id=item.subscription_id and status<>'CANCELLED';
  perform private.eva_patient_plan_subscription_record(item.subscription_id,'received',jsonb_build_object('periodId',item.id,'inboxId',item.inbox_id));
 end loop;
 for item in select s.id,s.contract_id,s.status from private.eva_patient_plan_subscriptions s
  join (select distinct p.subscription_id from private.eva_patient_plan_subscription_periods p where p.last_inbox_id=any(p_inbox_ids)) touched on touched.subscription_id=s.id
  order by s.id for update of s skip locked
 loop
  if item.status<>'CANCELLED' then perform private.eva_patient_plan_project_contract(item.contract_id); end if;
  perform private.eva_patient_plan_subscription_restrict(item.id);
 end loop;
end; $$;
revoke all on function private.eva_patient_plan_subscription_project_receipts(uuid[]) from public,anon,authenticated,service_role;

-- Preserve Finance V11's canonical public function body, OID and privileges.
-- Add only two asserted hooks; do not hide its audited guards behind a renamed
-- function or duplicate its implementation in a second financial engine.
do $patch$
declare definition text; marker text:='v_claimed:=v_claimed+1;';
 receipt_marker text:='return jsonb_build_object(''claimed'',v_claimed,''processed'',v_processed,''held'',v_held,''externalEffects'',false);';
 declaration_marker text:='v_claimed integer:=0; v_processed integer:=0; v_held integer:=0;';
 loop_marker text:='for i in select * from private.eva_finance_asaas_event_inbox where status=''PENDING_PROCESSING'' order by received_at,id for update skip locked limit p_limit loop';
begin
 definition:=pg_get_functiondef('public.eva_finance_asaas_payment_inbox_process(integer)'::regprocedure);
 if strpos(definition,marker)=0 or strpos(substr(definition,strpos(definition,marker)+length(marker)),marker)>0
  or strpos(definition,receipt_marker)=0 or strpos(substr(definition,strpos(definition,receipt_marker)+length(receipt_marker)),receipt_marker)>0
  or strpos(definition,declaration_marker)=0 or strpos(substr(definition,strpos(definition,declaration_marker)+length(declaration_marker)),declaration_marker)>0
  or strpos(definition,loop_marker)=0 or strpos(substr(definition,strpos(definition,loop_marker)+length(loop_marker)),loop_marker)>0 then
  raise exception 'Canonical Finance V11 worker hook must be reconciled'; end if;
 definition:=replace(definition,declaration_marker,'v_monthly_inbox_ids uuid[]:=array[]::uuid[];'||E'\n  '||declaration_marker);
 definition:=replace(definition,marker,marker||E'\n    v_monthly_inbox_ids:=array_append(v_monthly_inbox_ids,i.id);\n    perform private.eva_patient_plan_subscription_inbox(i.id);\n    if (select status from private.eva_finance_asaas_event_inbox where id=i.id) <> ''PENDING_PROCESSING'' then v_held:=v_held+1; continue; end if;');
 definition:=replace(definition,receipt_marker,'perform private.eva_patient_plan_subscription_project_receipts(v_monthly_inbox_ids);'||E'\n  '||receipt_marker);
 -- This RPC has no tenant parameter: its existing inbox batch is the scope.
 -- A nonblocking transaction lock is acquired before ANY inbox/subscription
 -- row lock, preventing A/B lock inversion between concurrent finance batches.
 definition:=replace(definition,loop_marker,
  'if not pg_catalog.pg_try_advisory_xact_lock(pg_catalog.hashtextextended(''finance:asaas_payment_inbox_process'',0)) then '||receipt_marker||E' end if;\n  '||loop_marker);
 execute definition;
end;
$patch$;
revoke all on function public.eva_finance_asaas_payment_inbox_process(integer) from public,anon,authenticated;
grant execute on function public.eva_finance_asaas_payment_inbox_process(integer) to service_role;

-- Minimal authorized clinical projection; no clinical record or bearer data.
create function private.eva_patient_plan_financial_state(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare c public.eva_finance_contracts; s private.eva_patient_plan_subscriptions; period private.eva_patient_plan_subscription_periods;
 coverage timestamptz; state text:='PENDENTE'; role text:='holder'; version text; received_id uuid;
begin
 select contract.* into c from public.eva_finance_contracts contract
 where contract.empresa_id=p_empresa_id and contract.commercial_snapshot ? 'patientPlan'
  and (contract.commercial_snapshot#>>'{offer,sale_product_id}')::uuid=p_product_id
  and (contract.source_lead_id=p_client_id or exists(select 1 from private.eva_patient_plan_slots slot
   join public.eva_client_relationships r on r.empresa_id=slot.empresa_id and r.product_id=slot.product_id
    and r.responsible_client_id=slot.holder_client_id and r.beneficiary_client_id=slot.beneficiary_client_id
    and r.relationship_type='DEPENDENT' and ((r.status='ACTIVE' and r.valid_from<=now() and (r.valid_until is null or r.valid_until>now()))
     or (r.status='ENDED' and contract.cancelled_at is not null))
   where slot.contract_id=contract.id and slot.beneficiary_client_id=p_client_id and slot.empresa_id=p_empresa_id and slot.product_id=p_product_id
   and r.metadata->>'patientPlanContractId'=contract.id::text))
 order by (contract.status in ('draft','active','suspended')) desc,contract.created_at desc,contract.id limit 1;
 if c.id is not null then
  if c.source_lead_id<>p_client_id then role:='dependent'; end if;
  select * into s from private.eva_patient_plan_subscriptions where contract_id=c.id;
  select * into period from private.eva_patient_plan_subscription_periods where subscription_id=s.id and due_date<=current_date order by due_date desc limit 1;
  select ent.valid_until,receipt.payment_id into coverage,received_id
  from public.eva_clinic_entitlements ent join private.eva_clinic_received_entitlements receipt on receipt.entitlement_id=ent.id
  join public.eva_finance_payments pay on pay.id=receipt.payment_id and pay.status='confirmed'
  join public.eva_finance_installments n on n.id=pay.installment_id and n.contract_id=c.id and n.empresa_id=c.empresa_id
  where ent.empresa_id=p_empresa_id and ent.product_id=p_product_id and ent.client_id=p_client_id and ent.status='ACTIVE'
   and ent.entitlement_type='PA' and ent.valid_from<=now() and ent.valid_until>now()
   and not exists(select 1 from private.eva_patient_plan_subscription_periods bad where bad.installment_id=n.id and bad.status in ('CANCELLED','REFUNDED','CHARGEBACK'))
  order by ent.valid_until desc limit 1;
  if c.cancelled_at is not null or c.status='cancelled' or s.status='CANCELLED' or period.status in ('CANCELLED','REFUNDED','CHARGEBACK') then state:='CANCELADO'; coverage:=null;
  elsif period.status='OVERDUE' or c.status='suspended' then state:='ATRASADO'; coverage:=null;
  elsif coverage is not null then state:='PAGANTE';
  elsif exists(select 1 from public.eva_finance_installments n where n.contract_id=c.id and n.empresa_id=c.empresa_id and n.due_date<current_date and n.status in ('pending','overdue','partial'))
    or exists(select 1 from public.eva_finance_payments pay join public.eva_finance_installments n on n.id=pay.installment_id where n.contract_id=c.id and pay.status='confirmed') then state:='ATRASADO';
  end if;
 end if;
 version:=encode(extensions.digest(jsonb_build_object('contractId',c.id,'subscriptionVersion',s.version,'periodId',period.id,'periodStatus',period.status,
  'paymentId',received_id,'status',state,'coverageUntil',coverage,'clientId',p_client_id)::text,'sha256'),'hex');
 return jsonb_build_object('role',role,'contractId',c.id,'financialStatus',state,'canConsultPaid',state='PAGANTE','coverageUntil',coverage,
  'planCode',c.commercial_snapshot#>>'{patientPlan,planCode}','providerPlanId',c.commercial_snapshot#>'{patientPlan,providerPlanId}','version',version);
end; $$;
revoke all on function private.eva_patient_plan_financial_state(uuid,uuid,uuid) from public,anon,authenticated,service_role;

create function public.eva_patient_plan_clinical_financial_context(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
 if not exists(select 1 from public.crm_leads l join public.eva_clinic_product_config cfg on cfg.empresa_id=l.empresa_id
  where l.id=p_client_id and l.empresa_id=p_empresa_id and cfg.product_id=p_product_id and cfg.provider_key='MOBIMEDICAL') then
  raise exception 'patient_financial_scope_denied' using errcode='42501'; end if;
 return private.eva_patient_plan_financial_state(p_empresa_id,p_product_id,p_client_id);
end; $$;
revoke all on function public.eva_patient_plan_clinical_financial_context(uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.eva_patient_plan_clinical_financial_context(uuid,uuid,uuid) to service_role;

create function public.eva_patient_plan_financial_context()
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare scope jsonb; state jsonb; contracts jsonb;
begin
 if not coalesce(private.eva_patient_auth_session_allowed(),false)
  or not private.eva_patient_plan_native_actor(auth.uid(),jsonb_build_object('nativeSessionId',auth.jwt()->>'session_id',
   'nativeProof',coalesce(nullif(current_setting('request.headers',true),'')::jsonb->>'x-eva-patient-proof',''))) then
  raise exception 'patient_plan_access_denied' using errcode='42501'; end if;
 scope:=private.eva_patient_plan_scope(auth.uid(),false);
 state:=private.eva_patient_plan_financial_state((scope->>'empresaId')::uuid,(scope->>'productId')::uuid,(scope->>'clientId')::uuid);
 if state->>'role'='dependent' then return state||jsonb_build_object('contracts','[]'::jsonb,'externalEffects',false); end if;
 select coalesce(jsonb_agg(jsonb_build_object('contractId',c.id,'planCode',c.commercial_snapshot#>>'{patientPlan,planCode}',
  'status',c.status,'financialStatus',case when c.id::text=state->>'contractId' then state->>'financialStatus' when c.cancelled_at is not null or c.status='cancelled' then 'CANCELADO' else 'PENDENTE' end,
  'amountCents',c.gross_amount_cents,'coverageUntil',case when c.id::text=state->>'contractId' then state->'coverageUntil' else 'null'::jsonb end,
  'subscriptionStatus',sub.status,'paymentUrl',coalesce(
   (select p.payment_url from private.eva_patient_plan_subscription_periods p join public.eva_finance_installments n on n.id=p.installment_id
    where p.subscription_id=sub.id and n.status in ('pending','overdue','partial') and p.status in ('PENDING','OVERDUE') order by p.due_date limit 1),
   case when exists(select 1 from public.eva_finance_installments n where n.id=intent.installment_id and n.status='pending') then intent.checkout_url end),
  'nextDueDate',coalesce((select min(n.due_date) from public.eva_finance_installments n where n.contract_id=c.id and n.status in ('pending','overdue','partial')),
    (select (sub.first_due_date+make_interval(months=>max(p.period_no)+1))::date from private.eva_patient_plan_subscription_periods p where p.subscription_id=sub.id)),
  'latestPayment',(select jsonb_build_object('status',pay.status,'paidAt',pay.paid_at,'amountCents',pay.amount_cents) from public.eva_finance_payments pay
    join public.eva_finance_installments n on n.id=pay.installment_id and n.empresa_id=c.empresa_id where n.contract_id=c.id order by pay.created_at desc,pay.id limit 1),
  'dependentSlots',coalesce((select jsonb_agg(jsonb_build_object('slotNo',slot.slot_no,'claimed',slot.claimed_user_id is not null) order by slot.slot_no)
    from private.eva_patient_plan_slots slot where slot.contract_id=c.id),'[]'::jsonb)) order by c.created_at desc,c.id),'[]'::jsonb) into contracts
 from public.eva_finance_contracts c left join private.eva_patient_plan_subscriptions sub on sub.contract_id=c.id
 left join private.eva_finance_accepted_sale_checkout_intents intent on intent.contract_id=c.id
 where c.empresa_id=(scope->>'empresaId')::uuid and c.source_lead_id=(scope->>'clientId')::uuid and c.commercial_snapshot ? 'patientPlan'
  and (c.commercial_snapshot#>>'{offer,sale_product_id}')::uuid=(scope->>'productId')::uuid;
 return state||jsonb_build_object('contracts',contracts,'externalEffects',false);
end; $$;
revoke all on function public.eva_patient_plan_financial_context() from public,anon,service_role;
grant execute on function public.eva_patient_plan_financial_context() to authenticated;

insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
values('patient.plan.dependent.slot.assign','FINANCE','CONTRACT','CUSTOM','patient.plan.self','HIGH',false,false)
on conflict(command_type) do nothing;
create function public.eva_patient_plan_dependent_slot_assign(p_contract_id uuid,p_slot_no integer,p_cpf text,p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare scope jsonb; c public.eva_finance_contracts; slot private.eva_patient_plan_slots; prior public.eva_commands;
 fingerprint text; payload jsonb; result jsonb; command_id uuid:=gen_random_uuid(); uid uuid:=auth.uid();
begin
 if not private.eva_patient_plan_native_actor(uid,jsonb_build_object('nativeSessionId',auth.jwt()->>'session_id',
  'nativeProof',coalesce(nullif(current_setting('request.headers',true),'')::jsonb->>'x-eva-patient-proof',''))) then
  raise exception 'patient_plan_slot_access_denied' using errcode='42501'; end if;
 scope:=private.eva_patient_plan_scope(uid,false);
 if p_cpf is null or p_cpf !~ '^[0-9]{11}$' or not private.eva_clinic_valid_cpf(p_cpf)
  or p_slot_no is null or p_slot_no<1 or coalesce(p_idempotency_key,'') !~ '^[A-Za-z0-9_-]{16,100}$' then
  raise exception 'patient_plan_slot_invalid' using errcode='22023'; end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-plan-dependent:'||p_cpf,0));
 select * into c from public.eva_finance_contracts where id=p_contract_id and empresa_id=(scope->>'empresaId')::uuid for update;
 if c.id is null or c.source_lead_id is distinct from (scope->>'clientId')::uuid or not(c.commercial_snapshot ? 'patientPlan')
  or (c.commercial_snapshot#>>'{offer,sale_product_id}')::uuid is distinct from (scope->>'productId')::uuid
  or c.status not in ('draft','active') or c.cancelled_at is not null
  or not exists(select 1 from public.eva_commands cmd where cmd.id=(c.commercial_snapshot->>'preparationCommandId')::uuid
   and cmd.command_type='patient.plan.prepare' and cmd.status='EXECUTED' and cmd.actor_user_id=uid and cmd.aggregate_id=c.id and cmd.empresa_id=c.empresa_id) then
  raise exception 'patient_plan_slot_access_denied' using errcode='42501'; end if;
 if p_slot_no>=(c.commercial_snapshot#>>'{patientPlan,totalLives}')::integer
  or p_cpf=(select cpf_digits from public.eva_identity_profiles where user_id=uid) then
  raise exception 'patient_plan_slot_capacity_or_identity_invalid' using errcode='22023'; end if;
 fingerprint:=encode(extensions.digest(p_cpf,'sha256'),'hex');
 payload:=jsonb_build_object('contractId',c.id,'slotNo',p_slot_no,'cpfSha256',fingerprint);
 select * into prior from public.eva_commands where empresa_id=c.empresa_id and command_type='patient.plan.dependent.slot.assign' and idempotency_key=p_idempotency_key;
 if prior.id is not null then
  if prior.payload is distinct from payload or prior.actor_user_id is distinct from uid then raise exception 'patient_plan_slot_idempotency_conflict' using errcode='23505'; end if;
  return prior.result||jsonb_build_object('replayed',true);
 end if;
 select * into slot from private.eva_patient_plan_slots where contract_id=c.id and slot_no=p_slot_no for update;
 if slot.claimed_user_id is not null or slot.beneficiary_client_id is not null then raise exception 'patient_plan_slot_already_claimed' using errcode='42501'; end if;
 if exists(select 1 from private.eva_patient_plan_slots other join public.eva_finance_contracts other_contract on other_contract.id=other.contract_id
  where other.empresa_id=c.empresa_id and other.product_id=(scope->>'productId')::uuid and other.cpf_sha256=fingerprint
   and (other.contract_id<>c.id or other.slot_no<>p_slot_no) and other_contract.cancelled_at is null and other_contract.status in ('draft','active','suspended')) then
  raise exception 'patient_plan_slot_identity_conflict' using errcode='23505'; end if;
 insert into private.eva_patient_plan_slots(contract_id,empresa_id,product_id,holder_client_id,slot_no,cpf_sha256)
 values(c.id,c.empresa_id,(scope->>'productId')::uuid,c.source_lead_id,p_slot_no,fingerprint)
 on conflict(contract_id,slot_no) do update set cpf_sha256=excluded.cpf_sha256;
 result:=jsonb_build_object('assigned',true,'slotNo',p_slot_no,'claimed',false,'externalEffects',false);
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,result,actor_user_id)
 values(command_id,c.empresa_id,(scope->>'productId')::uuid,'patient.plan.dependent.slot.assign','finance.contract',c.id,p_idempotency_key,payload,
  'EXECUTED','patient.plan.self','HIGH',false,'FINANCE_CONTROL',result,uid);
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 values(c.empresa_id,(scope->>'productId')::uuid,'finance.contract',c.id,'patient.plan.dependent.slot.assigned','FINANCE_CONTROL',
  jsonb_build_object('contractId',c.id,'slotNo',p_slot_no),command_id,uid);
 return result;
end; $$;
revoke all on function public.eva_patient_plan_dependent_slot_assign(uuid,integer,text,text) from public,anon,service_role;
grant execute on function public.eva_patient_plan_dependent_slot_assign(uuid,integer,text,text) to authenticated;

notify pgrst,'reload schema';
commit;
