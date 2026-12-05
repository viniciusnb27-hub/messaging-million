begin;
create extension if not exists pgtap with schema extensions;
select plan(28);

select has_table('public','eva_financial_models','financial model registry exists');
select has_table('public','eva_financial_model_versions','financial model versions exist');
select has_table('public','eva_financial_scenarios','financial scenarios exist');
select has_table('public','eva_financial_assumptions','financial assumptions exist');
select has_table('public','eva_financial_forecast_months','financial forecast projection exists');
select has_table('public','eva_financial_decision_simulations','dry-run decision simulations exist');

select has_function('public','eva_financial_bootstrap_model',array['uuid','text','text','date','smallint'],'bootstrap command exists');
select has_function('public','eva_financial_upsert_assumption',array['uuid','text','text','numeric','text','text','text','date'],'assumption command exists');
select has_function('public','eva_financial_approve_assumption',array['uuid','text'],'assumption approval command exists');
select has_function('public','eva_financial_generate_forecast',array['uuid','text'],'forecast generation command exists');
select has_function('public','eva_financial_simulate',array['uuid','text','text','jsonb'],'dry-run simulation command exists');
select has_function('public','eva_financial_approve_model_version',array['uuid','text'],'model approval command exists');
select has_function('public','eva_financial_intelligence_summary',array['uuid','text','text','date'],'financial intelligence read model exists');
select has_function('public','eva_financial_context_snapshot',array['uuid','text','text','date'],'Eden/agent financial context snapshot exists');

select ok(not has_table_privilege('authenticated','public.eva_financial_models','INSERT'),'browser cannot insert financial models directly');
select ok(not has_table_privilege('authenticated','public.eva_financial_assumptions','UPDATE'),'browser cannot update assumptions directly');
select ok(not has_table_privilege('authenticated','public.eva_financial_forecast_months','DELETE'),'browser cannot delete forecast projections directly');
select ok(not has_function_privilege('authenticated','private.eva_financial_project(uuid,jsonb,boolean)','EXECUTE'),'browser cannot invoke private projection helper');

select is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.finance_planning'),false,'financial planning feature is default-off');
select ok((select 'finance.planning.read'=any(capabilities) from private.eva_capability_templates where template_key='finance_manager'),'finance manager template receives planning read');
select ok((select 'finance.planning.manage'=any(capabilities) from private.eva_capability_templates where template_key='finance_manager'),'finance manager template receives planning manage');

-- Deterministic local fixture. No external provider, ledger posting or real company is touched.
set local session_replication_role = replica;

insert into public.eva_financial_models(
  id, empresa_id, scope_type, name, status
) values (
  '00000000-0000-0000-0000-000000000901',
  '00000000-0000-0000-0000-000000000900',
  'consolidated','Test Yatta Consolidated','active'
);

insert into public.eva_financial_model_versions(
  id, model_id, version, status, base_month, horizon_months
) values (
  '00000000-0000-0000-0000-000000000902',
  '00000000-0000-0000-0000-000000000901',
  1,'approved','2026-01-01',1
);

insert into public.eva_financial_scenarios(
  id, model_version_id, scenario_code, label, status
) values (
  '00000000-0000-0000-0000-000000000903',
  '00000000-0000-0000-0000-000000000902',
  'base','Base','approved'
);

insert into public.eva_financial_assumptions(
  scenario_id, driver_key, value_numeric, unit, source_ref, confidence, status
) values
('00000000-0000-0000-0000-000000000903','starting_paying_units',100,'count','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000903','new_paying_units_per_month',10,'count','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000903','churn_bps',0,'bps','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000903','arpu_cents',10000,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000903','starting_cash_cents',1000000,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000903','tax_bps',0,'bps','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000903','delinquency_bps',0,'bps','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000903','gateway_bps',0,'bps','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000903','direct_cost_bps',0,'bps','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000903','commission_bps',0,'bps','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000903','cac_cents',0,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000903','marketing_budget_cents',0,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000903','fixed_opex_cents',500000,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000903','shared_services_allocation_cents',0,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000903','capex_cents',0,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000903','debt_service_cents',0,'cents','pgtap','SOURCE_TIED','approved'),
('00000000-0000-0000-0000-000000000903','working_capital_change_cents',0,'cents','pgtap','SOURCE_TIED','approved');

select is(private.eva_financial_project('00000000-0000-0000-0000-000000000903','{}'::jsonb,false)->>'status','OK','deterministic projection is ready with all critical assumptions');
select is((private.eva_financial_project('00000000-0000-0000-0000-000000000903','{}'::jsonb,false)#>>'{months,0,payingUnits}')::numeric,110::numeric,'100 starting + 10 new - zero churn = 110 paying units');
select is((private.eva_financial_project('00000000-0000-0000-0000-000000000903','{}'::jsonb,false)#>>'{months,0,revenueCents}')::bigint,1100000::bigint,'ARPU x paying units drives deterministic revenue');
select is((private.eva_financial_project('00000000-0000-0000-0000-000000000903','{}'::jsonb,false)#>>'{months,0,ebitdaCents}')::bigint,600000::bigint,'EBITDA equals contribution less fixed OPEX in clean fixture');
select is((private.eva_financial_project('00000000-0000-0000-0000-000000000903','{}'::jsonb,false)#>>'{months,0,endingCashCents}')::bigint,1600000::bigint,'ending cash is derived from starting cash plus net cash flow');
select is(round((private.eva_financial_project('00000000-0000-0000-0000-000000000903','{}'::jsonb,false)#>>'{months,0,breakEvenUnits}')::numeric,2),50.00::numeric,'break-even units are calculated from fixed cost and unit contribution');
select is((private.eva_financial_project('00000000-0000-0000-0000-000000000903','{}'::jsonb,false)->>'externalMoneyEffects')::boolean,false,'projection explicitly carries zero external money effects');

select * from finish();
rollback;
