-- EVA Finance V11 P1: receipt-proportional PJ commission and receipt approval trace.
-- Forward-only. No provider, queue or external payment behavior is enabled.

alter table public.eva_finance_approval_requests
  add column if not exists result_payment_id uuid references public.eva_finance_payments(id) on delete restrict,
  add column if not exists reversed_by uuid references auth.users(id) on delete restrict,
  add column if not exists reversed_at timestamptz,
  add column if not exists reversal_reason text;

create unique index if not exists eva_finance_approval_result_payment_uq
  on public.eva_finance_approval_requests (result_payment_id)
  where result_payment_id is not null;

create index if not exists eva_finance_approval_receipt_payment_idx
  on public.eva_finance_approval_requests (empresa_id,result_payment_id)
  where kind='receipt' and result_payment_id is not null;

-- Backfill only a deterministic exact key match; no payment state is changed.
update public.eva_finance_approval_requests approval
   set result_payment_id=payment.id,
       payload=approval.payload || jsonb_build_object('resultPaymentId',payment.id)
  from public.eva_finance_payments payment
 where approval.kind='receipt'
   and approval.status in ('approved','reversed')
   and approval.result_payment_id is null
   and payment.empresa_id=approval.empresa_id
   and payment.provider='internal_eva'
   and coalesce(payment.confirmation_key,payment.provider_payment_id)=approval.idempotency_key;

create or replace function private.eva_sales_pj_receipt_release_amount(
  p_receipt_gross_cents bigint,
  p_prior_released_cents bigint,
  p_contract_gross_cents bigint,
  p_competency_sequence smallint
) returns bigint
language sql
immutable
set search_path=pg_catalog
as $eva_pj_receipt_release$
  -- The first two competencies are fixed thirds. The third can settle the
  -- remaining contracted balance, but never more than the actual receipt.
  select case
    when coalesce(p_competency_sequence,0) not between 1 and 3 then 0
    else greatest(
      least(
        greatest(coalesce(p_receipt_gross_cents,0),0),
        greatest(coalesce(p_contract_gross_cents,0)-greatest(coalesce(p_prior_released_cents,0),0),0),
        case
          when p_competency_sequence<3
            then floor(greatest(coalesce(p_contract_gross_cents,0),0)/3.0)::bigint
          else greatest(coalesce(p_contract_gross_cents,0)-greatest(coalesce(p_prior_released_cents,0),0),0)
        end
      ),
      0
    )
  end;
$eva_pj_receipt_release$;

