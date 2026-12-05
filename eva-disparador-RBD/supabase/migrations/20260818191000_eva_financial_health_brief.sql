-- EVA Financial Intelligence executive/CFO health brief.
-- Thresholds are model assumptions owned by the business; the engine does not
-- hardcode universal finance advice. Missing guardrails remain N/D.

begin;

create or replace function public.eva_financial_health_brief(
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
  v_actor uuid := auth.uid();
  v_summary jsonb;
  v_scenario_id uuid;
  v_current jsonb;
  v_actual jsonb;
  v_revenue numeric := 0;
  v_actual_revenue numeric := 0;
  v_contribution numeric := 0;
  v_ebitda numeric := 0;
  v_cash numeric := 0;
  v_cac numeric := 0;
  v_ltv numeric := 0;
  v_payback numeric := null;
  v_margin_bps numeric := null;
  v_ltv_cac_ratio_bps numeric := null;
  v_revenue_variance_bps numeric := null;
  v_min_cash numeric := null;
  v_min_margin_bps numeric := null;
  v_cac_target numeric := null;
  v_max_payback numeric := null;
  v_min_ltv_cac_ratio_bps numeric := null;
  v_forecast_variance_alert_bps numeric := null;
  v_signals jsonb := '[]'::jsonb;
  v_state text := 'SAFE';
  v_runway_months integer := null;
  v_month jsonb;
  v_index integer := 0;
  v_source_refs jsonb := '[]'::jsonb;
begin
  if v_actor is null or not private.eva_financial_can_read(p_empresa_id) then
    raise exception 'Financial planning read capability required' using errcode='42501';
  end if;

  v_summary := public.eva_financial_intelligence_summary(
    p_empresa_id,
    p_product_key,
    p_scenario_code,
    p_period_month
  );

  if coalesce(v_summary->>'readiness','') <> 'READY' then
    return jsonb_build_object(
      'status','MODEL_NOT_READY',
      'readiness',v_summary->>'readiness',
      'missingDrivers',coalesce(v_summary->'missingDrivers','[]'::jsonb),
      'state','HUMAN_APPROVAL_REQUIRED',
      'signals','[]'::jsonb,
      'externalMoneyEffects',false
    );
  end if;

  v_scenario_id := nullif(v_summary #>> '{selectedScenario,id}','')::uuid;
  v_current := coalesce(v_summary->'currentForecast','{}'::jsonb);
  v_actual := coalesce(v_summary->'actuals','{}'::jsonb);

  v_revenue := coalesce((v_current->>'revenueCents')::numeric,0);
  v_actual_revenue := coalesce((v_actual->>'revenueCents')::numeric,0);
  v_contribution := coalesce((v_current->>'contributionMarginCents')::numeric,0);
  v_ebitda := coalesce((v_current->>'ebitdaCents')::numeric,0);
  v_cash := coalesce((v_current->>'endingCashCents')::numeric,0);
  v_cac := coalesce((v_current->>'cacCents')::numeric,0);
  v_ltv := coalesce((v_current->>'ltvCents')::numeric,0);
  v_payback := nullif(v_current->>'paybackMonths','')::numeric;

  if v_revenue > 0 then
    v_margin_bps := v_contribution / v_revenue * 10000.0;
    v_revenue_variance_bps := (v_actual_revenue - v_revenue) / v_revenue * 10000.0;
  end if;
  if v_cac > 0 then
    v_ltv_cac_ratio_bps := v_ltv / v_cac * 10000.0;
  end if;

  select max(a.value_numeric) filter (where a.driver_key='minimum_cash_reserve_cents'),
         max(a.value_numeric) filter (where a.driver_key='min_contribution_margin_bps'),
         max(a.value_numeric) filter (where a.driver_key='cac_target_cents'),
         max(a.value_numeric) filter (where a.driver_key='max_payback_months'),
         max(a.value_numeric) filter (where a.driver_key='min_ltv_cac_ratio_bps'),
         max(a.value_numeric) filter (where a.driver_key='forecast_variance_alert_bps')
    into v_min_cash,
         v_min_margin_bps,
         v_cac_target,
         v_max_payback,
         v_min_ltv_cac_ratio_bps,
         v_forecast_variance_alert_bps
  from public.eva_financial_assumptions a
  where a.scenario_id=v_scenario_id
    and a.status='approved'
    and a.period_month is null;

  if v_cash < 0 then
    v_state := 'BLOCK_RECOMMENDED';
    v_signals := v_signals || jsonb_build_array(jsonb_build_object(
      'code','CASH_NEGATIVE','severity','BLOCK','actual',round(v_cash)::bigint,
      'threshold',0,'message','Caixa projetado abaixo de zero.'
    ));
  elsif v_min_cash is not null and v_cash < v_min_cash then
    v_state := 'WATCH';
    v_signals := v_signals || jsonb_build_array(jsonb_build_object(
      'code','CASH_BELOW_APPROVED_RESERVE','severity','WATCH',
      'actual',round(v_cash)::bigint,'threshold',round(v_min_cash)::bigint,
      'message','Caixa projetado abaixo da reserva mínima aprovada.'
    ));
  end if;

  if v_ebitda < 0 then
    if v_state not in ('BLOCK_RECOMMENDED') then v_state := 'RISK'; end if;
    v_signals := v_signals || jsonb_build_array(jsonb_build_object(
      'code','EBITDA_NEGATIVE','severity','RISK','actual',round(v_ebitda)::bigint,
      'message','EBITDA gerencial projetado negativo.'
    ));
  end if;

  if v_min_margin_bps is not null and v_margin_bps is not null and v_margin_bps < v_min_margin_bps then
    if v_state='SAFE' then v_state := 'RISK'; end if;
    v_signals := v_signals || jsonb_build_array(jsonb_build_object(
      'code','CONTRIBUTION_MARGIN_BELOW_APPROVED_FLOOR','severity','RISK',
      'actualBps',round(v_margin_bps,2),'thresholdBps',round(v_min_margin_bps,2),
      'message','Margem de contribuição abaixo do piso aprovado.'
    ));
  end if;

  if v_cac_target is not null and v_cac > v_cac_target then
    if v_state='SAFE' then v_state := 'WATCH'; end if;
    v_signals := v_signals || jsonb_build_array(jsonb_build_object(
      'code','CAC_ABOVE_APPROVED_TARGET','severity','WATCH',
      'actual',round(v_cac)::bigint,'threshold',round(v_cac_target)::bigint,
      'message','CAC projetado acima do alvo aprovado.'
    ));
  end if;

  if v_max_payback is not null and v_payback is not null and v_payback > v_max_payback then
    if v_state='SAFE' then v_state := 'WATCH'; end if;
    v_signals := v_signals || jsonb_build_array(jsonb_build_object(
      'code','PAYBACK_ABOVE_APPROVED_LIMIT','severity','WATCH',
      'actualMonths',round(v_payback,2),'thresholdMonths',round(v_max_payback,2),
      'message','Payback projetado acima do limite aprovado.'
    ));
  end if;

  if v_min_ltv_cac_ratio_bps is not null
     and v_ltv_cac_ratio_bps is not null
     and v_ltv_cac_ratio_bps < v_min_ltv_cac_ratio_bps then
    if v_state='SAFE' then v_state := 'RISK'; end if;
    v_signals := v_signals || jsonb_build_array(jsonb_build_object(
      'code','LTV_CAC_BELOW_APPROVED_FLOOR','severity','RISK',
      'actualRatioBps',round(v_ltv_cac_ratio_bps,2),
      'thresholdRatioBps',round(v_min_ltv_cac_ratio_bps,2),
      'message','Relação LTV/CAC abaixo do piso aprovado.'
    ));
  end if;

  if v_forecast_variance_alert_bps is not null
     and v_revenue_variance_bps is not null
     and abs(v_revenue_variance_bps) > v_forecast_variance_alert_bps then
    if v_state='SAFE' then v_state := 'WATCH'; end if;
    v_signals := v_signals || jsonb_build_array(jsonb_build_object(
      'code','REVENUE_ACTUAL_VS_FORECAST_VARIANCE','severity','WATCH',
      'actualBps',round(v_revenue_variance_bps,2),
      'thresholdBps',round(v_forecast_variance_alert_bps,2),
      'message','Receita realizada diverge do forecast além do limite aprovado.'
    ));
  end if;

  if v_min_cash is not null then
    v_runway_months := 0;
    for v_month in select value from jsonb_array_elements(coalesce(v_summary->'forecastMonths','[]'::jsonb)) loop
      v_index := v_index + 1;
      if coalesce((v_month->>'endingCashCents')::numeric,0) < v_min_cash then
        v_runway_months := v_index - 1;
        exit;
      end if;
      v_runway_months := v_index;
    end loop;
  end if;

  select coalesce(jsonb_agg(distinct jsonb_build_object(
    'driverKey',a.driver_key,
    'sourceRef',a.source_ref,
    'confidence',a.confidence,
    'approvedAt',a.approved_at
  )) filter (where a.source_ref is not null),'[]'::jsonb)
    into v_source_refs
  from public.eva_financial_assumptions a
  where a.scenario_id=v_scenario_id
    and a.status='approved'
    and a.driver_key = any(array[
      'minimum_cash_reserve_cents',
      'min_contribution_margin_bps',
      'cac_target_cents',
      'max_payback_months',
      'min_ltv_cac_ratio_bps',
      'forecast_variance_alert_bps'
    ]::text[]);

  return jsonb_build_object(
    'status','READY',
    'state',v_state,
    'empresaId',p_empresa_id,
    'productKey',p_product_key,
    'scenarioCode',p_scenario_code,
    'periodMonth',p_period_month,
    'signals',v_signals,
    'metrics',jsonb_build_object(
      'revenueForecastCents',round(v_revenue)::bigint,
      'revenueActualCents',round(v_actual_revenue)::bigint,
      'revenueVarianceBps',case when v_revenue_variance_bps is null then null else round(v_revenue_variance_bps,2) end,
      'contributionMarginBps',case when v_margin_bps is null then null else round(v_margin_bps,2) end,
      'ebitdaCents',round(v_ebitda)::bigint,
      'endingCashCents',round(v_cash)::bigint,
      'cacCents',round(v_cac)::bigint,
      'ltvCents',round(v_ltv)::bigint,
      'ltvCacRatioBps',case when v_ltv_cac_ratio_bps is null then null else round(v_ltv_cac_ratio_bps,2) end,
      'paybackMonths',v_payback,
      'runwayMonthsToApprovedReserve',v_runway_months
    ),
    'guardrails',jsonb_build_object(
      'minimumCashReserveCents',v_min_cash,
      'minContributionMarginBps',v_min_margin_bps,
      'cacTargetCents',v_cac_target,
      'maxPaybackMonths',v_max_payback,
      'minLtvCacRatioBps',v_min_ltv_cac_ratio_bps,
      'forecastVarianceAlertBps',v_forecast_variance_alert_bps
    ),
    'sourceVersions',v_source_refs,
    'recommendationClass','ASSISTIVE_ONLY',
    'humanApprovalRequiredForSensitiveAction',true,
    'externalMoneyEffects',false
  );
end;
$$;

revoke all on function public.eva_financial_health_brief(uuid,text,text,date) from public, anon;
grant execute on function public.eva_financial_health_brief(uuid,text,text,date) to authenticated;

commit;
