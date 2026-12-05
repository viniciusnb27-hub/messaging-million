begin;
create extension if not exists pgtap with schema extensions;
select plan(14);

select has_table('public','eva_financial_statement_snapshots','projected statement snapshots exist');
select has_table('public','eva_financial_capital_allocation_runs','capital allocation dry-run ledger exists');
select has_function('private','eva_financial_projected_statements',array['uuid','boolean','uuid'],'private projected statements engine exists');
select has_function('public','eva_financial_generate_projected_statements',array['uuid','text'],'projected statements command exists');
select has_function('public','eva_financial_compare_capital_allocation',array['uuid','text','jsonb'],'capital allocation comparison command exists');
select ok(not has_table_privilege('authenticated','public.eva_financial_statement_snapshots','INSERT'),'browser cannot insert statement snapshots directly');
select ok(not has_table_privilege('authenticated','public.eva_financial_capital_allocation_runs','UPDATE'),'browser cannot update capital allocation runs directly');

set local session_replication_role = replica;

insert into public.eva_financial_models(
  id, empresa_id, scope_type, name, status
) values (
  '00000000-0000-0000-0000-000000000911',
  '00000000-0000-0000-0000-000000000910',
  'consolidated','Advanced Statement Fixture','active'
);

insert into public.eva_financial_model_versions(
  id, model_id, version, status, base_month, horizon_months
) values (
  '00000000-0000-0000-0000-000000000912',
  '00000000-0000-0000-0000-000000000911',
  1,'approved','2026-01-01',1
);

insert into public.eva_financial_scenarios(
  id, model_version_id, scenario_code, label, status
) values (
  '00000000-0000-0000-0000-000000000913',
  '00000000-0000-0000-0000-000000000912',
  'base','Base','approved'
);

insert into public.eva_financial_assumptions(
  scenario_id, driver_key, value_numeric, unit, source_ref, confidence, status
) values
('00000000-0000-0000-0000-000000000913','starting_paying_units',100,'count','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','new_paying_units_per_month',10,'count','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','churn_bps',0,'bps','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','arpu_cents',10000,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','starting_cash_cents',1000000,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','tax_bps',0,'bps','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','delinquency_bps',0,'bps','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','gateway_bps',0,'bps','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','direct_cost_bps',0,'bps','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','commission_bps',0,'bps','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','cac_cents',0,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','marketing_budget_cents',0,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','fixed_opex_cents',500000,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','shared_services_allocation_cents',0,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','capex_cents',0,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','debt_service_cents',0,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','working_capital_change_cents',0,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','opening_accounts_receivable_cents',0,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','opening_accounts_payable_cents',0,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','opening_debt_cents',0,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','opening_fixed_assets_net_cents',0,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','opening_other_assets_cents',0,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','opening_other_liabilities_cents',0,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','opening_equity_cents',1000000,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','dso_days',0,'count','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','dpo_days',0,'count','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','depreciation_cents',0,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','interest_expense_cents',0,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','income_tax_cents',0,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','debt_principal_cents',0,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','new_debt_draw_cents',0,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','capital_injection_cents',0,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','distribution_cents',0,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','other_non_operating_cents',0,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','other_assets_change_cents',0,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000913','other_liabilities_change_cents',0,'cents','pgtap','SOURCE_TIED','approved');

select is(private.eva_financial_project('00000000-0000-0000-0000-000000000913','{}'::jsonb,true)->>'status','OK','deterministic forecast materializes before statements');
select is(private.eva_financial_projected_statements('00000000-0000-0000-0000-000000000913',false,null)->>'status','READY','three-statement projection is ready when accounting assumptions tie');
select is((private.eva_financial_projected_statements('00000000-0000-0000-0000-000000000913',false,null)#>>'{months,0,profitAndLoss,netIncomeCents}')::bigint,600000::bigint,'projected net income follows EBITDA when depreciation interest and income tax are zero');
select is((private.eva_financial_projected_statements('00000000-0000-0000-0000-000000000913',false,null)#>>'{months,0,balanceSheet,balanceCheckCents}')::bigint,0::bigint,'projected balance sheet ties to zero in clean fixture');
select is((private.eva_financial_projected_statements('00000000-0000-0000-0000-000000000913',false,null)->>'externalMoneyEffects')::boolean,false,'projected statements carry zero external money effects');
select ok(position('DRY_RUN' in pg_get_functiondef('public.eva_financial_compare_capital_allocation(uuid,text,jsonb)'::regprocedure)) > 0,'capital allocation function is explicitly DRY_RUN');
select ok(position('humanApprovalRequiredForCapitalAllocation' in pg_get_functiondef('public.eva_financial_compare_capital_allocation(uuid,text,jsonb)'::regprocedure)) > 0,'capital allocation requires human approval for real allocation');

select * from finish();
rollback;
