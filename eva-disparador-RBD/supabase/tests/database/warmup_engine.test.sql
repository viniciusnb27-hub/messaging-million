begin;

create extension if not exists pgtap with schema extensions;

select plan(12);

select has_table('private', 'eva_warmup_pool_members', 'the warm-up pool is a private table');
select has_table('private', 'eva_warmup_sessions', 'each daily dialogue between two chips is a private session');
select has_table('private', 'eva_warmup_messages', 'every warm-up line and its outcome are recorded privately');
select ok(
  not has_table_privilege('authenticated', 'private.eva_warmup_messages', 'SELECT'),
  'authenticated clients cannot read warm-up lines directly'
);
select ok(
  has_function_privilege('authenticated', 'public.eva_warmup_pool_set(uuid,uuid,boolean,text,text)', 'EXECUTE'),
  'the owner manages the pool through the governed RPC'
);
select ok(
  not has_function_privilege('authenticated', 'public.eva_warmup_claim_next(integer)', 'EXECUTE'),
  'the browser cannot claim warm-up lines'
);
select ok(
  not has_function_privilege('authenticated', 'public.eva_warmup_record_sent(uuid,integer,text,text,text,integer)', 'EXECUTE'),
  'the browser cannot record warm-up outcomes'
);
select ok(
  position('private.eva_warmup_enabled(s.empresa_id)' in pg_get_functiondef('public.eva_warmup_claim_next(integer)'::regprocedure)) > 0,
  'claiming lines honours the chip budget kill switch'
);
select ok(
  position('Warm-up disabled (kill switch)' in pg_get_functiondef('public.eva_warmup_plan_day(uuid,date)'::regprocedure)) > 0,
  'planning refuses when the budget is disabled'
);
select ok(
  position('join private.eva_warmup_pool_members m on m.device_id = d.id' in pg_get_functiondef('public.eva_warmup_claim_next(integer)'::regprocedure)) > 0,
  'a destination is always the phone of another active pool chip'
);
select ok(
  position('eva_chip_pipeline_require_owner' in pg_get_functiondef('public.eva_warmup_pool_set(uuid,uuid,boolean,text,text)'::regprocedure)) > 0,
  'pool changes are restricted to the active C-Level owner'
);
select is(private.eva_warmup_ramp(0, 120), 10, 'day 0 warms with 10 messages');

select * from finish();

rollback;
