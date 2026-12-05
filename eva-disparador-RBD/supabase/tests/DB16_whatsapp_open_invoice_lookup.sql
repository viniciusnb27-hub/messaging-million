begin;

select plan(3);

select has_column(
  'public', 'eva_finance_payments', 'payment_url',
  '[WHATSAPP_INVOICE] payment URL is persisted for reuse'
);

select has_function(
  'public',
  'eva_finance_get_open_invoice_for_whatsapp(uuid,text)',
  '[WHATSAPP_INVOICE] lookup function exists'
);

select ok(not pg_get_functiondef(
  'public.eva_finance_get_open_invoice_for_whatsapp(uuid,text)'::regprocedure
) ~* '\\b(insert|update|delete)\\b',
  '[WHATSAPP_INVOICE] lookup is read-only and cannot create a charge'
);

select * from finish();

rollback;
