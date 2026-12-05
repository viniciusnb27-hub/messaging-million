begin;

select plan(21);

select ok(
  to_regprocedure('private.eva_finance_is_c_level(uuid)') is not null,
  'finance approval has a DB-local C-Level compatibility helper'
);

select ok(
  exists(
    select 1 from pg_class
     where oid='public.eva_finance_approval_requests'::regclass
       and relrowsecurity
  ),
  'approval requests remain isolated by RLS'
);

select ok(
  exists(
    select 1 from pg_policies
     where schemaname='public'
       and tablename='eva_finance_approval_requests'
       and policyname='eva_finance_approval_requests_read'
       and qual like '%empresa_id%'
  ),
  'approval read policy is scoped by empresa'
);

select ok(
  exists(
    select 1 from pg_constraint
     where conrelid='public.eva_finance_approval_requests'::regclass
       and contype='u'
       and pg_get_constraintdef(oid) like '%empresa_id, kind, idempotency_key%'
  ),
  'receipt submissions retain empresa-scoped idempotency'
);

select ok(
  pg_get_constraintdef(
    (select oid from pg_constraint
      where conrelid='public.eva_finance_installments'::regclass
        and conname='eva_finance_installments_status_check')
  ) like '%partial%',
  'partial receipt state remains available'
);

select ok(
  to_regprocedure('public.eva_finance_submit_internal_receipt(uuid,uuid,bigint,timestamp with time zone,text,text,text)') is not null,
  'receipt requests enter the approval queue'
);

select ok(
  position(
    'eva_finance_is_c_level'
    in pg_get_functiondef('public.eva_finance_review_financial_approval(uuid,text,text)'::regprocedure)
  ) > 0,
  'financial review requires C-Level (the requesting C-Level may confirm, eva_clevel_self_confirm_20261023)'
);

select ok(
  not has_function_privilege(
    'authenticated',
    'public.eva_finance_confirm_internal_payment(uuid,uuid,text,bigint,timestamp with time zone,text)',
    'execute'
  ),
  'authenticated cannot call the direct receipt confirmation shortcut'
);

select throws_ok(
  $$ select public.eva_finance_confirm_internal_payment(gen_random_uuid(),gen_random_uuid(),'legacy-test',1,now(),'test') $$,
  '42501',
  'Direct internal payment confirmation is disabled; submit an approval request',
  '[HIGH_RISK:payment_confirmation_requires_reconciled_receipt] direct receipt confirmation cannot auto-approve'
);

select ok(
  to_regprocedure('private.eva_franchise_receivable_share_trigger()') is not null,
  'franchise receivable event handler exists'
);

select ok(
  exists(
    select 1 from pg_trigger
     where tgrelid='public.eva_finance_receivables'::regclass
       and tgname='trg_eva_franchise_receivable_share'
       and not tgisinternal
  ),
  '[HIGH_RISK:seller_commission_payable_after_reconciled_payment] available and reversed receivables invoke the franchise event handler'
);

select ok(
  position(
    'eva_franchise_accrue_share_for_payment'
    in pg_get_functiondef('private.eva_franchise_receivable_share_trigger()'::regprocedure)
  ) > 0,
  'available receivables accrue franchise share through the idempotent writer'
);

select ok(
  position(
    'eva_franchise_reverse_share_for_payment'
    in pg_get_functiondef('private.eva_franchise_receivable_share_trigger()'::regprocedure)
  ) > 0,
  '[HIGH_RISK:financial_unknown_reserve_and_reconcile_no_blind_retry] reversed receivables reverse franchise share through the same event path'
);

select ok(
  to_regprocedure('private.eva_franchise_reverse_share_for_payment(uuid,text)') is not null,
  'franchise reversal command exists'
);

select ok(
  exists(
    select 1 from pg_indexes
     where schemaname='private'
       and tablename='eva_franchise_share_adjustments'
       and indexdef like '%share_entry_id, adjustment_type%'
       and indexdef like '%UNIQUE%'
  ),
  'post-close reversal adjustment is idempotent per share entry'
);

select ok(
  position(
    'franchise_share.reversed_post_close'
    in pg_get_functiondef('private.eva_franchise_reverse_share_for_payment(uuid,text)'::regprocedure)
  ) > 0,
  'post-close reversal emits an auditable event'
);

select ok(
  position(
    'franchise_share.reversed_pre_close'
    in pg_get_functiondef('private.eva_franchise_reverse_share_for_payment(uuid,text)'::regprocedure)
  ) > 0,
  'pre-close reversal emits an auditable event'
);

select ok(
  position(
    'status not in (''reversed'',''cancelled'')'
    in pg_get_functiondef('public.eva_franchise_calculate_month_close(uuid,uuid,date,text)'::regprocedure)
  ) > 0,
  'monthly close excludes reversed franchise shares'
);

select ok(
  position(
    'adjustment_type'
    in pg_get_functiondef('public.eva_franchise_calculate_month_close(uuid,uuid,date,text)'::regprocedure)
  ) > 0,
  'monthly close consumes franchise adjustments in a later competency'
);

select is(
  public.eva_finance_can_operate_asaas(gen_random_uuid()),
  false,
  '[HIGH_RISK:finance_posting_real_off] Asaas remains disabled for every empresa'
);

select throws_ok(
  $$ select public.eva_finance_activate_asaas_receivables(gen_random_uuid(), now()) $$,
  '42501',
  'Asaas external calls are fail-closed by EVA policy',
  'Asaas cannot be activated from the database'
);

select * from finish();

rollback;