create or replace function private.eva_sales_accrue_settlement_for_payment(p_payment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $eva_pj_receipt_accrual$
declare
  v_r public.eva_finance_receivables; v_e private.eva_sales_commission_entitlements;
  v_seq integer; v_amount bigint; v_id uuid; v_existing private.eva_sales_commission_settlements; v_unit uuid;
  v_prior_released bigint:=0; v_contract_cap bigint:=0;
begin
  select * into v_r from public.eva_finance_receivables where payment_id=p_payment_id;
  if not found or v_r.status<>'available' or v_r.reversed_at is not null or v_r.source_contract_id is null then
    return jsonb_build_object('accrued',false,'reason','payment_not_eligible');
  end if;
  perform private.eva_sales_ensure_pj_entitlement_for_payment(p_payment_id);
  select * into v_e
    from private.eva_sales_commission_entitlements
   where contract_id=v_r.source_contract_id and status in('vesting','earned')
   order by created_at desc limit 1;
  if not found then return jsonb_build_object('accrued',false,'reason','entitlement_not_found'); end if;
  v_seq:=private.eva_sales_payment_sequence(v_e.contract_id,p_payment_id);
  if v_seq is null or v_seq>3 then return jsonb_build_object('accrued',false,'reason','outside_first_three_receivables','sequence',v_seq); end if;
  select * into v_existing from private.eva_sales_commission_settlements
   where entitlement_id=v_e.id and sequence_number=v_seq;
  if found then return jsonb_build_object('accrued',false,'reason','already_accrued','settlementId',v_existing.id,'sequence',v_seq); end if;
  select c.gross_amount_cents into v_contract_cap
    from public.eva_finance_contracts c
   where c.id=v_e.contract_id;
  v_contract_cap:=greatest(0,least(coalesce(v_contract_cap,0),v_e.entitlement_cents));
  select coalesce(sum(s.amount_cents),0) into v_prior_released
    from private.eva_sales_commission_settlements s
   where s.entitlement_id=v_e.id
     and s.status='earned'
     and s.reversed_at is null;
  v_amount:=private.eva_sales_pj_receipt_release_amount(
    v_r.gross_amount_cents,v_prior_released,v_contract_cap,v_seq::smallint
  );
  if v_amount=0 then
    return jsonb_build_object(
      'accrued',false,'reason','contract_cap_reached','sequence',v_seq,
      'contractCapCents',v_contract_cap,'priorReleasedCents',v_prior_released
    );
  end if;
  insert into private.eva_sales_commission_settlements(entitlement_id,payment_id,sequence_number,amount_cents,status)
  values(v_e.id,p_payment_id,v_seq,v_amount,'earned') returning id into v_id;
  if v_seq=3 then update private.eva_sales_commission_entitlements set status='earned' where id=v_e.id; end if;
  v_unit:=private.eva_management_business_unit_for_contract(v_e.contract_id);
  insert into private.eva_finance_management_entries(
    empresa_id,event_key,line_key,entry_date,competence_month,account_code,direction,amount_cents,ledger_scope,
    business_unit_id,contract_id,seller_user_id,source_entity_type,source_entity_id,trust_level
  ) values(
    v_e.empresa_id,'seller_commission:'||v_id::text,'earned',coalesce(v_r.available_at::date,v_r.created_at::date),
    date_trunc('month',coalesce(v_r.available_at::date,v_r.created_at::date))::date,'3.03','debit',v_amount,'corporate',
    v_unit,v_e.contract_id,v_e.seller_user_id,'eva_sales_commission_settlement',v_id,'verified_by_eva'
  ) on conflict(empresa_id,event_key,line_key) do nothing;
  return jsonb_build_object(
    'accrued',true,'settlementId',v_id,'sequence',v_seq,'amountCents',v_amount,
    'actualReceiptCents',v_r.gross_amount_cents,
    'contractCapCents',v_contract_cap,'priorReleasedCents',v_prior_released
  );
end;
$eva_pj_receipt_accrual$;

create or replace function public.eva_finance_review_financial_approval(
  p_approval_id uuid,p_decision text,p_reason text
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $eva_review_receipt$
declare
  v_actor uuid:=auth.uid();
  v_request public.eva_finance_approval_requests;
  v_subject_id uuid;
  v_payment_id uuid;
begin
  select * into v_request from public.eva_finance_approval_requests where id=p_approval_id for update;
  if not found then raise exception 'Approval request not found' using errcode='22023'; end if;
  if v_actor is null or not private.eva_finance_is_c_level(v_request.empresa_id) then
    raise exception 'C-Level approval required' using errcode='42501';
  end if;
  if v_request.status<>'pending' then
    return jsonb_build_object(
      'id',v_request.id,'status',v_request.status,
      'paymentId',v_request.result_payment_id,'idempotent',true
    );
  end if;
  if v_request.requested_by=v_actor then raise exception 'Requester cannot approve own request' using errcode='42501'; end if;
  if p_decision not in ('approved','rejected') or nullif(trim(coalesce(p_reason,'')),'') is null then
    raise exception 'Decision and reason are required' using errcode='22023';
  end if;
  if p_decision='rejected' then
    update public.eva_finance_approval_requests
       set status='rejected',reviewed_by=v_actor,review_reason=trim(p_reason),reviewed_at=now()
     where id=v_request.id;
    perform private.eva_finance_audit(v_request.empresa_id,'approval.rejected','approval',v_request.id,p_reason,to_jsonb(v_request),null);
    return jsonb_build_object('id',v_request.id,'status','rejected','idempotent',false);
  end if;

  if v_request.kind='receipt' then
    v_payment_id:=private.eva_finance_apply_internal_receipt(
      v_request.empresa_id,v_request.subject_id,v_request.idempotency_key,
      (v_request.payload->>'amountCents')::bigint,(v_request.payload->>'paidAt')::timestamptz,
      coalesce(v_request.reason,trim(p_reason))
    );
    v_subject_id:=v_payment_id;
  elsif v_request.kind='expense' then
    v_subject_id:=private.eva_finance_apply_expense_approval(v_request);
  else
    v_subject_id:=private.eva_finance_apply_franchise_close_approval(v_request);
  end if;

  update public.eva_finance_approval_requests
     set status='approved',
         reviewed_by=v_actor,
         review_reason=trim(p_reason),
         reviewed_at=now(),
         result_payment_id=case when v_request.kind='receipt' then v_payment_id else null end,
         payload=case when v_request.kind='receipt'
           then payload || jsonb_build_object('resultPaymentId',v_payment_id)
           else payload
         end
   where id=v_request.id;
  perform private.eva_finance_audit(
    v_request.empresa_id,'approval.approved','approval',v_request.id,p_reason,to_jsonb(v_request),
    jsonb_build_object('subjectResultId',v_subject_id,'paymentId',v_payment_id)
  );
  return jsonb_build_object(
    'id',v_request.id,'status','approved',
    'subjectResultId',v_subject_id,'paymentId',v_payment_id,'idempotent',false
  );
end;
$eva_review_receipt$;

create or replace function public.eva_finance_reverse_internal_payment(
  p_payment_id uuid,p_reason text
) returns public.eva_finance_payments
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $eva_receipt_reverse$
declare
  v_payment public.eva_finance_payments;
  v_installment public.eva_finance_installments;
  v_approval public.eva_finance_approval_requests;
  v_remaining_paid bigint;
begin
  select * into v_payment from public.eva_finance_payments where id=p_payment_id for update;
  if not found or v_payment.provider<>'internal_eva' then
    raise exception 'Internal payment not found' using errcode='22023';
  end if;
  if not private.eva_finance_is_c_level(v_payment.empresa_id) then
    raise exception 'C-Level financial governance required' using errcode='42501';
  end if;
  if v_payment.status<>'confirmed' or nullif(trim(coalesce(p_reason,'')),'') is null then
    raise exception 'Only confirmed payment with reason can be reversed' using errcode='22023';
  end if;

  select * into v_approval
    from public.eva_finance_approval_requests
   where empresa_id=v_payment.empresa_id
     and kind='receipt'
     and (
       result_payment_id=v_payment.id
       or (
         result_payment_id is null
         and idempotency_key=coalesce(v_payment.confirmation_key,v_payment.provider_payment_id)
       )
     )
   order by case when result_payment_id=v_payment.id then 0 else 1 end
   for update;
  if not found or v_approval.status<>'approved' then
    raise exception 'Confirmed payment is not tied to an approved receipt request' using errcode='22023';
  end if;

  update public.eva_finance_payments
     set status='refunded',reversed_at=now(),reversal_reason=trim(p_reason),updated_at=now()
   where id=v_payment.id returning * into v_payment;
  update public.eva_finance_receivables
     set status='reversed',reversed_at=now(),reversal_reason=trim(p_reason),updated_at=now()
   where payment_id=v_payment.id and status<>'reversed';
  update public.eva_finance_commissions
     set status='reversed',adjustment_reason=trim(p_reason),updated_at=now()
   where payment_id=v_payment.id and status<>'reversed';
  update public.eva_finance_wallet_entries
     set status='reversed',approval_reason=trim(p_reason),updated_at=now()
   where source_payment_id=v_payment.id and status in ('pending_approval','available');

  update public.eva_finance_approval_requests
     set status='reversed',
         result_payment_id=v_payment.id,
         reversed_by=auth.uid(),
         reversed_at=now(),
         reversal_reason=trim(p_reason),
         payload=payload || jsonb_build_object(
           'resultPaymentId',v_payment.id,
           'reversalPaymentId',v_payment.id,
           'reversedAt',now()
         )
   where id=v_approval.id;

  select * into v_installment from public.eva_finance_installments where id=v_payment.installment_id for update;
  select coalesce(sum(amount_cents),0) into v_remaining_paid
    from public.eva_finance_payments where installment_id=v_installment.id and status='confirmed';
  update public.eva_finance_installments
     set status=case
       when v_remaining_paid=0 then 'pending'
       when v_remaining_paid<v_installment.amount_cents then 'partial'
       else 'paid'
     end,updated_at=now()
   where id=v_installment.id;
  perform private.eva_finance_audit(
    v_payment.empresa_id,'payment.reversed.internal','payment',v_payment.id,p_reason,
    jsonb_build_object('status','confirmed','approvalId',v_approval.id),
    jsonb_build_object('status','refunded','approvalStatus','reversed','remainingPaidCents',v_remaining_paid)
  );
  perform private.eva_finance_audit(
    v_payment.empresa_id,'approval.reversed','approval',v_approval.id,p_reason,
    jsonb_build_object('status','approved','paymentId',v_payment.id),
    jsonb_build_object('status','reversed','paymentId',v_payment.id)
  );
  return v_payment;
end;
$eva_receipt_reverse$;

revoke all on function private.eva_sales_pj_receipt_release_amount(bigint,bigint,bigint,smallint)
  from public,anon,authenticated,service_role;
