-- Money and access dates in São Paulo time (teste total do financeiro, 2026-10-18).
--
-- The database session runs in UTC (Supabase default). Four places turned a
-- calendar date into an instant, or read "today", in UTC instead of São Paulo:
--
--   * the Asaas paymentDate '2026-02-10' became 2026-02-10 00:00 UTC, which is
--     09/02 21:00 in São Paulo. The fidelity start (and the 7-day withdrawal
--     window, and every fidelity month boundary) was recorded one day early,
--     so a person cancelling on day 7 was fined; a payment on the 1st of a
--     month counted as the previous month in the seller commission statement.
--     Fixed in the canonical inbox worker and in the contract receivables
--     (fine / post-paid invoice) worker.
--   * monthly coverage ended at 00:00 UTC of the next due date, i.e. 21:00 the
--     day before in São Paulo, and the portal showed one day less.
--   * the prepaid financial state compared due dates with the UTC current_date,
--     so a patient became ATRASADO at 21:00 São Paulo on the due day.
--   * the C-Level "contas a pagar vencidas" used the UTC current_date.
--
-- Each patch replaces an asserted fragment in place (same pattern as
-- 20261019200000) and fails the migration if the live definition differs.
-- Rows already written are not rewritten here; see the release notes for the
-- read-only check.
create function private.eva_sp_date_patch(p_function regprocedure,p_marker text,p_replacement text,p_count integer)
returns void language plpgsql security definer set search_path='' as $$
declare definition text:=pg_catalog.pg_get_functiondef(p_function); occurrences integer;
begin
  -- A second run finds the marker gone and fails here too.
  occurrences:=(length(definition)-length(replace(definition,p_marker,'')))/length(p_marker);
  if occurrences<>p_count then
    raise exception 'sao_paulo_date_definition_mismatch: % (% of %)',p_function,occurrences,p_count;
  end if;
  execute replace(definition,p_marker,p_replacement);
end; $$;
revoke all on function private.eva_sp_date_patch(regprocedure,text,text,integer) from public,anon,authenticated,service_role;

select private.eva_sp_date_patch('public.eva_finance_asaas_payment_inbox_process(integer)'::regprocedure,
  $m$(i.normalized_event->>'paymentDate')::date::timestamptz$m$,
  $r$((i.normalized_event->>'paymentDate')::date::timestamp at time zone 'America/Sao_Paulo')$r$,1);
select private.eva_sp_date_patch('public.eva_finance_contract_receivables_inbox_process(uuid,text,integer)'::regprocedure,
  $m$(i.normalized_event->>'paymentDate')::date::timestamptz$m$,
  $r$((i.normalized_event->>'paymentDate')::date::timestamp at time zone 'America/Sao_Paulo')$r$,1);
select private.eva_sp_date_patch('private.eva_patient_plan_subscription_period(uuid,text,date)'::regprocedure,
  $m$::date::timestamp at time zone 'UTC');$m$,
  $r$::date::timestamp at time zone 'America/Sao_Paulo');$r$,1);
select private.eva_sp_date_patch('private.eva_patient_plan_financial_state_base(uuid,uuid,uuid)'::regprocedure,
  'current_date',$r$(pg_catalog.now() at time zone 'America/Sao_Paulo')::date$r$,2);
select private.eva_sp_date_patch('private.eva_patient_plan_subscription_restrict(uuid)'::regprocedure,
  'current_date',$r$(pg_catalog.now() at time zone 'America/Sao_Paulo')::date$r$,1);
select private.eva_sp_date_patch('public.eva_finance_command_center(uuid,date,date)'::regprocedure,
  'due_date<current_date',$r$due_date<(pg_catalog.now() at time zone 'America/Sao_Paulo')::date$r$,1);

drop function private.eva_sp_date_patch(regprocedure,text,text,integer);

