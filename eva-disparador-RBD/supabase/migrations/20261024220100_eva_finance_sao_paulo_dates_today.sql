-- "Today" in São Paulo for the sale and the patient plan (financeiro de ponta
-- a ponta, 2026-10-23). Follows 20261019230100.
--
-- The database session runs in UTC, so current_date is already tomorrow from
-- 21:00 in São Paulo. Between 21:00 and midnight:
--   * a patient plan bought (eva_patient_plan_prepare) or resumed
--     (private.eva_patient_plan_refresh_draft_due_date) got installment 1 and
--     the Asaas PIX due tomorrow; the paid cycle then starts tomorrow, and the
--     patient who just paid is shown as ATRASADO until midnight;
--   * the seller could not pick today as the due date of an accepted sale
--     (eva_finance_prepare_accepted_sale: sale_due_date_invalid);
--   * a contract activated by the checkout started tomorrow (starts_at);
--   * commission and franchise rules and the accounting fallback dates used the
--     UTC day.
-- Every current_date of these functions becomes the São Paulo date. The count
-- of each function is asserted, so a definition that changed meanwhile fails
-- the migration instead of being patched blindly.
create function private.eva_sp_today_patch(p_function regprocedure,p_count integer)
returns void language plpgsql security definer set search_path='' as $$
declare definition text:=pg_catalog.pg_get_functiondef(p_function); occurrences integer;
begin
  occurrences:=(length(definition)-length(replace(definition,'current_date','')))/length('current_date');
  if occurrences<>p_count then
    raise exception 'sao_paulo_today_definition_mismatch: % (% of %)',p_function,occurrences,p_count;
  end if;
  execute replace(definition,'current_date',$r$(pg_catalog.now() at time zone 'America/Sao_Paulo')::date$r$);
end; $$;
revoke all on function private.eva_sp_today_patch(regprocedure,integer) from public,anon,authenticated,service_role;

select private.eva_sp_today_patch('public.eva_patient_plan_prepare(jsonb)'::regprocedure,1);
select private.eva_sp_today_patch('private.eva_patient_plan_refresh_draft_due_date(uuid,uuid,uuid)'::regprocedure,4);
select private.eva_sp_today_patch('public.eva_patient_plan_checkout_command(uuid,text,jsonb)'::regprocedure,1);
select private.eva_sp_today_patch('public.eva_finance_prepare_accepted_sale(uuid,uuid,jsonb)'::regprocedure,2);
select private.eva_sp_today_patch('public.eva_finance_accepted_sale_checkout_finish(uuid,uuid,uuid,text,text,text,text,bigint,text,text,text)'::regprocedure,1);
select private.eva_sp_today_patch('public.eva_finance_allocate_contract_sale(uuid,uuid,text,text)'::regprocedure,2);
select private.eva_sp_today_patch('public.eva_finance_allocate_contract_franchise_profit_share(uuid,uuid,bigint,text)'::regprocedure,2);
select private.eva_sp_today_patch('private.eva_finance_post_receivable(uuid)'::regprocedure,1);
select private.eva_sp_today_patch('private.eva_finance_post_provider_fee(uuid)'::regprocedure,1);
select private.eva_sp_today_patch('private.eva_finance_period_lock_guard()'::regprocedure,1);

drop function private.eva_sp_today_patch(regprocedure,integer);
