-- What happens to money after a cancellation (teste total do financeiro, 2026-10-18).
--
-- Cancelling marks the Asaas subscription CANCELLED in Eva at once, but Asaas
-- only removes its pending charges when the worker deletes the subscription
-- (behind the checkout permit, with retries). In that window:
--   1. the portal still showed the PIX of the next cycle (or the first charge)
--      of a cancelled plan. It now shows no PIX for a cancelled contract or
--      subscription; the fine and post-paid invoices keep theirs.
--   2. a PIX paid after the cancel was held as "subscription mismatch" with no
--      trace for anyone: the money sat in Asaas, no access, no refund. It stays
--      held (no access is granted) under its own reason and opens a C-Level
--      data quality issue to refund it.
--   3. a refund or chargeback of an already paid cycle of a cancelled plan was
--      held the same way, so revenue, commission and the franchise share were
--      never reversed and LSX kept the patient active until the end of access.
--      The period now records it, and a full refund reaches the canonical
--      reversal (payment, receivable, entitlement, commission, share).
-- 4. 7-day withdrawal (CDC art. 49, persons): the fine was already 0, but the
--    access lasted until the end of the paid cycle and nothing pointed to the
--    refund. A withdrawal now ends access at once and opens a C-Level issue
--    with the confirmed payments to refund (there is no automatic refund).
-- 5. An Asaas subscription cancel that exhausted its 10 attempts went to REVIEW
--    silently; it now also opens a C-Level issue.

create function private.eva_cancellation_patch(p_function regprocedure,p_marker text,p_replacement text)
returns void language plpgsql security definer set search_path='' as $$
declare definition text:=pg_catalog.pg_get_functiondef(p_function);
begin
  if (length(definition)-length(replace(definition,p_marker,'')))/length(p_marker)<>1 then
    raise exception 'cancellation_charges_definition_mismatch: %',p_function;
  end if;
  execute replace(definition,p_marker,p_replacement);
end; $$;
revoke all on function private.eva_cancellation_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

-- 1. No PIX of a cancelled plan in the portal (both fragments in one definition).
do $$
declare definition text:=pg_catalog.pg_get_functiondef('public.eva_patient_plan_financial_context()'::regprocedure);
  open_marker text:=$m$'subscriptionStatus',sub.status,'paymentUrl',coalesce($m$;
  close_marker text:=$m$then intent.checkout_url end),$m$;
begin
  if (length(definition)-length(replace(definition,open_marker,'')))/length(open_marker)<>1
    or (length(definition)-length(replace(definition,close_marker,'')))/length(close_marker)<>1 then
    raise exception 'cancellation_charges_definition_mismatch: eva_patient_plan_financial_context';
  end if;
  definition:=replace(definition,open_marker,
    $r$'subscriptionStatus',sub.status,'paymentUrl',case when c.cancelled_at is not null or c.status='cancelled' or sub.status='CANCELLED' then null else coalesce($r$);
  execute replace(definition,close_marker,$r$then intent.checkout_url end) end,$r$);
end $$;

