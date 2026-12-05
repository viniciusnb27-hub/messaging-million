-- Provider steps of the contract rules (20261019140100). Owner, 2026-10-16:
-- Eva controls everything in Asaas.
-- * A patient cancellation cancels the Asaas subscription (DELETE). The
--   cancellation record is append-only, so the provider outcome lives in its
--   own row. An ambiguous DELETE becomes UNKNOWN and is reconciled by GET; only
--   a GET that proves the subscription still ACTIVE allows another DELETE.
-- * Every pending fine (eva_contract_fine) and collectible post-paid invoice
--   (eva_postpaid_invoice) gets one one-off PIX keyed by an immutable external
--   reference; its payment URL is shown in the portal. An ambiguous POST stays
--   UNKNOWN (reconcile by GET only, never a blind second POST).
-- * Their receipts are reconciled from the Asaas inbox as financial
--   receivables only: no correlation, no clinical entitlement. The fine
--   belongs to a cancelled contract, which the canonical worker refuses.
-- * Post-paid invoices are issued once a day.
--
-- The service runner is asaas-payment-inbox-worker, behind the existing
-- checkout effect permit (EVA_ASAAS_CHECKOUT_ENABLED + authorizations) and
-- the singleton production connection. Nothing here calls a provider.
-- The RPCs are SECURITY DEFINER because they read and write private finance
-- records that no API role can reach; each is granted to service_role only
-- and checks auth.role() itself.
begin;

create table private.eva_finance_contract_provider_cancels (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  cancellation_id uuid not null unique references private.eva_finance_contract_cancellations(id) on delete restrict,
  contract_id uuid not null unique references public.eva_finance_contracts(id) on delete restrict,
  subscription_id uuid not null unique references private.eva_patient_plan_subscriptions(id) on delete restrict,
  account_ref text not null check (account_ref ~ '^[^[:space:][:cntrl:]]{1,255}$'),
  provider_subscription_id text not null check (provider_subscription_id ~ '^[^[:space:][:cntrl:]]{1,255}$'),
  -- PENDING may DELETE; DISPATCHING holds a lease (mode DISPATCH = DELETE,
  -- RECONCILE = GET only); UNKNOWN is reconcile-only; REVIEW needs a person.
  status text not null default 'PENDING' check (status in ('PENDING','DISPATCHING','UNKNOWN','CANCELLED','REVIEW')),
  mode text check (mode in ('DISPATCH','RECONCILE')),
  lease_id uuid,
  lease_until timestamptz,
  attempts integer not null default 0 check (attempts>=0),
  last_error_code text check (last_error_code is null or last_error_code ~ '^[a-z0-9_]{1,80}$'),
  provider_cancelled_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(account_ref,provider_subscription_id),
  check ((status='DISPATCHING')=(mode is not null and lease_id is not null and lease_until is not null)),
  check ((status='CANCELLED')=(provider_cancelled_at is not null))
);

