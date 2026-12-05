-- Owner decisions (2026-10-17): the paid cancellation fine generates no seller
-- commission, CLT and MEI alike, and stays out of the franchise 30% share. The fine is a receivable of a cancelled
-- contract (installment legacy_source 'eva_contract_fine', 20261019160000).
-- Every seller commission path reads eva_finance_receivables; this keeps them
-- from ever counting a fine receipt:
--   * v11 engine: payment sequence (first three receivables) and the first
--     available receivable skip fines, so a fine never takes a settlement slot
--     or becomes the contract's first sale;
--   * weekly closure: a fine is not part of the suspended commission basis;
--   * reseller seller commission (CLT/MEI): a fine is never the first receipt
--     that makes a contract a sale;
--   * franchise 30% share: a fine never accrues a share entry and is not a line
--     of the reseller share statement.
-- The fine stays revenue in the management ledger.
-- Each live body is patched in place only where an asserted fragment appears
-- exactly once; owner, grants and signature stay.
begin;

create function private.eva_finance_payment_is_contract_fine(p_payment_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select exists(select 1 from public.eva_finance_payments p
    join public.eva_finance_installments n on n.id=p.installment_id
    where p.id=p_payment_id and n.legacy_source='eva_contract_fine');
$$;
revoke all on function private.eva_finance_payment_is_contract_fine(uuid) from public,anon,authenticated,service_role;

create function private.eva_fine_commission_patch(p_function regprocedure,p_marker text,p_replacement text)
returns void language plpgsql set search_path='' as $$
declare definition text:=pg_catalog.pg_get_functiondef(p_function); v_owner oid; v_acl aclitem[];
begin
  select p.proowner,p.proacl into v_owner,v_acl from pg_catalog.pg_proc p where p.oid=p_function;
  if strpos(definition,'eva_finance_payment_is_contract_fine')>0 then
    raise exception 'contract_fine_commission_already_patched: %',p_function;
  end if;
  if strpos(definition,p_marker)=0 or strpos(substr(definition,strpos(definition,p_marker)+length(p_marker)),p_marker)>0 then
    raise exception 'contract_fine_commission_definition_mismatch: %',p_function;
  end if;
  execute replace(definition,p_marker,p_replacement);
  if not exists(select 1 from pg_catalog.pg_proc p where p.oid=p_function and p.proowner=v_owner and p.proacl is not distinct from v_acl) then
    raise exception 'contract_fine_commission_identity_changed: %',p_function;
  end if;
end; $$;
revoke all on function private.eva_fine_commission_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

select private.eva_fine_commission_patch('private.eva_sales_payment_sequence(uuid,uuid)'::regprocedure,
  'where r.source_contract_id=p_contract_id and r.status=''available'' and r.reversed_at is null',
  'where r.source_contract_id=p_contract_id and r.status=''available'' and r.reversed_at is null'
  ||' and not private.eva_finance_payment_is_contract_fine(r.payment_id)');
select private.eva_fine_commission_patch('private.eva_sales_first_available_receivable(uuid)'::regprocedure,
  'where r.source_contract_id=p_contract_id and r.status=''available'' and r.reversed_at is null',
  'where r.source_contract_id=p_contract_id and r.status=''available'' and r.reversed_at is null'
  ||' and not private.eva_finance_payment_is_contract_fine(r.payment_id)');
select private.eva_fine_commission_patch('private.eva_finance_weekly_commission_snapshot(uuid,uuid,date,date,jsonb)'::regprocedure,
  'and (c.cancelled_at is not null or c.status=''cancelled'');',
  'and (c.cancelled_at is not null or c.status=''cancelled'')'
  ||' and not private.eva_finance_payment_is_contract_fine(r.payment_id);');
select private.eva_fine_commission_patch('private.eva_revenda_seller_commission(uuid,private.eva_business_units,uuid,date)'::regprocedure,
  'where r.empresa_id=p_empresa_id and r.source_contract_id=c.id',
  'where r.empresa_id=p_empresa_id and r.source_contract_id=c.id'
  ||' and not private.eva_finance_payment_is_contract_fine(r.payment_id)');

select private.eva_fine_commission_patch('private.eva_franchise_accrue_share_for_payment(uuid)'::regprocedure,
  'if not found or v_receivable.source_contract_id is null then return null; end if;',
  'if not found or v_receivable.source_contract_id is null then return null; end if;'
  ||' if private.eva_finance_payment_is_contract_fine(p_payment_id) then return null; end if;');
select private.eva_fine_commission_patch('public.eva_revenda_share_statement(uuid,uuid,date)'::regprocedure,
  'and r.status=''available'' and r.reversed_at is null and p.status=''confirmed''',
  'and r.status=''available'' and r.reversed_at is null and p.status=''confirmed'''
  ||' and not private.eva_finance_payment_is_contract_fine(r.payment_id)');

drop function private.eva_fine_commission_patch(regprocedure,text,text);

notify pgrst, 'reload schema';
commit;