-- 2 and 3. Events of a cancelled subscription.
create function private.eva_patient_plan_subscription_inbox_after_cancel(p_inbox_id uuid,p_subscription_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare i private.eva_finance_asaas_event_inbox; s private.eva_patient_plan_subscriptions;
  p private.eva_patient_plan_subscription_periods; event_status text;
begin
  select * into strict i from private.eva_finance_asaas_event_inbox where id=p_inbox_id;
  select * into strict s from private.eva_patient_plan_subscriptions where id=p_subscription_id;
  if i.normalized_event->>'category'='RECEIVED' then
    update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='received_after_cancellation_refund_required' where id=i.id;
    insert into public.eva_data_quality_issues(empresa_id,product_id,entity_type,entity_id,issue_code,severity,evidence)
    values(i.empresa_id,s.product_id,'finance.asaas_event',i.id,'payment_after_cancellation_refund_required','ERROR',
      jsonb_build_object('contractId',s.contract_id,'providerPaymentId',i.normalized_event->>'paymentId',
        'grossAmountCents',(i.normalized_event->>'grossAmountCents')::bigint,'paymentDate',i.normalized_event->>'paymentDate'))
    on conflict(empresa_id,entity_type,entity_id,issue_code,status) do nothing;
    return;
  end if;
  event_status:=case
    when i.normalized_event->>'eventType' like '%CHARGEBACK%' then 'CHARGEBACK'
    when i.normalized_event->>'eventType' in ('PAYMENT_REFUNDED','PAYMENT_RECEIVED_IN_CASH_UNDONE') then 'REFUNDED'
    else null end;
  select * into p from private.eva_patient_plan_subscription_periods
    where subscription_id=s.id and account_ref=s.account_ref and provider_payment_id=i.normalized_event->>'paymentId' for update;
  if event_status is null or p.id is null then
    update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='canonical_subscription_mismatch_or_cancelled' where id=i.id;
    return;
  end if;
  if p.status not in ('CANCELLED','REFUNDED','CHARGEBACK') then
    update private.eva_patient_plan_subscription_periods set status=event_status,last_inbox_id=i.id where id=p.id;
    update private.eva_patient_plan_subscriptions set version=version+1,updated_at=now() where id=s.id;
    perform private.eva_patient_plan_subscription_record(s.id,lower(event_status),jsonb_build_object('periodId',p.id,'inboxId',i.id));
    perform private.eva_patient_plan_subscription_restrict(s.id);
  end if;
  -- A full refund continues to the canonical reversal; a chargeback is recorded only.
  if event_status<>'REFUNDED' then
    update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='subscription_state_recorded_no_financial_posting' where id=i.id;
  end if;
end; $$;
revoke all on function private.eva_patient_plan_subscription_inbox_after_cancel(uuid,uuid) from public,anon,authenticated,service_role;

select private.eva_cancellation_patch('private.eva_patient_plan_subscription_inbox(uuid)'::regprocedure,
  $m$  or not(i.normalized_event ? 'dueDate') or s.status='CANCELLED' then
  update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='canonical_subscription_mismatch_or_cancelled' where id=i.id; return;
 end if;$m$,
  $r$  or not(i.normalized_event ? 'dueDate') then
  update private.eva_finance_asaas_event_inbox set status='HELD',hold_reason='canonical_subscription_mismatch_or_cancelled' where id=i.id; return;
 end if;
 if s.status='CANCELLED' then
  perform private.eva_patient_plan_subscription_inbox_after_cancel(i.id,s.id); return;
 end if;$r$);

-- 4. Withdrawal: access ends now and the refund is flagged.
select private.eva_cancellation_patch('public.eva_patient_plan_cancel(uuid,text,text,text)'::regprocedure,
  $m$v_access:=greatest(coalesce(v_access,v_now),v_now);$m$,
  $r$v_access:=greatest(coalesce(v_access,v_now),v_now);
  -- CDC art. 49: a withdrawal undoes the purchase, so the paid cycle ends now.
  if q->>'fineReason'='WITHDRAWAL_PERIOD' then v_access:=v_now; end if;$r$);
select private.eva_cancellation_patch('public.eva_patient_plan_cancel(uuid,text,text,text)'::regprocedure,
  $m$  returning * into x;$m$,
  $r$  returning * into x;
  if x.fine_reason='WITHDRAWAL_PERIOD' then
    insert into public.eva_data_quality_issues(empresa_id,entity_type,entity_id,issue_code,severity,evidence)
    values(c.empresa_id,'finance.contract_cancellation',x.id,'withdrawal_refund_required','ERROR',
      jsonb_build_object('contractId',c.id,'cancelledAt',x.cancelled_at,'payments',coalesce((
        select jsonb_agg(jsonb_build_object('paymentId',pay.id,'provider',pay.provider,'providerPaymentId',pay.provider_payment_id,
          'amountCents',pay.amount_cents,'paidAt',pay.paid_at) order by pay.paid_at)
        from public.eva_finance_payments pay join public.eva_finance_installments n on n.id=pay.installment_id
        where n.contract_id=c.id and pay.status='confirmed'),'[]'::jsonb)))
    on conflict(empresa_id,entity_type,entity_id,issue_code,status) do nothing;
  end if;$r$);

-- 5. An exhausted Asaas subscription cancel reaches C-Level.
select private.eva_cancellation_patch('public.eva_finance_contract_provider_claim(uuid,uuid,text,integer)'::regprocedure,
  $m$  -- New cancels: cancellations that left a live Asaas subscription behind.$m$,
  $r$  insert into public.eva_data_quality_issues(empresa_id,entity_type,entity_id,issue_code,severity,evidence)
  select k.empresa_id,'finance.contract_provider_cancel',k.id,'asaas_subscription_cancel_review','ERROR',
    jsonb_build_object('contractId',k.contract_id,'attempts',k.attempts,'lastErrorCode',k.last_error_code)
  from private.eva_finance_contract_provider_cancels k where k.empresa_id=p_empresa_id and k.status='REVIEW'
  on conflict(empresa_id,entity_type,entity_id,issue_code,status) do nothing;

  -- New cancels: cancellations that left a live Asaas subscription behind.$r$);

drop function private.eva_cancellation_patch(regprocedure,text,text);
