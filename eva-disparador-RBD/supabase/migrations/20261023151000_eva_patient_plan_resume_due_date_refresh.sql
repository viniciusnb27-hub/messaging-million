begin;

-- A portal draft keeps installment 1 due on the day it was prepared
-- (eva_patient_plan_prepare writes current_date), and the checkout sends that
-- date as the Asaas subscription nextDueDate. A draft prepared while the PIX
-- permit was off and resumed days later would ask Asaas for a first charge in
-- the past. The resume now moves that date to today, only while nothing has
-- reached the provider: draft contract, installment 1 pending without an
-- external charge, and no checkout intent or subscription row for it. The
-- amount, the request hash (which has no due date) and every other field stay
-- as they are; each move is recorded in the ledger.

create or replace function private.eva_patient_plan_refresh_draft_due_date(
 p_contract_id uuid,p_actor_user_id uuid,p_product_id uuid)
returns date language plpgsql security definer set search_path='' as $$
declare c public.eva_finance_contracts; n public.eva_finance_installments;
begin
 select * into c from public.eva_finance_contracts where id=p_contract_id for update;
 if c.id is null or c.status is distinct from 'draft' or c.cancelled_at is not null
  or not coalesce(c.commercial_snapshot ? 'patientPlan',false) then return null; end if;
 select * into n from public.eva_finance_installments where contract_id=c.id and empresa_id=c.empresa_id
  order by installment_number limit 1 for update;
 if n.id is null or n.status is distinct from 'pending' or n.external_charge_id is not null
  or n.due_date>=current_date
  or exists(select 1 from private.eva_finance_accepted_sale_checkout_intents i where i.installment_id=n.id or i.contract_id=c.id)
  or exists(select 1 from private.eva_patient_plan_subscriptions s where s.contract_id=c.id) then
  return n.due_date; end if;
 update public.eva_finance_installments set due_date=current_date,updated_at=now() where id=n.id;
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
 values(c.empresa_id,p_product_id,'finance.contract',c.id,'PATIENT_PLAN_DRAFT_DUE_DATE_REFRESHED','FINANCE_CONTROL',
  jsonb_build_object('installmentId',n.id,'previousDueDate',n.due_date,'newDueDate',current_date,'source','eva_patient_plan_resume'),
  p_actor_user_id);
 return current_date;
end; $$;
revoke all on function private.eva_patient_plan_refresh_draft_due_date(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- Same body as 20261007053601 (identical in production on 2026-10-23), now
-- VOLATILE because it may refresh the draft due date above.
create or replace function public.eva_patient_plan_resume(p_contract_id uuid)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare uid uuid:=auth.uid(); scope jsonb; c public.eva_finance_contracts; n public.eva_finance_installments;
 i private.eva_finance_accepted_sale_checkout_intents;
begin
 if not coalesce(private.eva_patient_auth_session_allowed(),false) then raise exception 'patient_plan_access_denied' using errcode='42501'; end if;
 scope:=private.eva_patient_plan_scope(uid,false);
 select contract.* into c from public.eva_finance_contracts contract
 where contract.id=p_contract_id and contract.empresa_id=(scope->>'empresaId')::uuid
 and contract.source_lead_id=(scope->>'clientId')::uuid and contract.cancelled_at is null
 and contract.status in ('draft','active') and contract.commercial_snapshot ? 'patientPlan';
 if c.id is null or not exists(select 1 from public.eva_commands cmd
  where cmd.id=(c.commercial_snapshot->>'preparationCommandId')::uuid and cmd.empresa_id=c.empresa_id
  and cmd.aggregate_id=c.id and cmd.command_type='patient.plan.prepare' and cmd.status='EXECUTED' and cmd.actor_user_id=uid) then
  raise exception 'patient_plan_resume_denied' using errcode='42501'; end if;
 select installment.* into n from public.eva_finance_installments installment where installment.contract_id=c.id
 and installment.empresa_id=c.empresa_id order by installment.installment_number limit 1;
 if n.id is null or n.status is distinct from 'pending' then raise exception 'patient_plan_resume_denied' using errcode='42501'; end if;
 perform private.eva_patient_plan_refresh_draft_due_date(c.id,uid,(scope->>'productId')::uuid);
 select intent.* into i from private.eva_finance_accepted_sale_checkout_intents intent where intent.installment_id=n.id and intent.actor_user_id=uid;
 return jsonb_build_object('contractId',c.id,'installmentId',n.id,'empresaId',c.empresa_id,
  'productId',(scope->>'productId')::uuid,'productCode','MOBIMEDICAL','benefitActivated',false,
  'checkoutStatus',case when i.status='DISPATCHING' then 'IN_PROGRESS' else i.status end,
  'paymentUrl',case when i.status='CREATED' then i.checkout_url end,'externalEffects',false);
end; $$;
revoke all on function public.eva_patient_plan_resume(uuid) from public,anon,service_role;
grant execute on function public.eva_patient_plan_resume(uuid) to authenticated;

notify pgrst,'reload schema';
commit;
