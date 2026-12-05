-- CANDIDATE pgTAP CONTRACT. Materialize under supabase/tests/database after DB1-DB4 are real migrations.
begin;
create extension if not exists pgtap with schema extensions;
select plan(63);

-- Core private storage
select has_table('private','eva_org_units','V11 org units exist');
select has_table('private','eva_org_positions','V11 org positions exist');
select has_table('private','eva_business_units','V11 business units exist');
select has_table('private','eva_feature_flag_defaults','V11 feature flag defaults exist');
select has_table('private','eva_feature_flag_overrides','V11 feature flag overrides exist');
select has_table('private','eva_feature_flag_audit','V11 feature flag audit exists');
select has_table('private','eva_finance_management_entries','V11 management ledger exists');
select has_table('private','eva_finance_debts','V11 debt ledger exists');
select has_table('private','eva_sales_compensation_plans','V11 compensation plans exist');
select has_table('private','eva_sales_commission_entitlements','V11 commission entitlements exist');
select has_table('private','eva_sales_commission_settlements','V11 commission settlements exist');
select has_table('private','eva_hr_employee_records','V11 HR records exist');
select has_table('private','eva_franchise_share_entries','V11 franchise shares exist');
select has_table('private','eva_franchise_monthly_closings','V11 franchise closings exist');
select has_table('private','eva_kpi_definitions','V11 KPI registry exists');
select has_table('private','eva_management_insights','V11 insight storage exists');
select has_table('private','eva_legal_tenders','V11 tenders exist');
select has_table('private','eva_tender_commission_pools','V11 tender commission pools exist');
select has_table('private','eva_management_command_audit','V11 command audit exists');
select has_table('private','eva_queue_dead_letter_ledger','V11 dead-letter ledger exists');

-- Read/access functions
select has_function('public','eva_my_runtime_context',array['uuid'],'runtime context RPC exists');
select has_function('public','eva_admin_set_feature_flag',array['uuid','text','boolean','uuid[]','text[]','uuid[]','text'],'scoped feature flag command exists');
select has_function('public','eva_admin_feature_flag_status',array['uuid'],'feature flag status exists');
select has_function('public','eva_management_dre',array['uuid','date','date','uuid'],'DRE RPC exists');
select has_function('public','eva_seller_workspace_summary',array['uuid'],'seller summary RPC exists');
select has_function('public','eva_seller_action_queue',array['uuid','integer'],'seller action queue RPC exists');
select has_function('public','eva_seller_stage_options',array['uuid','uuid'],'seller stage options RPC exists');
select has_function('public','eva_seller_lead_timeline',array['uuid','uuid','integer'],'seller lead timeline RPC exists');
select has_function('public','eva_supervisor_commercial_summary',array['uuid','date'],'supervisor summary RPC exists');
select has_function('public','eva_team_management_summary',array['uuid'],'team summary RPC exists');
select has_function('public','eva_hr_summary',array['uuid','date'],'HR summary RPC exists');
select has_function('public','eva_finance_command_center',array['uuid','date','date'],'finance command center exists');
select has_function('public','eva_franchise_finance_summary',array['uuid','uuid','date','date'],'franchise summary RPC exists');
select has_function('public','eva_franchise_bi_summary',array['uuid','uuid','date','date'],'franchise BI RPC exists');
select has_function('public','eva_tender_summary',array['uuid'],'tender summary RPC exists');
select has_function('public','eva_executive_bi_summary',array['uuid','date','date'],'executive BI RPC exists');

-- Queue server API
select has_function('public','eva_queue_send',array['text','jsonb','integer'],'queue send RPC exists');
select has_function('public','eva_queue_read',array['text','integer','integer'],'queue read RPC exists');
select has_function('public','eva_queue_ack',array['text','bigint[]'],'queue ACK RPC exists');
select has_function('public','eva_queue_retry',array['text','bigint','integer'],'queue retry RPC exists');
select has_function('public','eva_queue_dead_letter',array['text','bigint','integer','jsonb','text'],'queue DLQ RPC exists');

-- Sensitive commands
select has_function('public','eva_hr_update_salary',array['uuid','uuid','bigint','date','text'],'salary command exists');
select has_function('public','eva_finance_create_debt',array['uuid','uuid','text','text','bigint','text','integer','text','date','date','jsonb','text'],'debt command exists');
select has_function('public','eva_goals_publish_plan',array['uuid','uuid','text'],'goal publish command exists');
select has_function('public','eva_franchise_submit_invoice',array['uuid','uuid','text','text','bigint','text'],'franchise invoice command exists');
select has_function('public','eva_tender_approve_commission_pool',array['uuid','uuid','bigint','integer','jsonb','text'],'tender pool command exists');
select has_function('public','eva_seller_set_next_action',array['uuid','uuid','timestamptz','text'],'seller follow-up command exists');
select has_function('public','eva_seller_set_opportunity_value',array['uuid','uuid','numeric'],'seller opportunity value command exists');
select has_function('public','eva_seller_set_stage',array['uuid','uuid','uuid'],'seller stage transition command exists');

-- Privilege gates
select ok(
  not has_function_privilege('authenticated','public.eva_queue_send(text,jsonb,integer)','EXECUTE'),
  'authenticated browser cannot call server queue send'
);
select ok(
  has_function_privilege('service_role','public.eva_queue_send(text,jsonb,integer)','EXECUTE'),
  'service role can call server queue send'
);
select ok(
  not has_function_privilege('anon','public.eva_management_dre(uuid,date,date,uuid)','EXECUTE'),
  'anon cannot execute management DRE'
);
select ok(
  not has_function_privilege('anon','public.eva_seller_action_queue(uuid,integer)','EXECUTE'),
  'anon cannot execute seller action queue'
);
select ok(
  not has_function_privilege('anon','public.eva_seller_stage_options(uuid,uuid)','EXECUTE'),
  'anon cannot execute seller stage options'
);
select ok(
  has_function_privilege('authenticated','public.eva_seller_stage_options(uuid,uuid)','EXECUTE'),
  'authenticated seller can reach guarded stage options'
);
select ok(
  not has_function_privilege('anon','public.eva_seller_lead_timeline(uuid,uuid,integer)','EXECUTE'),
  'anon cannot execute seller lead timeline'
);
select ok(
  has_function_privilege('authenticated','public.eva_seller_lead_timeline(uuid,uuid,integer)','EXECUTE'),
  'authenticated seller can reach guarded lead timeline'
);
select ok(
  not has_function_privilege('anon','public.eva_seller_set_next_action(uuid,uuid,timestamptz,text)','EXECUTE'),
  'anon cannot execute seller follow-up command'
);
select ok(
  has_function_privilege('authenticated','public.eva_seller_set_next_action(uuid,uuid,timestamptz,text)','EXECUTE'),
  'authenticated seller can reach the guarded follow-up command'
);
select ok(
  not has_function_privilege('anon','public.eva_seller_set_opportunity_value(uuid,uuid,numeric)','EXECUTE'),
  'anon cannot execute seller opportunity value command'
);
select ok(
  has_function_privilege('authenticated','public.eva_seller_set_opportunity_value(uuid,uuid,numeric)','EXECUTE'),
  'authenticated seller can reach the guarded opportunity value command'
);
select ok(
  not has_function_privilege('anon','public.eva_seller_set_stage(uuid,uuid,uuid)','EXECUTE'),
  'anon cannot execute seller stage transition command'
);
select ok(
  has_function_privilege('authenticated','public.eva_seller_set_stage(uuid,uuid,uuid)','EXECUTE'),
  'authenticated seller can reach the guarded stage transition command'
);

select * from finish();
rollback;
