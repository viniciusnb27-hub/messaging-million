begin;

create extension if not exists pgtap with schema extensions;

select plan(11);

select has_table(
  'public',
  'eva_finance_payables',
  'finance payables table exists'
);

select ok(
  has_table_privilege('authenticated', 'public.eva_finance_payables', 'SELECT'),
  'authenticated preserves the C-Level-filtered payable read model'
);

select ok(
  not has_table_privilege('authenticated', 'public.eva_finance_payables', 'INSERT'),
  'authenticated cannot insert a payable directly'
);

select ok(
  not has_table_privilege('authenticated', 'public.eva_finance_payables', 'UPDATE'),
  'authenticated cannot update a payable directly'
);

select ok(
  not has_table_privilege('authenticated', 'public.eva_finance_payables', 'DELETE'),
  'authenticated cannot delete a payable directly'
);

select ok(
  has_function_privilege(
    'authenticated',
    'public.eva_finance_submit_expense(uuid,uuid,text,text,date,date,bigint,text,uuid,uuid,text,text,text)',
    'EXECUTE'
  ),
  'authenticated can still submit an expense for approval'
);

select ok(
  has_function_privilege(
    'authenticated',
    'public.eva_finance_review_financial_approval(uuid,text,text)',
    'EXECUTE'
  ),
  'authenticated can still review an approval through the guarded command'
);

select ok(
  not has_function_privilege(
    'authenticated',
    to_regprocedure(
      'private.eva_finance_apply_expense_approval(public.eva_finance_approval_requests)'
    )::oid,
    'EXECUTE'
  ),
  'authenticated cannot call the privileged payable writer directly'
);

select ok(
  position(
    'insert into public.eva_finance_payables'
    in lower(
      pg_get_functiondef(
        'private.eva_finance_apply_expense_approval(public.eva_finance_approval_requests)'::regprocedure
      )
    )
  ) > 0,
  'the legitimate approval writer still materializes the payable'
);

select ok(
  exists(
    select 1
      from pg_policies
     where schemaname = 'public'
       and tablename = 'eva_finance_payables'
       and policyname = 'finance_c_level_or_reporting_read'
  ),
  'the reporting-scoped read policy remains separate from C-Level writes'
);

set local role authenticated;

select throws_ok(
  $$update public.eva_finance_payables
       set updated_at = updated_at
     where false$$,
  '42501',
  'permission denied for table eva_finance_payables',
  'the client role is rejected at the table boundary before any payable write'
);

reset role;

select * from finish();

rollback;
