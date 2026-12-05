-- PAYMENT_RECEIVED processing is database-atomic and service-only.  It never
-- calls Asaas, creates a patient, or invokes a clinical/provider API.
begin;

alter table private.eva_finance_asaas_event_inbox
  drop constraint if exists eva_finance_asaas_event_inbox_status_check;
alter table private.eva_finance_asaas_event_inbox
  add constraint eva_finance_asaas_event_inbox_status_check
  check (status in ('PENDING_PROCESSING','PROCESSING','PROCESSED','HELD'));
alter table private.eva_finance_asaas_event_inbox
  add column if not exists processed_at timestamptz,
  add column if not exists hold_reason text,
  add column if not exists processing_attempts integer not null default 0 check(processing_attempts >= 0);

-- This is established by a separate, approved sale/contract path.  The inbox
-- worker only consumes it; it cannot infer a beneficiary from webhook input.
create table if not exists private.eva_finance_asaas_payment_correlations (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  account_ref text not null check(length(account_ref) between 1 and 255 and account_ref !~ '[[:space:][:cntrl:]]'),
  provider_payment_id text not null check(length(provider_payment_id) between 1 and 255 and provider_payment_id !~ '[[:space:][:cntrl:]]'),
  external_reference text,
  installment_id uuid not null references public.eva_finance_installments(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  beneficiary_client_id uuid not null references public.crm_leads(id) on delete restrict,
  entitlement_type text not null check(length(entitlement_type) between 1 and 80 and entitlement_type !~ '[[:space:][:cntrl:]]'),
  remaining_uses integer check(remaining_uses is null or remaining_uses >= 0),
  valid_until timestamptz,
  created_at timestamptz not null default now(),
  unique(empresa_id, account_ref, provider_payment_id),
  unique(installment_id)
);
alter table private.eva_finance_asaas_payment_correlations enable row level security;
revoke all on private.eva_finance_asaas_payment_correlations from public, anon, authenticated, service_role;

create unique index if not exists eva_finance_asaas_processed_payment_uq
  on private.eva_finance_asaas_event_inbox(empresa_id, (normalized_event->>'paymentId'))
  where status='PROCESSED';
create unique index if not exists eva_clinic_entitlements_asaas_source_uq
  on public.eva_clinic_entitlements(empresa_id,source_ref)
  where source_ref like 'asaas:%';

create or replace function public.eva_finance_asaas_payment_inbox_process(p_limit integer default 25)
returns jsonb language plpgsql security definer
set search_path=pg_catalog,public,private
as $$
declare
  i private.eva_finance_asaas_event_inbox;
  c private.eva_finance_asaas_payment_correlations;
  inst public.eva_finance_installments;
  payment public.eva_finance_payments;
  entitlement public.eva_clinic_entitlements;
  v_paid_at timestamptz;
  v_net bigint;
  v_claimed integer:=0; v_processed integer:=0; v_held integer:=0;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  if p_limit is null or p_limit not between 1 and 100 then
    raise exception 'Invalid inbox worker limit' using errcode='22023';
  end if;
  for i in
    select * from private.eva_finance_asaas_event_inbox
     where status='PENDING_PROCESSING'
     order by received_at,id for update skip locked limit p_limit
  loop
    v_claimed:=v_claimed+1;
    update private.eva_finance_asaas_event_inbox set status='PROCESSING', processing_attempts=processing_attempts+1
      where id=i.id;
    if i.normalized_event->>'eventType' is distinct from 'PAYMENT_RECEIVED'
       or i.normalized_event->>'paymentStatus' is distinct from 'RECEIVED'
       or i.normalized_event->>'category' is distinct from 'RECEIVED' then
      update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='event_not_payment_received'
       where id=i.id;
      v_held:=v_held+1; continue;
    end if;
    -- Defense in depth: inbox intake validates this shape, but a malformed
    -- stored row must be held rather than aborting this worker batch on casts.
    if not (
      case when (i.normalized_event->>'grossAmountCents') ~ '^(0|[1-9][0-9]*)$'
        then (i.normalized_event->>'grossAmountCents')::numeric <= 9007199254740991 else false end
    ) or not (
      case when (i.normalized_event->>'netAmountCents') is null then true
        when (i.normalized_event->>'netAmountCents') ~ '^(0|[1-9][0-9]*)$'
          then (i.normalized_event->>'netAmountCents')::numeric <= 9007199254740991 else false end
    ) then
      update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='invalid_amount_encoding'
       where id=i.id;
      v_held:=v_held+1; continue;
    end if;
    if (i.normalized_event->>'netAmountCents') is not null
       and (i.normalized_event->>'netAmountCents')::bigint > (i.normalized_event->>'grossAmountCents')::bigint then
      update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='net_amount_exceeds_gross'
       where id=i.id;
      v_held:=v_held+1; continue;
    end if;
    if exists(
      select 1 from private.eva_finance_asaas_event_inbox prior
       where prior.empresa_id=i.empresa_id
         and prior.normalized_event->>'paymentId'=i.normalized_event->>'paymentId'
         and prior.status='PROCESSED'
    ) then
      update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='payment_already_processed'
       where id=i.id;
      v_held:=v_held+1; continue;
    end if;
    select * into c from private.eva_finance_asaas_payment_correlations
      where empresa_id=i.empresa_id and account_ref=i.account_ref
        and provider_payment_id=i.normalized_event->>'paymentId' for update;
    if not found or (c.external_reference is not null and c.external_reference is distinct from i.normalized_event->>'externalReference') then
      update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='canonical_correlation_missing_or_mismatched'
       where id=i.id;
      v_held:=v_held+1; continue;
    end if;
    select * into inst from public.eva_finance_installments
      where id=c.installment_id and empresa_id=i.empresa_id for update;
    if not found or inst.external_charge_id is distinct from c.provider_payment_id
       or inst.status in ('cancelled','refunded') then
      update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='installment_not_receivable'
       where id=i.id;
      v_held:=v_held+1; continue;
    end if;
    if (i.normalized_event->>'grossAmountCents')::bigint <> inst.amount_cents then
      update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='amount_mismatch'
       where id=i.id;
      v_held:=v_held+1; continue;
    end if;
    select * into payment from public.eva_finance_payments
      where empresa_id=i.empresa_id and provider='asaas' and provider_payment_id=c.provider_payment_id for update;
    if found then
      if payment.installment_id<>inst.id or payment.amount_cents<>(i.normalized_event->>'grossAmountCents')::bigint
         or payment.status<>'confirmed' then
        update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='payment_identity_conflict' where id=i.id;
        v_held:=v_held+1; continue;
      end if;
    else
      v_paid_at:=coalesce((i.normalized_event->>'paymentDate')::date::timestamptz,now());
      insert into public.eva_finance_payments(empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at,raw_event_id)
        values(i.empresa_id,inst.id,'asaas',c.provider_payment_id,'confirmed',(i.normalized_event->>'grossAmountCents')::bigint,v_paid_at,i.event_id)
        returning * into payment;
      v_net:=coalesce((i.normalized_event->>'netAmountCents')::bigint,payment.amount_cents);
      if v_net<0 or v_net>payment.amount_cents then
        raise exception 'Invalid normalized Asaas net amount' using errcode='22023';
      end if;
      insert into public.eva_finance_receivables(empresa_id,payment_id,gross_amount_cents,tax_amount_cents,net_amount_cents,status,available_at)
        values(i.empresa_id,payment.id,payment.amount_cents,payment.amount_cents-v_net,v_net,'available',v_paid_at)
        on conflict(payment_id) do nothing;
      update public.eva_finance_installments set status='paid',updated_at=now() where id=inst.id;
    end if;
    insert into public.eva_clinic_entitlements(empresa_id,product_id,client_id,entitlement_type,status,remaining_uses,valid_until,source_ref,metadata)
      values(i.empresa_id,c.product_id,c.beneficiary_client_id,c.entitlement_type,'ACTIVE',c.remaining_uses,c.valid_until,
        'asaas:'||i.id::text,jsonb_build_object('source','asaas_payment_inbox','inboxId',i.id,'paymentId',payment.id))
      on conflict do nothing returning * into entitlement;
    if entitlement.id is null then
      select * into entitlement from public.eva_clinic_entitlements
       where empresa_id=i.empresa_id and source_ref='asaas:'||i.id::text for update;
    end if;
    insert into private.eva_clinic_received_entitlements(entitlement_id,payment_id,inbox_id)
      values(entitlement.id,payment.id,i.id) on conflict(entitlement_id) do nothing;
    insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload)
      values(i.empresa_id,c.product_id,'finance.asaas_payment',payment.id,'finance.asaas_payment.received','SYSTEM_RECONCILIATION',
        jsonb_build_object('inboxId',i.id,'eventId',i.event_id,'amountCents',payment.amount_cents,'entitlementId',entitlement.id));
    update private.eva_finance_asaas_event_inbox set status='PROCESSED',processed_at=now(),hold_reason=null where id=i.id;
    v_processed:=v_processed+1;
  end loop;
  return jsonb_build_object('claimed',v_claimed,'processed',v_processed,'held',v_held,'externalEffects',false);
end;
$$;
revoke all on function public.eva_finance_asaas_payment_inbox_process(integer) from public,anon,authenticated;
grant execute on function public.eva_finance_asaas_payment_inbox_process(integer) to service_role;

commit;
