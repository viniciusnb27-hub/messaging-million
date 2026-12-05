-- CANDIDATE COMPANION FOR DB4.
-- Enforces the two-lens model: corporate and unit_internal are never summed together.

create or replace function public.eva_management_dre_scoped(
  p_empresa_id uuid,p_period_start date,p_period_end date,p_business_unit_id uuid,p_ledger_scope text
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_user uuid:=auth.uid();
  v_gross bigint:=0; v_deductions bigint:=0; v_direct bigint:=0; v_opex bigint:=0; v_financial bigint:=0;
  v_net bigint; v_contribution bigint; v_ebitda bigint;
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if p_period_start is null or p_period_end is null or p_period_end<p_period_start then raise exception 'Periodo invalido' using errcode='22023'; end if;
  if p_ledger_scope not in ('corporate','unit_internal') then raise exception 'Ledger scope invalido' using errcode='22023'; end if;

  if p_ledger_scope='corporate' then
    if not private.eva_has_capability(p_empresa_id,v_user,'finance.dre.read')
       and not private.eva_has_capability(p_empresa_id,v_user,'bi.executive.read') then
      raise exception 'Sem acesso ao DRE corporativo' using errcode='42501';
    end if;
  else
    if p_business_unit_id is null then raise exception 'Unidade obrigatoria para DRE interno' using errcode='22023'; end if;
    if not private.eva_business_unit_can_access(p_empresa_id,v_user,p_business_unit_id,'franchise.read.all')
       and not private.eva_has_capability(p_empresa_id,v_user,'franchise.finance.own.read') then
      raise exception 'Sem acesso ao DRE interno da unidade' using errcode='42501';
    end if;
  end if;

  with lines as (
    select case when e.direction='credit' then e.amount_cents else -e.amount_cents end signed_amount,
           a.dre_section
    from private.eva_finance_management_entries e
    join lateral (
      select c.dre_section
      from private.eva_finance_chart_accounts c
      where c.empresa_id=e.empresa_id and c.code=e.account_code and c.active
      order by c.version desc limit 1
    ) a on true
    where e.empresa_id=p_empresa_id
      and e.ledger_scope=p_ledger_scope
      and e.competence_month between date_trunc('month',p_period_start)::date and date_trunc('month',p_period_end)::date
      and (p_business_unit_id is null or e.business_unit_id=p_business_unit_id)
  )
  select
    coalesce(sum(signed_amount) filter(where dre_section='gross_revenue'),0),
    coalesce(-sum(signed_amount) filter(where dre_section='deductions'),0),
    coalesce(-sum(signed_amount) filter(where dre_section='direct_costs'),0),
    coalesce(-sum(signed_amount) filter(where dre_section='operating_expenses'),0),
    coalesce(sum(signed_amount) filter(where dre_section='financial_result'),0)
  into v_gross,v_deductions,v_direct,v_opex,v_financial from lines;

  v_net:=v_gross-v_deductions;
  v_contribution:=v_net-v_direct;
  v_ebitda:=v_contribution-v_opex;
  return jsonb_build_object(
    'ledgerScope',p_ledger_scope,'grossRevenueCents',v_gross,'deductionsCents',v_deductions,
    'netRevenueCents',v_net,'directCostsCents',v_direct,'contributionMarginCents',v_contribution,
    'operatingExpensesCents',v_opex,'managementEbitdaCents',v_ebitda,
    'financialResultCents',v_financial,'managementResultCents',v_ebitda+v_financial,
    'periodStart',p_period_start,'periodEnd',p_period_end,'businessUnitId',p_business_unit_id
  );
end;
$$;

create or replace function public.eva_management_dre(
  p_empresa_id uuid,p_period_start date,p_period_end date,p_business_unit_id uuid default null
) returns jsonb
language sql
security definer
set search_path=pg_catalog,public,private
as $$
  select public.eva_management_dre_scoped(p_empresa_id,p_period_start,p_period_end,p_business_unit_id,'corporate');
$$;

create or replace function public.eva_franchise_finance_summary(
  p_empresa_id uuid,p_business_unit_id uuid,p_period_start date,p_period_end date
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare v_user uuid:=auth.uid(); v_dre jsonb; v_accrued bigint; v_paid bigint;
begin
  if v_user is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if not private.eva_business_unit_can_access(p_empresa_id,v_user,p_business_unit_id,'franchise.read.all')
     and not private.eva_has_capability(p_empresa_id,v_user,'franchise.finance.own.read') then
    raise exception 'Sem acesso a unidade' using errcode='42501';
  end if;
  v_dre:=public.eva_management_dre_scoped(p_empresa_id,p_period_start,p_period_end,p_business_unit_id,'unit_internal');
  select coalesce(sum(share_cents),0),coalesce(sum(share_cents) filter(where status='paid'),0)
    into v_accrued,v_paid
  from private.eva_franchise_share_entries
  where empresa_id=p_empresa_id and business_unit_id=p_business_unit_id
    and created_at::date between p_period_start and p_period_end;
  return jsonb_build_object('dre',v_dre,'shareAccruedCents',v_accrued,'sharePaidCents',v_paid);
end;
$$;

revoke all on function public.eva_management_dre_scoped(uuid,date,date,uuid,text) from public,anon,authenticated;
grant execute on function public.eva_management_dre_scoped(uuid,date,date,uuid,text) to authenticated;
