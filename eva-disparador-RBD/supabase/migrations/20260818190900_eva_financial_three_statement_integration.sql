-- EVA Financial Intelligence three-statement integration.
-- Cash for projected statements is derived from P&L + working capital +
-- investing + financing, rather than copied from the lighter operating cash
-- forecast. This preserves the accounting identity and exposes reconciliation
-- against the operating forecast without using a silent balance-sheet plug.

begin;

create or replace function private.eva_financial_projected_statements(
  p_scenario_id uuid,
  p_persist boolean default false,
  p_actor uuid default null
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_version public.eva_financial_model_versions;
  v_model public.eva_financial_models;
  v_projection jsonb;
  v_missing_accounting text[];
  v_status text;
  v_rows jsonb := '[]'::jsonb;
  v_month jsonb;
  v_period date;
  v_revenue numeric;
  v_direct_cost numeric;
  v_taxes numeric;
  v_delinquency numeric;
  v_gateway numeric;
  v_commission numeric;
  v_acquisition numeric;
  v_contribution numeric;
  v_fixed_opex numeric;
  v_ebitda numeric;
  v_depreciation numeric;
  v_ebit numeric;
  v_interest numeric;
  v_other_non_operating numeric;
  v_income_tax numeric;
  v_net_income numeric;
  v_cash numeric;
  v_prev_cash numeric;
  v_operating_forecast_cash numeric;
  v_cash_reconciliation_delta numeric := 0;
  v_max_cash_reconciliation_delta numeric := 0;
  v_ar numeric;
  v_prev_ar numeric;
  v_ap numeric;
  v_prev_ap numeric;
  v_debt numeric;
  v_fixed_assets numeric;
  v_other_assets numeric;
  v_prev_other_assets numeric;
  v_other_liabilities numeric;
  v_prev_other_liabilities numeric;
  v_equity numeric;
  v_total_assets numeric;
  v_total_liabilities_equity numeric;
  v_balance_delta numeric := 0;
  v_max_balance_delta numeric := 0;
  v_opening_assets numeric;
  v_opening_liabilities_equity numeric;
  v_opening_tie_delta numeric;
  v_dso numeric;
  v_dpo numeric;
  v_debt_principal numeric;
  v_new_debt numeric;
  v_capital_injection numeric;
  v_distribution numeric;
  v_other_assets_change numeric;
  v_other_liabilities_change numeric;
  v_capex numeric;
  v_change_ar numeric;
  v_change_ap numeric;
  v_change_other_assets numeric;
  v_change_other_liabilities numeric;
  v_operating_cash_flow numeric;
  v_investing_cash_flow numeric;
  v_financing_cash_flow numeric;
  v_net_cash_flow numeric;
  v_snapshot_id uuid;
begin
  select v.* into v_version
  from public.eva_financial_model_versions v
  join public.eva_financial_scenarios s on s.model_version_id=v.id
  where s.id=p_scenario_id;
  if not found then
    raise exception 'Scenario not found' using errcode='22023';
  end if;

  select * into v_model
  from public.eva_financial_models
  where id=v_version.model_id;

  v_projection := private.eva_financial_project(p_scenario_id, '{}'::jsonb, false);
  if coalesce(v_projection->>'status','') <> 'OK' then
    return jsonb_build_object(
      'status','MODEL_NOT_READY',
      'projection',v_projection,
      'externalMoneyEffects',false
    );
  end if;

  v_missing_accounting := private.eva_financial_missing_accounting_drivers(p_scenario_id);
  if coalesce(array_length(v_missing_accounting,1),0) > 0 then
    return jsonb_build_object(
      'status','ACCOUNTING_ASSUMPTIONS_MISSING',
      'modelId',v_model.id,
      'modelVersionId',v_version.id,
      'scenarioId',p_scenario_id,
      'missingAccountingDrivers',to_jsonb(v_missing_accounting),
      'managementView',jsonb_build_object(
        'status','EBITDA_ONLY',
        'totalRevenueCents',v_projection->'totalRevenueCents',
        'totalEbitdaCents',v_projection->'totalEbitdaCents',
        'endingCashCents',v_projection->'endingCashCents'
      ),
      'accountingView','null'::jsonb,
      'externalMoneyEffects',false,
      'authority',jsonb_build_object(
        'actuals','FINANCE_V11',
        'planning','EVA_FINANCIAL_INTELLIGENCE',
        'accountingPolicy','APPROVED_ASSUMPTIONS_REQUIRED'
      )
    );
  end if;

  v_cash := private.eva_financial_driver_value(
    p_scenario_id,'starting_cash_cents',v_version.base_month,'{}'::jsonb
  );
  v_ar := private.eva_financial_driver_value(
    p_scenario_id,'opening_accounts_receivable_cents',v_version.base_month,'{}'::jsonb
  );
  v_ap := private.eva_financial_driver_value(
    p_scenario_id,'opening_accounts_payable_cents',v_version.base_month,'{}'::jsonb
  );
  v_debt := private.eva_financial_driver_value(
    p_scenario_id,'opening_debt_cents',v_version.base_month,'{}'::jsonb
  );
  v_fixed_assets := private.eva_financial_driver_value(
    p_scenario_id,'opening_fixed_assets_net_cents',v_version.base_month,'{}'::jsonb
  );
  v_other_assets := private.eva_financial_driver_value(
    p_scenario_id,'opening_other_assets_cents',v_version.base_month,'{}'::jsonb
  );
  v_other_liabilities := private.eva_financial_driver_value(
    p_scenario_id,'opening_other_liabilities_cents',v_version.base_month,'{}'::jsonb
  );
  v_equity := private.eva_financial_driver_value(
    p_scenario_id,'opening_equity_cents',v_version.base_month,'{}'::jsonb
  );

  v_opening_assets := v_cash + v_ar + v_fixed_assets + v_other_assets;
  v_opening_liabilities_equity := v_ap + v_debt + v_other_liabilities + v_equity;
  v_opening_tie_delta := v_opening_assets - v_opening_liabilities_equity;

  if abs(v_opening_tie_delta) > 1 then
    return jsonb_build_object(
      'status','OPENING_BALANCE_NOT_TIED',
      'modelId',v_model.id,
      'modelVersionId',v_version.id,
      'scenarioId',p_scenario_id,
      'openingBalanceDeltaCents',round(v_opening_tie_delta)::bigint,
      'externalMoneyEffects',false
    );
  end if;

  for v_month in
    select value from jsonb_array_elements(v_projection->'months')
  loop
    v_period := (v_month->>'periodMonth')::date;

    select
      f.revenue_cents,
      f.direct_cost_cents,
      f.taxes_cents,
      f.delinquency_cents,
      f.gateway_cents,
      f.commission_cents,
      f.acquisition_cents,
      f.contribution_margin_cents,
      f.fixed_opex_cents,
      f.ebitda_cents,
      f.ending_cash_cents
    into
      v_revenue,
      v_direct_cost,
      v_taxes,
      v_delinquency,
      v_gateway,
      v_commission,
      v_acquisition,
      v_contribution,
      v_fixed_opex,
      v_ebitda,
      v_operating_forecast_cash
    from public.eva_financial_forecast_months f
    where f.scenario_id=p_scenario_id and f.period_month=v_period;

    if not found then
      raise exception 'Persisted deterministic forecast missing for %', v_period
        using errcode='22023';
    end if;

    v_depreciation := private.eva_financial_driver_value(
      p_scenario_id,'depreciation_cents',v_period,'{}'::jsonb
    );
    v_interest := private.eva_financial_driver_value(
      p_scenario_id,'interest_expense_cents',v_period,'{}'::jsonb
    );
    v_other_non_operating := private.eva_financial_driver_value(
      p_scenario_id,'other_non_operating_cents',v_period,'{}'::jsonb
    );
    v_income_tax := private.eva_financial_driver_value(
      p_scenario_id,'income_tax_cents',v_period,'{}'::jsonb
    );
    v_debt_principal := private.eva_financial_driver_value(
      p_scenario_id,'debt_principal_cents',v_period,'{}'::jsonb
    );
    v_new_debt := private.eva_financial_driver_value(
      p_scenario_id,'new_debt_draw_cents',v_period,'{}'::jsonb
    );
    v_capital_injection := private.eva_financial_driver_value(
      p_scenario_id,'capital_injection_cents',v_period,'{}'::jsonb
    );
    v_distribution := private.eva_financial_driver_value(
      p_scenario_id,'distribution_cents',v_period,'{}'::jsonb
    );
    v_other_assets_change := private.eva_financial_driver_value(
      p_scenario_id,'other_assets_change_cents',v_period,'{}'::jsonb
    );
    v_other_liabilities_change := private.eva_financial_driver_value(
      p_scenario_id,'other_liabilities_change_cents',v_period,'{}'::jsonb
    );
    v_capex := private.eva_financial_driver_value(
      p_scenario_id,'capex_cents',v_period,'{}'::jsonb
    );
    v_dso := private.eva_financial_driver_value(
      p_scenario_id,'dso_days',v_period,'{}'::jsonb
    );
    v_dpo := private.eva_financial_driver_value(
      p_scenario_id,'dpo_days',v_period,'{}'::jsonb
    );

    v_ebit := v_ebitda - v_depreciation;
    v_net_income := v_ebit - v_interest - v_other_non_operating - v_income_tax;

    v_prev_cash := v_cash;
    v_prev_ar := v_ar;
    v_prev_ap := v_ap;
    v_prev_other_assets := v_other_assets;
    v_prev_other_liabilities := v_other_liabilities;

    v_ar := greatest(0, v_revenue * v_dso / 30.0);
    v_ap := greatest(
      0,
      (coalesce(v_direct_cost,0) + coalesce(v_gateway,0)) * v_dpo / 30.0
    );
    v_other_assets := greatest(0, v_other_assets + v_other_assets_change);
    v_other_liabilities := greatest(0, v_other_liabilities + v_other_liabilities_change);

    v_change_ar := v_ar - v_prev_ar;
    v_change_ap := v_ap - v_prev_ap;
    v_change_other_assets := v_other_assets - v_prev_other_assets;
    v_change_other_liabilities := v_other_liabilities - v_prev_other_liabilities;

    v_operating_cash_flow :=
      v_net_income
      + v_depreciation
      - v_change_ar
      + v_change_ap
      - v_change_other_assets
      + v_change_other_liabilities;
    v_investing_cash_flow := -v_capex;
    v_financing_cash_flow :=
      v_new_debt
      + v_capital_injection
      - v_debt_principal
      - v_distribution;
    v_net_cash_flow :=
      v_operating_cash_flow + v_investing_cash_flow + v_financing_cash_flow;
    v_cash := v_prev_cash + v_net_cash_flow;

    v_fixed_assets := greatest(0, v_fixed_assets + v_capex - v_depreciation);
    v_debt := greatest(0, v_debt + v_new_debt - v_debt_principal);
    v_equity := v_equity + v_net_income + v_capital_injection - v_distribution;

    v_total_assets := v_cash + v_ar + v_fixed_assets + v_other_assets;
    v_total_liabilities_equity := v_ap + v_debt + v_other_liabilities + v_equity;
    v_balance_delta := v_total_assets - v_total_liabilities_equity;
    v_max_balance_delta := greatest(v_max_balance_delta, abs(v_balance_delta));

    v_cash_reconciliation_delta := v_cash - v_operating_forecast_cash;
    v_max_cash_reconciliation_delta := greatest(
      v_max_cash_reconciliation_delta,
      abs(v_cash_reconciliation_delta)
    );

    v_rows := v_rows || jsonb_build_array(jsonb_build_object(
      'periodMonth',v_period,
      'profitAndLoss',jsonb_build_object(
        'revenueCents',round(v_revenue)::bigint,
        'directCostCents',round(coalesce(v_direct_cost,0))::bigint,
        'taxesOnRevenueCents',round(coalesce(v_taxes,0))::bigint,
        'delinquencyCents',round(coalesce(v_delinquency,0))::bigint,
        'gatewayCents',round(coalesce(v_gateway,0))::bigint,
        'commissionCents',round(coalesce(v_commission,0))::bigint,
        'acquisitionCents',round(coalesce(v_acquisition,0))::bigint,
        'contributionMarginCents',round(v_contribution)::bigint,
        'fixedOpexCents',round(v_fixed_opex)::bigint,
        'ebitdaCents',round(v_ebitda)::bigint,
        'depreciationCents',round(v_depreciation)::bigint,
        'ebitCents',round(v_ebit)::bigint,
        'interestExpenseCents',round(v_interest)::bigint,
        'otherNonOperatingCents',round(v_other_non_operating)::bigint,
        'incomeTaxCents',round(v_income_tax)::bigint,
        'netIncomeCents',round(v_net_income)::bigint
      ),
      'cashFlow',jsonb_build_object(
        'operatingCashFlowCents',round(v_operating_cash_flow)::bigint,
        'investingCashFlowCents',round(v_investing_cash_flow)::bigint,
        'financingCashFlowCents',round(v_financing_cash_flow)::bigint,
        'netCashFlowCents',round(v_net_cash_flow)::bigint,
        'beginningCashCents',round(v_prev_cash)::bigint,
        'endingCashCents',round(v_cash)::bigint,
        'operatingForecastEndingCashCents',round(v_operating_forecast_cash)::bigint,
        'operatingForecastReconciliationDeltaCents',round(v_cash_reconciliation_delta)::bigint
      ),
      'balanceSheet',jsonb_build_object(
        'cashCents',round(v_cash)::bigint,
        'accountsReceivableCents',round(v_ar)::bigint,
        'fixedAssetsNetCents',round(v_fixed_assets)::bigint,
        'otherAssetsCents',round(v_other_assets)::bigint,
        'totalAssetsCents',round(v_total_assets)::bigint,
        'accountsPayableCents',round(v_ap)::bigint,
        'debtCents',round(v_debt)::bigint,
        'otherLiabilitiesCents',round(v_other_liabilities)::bigint,
        'equityCents',round(v_equity)::bigint,
        'totalLiabilitiesEquityCents',round(v_total_liabilities_equity)::bigint,
        'balanceCheckCents',round(v_balance_delta)::bigint
      ),
      'workingCapital',jsonb_build_object(
        'changeAccountsReceivableCents',round(v_change_ar)::bigint,
        'changeAccountsPayableCents',round(v_change_ap)::bigint,
        'changeOtherAssetsCents',round(v_change_other_assets)::bigint,
        'changeOtherLiabilitiesCents',round(v_change_other_liabilities)::bigint
      )
    ));
  end loop;

  v_status := case
    when v_max_balance_delta <= 1 then 'READY'
    else 'BALANCE_OUT_OF_TOLERANCE'
  end;

  if p_persist then
    insert into public.eva_financial_statement_snapshots(
      empresa_id, model_version_id, scenario_id, status, result, generated_by
    ) values (
      v_model.empresa_id,
      v_version.id,
      p_scenario_id,
      v_status,
      jsonb_build_object(
        'status',v_status,
        'modelId',v_model.id,
        'modelVersionId',v_version.id,
        'scenarioId',p_scenario_id,
        'openingBalanceDeltaCents',round(v_opening_tie_delta)::bigint,
        'maxBalanceDeltaCents',round(v_max_balance_delta)::bigint,
        'maxOperatingForecastCashReconciliationDeltaCents',
          round(v_max_cash_reconciliation_delta)::bigint,
        'months',v_rows,
        'externalMoneyEffects',false
      ),
      p_actor
    ) returning id into v_snapshot_id;
  end if;

  return jsonb_build_object(
    'status',v_status,
    'snapshotId',v_snapshot_id,
    'modelId',v_model.id,
    'modelVersionId',v_version.id,
    'scenarioId',p_scenario_id,
    'openingBalanceDeltaCents',round(v_opening_tie_delta)::bigint,
    'endingBalanceDeltaCents',round(coalesce(v_balance_delta,0))::bigint,
    'maxBalanceDeltaCents',round(v_max_balance_delta)::bigint,
    'maxOperatingForecastCashReconciliationDeltaCents',
      round(v_max_cash_reconciliation_delta)::bigint,
    'operatingForecastCashReconciliationRequired',v_max_cash_reconciliation_delta > 1,
    'months',v_rows,
    'externalMoneyEffects',false,
    'authority',jsonb_build_object(
      'actuals','FINANCE_V11',
      'planning','EVA_FINANCIAL_INTELLIGENCE',
      'accountingPolicy','APPROVED_ASSUMPTIONS_ONLY',
      'cashMethod','NET_INCOME_PLUS_NONCASH_PLUS_WORKING_CAPITAL_PLUS_INVESTING_PLUS_FINANCING'
    )
  );
end;
$$;

revoke all on function private.eva_financial_projected_statements(uuid,boolean,uuid)
  from public, anon, authenticated;

commit;
