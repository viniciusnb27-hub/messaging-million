-- EVA Financial Intelligence V1.1
-- Adds projected management statements and cross-product capital-allocation
-- comparison without creating a second ledger or any real-money effect.

begin;

create table if not exists public.eva_financial_statement_snapshots (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  model_version_id uuid not null references public.eva_financial_model_versions(id) on delete restrict,
  scenario_id uuid not null references public.eva_financial_scenarios(id) on delete restrict,
  status text not null check (status in ('READY','EBITDA_ONLY','ACCOUNTING_ASSUMPTIONS_MISSING','BALANCE_OUT_OF_TOLERANCE')),
  result jsonb not null,
  generated_by uuid references auth.users(id) on delete set null,
  generated_at timestamptz not null default now()
);

create index if not exists eva_financial_statement_snapshots_lookup_idx
  on public.eva_financial_statement_snapshots (model_version_id, scenario_id, generated_at desc);

create table if not exists public.eva_financial_capital_allocation_runs (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  question text not null,
  cases jsonb not null,
  results jsonb not null,
  mode text not null default 'DRY_RUN' check (mode = 'DRY_RUN'),
  created_by uuid references auth.users(id) on delete restrict,
  created_at timestamptz not null default now()
);

create index if not exists eva_financial_capital_allocation_runs_empresa_idx
  on public.eva_financial_capital_allocation_runs (empresa_id, created_at desc);

alter table public.eva_financial_statement_snapshots enable row level security;
alter table public.eva_financial_capital_allocation_runs enable row level security;

revoke insert, update, delete on public.eva_financial_statement_snapshots from authenticated;
revoke insert, update, delete on public.eva_financial_capital_allocation_runs from authenticated;
grant select on public.eva_financial_statement_snapshots to authenticated;
grant select on public.eva_financial_capital_allocation_runs to authenticated;

drop policy if exists eva_financial_statement_snapshots_read on public.eva_financial_statement_snapshots;
create policy eva_financial_statement_snapshots_read on public.eva_financial_statement_snapshots
for select to authenticated using (private.eva_financial_can_read(empresa_id));

drop policy if exists eva_financial_capital_allocation_runs_read on public.eva_financial_capital_allocation_runs;
create policy eva_financial_capital_allocation_runs_read on public.eva_financial_capital_allocation_runs
for select to authenticated using (private.eva_financial_can_read(empresa_id));

create or replace function private.eva_financial_missing_accounting_drivers(p_scenario_id uuid)
returns text[]
language sql
stable
security definer
set search_path = pg_catalog, public, private
as $$
with required(driver_key) as (
  select unnest(array[
    'opening_accounts_receivable_cents',
    'opening_accounts_payable_cents',
    'opening_debt_cents',
    'opening_fixed_assets_net_cents',
    'opening_other_assets_cents',
    'opening_other_liabilities_cents',
    'opening_equity_cents',
    'dso_days',
    'dpo_days',
    'depreciation_cents',
    'interest_expense_cents',
    'income_tax_cents',
    'debt_principal_cents',
    'new_debt_draw_cents',
    'capital_injection_cents',
    'distribution_cents',
    'other_non_operating_cents',
    'other_assets_change_cents',
    'other_liabilities_change_cents'
  ]::text[])
)
select coalesce(array_agg(r.driver_key order by r.driver_key), '{}'::text[])
from required r
where not exists (
  select 1
  from public.eva_financial_assumptions a
  where a.scenario_id = p_scenario_id
    and a.driver_key = r.driver_key
    and a.status = 'approved'
    and a.period_month is null
);
$$;

revoke all on function private.eva_financial_missing_accounting_drivers(uuid) from public, anon, authenticated;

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
  v_ar numeric;
  v_ap numeric;
  v_debt numeric;
  v_fixed_assets numeric;
  v_other_assets numeric;
  v_other_liabilities numeric;
  v_equity numeric;
  v_total_assets numeric;
  v_total_liabilities_equity numeric;
  v_balance_delta numeric;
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
  v_cash_flow jsonb;
  v_snapshot_id uuid;
