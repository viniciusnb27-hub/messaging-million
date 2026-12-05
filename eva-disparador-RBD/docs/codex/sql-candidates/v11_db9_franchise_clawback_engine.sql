-- EVA V11 DB9 — FRANCHISE CLAWBACK / MONTHLY CLOSE ENGINE
-- Paid historical shares remain immutable. Chargebacks become negative adjustments consumed by future closes.

alter table private.eva_franchise_share_adjustments
  add column if not exists applied_amount_cents bigint not null default 0;

alter table private.eva_franchise_monthly_closings
  add column if not exists gross_share_cents bigint not null default 0,
  add column if not exists adjustment_cents bigint not null default 0;

create or replace function public.eva_franchise_calculate_month_close(
  p_empresa_id uuid,p_business_unit_id uuid,p_period_month date,p_reason text
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_actor uuid:=auth.uid(); v_role text:=coalesce(auth.role(),'');
  v_gross bigint:=0; v_available bigint:=0; v_applied_total bigint:=0; v_remaining bigint; v_consume bigint;
  v_close private.eva_franchise_monthly_closings; v_adj private.eva_franchise_share_adjustments;
  v_before jsonb; v_status text;
begin
  if v_actor is null and v_role<>'service_role' then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if v_role<>'service_role' and not private.eva_has_capability(p_empresa_id,v_actor,'finance.closing.manage') then raise exception 'Sem permissao para fechamento' using errcode='42501'; end if;
  if nullif(trim(coalesce(p_reason,'')),'') is null or date_trunc('month',p_period_month)::date<>p_period_month then raise exception 'Fechamento invalido' using errcode='22023'; end if;
  if not exists(select 1 from private.eva_business_units where id=p_business_unit_id and empresa_id=p_empresa_id and active) then raise exception 'Unidade invalida' using errcode='22023'; end if;

  select coalesce(sum(s.share_cents),0) into v_gross
  from private.eva_franchise_share_entries s
  join public.eva_finance_receivables r on r.payment_id=s.payment_id
  where s.empresa_id=p_empresa_id and s.business_unit_id=p_business_unit_id
    and date_trunc('month',coalesce(r.available_at,r.created_at))::date=p_period_month
    and s.status not in ('reversed','cancelled');

  select to_jsonb(c) into v_before from private.eva_franchise_monthly_closings c
  where c.business_unit_id=p_business_unit_id and c.period_month=p_period_month;

  insert into private.eva_franchise_monthly_closings(
    empresa_id,business_unit_id,period_month,gross_share_cents,adjustment_cents,share_cents,status,calculated_at
  ) values(p_empresa_id,p_business_unit_id,p_period_month,v_gross,0,v_gross,'calculated',now())
  on conflict(business_unit_id,period_month) do update set
    gross_share_cents=excluded.gross_share_cents,adjustment_cents=0,
    share_cents=case when private.eva_franchise_monthly_closings.status in('paid','closed') then private.eva_franchise_monthly_closings.share_cents else excluded.share_cents end,
    calculated_at=now()
  returning * into v_close;

  if v_close.status in('paid','closed') then
    return jsonb_build_object('closingId',v_close.id,'status',v_close.status,'immutable',true,'shareCents',v_close.share_cents);
  end if;

  -- Recalculate prior partial applications for this still-open close before applying current state.
  update private.eva_franchise_share_adjustments
  set applied_amount_cents=0,applied_closing_id=null,status='open'
  where applied_closing_id=v_close.id and status<>'cancelled';

  v_available:=v_gross;
  for v_adj in
    select * from private.eva_franchise_share_adjustments
    where empresa_id=p_empresa_id and business_unit_id=p_business_unit_id and status='open'
      and created_at < (p_period_month+interval '1 month')
    order by created_at,id
    for update
  loop
    exit when v_available<=0;
    v_remaining:=v_adj.amount_cents-v_adj.applied_amount_cents;
    if v_remaining>=0 then continue; end if;
    v_consume:=least(v_available,abs(v_remaining));
    update private.eva_franchise_share_adjustments
    set applied_amount_cents=applied_amount_cents-v_consume,
        applied_closing_id=v_close.id,
        status=case when applied_amount_cents-v_consume=amount_cents then 'applied' else 'open' end
    where id=v_adj.id;
    v_available:=v_available-v_consume;
    v_applied_total:=v_applied_total-v_consume;
  end loop;

  v_status:=case when v_available>0 then 'awaiting_invoice' else 'closed' end;
  update private.eva_franchise_monthly_closings
  set gross_share_cents=v_gross,adjustment_cents=v_applied_total,share_cents=v_available,
      status=v_status,calculated_at=now(),
      approved_at=case when v_status='closed' then now() else null end,
      paid_at=null
  where id=v_close.id returning * into v_close;

  insert into private.eva_management_command_audit(
    empresa_id,command_name,actor_user_id,actor_role,target_type,target_id,reason,before_value,after_value
  ) values(
    p_empresa_id,'eva_franchise_calculate_month_close',v_actor,v_role,'franchise_close',v_close.id::text,
    trim(p_reason),v_before,to_jsonb(v_close)
  );

  return jsonb_build_object(
    'closingId',v_close.id,'periodMonth',p_period_month,'grossShareCents',v_gross,
    'adjustmentCents',v_applied_total,'shareCents',v_available,'status',v_status
  );
end;
$$;

create or replace function public.eva_franchise_finance_summary(
  p_empresa_id uuid,p_business_unit_id uuid,p_period_start date,p_period_end date
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_user uuid:=auth.uid(); v_dre jsonb; v_accrued bigint; v_paid bigint; v_adjustments bigint; v_closings jsonb;
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if not private.eva_business_unit_can_access(p_empresa_id,v_user,p_business_unit_id,'franchise.read.all')
     and not private.eva_has_capability(p_empresa_id,v_user,'franchise.finance.own.read') then raise exception 'Sem acesso a unidade' using errcode='42501'; end if;
  v_dre:=public.eva_management_dre_scoped(p_empresa_id,p_period_start,p_period_end,p_business_unit_id,'unit_internal');
  select coalesce(sum(share_cents),0),coalesce(sum(share_cents) filter(where status='paid'),0)
    into v_accrued,v_paid
  from private.eva_franchise_share_entries s
  join public.eva_finance_receivables r on r.payment_id=s.payment_id
  where s.empresa_id=p_empresa_id and s.business_unit_id=p_business_unit_id
    and coalesce(r.available_at::date,r.created_at::date) between p_period_start and p_period_end;
  select coalesce(sum(amount_cents-applied_amount_cents),0) into v_adjustments
  from private.eva_franchise_share_adjustments
  where empresa_id=p_empresa_id and business_unit_id=p_business_unit_id and status='open';
  select coalesce(jsonb_agg(to_jsonb(c) order by c.period_month desc),'[]'::jsonb) into v_closings
  from private.eva_franchise_monthly_closings c
  where c.empresa_id=p_empresa_id and c.business_unit_id=p_business_unit_id
    and c.period_month between date_trunc('month',p_period_start)::date and date_trunc('month',p_period_end)::date;
  return jsonb_build_object(
    'dre',v_dre,'shareAccruedCents',v_accrued,'sharePaidCents',v_paid,
    'openAdjustmentCents',v_adjustments,'monthlyClosings',v_closings
  );
end;
$$;

-- V11 SECURITY: DB9 public command surface is explicit.
revoke all on function public.eva_franchise_calculate_month_close(uuid,uuid,date,text) from public,anon,authenticated;
grant execute on function public.eva_franchise_calculate_month_close(uuid,uuid,date,text) to authenticated,service_role;
revoke all on function public.eva_franchise_finance_summary(uuid,uuid,date,date) from public,anon,authenticated;
grant execute on function public.eva_franchise_finance_summary(uuid,uuid,date,date) to authenticated;
