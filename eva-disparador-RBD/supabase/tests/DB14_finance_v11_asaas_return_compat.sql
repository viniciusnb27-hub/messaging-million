begin;

select plan(5);

select ok(
  to_regprocedure(
    'public.eva_finance_activate_asaas_receivables(uuid,timestamp with time zone)'
  ) is not null,
  'Asaas activation hard-stop exists after the V11 core migration'
);

select is(
  pg_get_function_result(
    'public.eva_finance_activate_asaas_receivables(uuid,timestamp with time zone)'::regprocedure
  ),
  'eva_finance_settings',
  'clean V11 uses the base finance composite without a gateway config type'
);

select throws_ok(
  $$ select public.eva_finance_activate_asaas_receivables(gen_random_uuid(),now()) $$,
  '42501',
  'Asaas external calls are fail-closed by EVA policy',
  '[HIGH_RISK:finance_posting_real_off] Asaas activation cannot enable a provider in a clean V11 database'
);

select is(
  public.eva_finance_can_operate_asaas(gen_random_uuid()),
  false,
  '[HIGH_RISK:finance_posting_real_off] Asaas provider posture remains fail-closed'
);

select ok(
  position(
    'Asaas external calls are fail-closed by EVA policy'
    in pg_get_functiondef(
      'public.eva_finance_activate_asaas_receivables(uuid,timestamp with time zone)'::regprocedure
    )
  ) > 0,
  'the installed activation function contains the provider hard-stop'
);

select * from finish();

rollback;