begin
  select v.* into v_version
  from public.eva_financial_model_versions v
  join public.eva_financial_scenarios s on s.model_version_id=v.id
  where s.id=p_scenario_id;
  if not found then raise exception 'Scenario not found' using errcode='22023'; end if;

  select * into v_model from public.eva_financial_models where id=v_version.model_id;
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
    v_status := 'ACCOUNTING_ASSUMPTIONS_MISSING';
    return jsonb_build_object(
      'status',v_status,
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

  v_cash := private.eva_financial_driver_value(p_scenario_id,'starting_cash_cents',v_version.base_month,'{}'::jsonb);
  v_ar := private.eva_financial_driver_value(p_scenario_id,'opening_accounts_receivable_cents',v_version.base_month,'{}'::jsonb);
  v_ap := private.eva_financial_driver_value(p_scenario_id,'opening_accounts_payable_cents',v_version.base_month,'{}'::jsonb);
  v_debt := private.eva_financial_driver_value(p_scenario_id,'opening_debt_cents',v_version.base_month,'{}'::jsonb);
  v_fixed_assets := private.eva_financial_driver_value(p_scenario_id,'opening_fixed_assets_net_cents',v_version.base_month,'{}'::jsonb);
  v_other_assets := private.eva_financial_driver_value(p_scenario_id,'opening_other_assets_cents',v_version.base_month,'{}'::jsonb);
  v_other_liabilities := private.eva_financial_driver_value(p_scenario_id,'opening_other_liabilities_cents',v_version.base_month,'{}'::jsonb);
  v_equity := private.eva_financial_driver_value(p_scenario_id,'opening_equity_cents',v_version.base_month,'{}'::jsonb);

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

  for v_month in select value from jsonb_array_elements(v_projection->'months') loop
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
      v_cash
    from public.eva_financial_forecast_months f
    where f.scenario_id=p_scenario_id and f.period_month=v_period;

    if not found then
      v_revenue := (v_month->>'revenueCents')::numeric;
      v_contribution := (v_month->>'contributionMarginCents')::numeric;
      v_ebitda := (v_month->>'ebitdaCents')::numeric;
      v_cash := (v_month->>'endingCashCents')::numeric;
      v_direct_cost := 0;
      v_taxes := 0;
      v_delinquency := 0;
      v_gateway := 0;
      v_commission := 0;
      v_acquisition := 0;
      v_fixed_opex := v_contribution - v_ebitda;
    end if;

    v_depreciation := private.eva_financial_driver_value(p_scenario_id,'depreciation_cents',v_period,'{}'::jsonb);
    v_interest := private.eva_financial_driver_value(p_scenario_id,'interest_expense_cents',v_period,'{}'::jsonb);
    v_other_non_operating := private.eva_financial_driver_value(p_scenario_id,'other_non_operating_cents',v_period,'{}'::jsonb);
    v_income_tax := private.eva_financial_driver_value(p_scenario_id,'income_tax_cents',v_period,'{}'::jsonb);
    v_debt_principal := private.eva_financial_driver_value(p_scenario_id,'debt_principal_cents',v_period,'{}'::jsonb);
    v_new_debt := private.eva_financial_driver_value(p_scenario_id,'new_debt_draw_cents',v_period,'{}'::jsonb);
    v_capital_injection := private.eva_financial_driver_value(p_scenario_id,'capital_injection_cents',v_period,'{}'::jsonb);
    v_distribution := private.eva_financial_driver_value(p_scenario_id,'distribution_cents',v_period,'{}'::jsonb);
    v_other_assets_change := private.eva_financial_driver_value(p_scenario_id,'other_assets_change_cents',v_period,'{}'::jsonb);
    v_other_liabilities_change := private.eva_financial_driver_value(p_scenario_id,'other_liabilities_change_cents',v_period,'{}'::jsonb);
    v_capex := private.eva_financial_driver_value(p_scenario_id,'capex_cents',v_period,'{}'::jsonb);
    v_dso := private.eva_financial_driver_value(p_scenario_id,'dso_days',v_period,'{}'::jsonb);
    v_dpo := private.eva_financial_driver_value(p_scenario_id,'dpo_days',v_period,'{}'::jsonb);

    v_ebit := v_ebitda - v_depreciation;
    v_net_income := v_ebit - v_interest - v_other_non_operating - v_income_tax;

    v_ar := greatest(0, v_revenue * v_dso / 30.0);
    v_ap := greatest(0, (coalesce(v_direct_cost,0) + coalesce(v_gateway,0)) * v_dpo / 30.0);
    v_fixed_assets := greatest(0, v_fixed_assets + v_capex - v_depreciation);
    v_debt := greatest(0, v_debt + v_new_debt - v_debt_principal);
    v_other_assets := greatest(0, v_other_assets + v_other_assets_change);
    v_other_liabilities := greatest(0, v_other_liabilities + v_other_liabilities_change);
    v_equity := v_equity + v_net_income + v_capital_injection - v_distribution;

    v_total_assets := v_cash + v_ar + v_fixed_assets + v_other_assets;
    v_total_liabilities_equity := v_ap + v_debt + v_other_liabilities + v_equity;
    v_balance_delta := v_total_assets - v_total_liabilities_equity;

    v_cash_flow := jsonb_build_object(
      'operatingCashFlowCents',(v_month->>'netCashFlowCents')::bigint + round(v_capex)::bigint + round(private.eva_financial_driver_value(p_scenario_id,'debt_service_cents',v_period,'{}'::jsonb))::bigint,
      'capitalExpenditureCents',round(v_capex)::bigint,
      'debtServiceCents',round(private.eva_financial_driver_value(p_scenario_id,'debt_service_cents',v_period,'{}'::jsonb))::bigint,
      'netCashFlowCents',(v_month->>'netCashFlowCents')::bigint,
      'endingCashCents',round(v_cash)::bigint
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
      'cashFlow',v_cash_flow,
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
      )
    ));
  end loop;

  v_status := case when abs(coalesce(v_balance_delta,0)) <= 1 then 'READY' else 'BALANCE_OUT_OF_TOLERANCE' end;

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
    'months',v_rows,
    'externalMoneyEffects',false,
    'authority',jsonb_build_object(
      'actuals','FINANCE_V11',
      'planning','EVA_FINANCIAL_INTELLIGENCE',
      'accountingPolicy','APPROVED_ASSUMPTIONS_ONLY'
    )
  );
