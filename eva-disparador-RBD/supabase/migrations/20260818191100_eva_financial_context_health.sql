-- Enrich Eden/agent financial context with the governed CFO health brief.
-- This remains a read-only context snapshot and grants no effect capability.

begin;

create or replace function public.eva_financial_context_snapshot(
  p_empresa_id uuid,
  p_product_key text default null,
  p_scenario_code text default 'base',
  p_period_month date default date_trunc('month', current_date)::date
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_summary jsonb;
  v_health jsonb;
  v_scenario_id uuid;
  v_min_cash numeric := 0;
  v_min_margin numeric := null;
  v_cac_target numeric := null;
  v_max_discount numeric := null;
  v_sources jsonb := '[]'::jsonb;
begin
  if auth.uid() is null or not private.eva_financial_can_read(p_empresa_id) then
    raise exception 'Financial planning read capability required' using errcode='42501';
  end if;

  v_summary := public.eva_financial_intelligence_summary(
    p_empresa_id,
    p_product_key,
    p_scenario_code,
    p_period_month
  );
  v_health := public.eva_financial_health_brief(
    p_empresa_id,
    p_product_key,
    p_scenario_code,
    p_period_month
  );

  v_scenario_id := nullif(v_summary #>> '{selectedScenario,id}','')::uuid;

  if v_scenario_id is not null then
    v_min_cash := private.eva_financial_driver_value(
      v_scenario_id,'minimum_cash_reserve_cents',p_period_month,'{}'::jsonb
    );

    select a.value_numeric into v_min_margin
    from public.eva_financial_assumptions a
    where a.scenario_id=v_scenario_id
      and a.driver_key='min_contribution_margin_bps'
      and a.status='approved'
      and (a.period_month=p_period_month or a.period_month is null)
    order by (a.period_month is not null) desc, a.updated_at desc
    limit 1;

    select a.value_numeric into v_cac_target
    from public.eva_financial_assumptions a
    where a.scenario_id=v_scenario_id
      and a.driver_key='cac_target_cents'
      and a.status='approved'
      and (a.period_month=p_period_month or a.period_month is null)
    order by (a.period_month is not null) desc, a.updated_at desc
    limit 1;

    select a.value_numeric into v_max_discount
    from public.eva_financial_assumptions a
    where a.scenario_id=v_scenario_id
      and a.driver_key='max_discount_bps'
      and a.status='approved'
      and (a.period_month=p_period_month or a.period_month is null)
    order by (a.period_month is not null) desc, a.updated_at desc
    limit 1;

    select coalesce(jsonb_agg(distinct jsonb_build_object(
      'driverKey',a.driver_key,
      'sourceRef',a.source_ref,
      'confidence',a.confidence,
      'approvedAt',a.approved_at
    )) filter (where a.source_ref is not null),'[]'::jsonb)
    into v_sources
    from public.eva_financial_assumptions a
    where a.scenario_id=v_scenario_id and a.status='approved';
  end if;

  return jsonb_build_object(
    'snapshotClass','EVA_FINANCIAL_CONTEXT',
    'empresaId',p_empresa_id,
    'productKey',p_product_key,
    'periodMonth',p_period_month,
    'readiness',v_summary->>'readiness',
    'financialModelVersionId',v_summary #>> '{modelVersion,id}',
    'financialModelVersion',v_summary #>> '{modelVersion,version}',
    'financialScenarioId',v_summary #>> '{selectedScenario,id}',
    'financialScenario',v_summary #>> '{selectedScenario,code}',
    'actuals',coalesce(v_summary->'actuals','{}'::jsonb),
    'forecast',coalesce(v_summary->'currentForecast','{}'::jsonb),
    'health',coalesce(v_health,'{}'::jsonb),
    'financialLimits',jsonb_build_object(
      'minimumCashReserveCents',coalesce(v_min_cash,0),
      'minContributionMarginBps',v_min_margin,
      'cacTargetCents',v_cac_target,
      'maxDiscountBps',v_max_discount
    ),
    'sourceVersions',v_sources,
    'authority',jsonb_build_object(
      'actuals','FINANCE_V11',
      'rules','EDEN',
      'planning','EVA_FINANCIAL_INTELLIGENCE',
      'authorization','CONTEXT_CAPABILITY_POLICY',
      'realEffects','COMMAND_BUS_FINANCE_V11_SEPARATE_GO'
    ),
    'mode','READ_ONLY_CONTEXT',
    'externalEffects',false,
    'generatedAt',now()
  );
end;
$$;

revoke all on function public.eva_financial_context_snapshot(uuid,text,text,date) from public, anon;
grant execute on function public.eva_financial_context_snapshot(uuid,text,text,date) to authenticated;

commit;
