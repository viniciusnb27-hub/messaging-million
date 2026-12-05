begin;
create extension if not exists pgtap with schema extensions;
select plan(5);

select has_function(
  'private',
  'eva_financial_capital_allocation_guard',
  array[]::text[],
  'capital allocation row guard exists'
);

set local session_replication_role = origin;

select throws_ok(
  $$
  insert into public.eva_financial_capital_allocation_runs(
    empresa_id, question, cases, results, created_by
  ) values (
    '00000000-0000-0000-0000-000000000910',
    'forbidden cash override',
    '[{"label":"MobiMedical","productKey":"MOBIMEDICAL","scenarioCode":"base","investmentCents":100000,"overrides":{"starting_cash_cents":999999999}}]'::jsonb,
    '[]'::jsonb,
    null
  )
  $$,
  '22023',
  'Capital allocation override not allowed: starting_cash_cents',
  'starting cash cannot be manipulated by capital-allocation input'
);

select throws_ok(
  $$
  insert into public.eva_financial_capital_allocation_runs(
    empresa_id, question, cases, results, created_by
  ) values (
    '00000000-0000-0000-0000-000000000910',
    'empty operational effect',
    '[{"label":"MobiMedical","productKey":"MOBIMEDICAL","scenarioCode":"base","investmentCents":100000,"overrides":{}}]'::jsonb,
    '[]'::jsonb,
    null
  )
  $$,
  '22023',
  'Capital allocation requires an explicit operational-effect override',
  'capital allocation requires an explicit operating effect'
);

select throws_ok(
  $$
  insert into public.eva_financial_capital_allocation_runs(
    empresa_id, question, cases, results, created_by
  ) values (
    '00000000-0000-0000-0000-000000000910',
    'no cases',
    '[]'::jsonb,
    '[]'::jsonb,
    null
  )
  $$,
  '22023',
  'Capital allocation supports 1 to 12 cases',
  'empty capital allocation case list is rejected'
);

select ok(
  position(
    'starting_cash_cents' in pg_get_functiondef('private.eva_financial_capital_allocation_guard()'::regprocedure)
  ) = 0,
  'starting cash is not present in the capital-allocation override allowlist'
);

select * from finish();
rollback;