end;
$$;

revoke all on function private.eva_financial_projected_statements(uuid,boolean,uuid) from public, anon, authenticated;

create or replace function public.eva_financial_generate_projected_statements(
  p_model_version_id uuid,
  p_scenario_code text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
  v_empresa_id uuid;
  v_scenario_id uuid;
  v_result jsonb;
begin
  select m.empresa_id, s.id into v_empresa_id, v_scenario_id
  from public.eva_financial_model_versions v
  join public.eva_financial_models m on m.id=v.model_id
  join public.eva_financial_scenarios s on s.model_version_id=v.id and s.scenario_code=p_scenario_code
  where v.id=p_model_version_id and v.status in ('draft','approved');

  if not found or v_actor is null or not private.eva_financial_can_read(v_empresa_id) then
    raise exception 'Financial planning read capability required' using errcode='42501';
  end if;

  v_result := private.eva_financial_projected_statements(v_scenario_id,true,v_actor);

  insert into public.eva_finance_audit_events(
    empresa_id, actor_user_id, event_type, entity_type, entity_id, reason, after_data
  ) values (
    v_empresa_id,
    v_actor,
    'financial_statements.projected',
    'financial_scenario',
    v_scenario_id,
    'Projected management statements generated without posting',
    jsonb_build_object('status',v_result->>'status','externalMoneyEffects',false)
  );

  return v_result;
end;
$$;

create or replace function public.eva_financial_compare_capital_allocation(
  p_empresa_id uuid,
  p_question text,
  p_cases jsonb
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
  v_case jsonb;
  v_results jsonb := '[]'::jsonb;
  v_model public.eva_financial_models;
  v_version public.eva_financial_model_versions;
  v_scenario public.eva_financial_scenarios;
  v_product_key text;
  v_scenario_code text;
  v_label text;
  v_investment numeric;
  v_overrides jsonb;
  v_missing text[];
  v_baseline jsonb;
  v_candidate jsonb;
  v_incremental_revenue numeric;
  v_incremental_ebitda numeric;
  v_roi_bps numeric;
  v_payback_month integer;
  v_cumulative_cash numeric;
  v_idx integer;
  v_baseline_month jsonb;
  v_candidate_month jsonb;
  v_ending_cash_after numeric;
  v_state text;
  v_run_id uuid;
begin
  if v_actor is null or not private.eva_financial_can_read(p_empresa_id) then
    raise exception 'Financial planning read capability required' using errcode='42501';
  end if;
  if nullif(trim(coalesce(p_question,'')),'') is null then
    raise exception 'Capital allocation question is required' using errcode='22023';
  end if;
  if jsonb_typeof(coalesce(p_cases,'[]'::jsonb)) <> 'array' then
    raise exception 'Capital allocation cases must be a JSON array' using errcode='22023';
  end if;
  if jsonb_array_length(p_cases) < 1 or jsonb_array_length(p_cases) > 12 then
    raise exception 'Capital allocation supports 1 to 12 cases' using errcode='22023';
  end if;

  for v_case in select value from jsonb_array_elements(p_cases) loop
    v_product_key := nullif(trim(coalesce(v_case->>'productKey','')),'');
    v_scenario_code := coalesce(nullif(trim(coalesce(v_case->>'scenarioCode','')),''),'base');
    v_label := coalesce(nullif(trim(coalesce(v_case->>'label','')),''),coalesce(v_product_key,'Yatta consolidado'));
    v_investment := coalesce((v_case->>'investmentCents')::numeric,0);
    v_overrides := coalesce(v_case->'overrides','{}'::jsonb);

    if v_investment < 0 then
      raise exception 'Investment cannot be negative' using errcode='22023';
    end if;
    if jsonb_typeof(v_overrides) <> 'object' then
      raise exception 'Capital allocation overrides must be JSON objects' using errcode='22023';
    end if;

    select * into v_model
    from public.eva_financial_models m
    where m.empresa_id=p_empresa_id
      and coalesce(m.product_key,'')=coalesce(v_product_key,'')
      and m.status='active'
    limit 1;

    if not found then
      v_results := v_results || jsonb_build_array(jsonb_build_object(
        'label',v_label,'productKey',v_product_key,'status','MODEL_NOT_CONFIGURED','externalMoneyEffects',false
      ));
      continue;
    end if;

    select * into v_version
    from public.eva_financial_model_versions v
    where v.model_id=v_model.id and v.status in ('approved','draft')
    order by case v.status when 'approved' then 0 else 1 end, v.version desc
    limit 1;

    if not found then
      v_results := v_results || jsonb_build_array(jsonb_build_object(
        'label',v_label,'productKey',v_product_key,'status','MODEL_VERSION_NOT_CONFIGURED','externalMoneyEffects',false
      ));
      continue;
    end if;

    select * into v_scenario
    from public.eva_financial_scenarios s
    where s.model_version_id=v_version.id and s.scenario_code=v_scenario_code and s.status<>'retired'
    limit 1;

    if not found then
      v_results := v_results || jsonb_build_array(jsonb_build_object(
        'label',v_label,'productKey',v_product_key,'status','SCENARIO_NOT_CONFIGURED','externalMoneyEffects',false
      ));
      continue;
    end if;

    select coalesce(array_agg(driver_key order by driver_key), '{}'::text[])
      into v_missing
    from unnest(private.eva_financial_missing_core_drivers(v_scenario.id)) as missing(driver_key)
    where not (v_overrides ? driver_key);

    if coalesce(array_length(v_missing,1),0) > 0 then
      v_results := v_results || jsonb_build_array(jsonb_build_object(
        'label',v_label,
        'productKey',v_product_key,
        'status','MISSING_ASSUMPTIONS',
        'missingDrivers',to_jsonb(v_missing),
        'externalMoneyEffects',false
      ));
      continue;
    end if;

    v_baseline := private.eva_financial_project(v_scenario.id,'{}'::jsonb,false);
    v_candidate := private.eva_financial_project(v_scenario.id,v_overrides,false);

    if v_baseline->>'status' <> 'OK' or v_candidate->>'status' <> 'OK' then
      v_results := v_results || jsonb_build_array(jsonb_build_object(
        'label',v_label,'productKey',v_product_key,'status','MODEL_NOT_READY','externalMoneyEffects',false
      ));
      continue;
    end if;

    v_incremental_revenue := (v_candidate->>'totalRevenueCents')::numeric - (v_baseline->>'totalRevenueCents')::numeric;
    v_incremental_ebitda := (v_candidate->>'totalEbitdaCents')::numeric - (v_baseline->>'totalEbitdaCents')::numeric;
    v_roi_bps := case when v_investment > 0 then v_incremental_ebitda / v_investment * 10000.0 else null end;
    v_ending_cash_after := (v_candidate->>'endingCashCents')::numeric - v_investment;
    v_payback_month := null;
    v_cumulative_cash := -v_investment;

    if v_investment > 0 then
      for v_idx in 0..(jsonb_array_length(v_candidate->'months')-1) loop
        v_candidate_month := (v_candidate->'months')->v_idx;
        v_baseline_month := (v_baseline->'months')->v_idx;
        v_cumulative_cash := v_cumulative_cash
          + (v_candidate_month->>'netCashFlowCents')::numeric
          - (v_baseline_month->>'netCashFlowCents')::numeric;
        if v_payback_month is null and v_cumulative_cash >= 0 then
          v_payback_month := v_idx + 1;
        end if;
      end loop;
    else
      v_payback_month := 0;
    end if;

    v_state := case
      when v_ending_cash_after < 0 then 'BLOCK_RECOMMENDED'
      when v_incremental_ebitda <= 0 then 'RISK'
      when v_investment > 0 and v_payback_month is null then 'WATCH'
      else 'SAFE'
    end;

    v_results := v_results || jsonb_build_array(jsonb_build_object(
      'label',v_label,
      'productKey',v_product_key,
      'modelVersionId',v_version.id,
      'scenarioId',v_scenario.id,
      'scenarioCode',v_scenario.scenario_code,
      'status','OK',
      'decisionState',v_state,
      'investmentCents',round(v_investment)::bigint,
      'incrementalRevenueCents',round(v_incremental_revenue)::bigint,
      'incrementalEbitdaCents',round(v_incremental_ebitda)::bigint,
      'incrementalEbitdaRoiBps',case when v_roi_bps is null then null else round(v_roi_bps,2) end,
      'paybackMonth',v_payback_month,
      'endingCashAfterInvestmentCents',round(v_ending_cash_after)::bigint,
      'baselineEndingCashCents',(v_baseline->>'endingCashCents')::bigint,
      'candidateEndingCashCents',(v_candidate->>'endingCashCents')::bigint,
      'externalMoneyEffects',false
    ));
  end loop;

  insert into public.eva_financial_capital_allocation_runs(
    empresa_id, question, cases, results, created_by
  ) values (
    p_empresa_id, trim(p_question), p_cases, v_results, v_actor
  ) returning id into v_run_id;

  insert into public.eva_finance_audit_events(
    empresa_id, actor_user_id, event_type, entity_type, entity_id, reason, after_data
  ) values (
    p_empresa_id,
    v_actor,
    'financial_capital_allocation.compared',
    'financial_capital_allocation_run',
    v_run_id,
    trim(p_question),
    jsonb_build_object('cases',jsonb_array_length(p_cases),'mode','DRY_RUN','externalMoneyEffects',false)
  );

  return jsonb_build_object(
    'runId',v_run_id,
    'question',trim(p_question),
    'mode','DRY_RUN',
    'results',v_results,
    'rankingMetric','INCREMENTAL_EBITDA_ROI_WITH_CASH_AND_PAYBACK_GUARDS',
    'externalMoneyEffects',false,
    'humanApprovalRequiredForCapitalAllocation',true
  );
end;
$$;

revoke all on function public.eva_financial_generate_projected_statements(uuid,text) from public, anon;
revoke all on function public.eva_financial_compare_capital_allocation(uuid,text,jsonb) from public, anon;
grant execute on function public.eva_financial_generate_projected_statements(uuid,text) to authenticated;
grant execute on function public.eva_financial_compare_capital_allocation(uuid,text,jsonb) to authenticated;

commit;
