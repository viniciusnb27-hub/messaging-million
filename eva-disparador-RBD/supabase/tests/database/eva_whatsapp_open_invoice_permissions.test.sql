begin;

create extension if not exists pgtap with schema extensions;

select plan(16);

select has_function(
  'public',
  'eva_finance_get_open_invoice_for_whatsapp',
  array['uuid', 'text'],
  '[WHATSAPP_INVOICE_PERMISSION] internal invoice lookup exists'
);

select ok(
  position('SECURITY DEFINER' in upper(pg_get_functiondef(
    'public.eva_finance_get_open_invoice_for_whatsapp(uuid,text)'::regprocedure
  ))) > 0,
  '[WHATSAPP_INVOICE_PERMISSION] worker lookup retains its RLS-bypassing contract'
);

select is(
  md5(pg_get_functiondef(
    'public.eva_finance_get_open_invoice_for_whatsapp(uuid,text)'::regprocedure
  )),
  '7dda087c5d731c7be3319daad911756d',
  '[WHATSAPP_INVOICE_PERMISSION] lookup body is preserved exactly'
);

select ok(
  has_function_privilege(
    'service_role',
    'public.eva_finance_get_open_invoice_for_whatsapp(uuid,text)',
    'execute'
  ),
  '[WHATSAPP_INVOICE_PERMISSION] service_role can execute the internal lookup'
);

select ok(
  not has_function_privilege(
    'anon',
    'public.eva_finance_get_open_invoice_for_whatsapp(uuid,text)',
    'execute'
  ),
  '[WHATSAPP_INVOICE_PERMISSION] anon cannot execute the internal lookup'
);

select ok(
  not has_function_privilege(
    'authenticated',
    'public.eva_finance_get_open_invoice_for_whatsapp(uuid,text)',
    'execute'
  ),
  '[WHATSAPP_INVOICE_PERMISSION] authenticated cannot execute the internal lookup'
);

select ok(
  not exists(
    select 1
    from pg_proc function_row
    cross join lateral aclexplode(
      coalesce(function_row.proacl, acldefault('f', function_row.proowner))
    ) as acl(grantor, grantee, privilege_type, is_grantable)
    where function_row.oid =
      'public.eva_finance_get_open_invoice_for_whatsapp(uuid,text)'::regprocedure
      and acl.grantee = 0
      and acl.privilege_type = 'EXECUTE'
  ),
  '[WHATSAPP_INVOICE_PERMISSION] PUBLIC has no inherited execute ACL'
);

insert into public.crm_empresas (id, name, slug)
values
  ('10000000-0000-0000-0000-000000000001', 'pgTAP Invoice Tenant A', 'pgtap-invoice-permission-a'),
  ('10000000-0000-0000-0000-000000000002', 'pgTAP Invoice Tenant B', 'pgtap-invoice-permission-b');

insert into public.eva_finance_customers (id, empresa_id, person_kind, legal_name, phone)
values
  ('10000000-0000-0000-0000-000000000011', '10000000-0000-0000-0000-000000000001', 'person', 'pgTAP Invoice Customer A', '+55 (11) 90000-0001'),
  ('10000000-0000-0000-0000-000000000012', '10000000-0000-0000-0000-000000000002', 'person', 'pgTAP Invoice Customer B', '55-11-90000-0001');

insert into public.eva_finance_contracts (
  id, empresa_id, customer_id, contract_number, status, gross_amount_cents
)
values
  ('10000000-0000-0000-0000-000000000021', '10000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000011', 'PGTAP-INV-A', 'active', 30000),
  ('10000000-0000-0000-0000-000000000022', '10000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000012', 'PGTAP-INV-B', 'active', 10000);

insert into public.eva_finance_installments (
  id, empresa_id, contract_id, installment_number, due_date, amount_cents, status,
  legacy_source, legacy_id
)
values
  ('10000000-0000-0000-0000-000000000031', '10000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000021', 1, date '2026-09-10', 10000, 'pending', 'pgtap-invoice-permission', 'installment-a-1'),
  ('10000000-0000-0000-0000-000000000032', '10000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000021', 2, date '2026-09-20', 10000, 'pending', 'pgtap-invoice-permission', 'installment-a-2'),
  ('10000000-0000-0000-0000-000000000033', '10000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000021', 3, date '2026-09-01', 10000, 'pending', 'pgtap-invoice-permission', 'installment-a-3'),
  ('10000000-0000-0000-0000-000000000034', '10000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000021', 4, date '2026-09-05', 10000, 'pending', 'pgtap-invoice-permission', 'installment-a-4'),
  ('10000000-0000-0000-0000-000000000035', '10000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000022', 1, date '2026-09-01', 10000, 'pending', 'pgtap-invoice-permission', 'installment-b-1');

insert into public.eva_finance_payments (
  id, empresa_id, installment_id, provider, provider_payment_id, status, amount_cents, payment_url
)
values
  ('10000000-0000-0000-0000-000000000041', '10000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000031', 'pgtap', 'pgtap-a-earliest', 'pending', 10000, 'https://example.invalid/pgtap/a-earliest'),
  ('10000000-0000-0000-0000-000000000042', '10000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000032', 'pgtap', 'pgtap-a-later', 'pending', 10000, 'https://example.invalid/pgtap/a-later'),
  ('10000000-0000-0000-0000-000000000043', '10000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000033', 'pgtap', 'pgtap-a-no-url', 'pending', 10000, null),
  ('10000000-0000-0000-0000-000000000044', '10000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000034', 'pgtap', 'pgtap-a-confirmed', 'confirmed', 10000, 'https://example.invalid/pgtap/a-confirmed'),
  ('10000000-0000-0000-0000-000000000045', '10000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000035', 'pgtap', 'pgtap-b-earlier', 'pending', 10000, 'https://example.invalid/pgtap/b-earlier');

