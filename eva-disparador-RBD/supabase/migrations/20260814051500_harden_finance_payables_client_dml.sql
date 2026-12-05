begin;

-- Expense approval is the only supported client path that may materialize a
-- payable. C-Level RLS remains useful for reads, but table DML would let an
-- authenticated C-Level bypass the approval request, four-eyes review and
-- finance audit performed by the SECURITY DEFINER command boundary.
revoke insert, update, delete
  on table public.eva_finance_payables
  from authenticated;

-- Preserve the existing read model. Privileged backend/service operations are
-- intentionally unchanged; this patch only closes the client-role write path.
grant select
  on table public.eva_finance_payables
  to authenticated;

commit;
