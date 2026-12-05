create or replace function public.eva_franchise_finance_summary(
  p_empresa_id uuid,
  p_business_unit_id uuid,
  p_period_start date,
  p_period_end date
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid:=auth.uid();
  v_dre jsonb;
  v_accrued bigint;
  v_paid bigint;
  v_adjustments bigint;
  v_closings jsonb;
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if not private.eva_business_unit_can_access(p_empresa_id,v_user,p_business_unit_id,'franchise.read.all')
     and not private.eva_has_capability(p_empresa_id,v_user,'franchise.finance.own.read') then
    raise exception 'Sem acesso a unidade' using errcode='42501';
  end if;

  v_dre:=public.eva_management_dre_scoped(p_empresa_id,p_period_start,p_period_end,p_business_unit_id,'unit_internal');

  select
    coalesce(sum(s.share_cents),0),
    coalesce(sum(s.share_cents) filter(where s.status='paid'),0)
  into v_accrued,v_paid
  from private.eva_franchise_share_entries s
  join public.eva_finance_receivables r on r.payment_id=s.payment_id
  where s.empresa_id=p_empresa_id
    and s.business_unit_id=p_business_unit_id
    and coalesce(r.available_at::date,r.created_at::date) between p_period_start and p_period_end;

  select coalesce(sum(a.amount_cents-a.applied_amount_cents),0)
  into v_adjustments
  from private.eva_franchise_share_adjustments a
  where a.empresa_id=p_empresa_id
    and a.business_unit_id=p_business_unit_id
    and a.status='open';

  select coalesce(jsonb_agg(to_jsonb(c) order by c.period_month desc),'[]'::jsonb)
  into v_closings
  from private.eva_franchise_monthly_closings c
  where c.empresa_id=p_empresa_id
    and c.business_unit_id=p_business_unit_id
    and c.period_month between date_trunc('month',p_period_start)::date and date_trunc('month',p_period_end)::date;

  return jsonb_build_object(
    'dre',v_dre,
    'shareAccruedCents',v_accrued,
    'sharePaidCents',v_paid,
    'openAdjustmentCents',v_adjustments,
    'monthlyClosings',v_closings
  );
end;
$$;

revoke all on function public.eva_franchise_finance_summary(uuid,uuid,date,date) from public,anon,authenticated;
grant execute on function public.eva_franchise_finance_summary(uuid,uuid,date,date) to authenticated;
