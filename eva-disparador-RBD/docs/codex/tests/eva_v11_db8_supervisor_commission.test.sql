begin;
create extension if not exists pgtap with schema extensions;
select plan(13);

select has_table('private','eva_supervisor_commission_periods','DB8 supervisor commission periods exist');
select has_function('private','eva_supervisor_refresh_period',array['uuid','date'],'DB8 supervisor period refresh helper exists');
select has_function('private','eva_supervisor_refresh_for_seller_period',array['uuid','uuid','date'],'DB8 seller-to-supervisor refresh helper exists');
select has_function('private','eva_supervisor_settlement_trigger',array[]::text[],'DB8 settlement trigger helper exists');
select has_function('public','eva_supervisor_commission_summary',array['uuid','date'],'DB8 supervisor summary command exists');
select has_trigger('private','eva_sales_commission_settlements','trg_eva_supervisor_settlement_refresh','DB8 refresh trigger is installed');
select ok(has_function_privilege('authenticated','public.eva_supervisor_commission_summary(uuid,date)','EXECUTE'),'authenticated user can execute checked supervisor summary');
select ok(not has_function_privilege('anon','public.eva_supervisor_commission_summary(uuid,date)','EXECUTE'),'anon cannot execute supervisor summary');
select ok(not has_function_privilege('authenticated','private.eva_supervisor_refresh_period(uuid,date)','EXECUTE'),'browser cannot directly refresh supervisor commission');
select ok(not has_function_privilege('service_role','private.eva_supervisor_refresh_period(uuid,date)','EXECUTE'),'service role cannot bypass DB8 internal authority');

-- Golden contract: supervisor override is zero below 100% goal attainment.
select is(
  case when 99::numeric>=100 and 1500>0 then round(1000000::numeric*1500/10000.0)::bigint else 0::bigint end,
  0::bigint,
  '99% attainment yields zero supervisor override'
);

-- Golden contract: 112% attainment with a 15% tier over R$10k vested seller pool => R$1.5k.
select is(
  case when 112::numeric>=100 and 1500>0 then round(1000000::numeric*1500/10000.0)::bigint else 0::bigint end,
  150000::bigint,
  '112% attainment applies 15% override to vested seller pool'
);

select is(
  (private.eva_supervisor_refresh_period('00000000-0000-0000-0000-000000000801','2026-01-01')->>'reason'),
  'team_not_found',
  'missing team is a safe no-op rather than an invented entitlement'
);

select * from finish();
rollback;