create table private.eva_finance_contract_provider_charges (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  contract_id uuid not null references public.eva_finance_contracts(id) on delete restrict,
  installment_id uuid not null unique references public.eva_finance_installments(id) on delete restrict,
  kind text not null check (kind in ('CONTRACT_FINE','POSTPAID_INVOICE')),
  account_ref text not null check (account_ref ~ '^[^[:space:][:cntrl:]]{1,255}$'),
  external_reference text not null unique check (external_reference ~ '^eva-contract-charge:[0-9a-f-]{36}$'),
  amount_cents bigint not null check (amount_cents>0),
  -- Asaas refuses a past due date: frozen at max(installment due date, today).
  due_date date not null,
  status text not null default 'PENDING' check (status in ('PENDING','DISPATCHING','UNKNOWN','CREATED','REVIEW')),
  mode text check (mode in ('DISPATCH','RECONCILE')),
  lease_id uuid,
  lease_until timestamptz,
  attempts integer not null default 0 check (attempts>=0),
  last_error_code text check (last_error_code is null or last_error_code ~ '^[a-z0-9_]{1,80}$'),
  provider_customer_id text check (provider_customer_id is null or provider_customer_id ~ '^[^[:space:][:cntrl:]]{1,255}$'),
  provider_payment_id text check (provider_payment_id is null or provider_payment_id ~ '^[^[:space:][:cntrl:]]{1,255}$'),
  payment_url text check (payment_url is null or payment_url ~ '^https://(www\.)?asaas\.com/[^[:space:][:cntrl:]#]*$'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(account_ref,provider_payment_id),
  check ((status='DISPATCHING')=(mode is not null and lease_id is not null and lease_until is not null)),
  check ((status='CREATED')=(provider_payment_id is not null and provider_customer_id is not null and payment_url is not null))
);

-- One row per São Paulo calendar day: the daily post-paid issue runs once.
create table private.eva_finance_postpaid_issue_runs (
  run_date date primary key,
  issued integer not null default 0 check (issued>=0),
  ran_at timestamptz not null default now()
);

alter table private.eva_finance_contract_provider_cancels enable row level security;
alter table private.eva_finance_contract_provider_charges enable row level security;
alter table private.eva_finance_postpaid_issue_runs enable row level security;
revoke all on private.eva_finance_contract_provider_cancels, private.eva_finance_contract_provider_charges,
  private.eva_finance_postpaid_issue_runs from public,anon,authenticated,service_role;

create function private.eva_finance_contract_product_id(p_contract_id uuid)
returns uuid language sql stable security definer set search_path='' as $$
  select coalesce(c.commercial_snapshot#>>'{offer,sale_product_id}',
    (select o.sale_product_id::text from public.eva_finance_offers o where o.id=c.offer_id))::uuid
  from public.eva_finance_contracts c where c.id=p_contract_id;
$$;
revoke all on function private.eva_finance_contract_product_id(uuid) from public,anon,authenticated,service_role;

-- Leases provider work to the runner: subscription cancels and one-off PIX
-- charges of the permitted company/product on the server-resolved account.
create function public.eva_finance_contract_provider_claim(
  p_empresa_id uuid, p_product_id uuid, p_account_ref text, p_limit integer default 10)
returns jsonb language plpgsql security definer set search_path='' as $$
declare cancels jsonb:='[]'::jsonb; charges jsonb:='[]'::jsonb; v_lease uuid; v_mode text;
  v_today date:=(now() at time zone 'America/Sao_Paulo')::date;
  t private.eva_finance_contract_provider_cancels; g private.eva_finance_contract_provider_charges;
  s private.eva_patient_plan_subscriptions; c public.eva_finance_contracts; n public.eva_finance_installments;
  cu public.eva_finance_customers; v_doc text; v_phone text;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'service_role_required' using errcode='42501'; end if;
  if p_empresa_id is null or p_product_id is null or coalesce(p_account_ref,'') !~ '^[^[:space:][:cntrl:]]{1,255}$'
    or p_limit is null or p_limit not between 1 and 50 then
    raise exception 'contract_provider_claim_invalid' using errcode='22023';
  end if;

  -- Exhausted work stops for a person instead of looping on the provider.
  update private.eva_finance_contract_provider_cancels set status='REVIEW',mode=null,lease_id=null,lease_until=null,
    last_error_code=coalesce(last_error_code,'attempts_exhausted'),updated_at=now()
  where empresa_id=p_empresa_id and attempts>=10
    and (status in ('PENDING','UNKNOWN') or (status='DISPATCHING' and lease_until<now()));
  update private.eva_finance_contract_provider_charges set status='REVIEW',mode=null,lease_id=null,lease_until=null,
    last_error_code=coalesce(last_error_code,'attempts_exhausted'),updated_at=now()
  where empresa_id=p_empresa_id and attempts>=10
    and (status in ('PENDING','UNKNOWN') or (status='DISPATCHING' and lease_until<now()));

  -- New cancels: cancellations that left a live Asaas subscription behind.
  insert into private.eva_finance_contract_provider_cancels(empresa_id,cancellation_id,contract_id,subscription_id,account_ref,provider_subscription_id)
  select x.empresa_id,x.id,x.contract_id,sub.id,sub.account_ref,sub.provider_subscription_id
  from private.eva_finance_contract_cancellations x
  join private.eva_patient_plan_subscriptions sub on sub.contract_id=x.contract_id and sub.empresa_id=x.empresa_id
  where x.empresa_id=p_empresa_id and x.provider_cancellation_pending and sub.product_id=p_product_id
    and sub.account_ref=p_account_ref and sub.provider_subscription_id is not null
    and not exists(select 1 from private.eva_finance_contract_provider_cancels k where k.cancellation_id=x.id)
  on conflict do nothing;

  -- New charges: pending fines and collectible post-paid invoices.
  insert into private.eva_finance_contract_provider_charges(empresa_id,contract_id,installment_id,kind,account_ref,external_reference,amount_cents,due_date)
  select n2.empresa_id,n2.contract_id,n2.id,
    case n2.legacy_source when 'eva_contract_fine' then 'CONTRACT_FINE' else 'POSTPAID_INVOICE' end,
    p_account_ref,'eva-contract-charge:'||n2.id::text,n2.amount_cents,greatest(n2.due_date,v_today)
  from public.eva_finance_installments n2
  join public.eva_finance_contracts c2 on c2.id=n2.contract_id and c2.empresa_id=n2.empresa_id
  where n2.empresa_id=p_empresa_id and n2.status in ('pending','overdue') and n2.amount_cents>0 and n2.external_charge_id is null
    and private.eva_finance_contract_product_id(c2.id)=p_product_id
    and ((n2.legacy_source='eva_contract_fine' and exists(select 1 from private.eva_finance_contract_cancellations x
          where x.contract_id=c2.id and x.fine_installment_id=n2.id))
      or (n2.legacy_source='eva_postpaid_invoice' and c2.billing_mode='POSTPAID'))
    and private.eva_finance_installment_collectible(n2.id)
    and not exists(select 1 from private.eva_finance_contract_provider_charges k where k.installment_id=n2.id)
  order by n2.due_date,n2.id
  limit 100
  on conflict do nothing;

  for t in select * from private.eva_finance_contract_provider_cancels
    where empresa_id=p_empresa_id and account_ref=p_account_ref
      and (status in ('PENDING','UNKNOWN') or (status='DISPATCHING' and lease_until<now()))
    order by updated_at,id for update skip locked limit p_limit
  loop
    -- An expired DISPATCH lease may have sent the DELETE: reconcile only.
    v_mode:=case when t.status='PENDING' then 'DISPATCH' else 'RECONCILE' end;
    v_lease:=gen_random_uuid();
    update private.eva_finance_contract_provider_cancels set status='DISPATCHING',mode=v_mode,lease_id=v_lease,
      lease_until=now()+interval '5 minutes',attempts=attempts+1,updated_at=now() where id=t.id;
    select * into strict s from private.eva_patient_plan_subscriptions where id=t.subscription_id;
    cancels:=cancels||jsonb_build_array(jsonb_build_object('taskId',t.id,'leaseId',v_lease,'mode',v_mode,
      'providerSubscriptionId',t.provider_subscription_id,'providerCustomerId',s.provider_customer_id,
      'externalReference',s.external_reference));
  end loop;

  for g in select * from private.eva_finance_contract_provider_charges
    where empresa_id=p_empresa_id and account_ref=p_account_ref
      and (status in ('PENDING','UNKNOWN') or (status='DISPATCHING' and lease_until<now()))
    order by updated_at,id for update skip locked limit p_limit
  loop
    v_mode:=case when g.status='PENDING' then 'DISPATCH' else 'RECONCILE' end;
    select * into strict n from public.eva_finance_installments where id=g.installment_id;
    select * into strict c from public.eva_finance_contracts where id=g.contract_id;
    select * into cu from public.eva_finance_customers where id=c.customer_id and empresa_id=c.empresa_id;
    v_doc:=regexp_replace(coalesce(cu.document,''),'[^0-9]','','g');
    v_phone:=coalesce(nullif(btrim(cu.phone),''),(select nullif(btrim(l.contact_number),'') from public.crm_leads l
      where l.id=coalesce(c.source_lead_id,cu.source_lead_id) and l.empresa_id=c.empresa_id));
    if v_mode='DISPATCH' and (n.status not in ('pending','overdue') or n.external_charge_id is not null
      or n.amount_cents is distinct from g.amount_cents or not private.eva_finance_installment_collectible(n.id)) then
      update private.eva_finance_contract_provider_charges set status='REVIEW',last_error_code='installment_not_collectible',updated_at=now()
        where id=g.id;
      continue;
    end if;
    if cu.id is null or nullif(btrim(cu.legal_name),'') is null or v_doc !~ '^([0-9]{11}|[0-9]{14})$' or v_phone is null then
      update private.eva_finance_contract_provider_charges set status='REVIEW',mode=null,lease_id=null,lease_until=null,
        last_error_code='customer_identity_incomplete',updated_at=now() where id=g.id;
      continue;
    end if;
    v_lease:=gen_random_uuid();
    update private.eva_finance_contract_provider_charges set status='DISPATCHING',mode=v_mode,lease_id=v_lease,
      lease_until=now()+interval '5 minutes',attempts=attempts+1,updated_at=now() where id=g.id;
    charges:=charges||jsonb_build_array(jsonb_build_object('taskId',g.id,'leaseId',v_lease,'mode',v_mode,'kind',g.kind,
      'installmentId',g.installment_id,'externalReference',g.external_reference,'amountCents',g.amount_cents,
      'dueDate',g.due_date,'customer',jsonb_build_object('legalName',btrim(cu.legal_name),'document',v_doc,'phone',v_phone)));
  end loop;
  return jsonb_build_object('cancels',cancels,'charges',charges,'externalEffects',false);
end; $$;
revoke all on function public.eva_finance_contract_provider_claim(uuid,uuid,text,integer) from public,anon,authenticated;
grant execute on function public.eva_finance_contract_provider_claim(uuid,uuid,text,integer) to service_role;

-- CANCELLED: a DELETE receipt or a GET that shows the subscription deleted.
-- PENDING: only after a GET proved it is still ACTIVE (DELETE is idempotent).
-- UNKNOWN: any ambiguous answer; the next claim reconciles by GET.
create function public.eva_finance_contract_provider_cancel_finish(
  p_task_id uuid, p_lease_id uuid, p_outcome text, p_error_code text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare t private.eva_finance_contract_provider_cancels;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'service_role_required' using errcode='42501'; end if;
  if p_outcome is null or p_outcome not in ('CANCELLED','UNKNOWN','PENDING','REVIEW')
    or (p_error_code is not null and p_error_code !~ '^[a-z0-9_]{1,80}$') then
    raise exception 'contract_provider_finish_invalid' using errcode='22023';
  end if;
  select * into t from private.eva_finance_contract_provider_cancels where id=p_task_id for update;
  if t.id is not null and t.status='CANCELLED' and p_outcome='CANCELLED' then
    return jsonb_build_object('taskId',t.id,'status',t.status,'replayed',true,'externalEffects',false);
  end if;
  if t.id is null or t.status<>'DISPATCHING' or t.lease_id is distinct from p_lease_id then
    raise exception 'contract_provider_lease_lost' using errcode='42501';
  end if;
  if p_outcome='PENDING' and t.mode<>'RECONCILE' then
    raise exception 'contract_provider_retry_denied' using errcode='42501';
  end if;
  update private.eva_finance_contract_provider_cancels set status=p_outcome,mode=null,lease_id=null,lease_until=null,
    last_error_code=case when p_outcome='CANCELLED' then null else p_error_code end,
    provider_cancelled_at=case when p_outcome='CANCELLED' then now() end,updated_at=now()
  where id=t.id returning * into t;
  perform private.eva_patient_plan_subscription_record(t.subscription_id,
    case p_outcome when 'CANCELLED' then 'provider-cancelled' when 'PENDING' then 'provider-cancel-active'
      when 'REVIEW' then 'provider-cancel-review' else 'provider-cancel-unknown' end,
    jsonb_build_object('cancellationId',t.cancellation_id,'providerSubscriptionId',t.provider_subscription_id,
      'attempt',t.attempts,'errorCode',t.last_error_code));
  return jsonb_build_object('taskId',t.id,'status',t.status,'replayed',false,'externalEffects',false);
end; $$;
revoke all on function public.eva_finance_contract_provider_cancel_finish(uuid,uuid,text,text) from public,anon,authenticated;
grant execute on function public.eva_finance_contract_provider_cancel_finish(uuid,uuid,text,text) to service_role;

-- CREATED stores the validated provider receipt and the payment URL and
-- attaches the charge to the installment (the post-paid guard still applies).
-- PENDING is allowed only for a failure before any POST.
create function public.eva_finance_contract_provider_charge_finish(
  p_task_id uuid, p_lease_id uuid, p_outcome text, p_receipt jsonb default null, p_error_code text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare g private.eva_finance_contract_provider_charges; n public.eva_finance_installments;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'service_role_required' using errcode='42501'; end if;
  if p_outcome is null or p_outcome not in ('CREATED','UNKNOWN','PENDING','REVIEW')
    or (p_error_code is not null and p_error_code !~ '^[a-z0-9_]{1,80}$') then
    raise exception 'contract_provider_finish_invalid' using errcode='22023';
  end if;
  select * into g from private.eva_finance_contract_provider_charges where id=p_task_id for update;
  if g.id is not null and g.status='CREATED' and p_outcome='CREATED'
    and g.provider_payment_id is not distinct from p_receipt->>'paymentId' then
    return jsonb_build_object('taskId',g.id,'status',g.status,'paymentUrl',g.payment_url,'replayed',true,'externalEffects',false);
  end if;
  if g.id is null or g.status<>'DISPATCHING' or g.lease_id is distinct from p_lease_id then
    raise exception 'contract_provider_lease_lost' using errcode='42501';
  end if;
  if p_outcome='PENDING' and g.mode<>'DISPATCH' then
    raise exception 'contract_provider_retry_denied' using errcode='42501';
  end if;
  if p_outcome='CREATED' then
    if jsonb_typeof(p_receipt) is distinct from 'object'
      or coalesce(p_receipt->>'paymentId','') !~ '^[^[:space:][:cntrl:]]{1,255}$'
      or coalesce(p_receipt->>'customerId','') !~ '^[^[:space:][:cntrl:]]{1,255}$'
      or coalesce(p_receipt->>'paymentUrl','') !~ '^https://(www\.)?asaas\.com/[^[:space:][:cntrl:]#]*$'
      or p_receipt->>'externalReference' is distinct from g.external_reference
      or p_receipt->>'amountCents' is distinct from g.amount_cents::text
      or p_receipt->>'dueDate' is distinct from g.due_date::text then
      raise exception 'contract_provider_receipt_invalid' using errcode='22023';
    end if;
    select * into strict n from public.eva_finance_installments where id=g.installment_id for update;
    if n.external_charge_id is not null and n.external_charge_id is distinct from p_receipt->>'paymentId' then
      raise exception 'contract_provider_charge_conflict' using errcode='23505';
    end if;
    update private.eva_finance_contract_provider_charges set status='CREATED',mode=null,lease_id=null,lease_until=null,
      last_error_code=null,provider_customer_id=p_receipt->>'customerId',provider_payment_id=p_receipt->>'paymentId',
      payment_url=p_receipt->>'paymentUrl',updated_at=now()
    where id=g.id returning * into g;
    update public.eva_finance_installments set external_charge_id=g.provider_payment_id,updated_at=now()
      where id=n.id and external_charge_id is null;
  else
    update private.eva_finance_contract_provider_charges set status=p_outcome,mode=null,lease_id=null,lease_until=null,
      last_error_code=p_error_code,updated_at=now()
    where id=g.id returning * into g;
  end if;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload)
  values(g.empresa_id,private.eva_finance_contract_product_id(g.contract_id),'finance.contract',g.contract_id,
    'finance.contract.provider_charge.'||lower(g.status),'SYSTEM_RECONCILIATION',
    jsonb_build_object('chargeId',g.id,'installmentId',g.installment_id,'kind',g.kind,'attempt',g.attempts,
      'providerPaymentId',g.provider_payment_id,'errorCode',g.last_error_code,'externalEffects',false));
  return jsonb_build_object('taskId',g.id,'status',g.status,'paymentUrl',g.payment_url,'replayed',false,'externalEffects',false);
end; $$;
revoke all on function public.eva_finance_contract_provider_charge_finish(uuid,uuid,text,jsonb,text) from public,anon,authenticated;
grant execute on function public.eva_finance_contract_provider_charge_finish(uuid,uuid,text,jsonb,text) to service_role;

-- Posts the PIX receipt of a fine or post-paid invoice charged by Eva. These
-- payments have no canonical correlation: the canonical worker leaves them
-- PENDING_PROCESSING (scoped) or HELD canonical_correlation_missing_or_mismatched
-- (legacy). Financial receivable only: no correlation, no entitlement.
create function public.eva_finance_contract_receivables_inbox_process(
  p_empresa_id uuid, p_account_ref text, p_limit integer default 25)
returns jsonb language plpgsql security definer set search_path='' as $$
declare i private.eva_finance_asaas_event_inbox; g private.eva_finance_contract_provider_charges;
  n public.eva_finance_installments; payment public.eva_finance_payments;
  v_gross bigint; v_net bigint; v_tax bigint; v_fee bigint; v_paid_at timestamptz; v_hold text;
  v_claimed integer:=0; v_processed integer:=0; v_held integer:=0;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'service_role_required' using errcode='42501'; end if;
  if p_empresa_id is null or coalesce(p_account_ref,'') !~ '^[^[:space:][:cntrl:]]{1,255}$'
    or p_limit is null or p_limit not between 1 and 100 then
    raise exception 'contract_receivables_inbox_invalid' using errcode='22023';
  end if;
  -- Same nonblocking lock as the canonical worker: never post concurrently.
  if not pg_catalog.pg_try_advisory_xact_lock(pg_catalog.hashtextextended('finance:asaas_payment_inbox_process',0)) then
    return jsonb_build_object('claimed',0,'processed',0,'held',0,'busy',true,'externalEffects',false);
  end if;
  for i in select inbox.* from private.eva_finance_asaas_event_inbox inbox
    where inbox.empresa_id=p_empresa_id and inbox.account_ref=p_account_ref
      and (inbox.status='PENDING_PROCESSING'
        or (inbox.status='HELD' and inbox.hold_reason='canonical_correlation_missing_or_mismatched'))
      and exists(select 1 from private.eva_finance_contract_provider_charges k where k.empresa_id=inbox.empresa_id
        and k.account_ref=inbox.account_ref and k.provider_payment_id=inbox.normalized_event->>'paymentId')
      and not exists(select 1 from private.eva_finance_asaas_payment_correlations k where k.account_ref=inbox.account_ref
        and k.provider_payment_id=inbox.normalized_event->>'paymentId')
    order by inbox.received_at,inbox.id for update skip locked limit p_limit
  loop
    v_claimed:=v_claimed+1; v_hold:=null;
    update private.eva_finance_asaas_event_inbox set status='PROCESSING',processing_attempts=processing_attempts+1 where id=i.id;
    select * into strict g from private.eva_finance_contract_provider_charges
      where empresa_id=i.empresa_id and account_ref=i.account_ref and provider_payment_id=i.normalized_event->>'paymentId' for update;
    select * into n from public.eva_finance_installments where id=g.installment_id and empresa_id=i.empresa_id for update;
    if i.normalized_event->>'category'='REVIEW_REQUIRED' then v_hold:='contract_receivable_review_required';
    elsif i.normalized_event->>'eventType' is distinct from 'PAYMENT_RECEIVED' or i.normalized_event->>'paymentStatus' is distinct from 'RECEIVED'
      or i.normalized_event->>'category' is distinct from 'RECEIVED' then v_hold:='contract_receivable_event_not_received';
    elsif coalesce(i.normalized_event->>'grossAmountCents','') !~ '^[1-9][0-9]{0,15}$'
      or coalesce(i.normalized_event->>'netAmountCents','0') !~ '^(0|[1-9][0-9]{0,15})$' then v_hold:='invalid_amount_encoding';
    elsif i.normalized_event->>'externalReference' is distinct from g.external_reference then v_hold:='contract_receivable_reference_mismatch';
    elsif exists(select 1 from private.eva_finance_asaas_event_inbox prior where prior.empresa_id=i.empresa_id and prior.id<>i.id
      and prior.normalized_event->>'paymentId'=i.normalized_event->>'paymentId' and prior.status='PROCESSED'
      and prior.normalized_event->>'eventType'='PAYMENT_RECEIVED') then v_hold:='payment_already_processed';
    elsif n.id is null or n.external_charge_id is distinct from g.provider_payment_id or n.status not in ('pending','overdue') then
      v_hold:='contract_receivable_not_receivable';
    elsif (i.normalized_event->>'grossAmountCents')::bigint<>n.amount_cents then v_hold:='contract_receivable_amount_mismatch';
    elsif exists(select 1 from public.eva_finance_payments p where p.installment_id=n.id and p.status='confirmed')
      or exists(select 1 from public.eva_finance_payments p where p.empresa_id=i.empresa_id and p.provider='asaas'
        and p.provider_payment_id=g.provider_payment_id) then v_hold:='payment_identity_conflict';
    end if;
    if v_hold is null then
      v_gross:=(i.normalized_event->>'grossAmountCents')::bigint;
      v_net:=(i.normalized_event->>'netAmountCents')::bigint;
      select round(v_gross*s.tax_rate_bps/10000.0)::bigint into v_tax from public.eva_finance_settings s where s.empresa_id=i.empresa_id;
      if v_tax is null or v_net is null then v_hold:='tax_policy_or_provider_net_missing';
      elsif v_net>v_gross or v_tax+(v_gross-v_net)>v_gross then v_hold:='tax_and_provider_fee_exceed_gross';
      end if;
    end if;
    if v_hold is not null then
      update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason=v_hold where id=i.id;
      v_held:=v_held+1; continue;
    end if;
    v_fee:=v_gross-v_net;
    v_paid_at:=coalesce((i.normalized_event->>'paymentDate')::date::timestamptz,now());
    insert into public.eva_finance_payments(empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at,raw_event_id)
    values(i.empresa_id,n.id,'asaas',g.provider_payment_id,'confirmed',v_gross,v_paid_at,i.event_id) returning * into payment;
    insert into public.eva_finance_receivables(empresa_id,payment_id,source_contract_id,gross_amount_cents,tax_amount_cents,
      provider_fee_amount_cents,net_amount_cents,status,available_at)
    values(i.empresa_id,payment.id,g.contract_id,v_gross,v_tax,v_fee,v_gross-v_tax-v_fee,'available',v_paid_at)
    on conflict(payment_id) do nothing;
    update public.eva_finance_installments set status='paid',updated_at=now() where id=n.id;
    insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload)
    values(i.empresa_id,private.eva_finance_contract_product_id(g.contract_id),'finance.asaas_payment',payment.id,
      'finance.contract_receivable.received','SYSTEM_RECONCILIATION',
      jsonb_build_object('inboxId',i.id,'eventId',i.event_id,'kind',g.kind,'chargeId',g.id,'installmentId',n.id,
        'contractId',g.contract_id,'grossAmountCents',v_gross,'taxAmountCents',v_tax,'providerFeeAmountCents',v_fee,
        'entitlement',false));
    update private.eva_finance_asaas_event_inbox set status='PROCESSED',processed_at=now(),hold_reason=null where id=i.id;
    v_processed:=v_processed+1;
  end loop;
  return jsonb_build_object('claimed',v_claimed,'processed',v_processed,'held',v_held,'busy',false,'externalEffects',false);
end; $$;
revoke all on function public.eva_finance_contract_receivables_inbox_process(uuid,text,integer) from public,anon,authenticated;
grant execute on function public.eva_finance_contract_receivables_inbox_process(uuid,text,integer) to service_role;

-- The runner calls this every cycle; it issues post-paid invoices once per
-- São Paulo day (a failed run rolls back its day and is retried).
create function public.eva_finance_postpaid_invoices_issue_daily()
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_today date:=(now() at time zone 'America/Sao_Paulo')::date; v_run date; result jsonb;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'service_role_required' using errcode='42501'; end if;
  insert into private.eva_finance_postpaid_issue_runs(run_date) values(v_today) on conflict do nothing returning run_date into v_run;
  if v_run is null then
    return jsonb_build_object('ran',false,'issued',0,'asOf',v_today,'externalEffects',false);
  end if;
  result:=public.eva_finance_postpaid_invoices_issue(v_today);
  update private.eva_finance_postpaid_issue_runs set issued=(result->>'issued')::integer where run_date=v_today;
  return jsonb_build_object('ran',true,'issued',(result->>'issued')::integer,'asOf',v_today,'externalEffects',false);
end; $$;
revoke all on function public.eva_finance_postpaid_invoices_issue_daily() from public,anon,authenticated;
grant execute on function public.eva_finance_postpaid_invoices_issue_daily() to service_role;

-- The portal reads the PIX of the fine and of each post-paid invoice, and
-- whether the Asaas subscription is already cancelled. Same body as
-- 20261019140100 plus paymentUrl and providerCancellationStatus.
create or replace function public.eva_patient_plan_contract_terms()
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); scope jsonb; contracts jsonb;
begin
  if not coalesce(private.eva_patient_auth_session_allowed(),false)
    or not coalesce(private.eva_patient_plan_native_actor(uid,jsonb_build_object('nativeSessionId',auth.jwt()->>'session_id',
      'nativeProof',coalesce(nullif(current_setting('request.headers',true),'')::jsonb->>'x-eva-patient-proof',''))),false) then
    raise exception 'patient_contract_access_denied' using errcode='42501';
  end if;
  scope:=private.eva_patient_plan_scope(uid,false);
  select coalesce(jsonb_agg(jsonb_build_object('contractId',c.id,
    'planCode',c.commercial_snapshot#>>'{patientPlan,planCode}','status',c.status,'billingMode',c.billing_mode,
    'livesCount',c.lives_count,'monthlyAmountCents',c.monthly_amount_cents,'fidelityMonths',c.fidelity_months,
    'fidelityStartsOn',c.fidelity_starts_on,'fidelityEndsOn',c.fidelity_ends_on,'termsVersionId',c.terms_version_id,
    'cancellation',(select jsonb_build_object('cancelledAt',x.cancelled_at,'accessUntil',x.access_until,'fineCents',x.fine_cents,
      'remainingMonths',x.remaining_months,'fineReason',x.fine_reason,
      'providerCancellationStatus',case when not x.provider_cancellation_pending then null
        else coalesce((select case k.status when 'CANCELLED' then 'CANCELLED' when 'REVIEW' then 'REVIEW' else 'PENDING' end
          from private.eva_finance_contract_provider_cancels k where k.cancellation_id=x.id),'PENDING') end,
      'fineInstallment',(select jsonb_build_object('installmentId',n.id,'amountCents',n.amount_cents,'dueDate',n.due_date,'status',n.status,
          'paymentUrl',(select g.payment_url from private.eva_finance_contract_provider_charges g
            where g.installment_id=n.id and g.status='CREATED' and n.status in ('pending','overdue')))
        from public.eva_finance_installments n where n.id=x.fine_installment_id))
      from private.eva_finance_contract_cancellations x where x.contract_id=c.id),
    'billingAcceptanceRequired',c.billing_mode='POSTPAID' and c.cancelled_at is null
      and not exists(select 1 from private.eva_finance_postpaid_billing_acceptances a where a.contract_id=c.id),
    'billingAcceptedAt',(select a.accepted_at from private.eva_finance_postpaid_billing_acceptances a where a.contract_id=c.id),
    'invoices',case when c.billing_mode='POSTPAID' then coalesce((select jsonb_agg(jsonb_build_object('installmentId',n.id,
      'usageMonth',split_part(n.legacy_id,':',2),'dueDate',n.due_date,'amountCents',n.amount_cents,'status',n.status,
      'paymentUrl',(select g.payment_url from private.eva_finance_contract_provider_charges g
        where g.installment_id=n.id and g.status='CREATED' and n.status in ('pending','overdue')))
      order by n.due_date) from public.eva_finance_installments n
      where n.contract_id=c.id and n.empresa_id=c.empresa_id and n.legacy_source='eva_postpaid_invoice'),'[]'::jsonb) else '[]'::jsonb end)
    order by c.created_at desc,c.id),'[]'::jsonb) into contracts
  from public.eva_finance_contracts c
  where c.empresa_id=(scope->>'empresaId')::uuid and c.source_lead_id=(scope->>'clientId')::uuid
    and (c.commercial_snapshot ? 'patientPlan' or c.billing_mode='POSTPAID')
    and coalesce(c.commercial_snapshot#>>'{offer,sale_product_id}',
      (select o.sale_product_id::text from public.eva_finance_offers o where o.id=c.offer_id))=scope->>'productId';
  return jsonb_build_object('contracts',contracts,'externalEffects',false);
end; $$;

notify pgrst, 'reload schema';
commit;