-- One-off correction of rows already written with the UTC date, for the owner
-- to run later in the SQL editor (database owner only; no API role can call it):
--   select public.eva_finance_sao_paulo_dates_correction();      -- dry run: lists what would change
--   select public.eva_finance_sao_paulo_dates_correction(true);  -- applies it
-- Idempotent: a corrected payment no longer matches the UTC-midnight signature.
-- It moves an Asaas payment's paid_at (and its receivable's available_at) from
-- 00:00 UTC to 00:00 São Paulo of the same paymentDate, and the fidelity start
-- and end of an active PREPAID contract whose fidelity began on that payment.
-- It never edits append-only records: cancellations (and their fines), frozen
-- franchise share entries and ledger entries are only listed for review.
create function public.eva_finance_sao_paulo_dates_correction(p_apply boolean default false)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_payments jsonb; v_contracts jsonb; v_review jsonb; v_shares jsonb;
begin
  create temp table if not exists eva_sp_fix(payment_id uuid primary key, contract_id uuid, old_paid_at timestamptz,
    new_paid_at timestamptz) on commit drop;
  truncate pg_temp.eva_sp_fix;
  insert into pg_temp.eva_sp_fix
  select pay.id,n.contract_id,pay.paid_at,((i.normalized_event->>'paymentDate')::date::timestamp at time zone 'America/Sao_Paulo')
  from public.eva_finance_payments pay
  join public.eva_finance_installments n on n.id=pay.installment_id
  join private.eva_finance_asaas_event_inbox i on i.empresa_id=pay.empresa_id and i.event_id=pay.raw_event_id
  where pay.provider='asaas' and i.normalized_event->>'paymentDate' ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
    and pay.paid_at=((i.normalized_event->>'paymentDate')::date::timestamp at time zone 'UTC');

  select coalesce(jsonb_agg(jsonb_build_object('paymentId',f.payment_id,'contractId',f.contract_id,
    'oldPaidAt',f.old_paid_at,'newPaidAt',f.new_paid_at) order by f.old_paid_at),'[]'::jsonb) into v_payments from pg_temp.eva_sp_fix f;
  -- Fidelity that started on the shifted payment (its São Paulo date is one day early).
  select coalesce(jsonb_agg(jsonb_build_object('contractId',c.id,'status',c.status,'oldFidelityStartsOn',c.fidelity_starts_on,
    'newFidelityStartsOn',(f.new_paid_at at time zone 'America/Sao_Paulo')::date,'cancelled',x.id is not null)),'[]'::jsonb)
    into v_contracts
  from pg_temp.eva_sp_fix f join public.eva_finance_contracts c on c.id=f.contract_id
  left join private.eva_finance_contract_cancellations x on x.contract_id=c.id
  where c.billing_mode='PREPAID' and c.fidelity_starts_on=(f.old_paid_at at time zone 'America/Sao_Paulo')::date;
  select coalesce(jsonb_agg(e) filter (where (e->>'cancelled')::boolean),'[]'::jsonb) into v_review from jsonb_array_elements(v_contracts) e;
  select coalesce(jsonb_agg(jsonb_build_object('shareEntryId',s.id,'paymentId',s.payment_id,'status',s.status)),'[]'::jsonb)
    into v_shares from private.eva_franchise_share_entries s join pg_temp.eva_sp_fix f on f.payment_id=s.payment_id;

  if p_apply then
    update public.eva_finance_receivables r set available_at=f.new_paid_at
      from pg_temp.eva_sp_fix f where r.payment_id=f.payment_id and r.available_at=f.old_paid_at;
    update public.eva_finance_payments p set paid_at=f.new_paid_at
      from pg_temp.eva_sp_fix f where p.id=f.payment_id;
    perform pg_catalog.set_config('eva.contract_fidelity_writer','on',true);
    update public.eva_finance_contracts c set fidelity_starts_on=(f.new_paid_at at time zone 'America/Sao_Paulo')::date,
      fidelity_ends_on=((f.new_paid_at at time zone 'America/Sao_Paulo')::date+interval '12 months')::date,updated_at=now()
      from pg_temp.eva_sp_fix f
      where c.id=f.contract_id and c.billing_mode='PREPAID'
        and c.fidelity_starts_on=(f.old_paid_at at time zone 'America/Sao_Paulo')::date
        and not exists(select 1 from private.eva_finance_contract_cancellations x where x.contract_id=c.id);
    perform pg_catalog.set_config('eva.contract_fidelity_writer','off',true);
  end if;
  return jsonb_build_object('applied',p_apply,'payments',v_payments,'contracts',v_contracts,
    'cancelledContractsToReview',v_review,'frozenShareEntriesToReview',v_shares,
    'note','Seller commission statements are computed from paid_at and follow the corrected date. Cancellations, fines and frozen share entries are not changed.');
end; $$;
revoke all on function public.eva_finance_sao_paulo_dates_correction(boolean) from public,anon,authenticated,service_role;
