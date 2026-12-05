-- EVA Finance V11 P1 hardening. Forward-only and internal only.
-- Franchise shares are derived from available receivables. No provider call or payout is enabled here.

create or replace function private.eva_franchise_reverse_share_for_payment(
  p_payment_id uuid,
  p_reason text default null
) returns uuid
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_entry private.eva_franchise_share_entries;
  v_receivable public.eva_finance_receivables;
  v_close private.eva_franchise_monthly_closings;
  v_adjustment_id uuid;
  v_period_month date;
  v_closed boolean:=false;
  v_reason text:=coalesce(nullif(trim(coalesce(p_reason,'')),''),'Receivable reversed');
begin
  select * into v_entry
    from private.eva_franchise_share_entries
   where payment_id=p_payment_id
   for update;
  if not found then
    return null;
  end if;

  select * into v_receivable
    from public.eva_finance_receivables
   where payment_id=p_payment_id;
  if not found then
    raise exception 'Franchise share payment has no receivable' using errcode='22023';
  end if;

  v_period_month:=date_trunc('month',coalesce(v_receivable.available_at,v_receivable.created_at))::date;
  select * into v_close
    from private.eva_franchise_monthly_closings
   where business_unit_id=v_entry.business_unit_id
     and period_month=v_period_month
   for update;
  v_closed:=found and v_close.status in ('closed','paid');

  update private.eva_franchise_share_entries
     set status='reversed'
   where id=v_entry.id and status<>'reversed';

  if v_closed then
    insert into private.eva_franchise_share_adjustments(
      empresa_id,business_unit_id,share_entry_id,payment_id,amount_cents,
      adjustment_type,reason,status
    ) values (
      v_entry.empresa_id,v_entry.business_unit_id,v_entry.id,p_payment_id,
      -abs(v_entry.share_cents),'reversal',v_reason,'open'
    )
    on conflict (share_entry_id,adjustment_type) do update
      set reason=excluded.reason
    returning id into v_adjustment_id;

    perform private.eva_finance_audit(
      v_entry.empresa_id,'franchise_share.reversed_post_close','franchise_share',v_entry.id,
      v_reason,to_jsonb(v_entry),
      jsonb_build_object(
        'paymentId',p_payment_id,'closingId',v_close.id,'closedPeriod',v_period_month,
        'nextCompetencyAdjustmentId',v_adjustment_id,'amountCents',-abs(v_entry.share_cents)
      )
    );
    return v_adjustment_id;
  end if;

  perform private.eva_finance_audit(
    v_entry.empresa_id,'franchise_share.reversed_pre_close','franchise_share',v_entry.id,
    v_reason,to_jsonb(v_entry),
    jsonb_build_object(
      'paymentId',p_payment_id,'periodMonth',v_period_month,
      'closingStatus',case when found then v_close.status else null end,
      'shareEntryStatus','reversed'
    )
  );
  return v_entry.id;
end;
$$;

create or replace function private.eva_franchise_receivable_share_trigger()
returns trigger
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
begin
  if new.reversed_at is not null or new.status='reversed' then
    perform private.eva_franchise_reverse_share_for_payment(new.payment_id,new.reversal_reason);
  elsif new.status='available'
    and new.reversed_at is null
    and private.eva_v11_runtime_gate_enabled(new.empresa_id,'finance_posting') then
    perform private.eva_franchise_accrue_share_for_payment(new.payment_id);
  end if;
  return new;
end;
$$;

drop trigger if exists trg_eva_franchise_receivable_share on public.eva_finance_receivables;
create trigger trg_eva_franchise_receivable_share
after insert or update of status,reversed_at,reversal_reason,tax_amount_cents,net_amount_cents,gross_amount_cents
on public.eva_finance_receivables
for each row execute function private.eva_franchise_receivable_share_trigger();

-- Retire the direct confirmation shortcut. All authenticated receipt writes now
-- begin at eva_finance_submit_internal_receipt and require a distinct C-Level review.
create or replace function public.eva_finance_confirm_internal_payment(
  p_empresa_id uuid,
  p_installment_id uuid,
  p_confirmation_key text,
  p_amount_cents bigint,
  p_paid_at timestamptz default now(),
  p_reason text default null
) returns public.eva_finance_payments
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
begin
  raise exception 'Direct internal payment confirmation is disabled; submit an approval request' using errcode='42501';
end;
$$;

revoke all on function public.eva_finance_confirm_internal_payment(uuid,uuid,text,bigint,timestamptz,text)
  from public,anon,authenticated;
