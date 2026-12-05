begin;

select plan(15);

select is(
  private.eva_sales_pj_receipt_release_amount(30000,0,30000,1::smallint),
  10000::bigint,
  'an integral first receipt releases exactly the first of three PJ competencies'
);

select is(
  private.eva_sales_pj_receipt_release_amount(5000,0,30000,1::smallint),
  5000::bigint,
  'a partial first receipt releases only the amount actually received'
);

select is(
  private.eva_sales_pj_receipt_release_amount(30000,10000,30000,2::smallint),
  10000::bigint,
  'the second integral receipt preserves the fixed second PJ competency'
);

select is(
  private.eva_sales_pj_receipt_release_amount(15000,15000,30000,3::smallint),
  15000::bigint,
  'the third competency can catch up only from an actual receipt'
);

select is(
  private.eva_sales_pj_receipt_release_amount(30000,25000,30000,3::smallint),
  5000::bigint,
  'the final PJ competency is capped by remaining contracted gross'
);

select is(
  private.eva_sales_pj_receipt_release_amount(30000,0,30000,4::smallint),
  0::bigint,
  'no PJ release is permitted outside the three contracted competencies'
);

select is(
  private.eva_sales_pj_receipt_release_amount(10000,0,0,1::smallint),
  0::bigint,
  'PJ release never creates entitlement without contracted gross'
);

select ok(
  exists(
    select 1 from information_schema.columns
     where table_schema='public' and table_name='eva_finance_approval_requests'
       and column_name='result_payment_id'
  ),
  'receipt approval persists its exact result payment'
);

select ok(
  exists(
    select 1 from pg_indexes
     where schemaname='public'
       and tablename='eva_finance_approval_requests'
       and indexname='eva_finance_approval_result_payment_uq'
       and indexdef like '%UNIQUE%'
  ),
  'a payment can be tied to only one receipt approval'
);

select ok(
  position(
    'result_payment_id=case when v_request.kind=''receipt'' then v_payment_id else null end'
    in pg_get_functiondef('public.eva_finance_review_financial_approval(uuid,text,text)'::regprocedure)
  ) > 0,
  'receipt approval review persists the exact payment result'
);

select ok(
  position(
    'actualReceiptCents'
    in pg_get_functiondef('private.eva_sales_accrue_settlement_for_payment(uuid)'::regprocedure)
  ) > 0
  and position(
    'v_seq::smallint'
    in pg_get_functiondef('private.eva_sales_accrue_settlement_for_payment(uuid)'::regprocedure)
  ) > 0,
  'PJ accrual records the actual receipt and competency used for release'
);

select ok(
  position(
    'contract_cap_reached'
    in pg_get_functiondef('private.eva_sales_accrue_settlement_for_payment(uuid)'::regprocedure)
  ) > 0,
  'PJ accrual is explicitly capped at contracted gross'
);

select ok(
  position(
    'result_payment_id=v_payment.id'
    in pg_get_functiondef('public.eva_finance_reverse_internal_payment(uuid,text)'::regprocedure)
  ) > 0,
  'reversal resolves the approval by its exact result payment'
);

select ok(
  position(
    'set status=''reversed'''
    in pg_get_functiondef('public.eva_finance_reverse_internal_payment(uuid,text)'::regprocedure)
  ) > 0,
  'reversal marks the linked approval reversed'
);

select is(
  public.eva_finance_can_operate_asaas(gen_random_uuid()),
  false,
  'external provider posture remains fail-closed'
);

select * from finish();

rollback;
