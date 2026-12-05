-- Forward-only: the paid PA period begins at canonical PAYMENT_RECEIVED
-- processing, not when an external checkout is merely created.
begin;

create or replace function private.eva_finance_received_monthly_pa_window()
returns trigger language plpgsql security definer set search_path=pg_catalog,public,private
as $$
declare v_payment_id uuid; v_contract public.eva_finance_contracts; v_received_at timestamptz; v_account_ref text; v_product_id uuid; v_client_id uuid;
begin
  if new.entitlement_type is distinct from 'PA' or new.source_ref !~ '^asaas:[0-9a-f-]{36}$' then return new; end if;
  v_payment_id:=substring(new.source_ref from 7)::uuid;
  select c.* into v_contract from public.eva_finance_payments p
    join public.eva_finance_installments i on i.id=p.installment_id
    join public.eva_finance_contracts c on c.id=i.contract_id
    join private.eva_finance_asaas_payment_correlations a on a.installment_id=i.id and a.provider_payment_id=p.provider_payment_id
   where p.id=v_payment_id and p.empresa_id=new.empresa_id and a.entitlement_type='PA'
     and c.commercial_snapshot#>>'{offer,billing_interval}'='monthly';
  if found then
    select account_ref,product_id,beneficiary_client_id into v_account_ref,v_product_id,v_client_id from private.eva_finance_asaas_payment_correlations where installment_id=(select installment_id from public.eva_finance_payments where id=v_payment_id) and provider_payment_id=(select provider_payment_id from public.eva_finance_payments where id=v_payment_id) and entitlement_type='PA';
  end if;
  if found and new.product_id=v_product_id and new.client_id=v_client_id then
    select inbox.received_at into v_received_at from private.eva_finance_asaas_event_inbox inbox
      join public.eva_finance_payments payment on payment.id=v_payment_id and payment.raw_event_id=inbox.event_id
      where inbox.empresa_id=new.empresa_id and inbox.account_ref=v_account_ref and inbox.status in ('PROCESSING','PROCESSED');
    if v_received_at is null then return new; end if;
    new.valid_from:=v_received_at;
    new.valid_until:=v_received_at+interval '1 month';
    new.remaining_uses:=null;
    new.metadata:=coalesce(new.metadata,'{}'::jsonb)||jsonb_build_object('periodStartsAt','PAYMENT_RECEIVED','billingInterval','monthly');
  end if;
  return new;
end;
$$;
revoke all on function private.eva_finance_received_monthly_pa_window() from public,anon,authenticated,service_role;
drop trigger if exists eva_finance_received_monthly_pa_window on public.eva_clinic_entitlements;
create trigger eva_finance_received_monthly_pa_window before insert on public.eva_clinic_entitlements
for each row execute function private.eva_finance_received_monthly_pa_window();
commit;
