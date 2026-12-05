begin;
create extension if not exists pgtap with schema extensions;
select plan(25);

select has_table('public','eva_agent_versions','agent version registry exists');
select has_table('public','eva_workflows','workflow registry exists');
select has_table('public','eva_workflow_versions','workflow version registry exists');
select has_table('public','eva_workflow_runs','workflow run registry exists');
select has_table('public','eva_mcp_tool_policies','MCP policy registry exists');
select has_table('public','eva_effect_switchboard','effect switchboard exists');

select has_function('public','eva_agent_version_create',array['uuid','uuid','text','text','text','text','text','jsonb','text[]','text[]','boolean'],'agent version create RPC exists');
select has_function('public','eva_agent_version_transition',array['uuid','text','text'],'agent lifecycle RPC exists');
select has_function('public','eva_workflow_version_create',array['uuid','uuid','text','text','text','jsonb'],'workflow version create RPC exists');
select has_function('public','eva_workflow_version_publish',array['uuid','text','text'],'workflow lifecycle RPC exists');
select has_function('public','eva_workflow_run_start',array['uuid','text','jsonb'],'workflow run RPC exists');
select has_function('public','eva_mcp_tool_policy_upsert',array['uuid','uuid','text','text','text','text[]','text[]','text','integer','integer','boolean','text'],'MCP policy command exists');
select has_function('public','eva_effect_switch_set',array['uuid','uuid','text','text','integer','text'],'effect switch C-Level RPC exists');

select ok(not has_table_privilege('authenticated','public.eva_agent_versions','INSERT'),'[HIGH_RISK:agent_workflow_lifecycle_and_no_hard_delete_referenced] browser cannot insert agent versions directly');
select ok(not has_table_privilege('authenticated','public.eva_workflow_versions','UPDATE'),'[HIGH_RISK:agent_workflow_lifecycle_and_no_hard_delete_referenced] browser cannot mutate workflow versions directly');
select ok(not has_table_privilege('authenticated','public.eva_workflow_runs','INSERT'),'[HIGH_RISK:agent_max_hops_retry_deadline_circuit_fallback] browser cannot queue workflow runs directly');
select ok(not has_table_privilege('authenticated','public.eva_mcp_tool_policies','INSERT'),'browser cannot create MCP policy directly');
select ok(not has_table_privilege('authenticated','public.eva_effect_switchboard','UPDATE'),'browser cannot activate effect switch directly');

select ok(exists(select 1 from pg_indexes where schemaname='public' and tablename='eva_agent_versions' and indexname='eva_agent_one_customer_facing_active_idx'),'one customer-facing ACTIVE agent unique index exists');
select ok(exists(select 1 from pg_trigger where tgname='trg_eva_workflow_versions_immutable' and not tgisinternal),'[HIGH_RISK:agent_workflow_lifecycle_and_no_hard_delete_referenced] immutable workflow trigger exists');
select ok(exists(select 1 from pg_trigger where tgname='trg_eva_agent_versions_no_hard_delete' and not tgisinternal),'[HIGH_RISK:agent_workflow_lifecycle_and_no_hard_delete_referenced] agent hard-delete guard exists');
select is((select external_effect from public.eva_command_catalog where command_type='automation.workflow.run'),false,'[HIGH_RISK:agent_max_hops_retry_deadline_circuit_fallback] workflow command itself never grants external provider effect');
select is((select state_mode from public.eva_mcp_tool_policies limit 1),null::text,'MCP policy registry has no permissive default seed');
select is((select count(*)::integer from public.eva_effect_switchboard where mode in ('CANARY','ACTIVE')),0,'no real-effect switch is activated by prebuild');
select ok((select count(*)=0 from public.eva_agent_versions where customer_effect_allowed),'no agent version has direct customer effect by default');

select * from finish();
rollback;
