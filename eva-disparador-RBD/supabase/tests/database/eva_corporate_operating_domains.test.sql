begin;
create extension if not exists pgtap with schema extensions;
select plan(26);

select has_table('public','eva_finance_period_controls','finance period control exists');
select has_table('public','eva_intercompany_controls','intercompany control exists');
select has_table('public','eva_legal_holds','legal hold registry exists');
select has_table('public','eva_incidents','incident registry exists');
select has_table('public','eva_data_quality_issues','data quality issue registry exists');
select has_table('public','eva_operating_slo_snapshots','operating SLO snapshots exist');

select has_function('public','eva_finance_period_transition',array['uuid','date','text','text'],'finance close transition exists');
select has_function('public','eva_incident_upsert',array['uuid','uuid','text','text','text','uuid','jsonb','uuid'],'incident command exists');
select has_function('public','eva_legal_hold_set',array['uuid','text','text','text','boolean'],'legal hold command exists');
select has_function('private','eva_finance_period_is_open',array['uuid','date'],'finance period guard exists');

select ok(not has_table_privilege('authenticated','public.eva_finance_period_controls','UPDATE'),'browser cannot lock/unlock finance directly');
select ok(not has_table_privilege('authenticated','public.eva_intercompany_controls','INSERT'),'browser cannot insert intercompany directly');
select ok(not has_table_privilege('authenticated','public.eva_legal_holds','DELETE'),'[HIGH_RISK:legal_hold_blocks_purge] browser cannot delete legal holds directly');
select ok(not has_table_privilege('authenticated','public.eva_incidents','INSERT'),'browser cannot insert incidents directly');
select ok(not has_table_privilege('authenticated','public.eva_data_quality_issues','UPDATE'),'browser cannot rewrite data-quality findings directly');

select is((select external_effect from public.eva_command_catalog where command_type='finance.expense.upsert'),false,'expense request command does not post money');
select is((select external_effect from public.eva_command_catalog where command_type='finance.asset.upsert'),false,'asset control command does not post a second ledger');
select is((select external_effect from public.eva_command_catalog where command_type='finance.intercompany-note.upsert'),false,'intercompany note does not post money');
select ok(not exists(select 1 from information_schema.tables where table_schema='public' and table_name in ('eva_finance_ledger','eva_parallel_ledger','eva_second_ledger')),'no parallel finance ledger introduced');
select ok(exists(select 1 from information_schema.tables where table_schema='private' and table_name='eva_management_command_audit'),'existing V11 management command audit authority remains present');
select ok(exists(select 1 from information_schema.tables where table_schema='public' and table_name='eva_finance_contracts'),'existing Finance V11 contracts authority remains present');
select ok(exists(select 1 from information_schema.tables where table_schema='public' and table_name='eva_finance_payments'),'existing Finance V11 payments authority remains present');

select is(private.eva_finance_period_is_open('00000000-0000-0000-0000-000000001700',date '2026-08-01'),true,'missing period control defaults open for compatibility');
select ok((select count(*)=0 from public.eva_legal_holds where status='ACTIVE'),'prebuild creates no active legal hold');
select ok((select count(*)=0 from public.eva_incidents where severity='SEV0'),'prebuild creates no synthetic SEV0 incident');
select ok((select count(*)=0 from public.eva_intercompany_controls),'prebuild invents no intercompany balance');

select * from finish();
rollback;
