begin;

-- This SECURITY DEFINER lookup returns pending billing data and is an internal
-- worker capability only.  Explicit role revokes also prevent PUBLIC ACL
-- inheritance from re-exposing it through the Data API.
revoke all on function public.eva_finance_get_open_invoice_for_whatsapp(uuid, text)
  from public, anon, authenticated;
grant execute on function public.eva_finance_get_open_invoice_for_whatsapp(uuid, text)
  to service_role;

commit;