set local role anon;
select throws_ok(
  $$ select public.eva_finance_get_open_invoice_for_whatsapp('10000000-0000-0000-0000-000000000001'::uuid, '5511900000001') $$,
  '42501',
  'permission denied for function eva_finance_get_open_invoice_for_whatsapp',
  '[WHATSAPP_INVOICE_PERMISSION] anon receives SQLSTATE 42501 for a normalized phone'
);
reset role;

set local role authenticated;
select throws_ok(
  $$ select public.eva_finance_get_open_invoice_for_whatsapp('10000000-0000-0000-0000-000000000001'::uuid, '+55 (11) 90000-0001') $$,
  '42501',
  'permission denied for function eva_finance_get_open_invoice_for_whatsapp',
  '[WHATSAPP_INVOICE_PERMISSION] authenticated receives SQLSTATE 42501 for a formatted phone'
);
reset role;

set local role service_role;

select is(
  public.eva_finance_get_open_invoice_for_whatsapp(
    '10000000-0000-0000-0000-000000000001', '+55 (11) 90000-0001'
  ),
  jsonb_build_object(
    'payment_id', '10000000-0000-0000-0000-000000000041'::uuid,
    'installment_id', '10000000-0000-0000-0000-000000000031'::uuid,
    'installment_number', 1,
    'due_date', date '2026-09-10',
    'amount_cents', 10000,
    'status', 'pending',
    'payment_url', 'https://example.invalid/pgtap/a-earliest',
    'reused_existing_charge', true
  ),
  '[WHATSAPP_INVOICE_PERMISSION] service_role receives the earliest eligible invoice for tenant A'
);

select is(
  public.eva_finance_get_open_invoice_for_whatsapp(
    '10000000-0000-0000-0000-000000000001', '5511900000001'
  ),
  jsonb_build_object(
    'payment_id', '10000000-0000-0000-0000-000000000041'::uuid,
    'installment_id', '10000000-0000-0000-0000-000000000031'::uuid,
    'installment_number', 1,
    'due_date', date '2026-09-10',
    'amount_cents', 10000,
    'status', 'pending',
    'payment_url', 'https://example.invalid/pgtap/a-earliest',
    'reused_existing_charge', true
  ),
  '[WHATSAPP_INVOICE_PERMISSION] service_role normalizes the caller phone'
);

select is(
  public.eva_finance_get_open_invoice_for_whatsapp(
    '10000000-0000-0000-0000-000000000002', '5511900000001'
  ),
  jsonb_build_object(
    'payment_id', '10000000-0000-0000-0000-000000000045'::uuid,
    'installment_id', '10000000-0000-0000-0000-000000000035'::uuid,
    'installment_number', 1,
    'due_date', date '2026-09-01',
    'amount_cents', 10000,
    'status', 'pending',
    'payment_url', 'https://example.invalid/pgtap/b-earlier',
    'reused_existing_charge', true
  ),
  '[WHATSAPP_INVOICE_PERMISSION] tenant B never receives tenant A invoice data'
);

select is(
  public.eva_finance_get_open_invoice_for_whatsapp(
    '10000000-0000-0000-0000-000000000001', '5511999999999'
  ),
  null::jsonb,
  '[WHATSAPP_INVOICE_PERMISSION] an unmatched normalized phone returns null'
);

select is(
  public.eva_finance_get_open_invoice_for_whatsapp(
    '10000000-0000-0000-0000-000000000001', null
  ),
  null::jsonb,
  '[WHATSAPP_INVOICE_PERMISSION] a null phone cannot select a stored invoice'
);

reset role;

select is(
  (select count(*) from public.eva_finance_payments
   where id between '10000000-0000-0000-0000-000000000041'::uuid
     and '10000000-0000-0000-0000-000000000045'::uuid),
  5::bigint,
  '[WHATSAPP_INVOICE_PERMISSION] lookup calls do not change synthetic payment count'
);

select is(
  (
    select jsonb_agg(
      jsonb_build_object('id', id, 'status', status, 'payment_url', payment_url)
      order by id
    )
    from public.eva_finance_payments
    where id between '10000000-0000-0000-0000-000000000041'::uuid
      and '10000000-0000-0000-0000-000000000045'::uuid
  ),
  jsonb_build_array(
    jsonb_build_object('id', '10000000-0000-0000-0000-000000000041'::uuid, 'status', 'pending', 'payment_url', 'https://example.invalid/pgtap/a-earliest'),
    jsonb_build_object('id', '10000000-0000-0000-0000-000000000042'::uuid, 'status', 'pending', 'payment_url', 'https://example.invalid/pgtap/a-later'),
    jsonb_build_object('id', '10000000-0000-0000-0000-000000000043'::uuid, 'status', 'pending', 'payment_url', null),
    jsonb_build_object('id', '10000000-0000-0000-0000-000000000044'::uuid, 'status', 'confirmed', 'payment_url', 'https://example.invalid/pgtap/a-confirmed'),
    jsonb_build_object('id', '10000000-0000-0000-0000-000000000045'::uuid, 'status', 'pending', 'payment_url', 'https://example.invalid/pgtap/b-earlier')
  ),
  '[WHATSAPP_INVOICE_PERMISSION] lookup calls do not mutate synthetic payment data'
);

select * from finish();

rollback;
