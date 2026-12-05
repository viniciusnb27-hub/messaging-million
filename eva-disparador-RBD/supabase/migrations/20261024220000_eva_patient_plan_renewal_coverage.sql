-- Monthly renewal paid before its due date (financeiro de ponta a ponta, 2026-10-23).
--
-- Two BEFORE INSERT triggers shape the PA entitlement of an Asaas payment, in
-- name order:
--   1. eva_finance_received_monthly_pa_window (one-off monthly sales): window
--      from the moment the payment was received, for one month;
--   2. eva_patient_plan_period_entitlement (monthly subscription): window of
--      the subscription period, capped by whatever trigger 1 left.
-- For a subscription the cap is wrong. A PIX paid before the due date (Asaas
-- issues the next charge in advance) produced valid_from = due date and
-- valid_until = received + 1 month: the paid month became a few hours of
-- access, and a charge paid more than a month ahead violated
-- eva_clinic_entitlements_check, which aborts the whole inbox batch
-- (eva_finance_asaas_payment_inbox_process) for every customer, at every run.
-- The subscription period now owns the window: due date to next due date, in
-- São Paulo time (coverage_until is already São Paulo, 20261019230100).
--
-- The same early payment never reached the dependents: their coverage is
-- copied from the holder's current entitlements only, and a future window is
-- not current. It is now copied as soon as the period is RECEIVED.
--
-- Production has no subscription period yet: no row to correct.
create function private.eva_renewal_coverage_patch(p_function regprocedure,p_marker text,p_replacement text)
returns void language plpgsql security definer set search_path='' as $$
declare definition text:=pg_catalog.pg_get_functiondef(p_function);
begin
  if (length(definition)-length(replace(definition,p_marker,'')))/length(p_marker)<>1 then
    raise exception 'renewal_coverage_definition_mismatch: %',p_function;
  end if;
  execute replace(definition,p_marker,p_replacement);
end; $$;
revoke all on function private.eva_renewal_coverage_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

select private.eva_renewal_coverage_patch('private.eva_patient_plan_period_entitlement()'::regprocedure,
  $m$  new.valid_from:=p.due_date::timestamp at time zone 'UTC';
  new.valid_until:=least(coalesce(new.valid_until,p.coverage_until),p.coverage_until);$m$,
  $r$  -- The paid cycle is the period itself, whatever day the PIX was paid.
  new.valid_from:=p.due_date::timestamp at time zone 'America/Sao_Paulo';
  new.valid_until:=p.coverage_until;$r$);

select private.eva_renewal_coverage_patch('private.eva_patient_plan_project_contract(uuid)'::regprocedure,
  $m$  where e.id in(select private.eva_clinic_received_pa_entitlement_ids(c.empresa_id,(c.commercial_snapshot#>>'{offer,sale_product_id}')::uuid,c.source_lead_id))$m$,
  $r$  where (e.id in(select private.eva_clinic_received_pa_entitlement_ids(c.empresa_id,(c.commercial_snapshot#>>'{offer,sale_product_id}')::uuid,c.source_lead_id))
   -- A cycle paid in advance starts in the future: its dependents get the same window now.
   or (e.client_id=c.source_lead_id and e.entitlement_type='PA' and e.status='ACTIVE' and e.valid_from>now() and p.status='confirmed'
    and exists(select 1 from private.eva_patient_plan_subscription_periods period
     where period.installment_id=n.id and period.provider_payment_id=p.provider_payment_id and period.status='RECEIVED')))$r$);

-- One event can no longer stop the money of everyone. An unexpected error in
-- one inbox row (like the check violation above) rolled back the batch and the
-- same row came first again at every run. Each row now runs in its own
-- subtransaction: on a data error only that row is rolled back and goes back
-- to the queue with the attempt counted (HELD with the SQLSTATE after 5), and
-- the rest of the batch goes on. Transaction-level failures (serialization,
-- deadlock, resources, cancel, internal) still abort the batch for a retry.
do $$
declare definition text:=pg_catalog.pg_get_functiondef('public.eva_finance_asaas_payment_inbox_process(integer)'::regprocedure);
  declare_marker text:=$m$  v_claimed integer:=0; v_processed integer:=0; v_held integer:=0;$m$;
  open_marker text:=$m$    v_claimed:=v_claimed+1;
    v_monthly_inbox_ids:=array_append(v_monthly_inbox_ids,i.id);$m$;
  close_marker text:=$m$    update private.eva_finance_asaas_event_inbox set status='PROCESSED',processed_at=now(),hold_reason=null where id=i.id; v_processed:=v_processed+1;
  end loop;$m$;
begin
  if (length(definition)-length(replace(definition,declare_marker,'')))/length(declare_marker)<>1
    or (length(definition)-length(replace(definition,open_marker,'')))/length(open_marker)<>1
    or (length(definition)-length(replace(definition,close_marker,'')))/length(close_marker)<>1 then
    raise exception 'renewal_coverage_definition_mismatch: eva_finance_asaas_payment_inbox_process';
  end if;
  definition:=replace(definition,declare_marker,declare_marker||E'\n  v_error_state text;');
  definition:=replace(definition,open_marker,open_marker||E'\n    begin');
  execute replace(definition,close_marker,$r$    update private.eva_finance_asaas_event_inbox set status='PROCESSED',processed_at=now(),hold_reason=null where id=i.id; v_processed:=v_processed+1;
    exception when others then
      get stacked diagnostics v_error_state=returned_sqlstate;
      if left(v_error_state,2) in ('40','53','54','55','57','58','XX') then raise; end if;
      -- Retried at the next runs; after 5 attempts it waits for a person.
      update private.eva_finance_asaas_event_inbox set processing_attempts=processing_attempts+1,
        status=case when processing_attempts+1>=5 then 'HELD' else 'PENDING_PROCESSING' end,
        hold_reason=case when processing_attempts+1>=5 then 'processing_failed_'||v_error_state end where id=i.id;
      v_held:=v_held+1;
    end;
  end loop;$r$);
end $$;

drop function private.eva_renewal_coverage_patch(regprocedure,text,text);
