-- Read-only WhatsApp finance support. This migration never creates or mutates a charge.
alter table public.eva_finance_payments
  add column if not exists payment_url text;

create index if not exists eva_finance_payments_open_url_idx
  on public.eva_finance_payments (empresa_id, status, installment_id)
  where status = 'pending' and payment_url is not null;

create or replace function public.eva_finance_get_open_invoice_for_whatsapp(
  p_empresa_id uuid,
  p_phone text
)
returns jsonb
language sql
security definer
set search_path = pg_catalog, public
as $$
  select jsonb_build_object(
    'payment_id', payment.id,
    'installment_id', installment.id,
    'installment_number', installment.installment_number,
    'due_date', installment.due_date,
    'amount_cents', installment.amount_cents,
    'status', installment.status,
    'payment_url', payment.payment_url,
    'reused_existing_charge', true
  )
  from public.eva_finance_customers customer
  join public.eva_finance_contracts contract
    on contract.customer_id = customer.id
   and contract.empresa_id = customer.empresa_id
   and contract.status = 'active'
  join public.eva_finance_installments installment
    on installment.contract_id = contract.id
   and installment.empresa_id = contract.empresa_id
   and installment.status in ('pending', 'overdue')
  join public.eva_finance_payments payment
    on payment.installment_id = installment.id
   and payment.empresa_id = installment.empresa_id
   and payment.status = 'pending'
   and payment.payment_url is not null
  where customer.empresa_id = p_empresa_id
    and regexp_replace(coalesce(customer.phone, ''), '[^0-9]', '', 'g') =
        regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g')
  order by installment.due_date asc, installment.installment_number asc
  limit 1;
$$;

revoke all on function public.eva_finance_get_open_invoice_for_whatsapp(uuid, text) from public;
grant execute on function public.eva_finance_get_open_invoice_for_whatsapp(uuid, text) to service_role;
