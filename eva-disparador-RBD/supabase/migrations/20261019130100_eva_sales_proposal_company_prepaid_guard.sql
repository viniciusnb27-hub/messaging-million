-- A company proposal above 4 vidas is billed by monthly invoice only.
--
-- The patient portal can collect a prepaid company plan only from the "Empresa 1 a 4
-- vidas" catalog (contract session, PR #463 raises sales_proposal_prepaid_company_unavailable
-- on acceptance). A 5+ vidas PIX proposal could therefore never be accepted; refuse it
-- when the seller saves it instead. Forward-only guard on the private table, so every
-- writer (eva_seller_proposal_save today) is covered without redefining it.

begin;

create or replace function private.eva_sales_proposal_company_prepaid_guard()
returns trigger
language plpgsql
set search_path = ''
as $function$
begin
  if new.customer_kind = 'COMPANY' and new.billing_mode = 'PREPAID' and new.lives > 4 then
    raise exception 'sales_proposal_prepaid_company_unavailable' using errcode = '22023';
  end if;
  return new;
end;
$function$;
revoke all on function private.eva_sales_proposal_company_prepaid_guard()
  from public, anon, authenticated, service_role;

drop trigger if exists eva_sales_proposal_company_prepaid_guard on private.eva_sales_proposals;
create trigger eva_sales_proposal_company_prepaid_guard
  before insert or update of customer_kind, billing_mode, lives on private.eva_sales_proposals
  for each row execute function private.eva_sales_proposal_company_prepaid_guard();

commit;
