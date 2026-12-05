begin;
select plan(5);

select has_column('public', 'eva_orchestrator_shadow_traces', 'covered_lives',
  'shadow traces persist the resolved covered-lives contract');
select has_column('public', 'eva_orchestrator_shadow_traces', 'product_mentions',
  'shadow traces persist product mentions without activating product resolution');
select has_column('public', 'eva_orchestrator_shadow_traces', 'product_resolution',
  'shadow traces persist the registry-required resolution state');
select has_column('public', 'eva_orchestrator_shadow_traces', 'handoff_receipt_status',
  'shadow traces persist required handoff receipt state');
select ok(
  exists (
    select 1 from pg_constraint
    where conrelid = 'public.eva_orchestrator_shadow_traces'::regclass
      and conname = 'eva_shadow_product_mentions_check'
  ) and exists (
    select 1 from pg_constraint
    where conrelid = 'public.eva_orchestrator_shadow_traces'::regclass
      and conname = 'eva_shadow_handoff_receipt_status_check'
  ),
  'shadow evidence accepts only registered products and defined receipt states'
);

select * from finish();
rollback;
