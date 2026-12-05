begin;
create extension if not exists pgtap with schema extensions;
select plan(12);

select has_table('public','eva_sales_agent_versions','sales agent shadow registry exists');
select has_table('public','eva_sales_agent_bindings','sales agent binding registry exists');
select has_table('public','eva_orchestrator_shadow_traces','orchestrator shadow trace table exists');
select has_column('public','eva_orchestrator_shadow_traces','should_affect_legacy_flow','legacy flow effect flag exists');
select has_column('public','eva_orchestrator_shadow_traces','auditor_customer_effect','auditor customer effect flag exists');
select has_column('public','eva_orchestrator_shadow_traces','message_fingerprint','only fingerprint is persisted for message evidence');
select ok(not has_table_privilege('authenticated','public.eva_orchestrator_shadow_traces','SELECT'),'browser cannot read raw shadow traces directly');
select ok(not has_table_privilege('authenticated','public.eva_orchestrator_shadow_traces','INSERT'),'browser cannot insert shadow traces');
select ok(not has_table_privilege('authenticated','public.eva_sales_agent_bindings','UPDATE'),'browser cannot activate orchestration binding');
select is((select count(*)::integer from public.eva_sales_agent_bindings where mode in ('canary','active') or external_effects_enabled),0,'no real-effect orchestration binding is enabled by migration');
select ok((select count(*)=0 from public.eva_orchestrator_shadow_traces where should_affect_legacy_flow),'no persisted shadow trace can affect legacy flow');
select ok((select count(*)=0 from public.eva_orchestrator_shadow_traces where auditor_customer_effect),'auditor has zero customer effect');

select * from finish();
rollback;
