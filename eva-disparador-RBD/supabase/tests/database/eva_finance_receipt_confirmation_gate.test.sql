begin;

create extension if not exists pgtap with schema extensions;

select plan(3);

select ok(
  to_regprocedure('public.eva_finance_submit_internal_receipt(uuid,uuid,bigint,timestamp with time zone,text,text,text)') is not null,
  'receipt confirmation enters the governed internal approval queue'
);

select ok(
  not has_function_privilege(
    'authenticated',
    'public.eva_finance_confirm_internal_payment(uuid,uuid,text,bigint,timestamp with time zone,text)',
    'execute'
  ),
  'authenticated cannot call the direct receipt-confirmation shortcut'
);

select throws_ok(
  $$ select public.eva_finance_confirm_internal_payment(gen_random_uuid(),gen_random_uuid(),'pr156-proof',1,now(),'proof') $$,
  '42501',
  'Direct internal payment confirmation is disabled; submit an approval request',
  '[HIGH_RISK:payment_confirmation_requires_reconciled_receipt] direct confirmation cannot bypass the governed reconciliation and approval path'
);

select * from finish();

rollback;
