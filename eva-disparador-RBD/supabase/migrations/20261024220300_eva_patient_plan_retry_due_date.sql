-- A new attempt after a failed PIX never sends a past due date (FIN-01, 2026-10-23).
--
-- When the first attempt fails before anything charges (Asaas refused it, or it
-- failed before the POST), the intent becomes FAILED and the subscription row
-- keeps first_due_date. The next "Gerar PIX" (claim of the same intent) reused
-- that date: from the next day on, Asaas got a nextDueDate in the past.
-- 20261023151000 refreshes the due date only before the first attempt (no
-- intent, no subscription row). Now the claim of a retry also moves installment
-- 1 and the subscription's first_due_date to today in São Paulo, only while
-- nothing reached Asaas (no provider subscription, installment pending without
-- external charge). The change is recorded in the ledger
-- (patient.plan.subscription.due-date-refreshed).
--
-- Production has one such row (the owner's test of 23/10, FAILED,
-- first_due_date 2026-10-23); it is refreshed at its next claim.
create function private.eva_retry_due_date_patch(p_function regprocedure,p_marker text,p_replacement text)
returns void language plpgsql security definer set search_path='' as $$
declare definition text:=pg_catalog.pg_get_functiondef(p_function);
begin
  if (length(definition)-length(replace(definition,p_marker,'')))/length(p_marker)<>1 then
    raise exception 'retry_due_date_definition_mismatch: %',p_function;
  end if;
  execute replace(definition,p_marker,p_replacement);
end; $$;
revoke all on function private.eva_retry_due_date_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

select private.eva_retry_due_date_patch('public.eva_patient_plan_subscription_command(uuid,text,jsonb)'::regprocedure,
  $m$  elsif s.provider_subscription_id is not null and result->>'status'='CLAIMED' then
   raise exception 'patient_subscription_reconciliation_required' using errcode='42501';
  end if;
  return result||jsonb_build_object('subscriptionId',s.provider_subscription_id);$m$,
  $r$  elsif s.provider_subscription_id is not null and result->>'status'='CLAIMED' then
   raise exception 'patient_subscription_reconciliation_required' using errcode='42501';
  end if;
  -- Nothing reached Asaas yet: never send it a due date already past.
  if result->>'status'='CLAIMED' and s.provider_subscription_id is null
   and s.first_due_date<(pg_catalog.now() at time zone 'America/Sao_Paulo')::date then
   update public.eva_finance_installments set due_date=(pg_catalog.now() at time zone 'America/Sao_Paulo')::date,updated_at=now()
    where id=i.installment_id and status='pending' and external_charge_id is null;
   if found then
    perform private.eva_patient_plan_subscription_record(s.id,'due-date-refreshed',
     jsonb_build_object('previousDueDate',s.first_due_date,'newDueDate',(pg_catalog.now() at time zone 'America/Sao_Paulo')::date));
    update private.eva_patient_plan_subscriptions set first_due_date=(pg_catalog.now() at time zone 'America/Sao_Paulo')::date,
     version=version+1,updated_at=now() where id=s.id returning * into s;
   end if;
  end if;
  return result||jsonb_build_object('subscriptionId',s.provider_subscription_id);$r$);

drop function private.eva_retry_due_date_patch(regprocedure,text,text);
