-- Post-paid billing fixes (teste total do financeiro, 2026-10-18).
--
-- 1. Lives were cut for invoices Eva never sent. A finished usage month without
--    an issued invoice counted as overdue after the 5th business day, and the
--    daily issue only ran while the Asaas checkout permit was on. An issued
--    invoice whose PIX was never created (permit off, REVIEW, amount 0) was
--    overdue too, although the company had nothing to pay. Now only an invoice
--    with a created Asaas charge is overdue, from the later of the invoice due
--    date and the charge due date (Asaas refuses a past due date, so a charge
--    created late is due later). The worker issues invoices every cycle,
--    permit or not (finance-contract-provider.ts).
-- 2. Invoices kept coming after a contract ended. The issue now skips contracts
--    that are not active, unless a cancellation keeps them billable up to the
--    last month of access. One failing contract no longer rolls back every
--    other contract's invoice: it is skipped and recorded as an open data
--    quality issue for C-Level, and retried on the next day's run.
-- 3. A post-paid sale never paid seller commission: the reseller statement
--    required the first receipt to cover the full monthly value, and the first
--    post-paid invoice is pro rata. A POSTPAID contract now counts as a sale on
--    its first paid invoice, for the full monthly value (owner rule: 100% of
--    the monthly value, in 3 installments).

create or replace function private.eva_finance_postpaid_contract_overdue(p_contract_id uuid,p_today date)
returns boolean language sql stable security definer set search_path='' as $$
  select exists(select 1 from public.eva_finance_installments n
      join private.eva_finance_contract_provider_charges g on g.installment_id=n.id and g.status='CREATED'
      where n.contract_id=p_contract_id and n.legacy_source='eva_postpaid_invoice'
        and n.status in ('pending','overdue','partial','refunded')
        and greatest(n.due_date,g.due_date)<p_today);
$$;
revoke all on function private.eva_finance_postpaid_contract_overdue(uuid,date) from public,anon,authenticated,service_role;

create or replace function public.eva_finance_postpaid_invoices_issue(p_as_of date default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare as_of date:=coalesce(p_as_of,(now() at time zone 'America/Sao_Paulo')::date); item record; m date; issued integer:=0;
  failed integer:=0; last_month date; contract_issued integer;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'service_role_required' using errcode='42501'; end if;
  for item in select c.id, c.empresa_id, c.fidelity_starts_on, x.access_until from public.eva_finance_contracts c
    join private.eva_finance_postpaid_billing_acceptances a on a.contract_id=c.id
    left join private.eva_finance_contract_cancellations x on x.contract_id=c.id
    where c.billing_mode='POSTPAID' and c.fidelity_starts_on is not null
      and (c.status='active' or x.id is not null)
  loop
    begin
      contract_issued:=0;
      m:=date_trunc('month',item.fidelity_starts_on)::date;
      last_month:=date_trunc('month',coalesce((item.access_until at time zone 'America/Sao_Paulo')::date-1,as_of))::date;
      while m<date_trunc('month',as_of)::date and m<=last_month loop
        if not exists(select 1 from public.eva_finance_installments where legacy_source='eva_postpaid_invoice'
          and legacy_id=item.id::text||':'||to_char(m,'YYYY-MM')) then
          perform private.eva_finance_postpaid_issue_invoice(item.id,m);
          contract_issued:=contract_issued+1;
        end if;
        m:=(m+interval '1 month')::date;
      end loop;
      issued:=issued+contract_issued;
    exception when others then
      -- This contract's months roll back; the others keep theirs.
      failed:=failed+1;
      insert into public.eva_data_quality_issues(empresa_id,entity_type,entity_id,issue_code,severity,evidence)
      values(item.empresa_id,'finance.postpaid_invoice_issue',item.id,'postpaid_invoice_issue_failed','ERROR',
        jsonb_build_object('sqlstate',sqlstate,'asOf',as_of))
      on conflict(empresa_id,entity_type,entity_id,issue_code,status) do nothing;
    end;
  end loop;
  return jsonb_build_object('issued',issued,'failed',failed,'asOf',as_of,'externalEffects',false);
end; $$;
revoke all on function public.eva_finance_postpaid_invoices_issue(date) from public,anon,authenticated;
grant execute on function public.eva_finance_postpaid_invoices_issue(date) to service_role;

-- 3. Asserted in-place patch of the reseller seller commission (same pattern
-- as 20261019200000).
do $$
declare fn regprocedure:='private.eva_revenda_seller_commission(uuid,private.eva_business_units,uuid,date)'::regprocedure;
  definition text:=pg_catalog.pg_get_functiondef(fn);
  marker text:='and fr.amount_cents>=c.gross_amount_cents';
  replacement text:=$r$and (c.billing_mode='POSTPAID' or fr.amount_cents>=c.gross_amount_cents)$r$;
begin
  if (length(definition)-length(replace(definition,marker,'')))/length(marker)<>1 then
    raise exception 'postpaid_commission_definition_mismatch';
  end if;
  execute replace(definition,marker,replacement);
end $$;
